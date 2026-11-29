import Cocoa

// ═══════════════════════════════════════════════════════════
//  Le terminal, dans le fil du chat
//
//    $ ls -la            sûre : exécutée, sortie en direct
//    $ rm vieux.txt      à valider : carte « Approuver / Rejeter »
//    $ sudo …            root : carte, puis mot de passe macOS
//    $ rm -rf ~          refusée : jamais exécutée
//
//  Une carte de validation ne sert qu'une fois : approuvée ou
//  rejetée, elle se fige. La sortie complète reste copiable même
//  quand la bulle n'en montre que la fin.
// ═══════════════════════════════════════════════════════════

/// Ce que le chat garde du terminal : les cartes déjà tranchées, les
/// sorties complètes, les travaux en cours.
final class TerminalChatState {
    static let shared = TerminalChatState()
    var decided: Set<UUID> = []
    var outputs: [UUID: String] = [:]
    var jobs: [UUID: TerminalJob] = [:]
}

extension ChatPanelView {

    /// « $ cmd », « /sh cmd » ou « /terminal cmd » : la commande, sinon nil.
    static func terminalCommand(_ text: String) -> String? {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        for p in ["$ ", "/sh ", "/terminal "] where t.hasPrefix(p) {
            let c = String(t.dropFirst(p.count)).trimmingCharacters(in: .whitespaces)
            return c.isEmpty ? nil : c
        }
        if t.hasPrefix("$"), t.count > 1 { return String(t.dropFirst()).trimmingCharacters(in: .whitespaces) }
        return nil
    }

    private var tm: TerminalManager { .shared }
    private var st: TerminalChatState { .shared }
    private var mood: ((BudExpression, TimeInterval) -> Void)? { BudAgentManager.shared.onExpression }

    func terminal(_ cmd: String) {
        // « cd » : géré par BUD (chaque commande a son propre shell).
        if let r = tm.changeDirectory(cmd) {
            var m = ChatMsg(fromBud: true, text: r.message, date: Date())
            m.tool = ToolBubble(icon: "folder", tint: TH.accent, phase: r.ok ? .ok : .failed)
            append(m)
            tm.log(r.ok ? "cd" : "cd-échec", cmd)
            refreshTerminalPrompt()
            return
        }

        let a = CommandAnalyzer.assess(cmd)
        switch a.risk {
        case .safe:
            tm.log("auto", cmd)
            execute(cmd, asRoot: false)
        case .refused:
            tm.log("refusé", cmd)
            let why = a.reasons.map { "• " + $0 }.joined(separator: "\n")
            var m = ChatMsg(fromBud: true,
                            text: "✕ Commande refusée — BUD ne l'exécutera pas, même approuvée.\n\n$ \(cmd)\n\n" + why
                                + "\n\nSi c'est vraiment voulu, faites-le vous-même dans Terminal, en connaissance de cause.",
                            date: Date())
            m.tool = ToolBubble(icon: "xmark.shield.fill", tint: dangerColor, phase: .failed)
            append(m)
            mood?(.annoyed, 3)
        case .review, .root:
            tm.log(a.risk == .root ? "à valider (root)" : "à valider", cmd)
            confirmCard(cmd, a)
        }
    }

    /// La carte de validation : la commande exacte, le dossier, les risques.
    private func confirmCard(_ cmd: String, _ a: CommandAssessment) {
        let root = a.risk == .root
        var text = root ? "Commande avec privilèges administrateur — votre validation est requise.\n\n"
                        : "Commande à valider — elle peut modifier votre Mac.\n\n"
        text += "$ \(cmd)\n\nDossier : \(tm.cwdShort)\nRisques :\n" + a.reasons.map { "• " + $0 }.joined(separator: "\n")
        if root {
            text += "\n\nApprouver ouvrira la fenêtre d'authentification de macOS : BUD ne voit jamais votre mot de passe."
        }
        var m = ChatMsg(fromBud: true, text: text, date: Date())
        m.tool = ToolBubble(icon: root ? "lock.shield.fill" : "exclamationmark.shield.fill",
                            tint: root ? dangerColor : warnColor, phase: .waiting)
        let id = m.id
        m.actions = [
            ChatAction(title: root ? "Approuver (mot de passe admin)" : "Approuver", icon: "checkmark") { [weak self] in
                self?.decide(id, approve: true, cmd: cmd, a: a)
            },
            ChatAction(title: "Rejeter", icon: "xmark") { [weak self] in
                self?.decide(id, approve: false, cmd: cmd, a: a)
            }
        ]
        append(m)
        mood?(.reflection, 3)
        onStatus?("Commande en attente de votre validation")
    }

    private func decide(_ card: UUID, approve: Bool, cmd: String, a: CommandAssessment) {
        // Une carte ne sert qu'une fois.
        guard !st.decided.contains(card) else { return }
        st.decided.insert(card)
        update(card) {
            $0.actions = []
            $0.tool?.phase = approve ? .ok : .failed
            $0.text = (approve ? "✓ Approuvée" : "✕ Rejetée — rien n'a été exécuté") + "\n\n$ \(cmd)"
        }
        tm.log(approve ? "approuvé" : "rejeté", cmd)
        if approve {
            execute(a.risk == .root ? a.effective : cmd, asRoot: a.risk == .root)
        } else {
            mood?(.neutral, 1.5)
        }
    }

    /// Exécute, et montre la sortie en direct dans sa bulle.
    private func execute(_ cmd: String, asRoot: Bool) {
        let head = (asRoot ? "# " : "$ ") + cmd + "\n"
        var m = ChatMsg(fromBud: true, text: head + "…", date: Date())
        m.mono = true
        m.tool = ToolBubble(icon: "terminal.fill", tint: TH.accent, phase: .working)
        let id = m.id
        m.actions = [ChatAction(title: "Arrêter", icon: "stop.fill") { [weak self] in
            TerminalChatState.shared.jobs[id]?.stop()
            self?.onStatus?("Arrêt demandé")
        }]
        append(m)
        st.outputs[id] = ""
        mood?(.working, 120)
        onStatus?(asRoot ? "En attente de votre mot de passe…" : "Commande en cours…")

        let started = Date()
        let job = tm.run(cmd, asRoot: asRoot, output: { [weak self] chunk in
            guard let s = self else { return }
            s.st.outputs[id, default: ""] += chunk
            s.update(id) { $0.text = head + Self.tail(s.st.outputs[id] ?? "") }
        }, done: { [weak self] status, note in
            guard let s = self else { return }
            s.st.jobs[id] = nil
            var out = s.st.outputs[id] ?? ""
            // L'élévation annulée : osascript le dit à sa façon.
            var cancelled = false
            if asRoot, out.contains("(-128)") {
                out = "Élévation annulée : aucun mot de passe donné, rien n'a été exécuté.\n"
                cancelled = true
            }
            s.st.outputs[id] = out
            let secs = Date().timeIntervalSince(started)
            let dur = secs < 1 ? String(format: "%.0f ms", secs * 1000) : String(format: "%.1f s", secs)
            let ok = status == 0 && note == nil
            var footer = "— " + (ok ? "terminée" : "code de sortie \(status)") + " · \(dur) · \(s.tm.cwdShort)"
            if let n = note { footer += " · \(n)" }
            s.tm.log(cancelled ? "élévation annulée" : "fin \(status)", cmd)
            s.update(id) {
                let body = out.isEmpty ? "(aucune sortie)\n" : Self.tail(out)
                $0.text = head + body + (body.hasSuffix("\n") ? "" : "\n") + footer
                $0.tool?.phase = ok ? .ok : .failed
                $0.actions = out.isEmpty ? [] : [ChatAction(title: "Copier la sortie", icon: "doc.on.doc") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(TerminalChatState.shared.outputs[id] ?? "", forType: .string)
                }]
            }
            s.mood?(ok ? .happy : .sad, ok ? 1.5 : 3)
            s.onStatus?(ok ? "Commande terminée" : "✕ Commande en échec (\(status))")
        })
        st.jobs[id] = job
    }

    /// La fin de la sortie : la bulle reste lisible même pour une sortie
    /// de plusieurs milliers de lignes, copiable en entier.
    static func tail(_ s: String, lines: Int = 80, chars: Int = 6000) -> String {
        var parts = s.components(separatedBy: "\n")
        var hidden = 0
        if parts.count > lines { hidden = parts.count - lines; parts = Array(parts.suffix(lines)) }
        var t = parts.joined(separator: "\n")
        if t.count > chars { t = String(t.suffix(chars)); if hidden == 0 { hidden = -1 } }
        if hidden > 0 { return "… \(hidden) ligne\(hidden > 1 ? "s" : "") plus haut (« Copier la sortie » pour tout)\n" + t }
        if hidden < 0 { return "… début masqué (« Copier la sortie » pour tout)\n" + t }
        return t
    }
}
