import Cocoa

// ═══════════════════════════════════════════════════════════
//  La file des approbations
//
//  Toute demande de validation humaine passe par une seule
//  file, que la section Agents affiche et où l'on valide ou
//  refuse :
//
//    • les agents du Flux — dès qu'un nœud attend une
//      approbation (Nettoyage & Rangement, Cybersécurité…),
//      sa demande y entre, avec ses éléments à cocher ; elle en
//      sort dès qu'elle est tranchée, ici ou dans le Flux ;
//    • les demandes autonomes — une désinstallation analysée
//      dans l'onglet Nettoyage, par exemple ;
//    • les agents IA externes — les fichiers déposés par
//      bud-ask, comme avant.
//
//  La file ne fabrique rien : elle reflète l'état réel des
//  agents (BudAgentManager) et des fichiers d'AgentCenter, et
//  chaque validation exécute la vraie opération sous le nœud
//  concerné du Flux.
// ═══════════════════════════════════════════════════════════

struct PendingApproval {
    enum Origin {
        /// L'approbation d'un nœud du Flux.
        case flux(String)
        /// Une demande autonome, exécutée sous ce nœud du Flux.
        case standalone(node: String)
        /// Un agent IA externe (bud-ask).
        case external(AgentRequest)
    }
    let id: String
    var origin: Origin
    var source: String
    var title: String
    var message: String
    var icon: String
    var tint: NSColor
    var created: Date
    /// Les éléments et l'exécution ; nil pour une demande externe.
    var request: ApprovalRequest?

    var nodeID: String? {
        switch origin {
        case .flux(let id): return id
        case .standalone(let n): return n
        case .external: return nil
        }
    }
}

extension Notification.Name {
    /// Une demande a quitté la file (validée, refusée ou retirée) ; l'objet
    /// est son identifiant.
    static let budApprovalResolved = Notification.Name("BUDApprovalResolved")
}

final class ApprovalManager {
    static let shared = ApprovalManager()

    private(set) var pending: [PendingApproval] = []
    private var standalone: [String: PendingApproval] = [:]
    private var createdAt: [String: Date] = [:]
    private var observers: [([PendingApproval], PendingApproval?) -> Void] = []
    private var started = false

    /// `f(file, nouvelle demande éventuelle)`, sur le fil principal.
    func observe(_ f: @escaping ([PendingApproval], PendingApproval?) -> Void) { observers.append(f) }

    func start() {
        guard !started else { return }
        started = true
        // Chaque changement d'état d'un agent du Flux relit la file.
        BudAgentManager.shared.observe { [weak self] _ in self?.rebuild() }
        rebuild()
    }

    // ── Production ──

    /// Ajoute (ou remplace) une demande autonome.
    func submit(id: String, node: String, source: String, title: String, message: String,
                icon: String, tint: NSColor, request: ApprovalRequest) {
        standalone[id] = PendingApproval(id: id, origin: .standalone(node: node), source: source, title: title,
                                         message: message, icon: icon, tint: tint,
                                         created: createdAt[id] ?? Date(), request: request)
        rebuild()
    }

    /// Retire une demande autonome sans l'exécuter.
    func withdraw(_ id: String) {
        guard standalone.removeValue(forKey: id) != nil else { return }
        rebuild()
    }

    /// Relit l'état réel : nœuds du Flux en attente, demandes autonomes,
    /// fichiers des agents externes.
    func rebuild() {
        let m = BudAgentManager.shared
        var list: [PendingApproval] = []
        for a in m.agents {
            let st = m.state(a.id)
            guard st.status == .needsApproval, let req = st.result?.approval, !req.items.isEmpty else { continue }
            let id = "flux:" + a.id
            list.append(PendingApproval(id: id, origin: .flux(a.id), source: a.name, title: req.title,
                                        message: st.line.isEmpty ? req.message : st.line + "\n" + req.message,
                                        icon: a.icon, tint: a.tint, created: createdAt[id] ?? Date(), request: req))
        }
        list += standalone.values
        for r in AgentCenter.shared.requests {
            let id = "ext:" + r.id
            list.append(PendingApproval(id: id, origin: .external(r), source: r.source, title: r.title,
                                        message: r.detail, icon: r.icon, tint: warnColor,
                                        created: r.createdDate, request: nil))
        }
        list.sort { $0.created < $1.created }

        let before = Set(pending.map { $0.id })
        let after = Set(list.map { $0.id })
        for p in list where createdAt[p.id] == nil { createdAt[p.id] = p.created }
        for gone in before.subtracting(after) {
            createdAt[gone] = nil
            NotificationCenter.default.post(name: .budApprovalResolved, object: gone)
        }
        let fresh = list.filter { !before.contains($0.id) }.last
        // On notifie aussi quand le contenu change (éléments, message).
        let same = before == after && fresh == nil
            && zip(pending, list).allSatisfy { $0.message == $1.message && $0.request?.items.count == $1.request?.items.count }
        pending = list
        if !same { observers.forEach { $0(list, fresh) } }
    }

    // ── Décision ──

    /// Valide avec les éléments cochés : la vraie opération, sous le nœud
    /// du Flux concerné.
    func approve(_ id: String, items: [ApprovalItem]) {
        guard let p = pending.first(where: { $0.id == id }) else { return }
        switch p.origin {
        case .flux(let agent):
            BudAgentManager.shared.approve(agent, items: items)
        case .standalone(let node):
            guard let req = p.request else { return }
            let chosen = items.filter { $0.selected }
            guard !chosen.isEmpty else { return reject(id) }
            standalone[id] = nil
            rebuild()
            let m = BudAgentManager.shared
            if m.agent(node) != nil, m.state(node).status != .running {
                m.runTask(node, title: p.title) { _, finish in req.perform(chosen, finish) }
            } else {
                m.onExpression?(.working, 60)
                req.perform(chosen) { r in
                    DispatchQueue.main.async {
                        m.onExpression?(r.expression, r.hold)
                        m.onStatus?(r.headline)
                    }
                }
            }
        case .external(let r):
            AgentCenter.shared.answer(r, reply: "approved")
        }
    }

    func reject(_ id: String) {
        guard let p = pending.first(where: { $0.id == id }) else { return }
        switch p.origin {
        case .flux(let agent): BudAgentManager.shared.decline(agent)
        case .standalone:
            standalone[id] = nil
            BudAgentManager.shared.onExpression?(.neutral, 2)
            BudAgentManager.shared.onStatus?("Refusé : rien n'a été touché.")
            rebuild()
        case .external(let r): AgentCenter.shared.answer(r, reply: "dismissed")
        }
    }

    func rejectAll() { pending.map { $0.id }.forEach { reject($0) } }
}

// ═══════════════════════════════════════════════════════════
//  La section Agents
// ═══════════════════════════════════════════════════════════

final class AgentsPanelView: NSView {
    private let hero: HeroHeader
    private var emptyIcon: NSImageView!
    private var emptyLabel: NSTextField!
    private var emptyHint: NSTextField!
    private let scroll = NSScrollView(frame: .zero)
    /// Les coches de chaque demande, gardées entre deux rafraîchissements.
    private var selections: [String: [ApprovalItem]] = [:]

    var onAnswered: ((String) -> Void)?
    /// Montrer un nœud dans le Flux (branché par l'application).
    var onShowInFlow: ((String) -> Void)?

    override init(frame: NSRect) {
        hero = HeroHeader(frame: NSRect(x: 0, y: frame.height - 92, width: frame.width, height: 92),
                          title: "Agents", subtitle: "Toutes les validations qui attendent votre décision.")
        super.init(frame: frame)
        build()
    }
    required init?(coder: NSCoder) { fatalError() }

    private func build() {
        let W = bounds.width, H = bounds.height
        addSubview(hero)
        mkSection(self, H - 116, W, "Demandes en attente")

        scroll.frame = NSRect(x: 0, y: 56, width: W, height: H - 180)
        scroll.hasVerticalScroller = true
        scroll.scrollerStyle = .overlay
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.autohidesScrollers = true
        addSubview(scroll)

        let cy = scroll.frame.midY
        emptyIcon = mkIcon(self, "checkmark.circle.fill", x: W / 2 - 14, y: cy + 24, size: 26, alpha: 0.25)
        emptyLabel = mkLabel("Tout est calme", NSRect(x: 0, y: cy - 4, width: W, height: 22), 14, .semibold, alpha: 0.5, .center)
        addSubview(emptyLabel)
        emptyHint = mkLabel("Les demandes des agents du Flux et de vos agents IA (bud-ask) arrivent ici.",
                            NSRect(x: 0, y: cy - 26, width: W, height: 18), 11.5, .regular, alpha: 0.32, .center)
        addSubview(emptyHint)

        let bw = (W - 36) / 4
        let items: [(String, String, () -> Void)] = [
            ("Relire", "arrow.clockwise", {
                AgentCenter.shared.reload(announce: false)
                ApprovalManager.shared.rebuild()
            }),
            ("Tout refuser", "xmark.circle", { [weak self] in
                ApprovalManager.shared.rejectAll()
                self?.onAnswered?("Demandes refusées : rien n'a été touché")
            }),
            ("Copier bud-ask", "doc.on.doc.fill", { [weak self] in
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString("\"\(budSupportDir.path)/bud-ask\" \"Titre\" \"Détail\" \"$PWD\"", forType: .string)
                self?.onAnswered?("Commande copiée")
            }),
            ("Dossier", "folder.fill", { NSWorkspace.shared.open(AgentCenter.shared.dir) })
        ]
        for (i, it) in items.enumerated() {
            let b = GlassButton(frame: NSRect(x: CGFloat(i) * (bw + 12), y: 0, width: bw, height: 40),
                                title: it.0, icon: it.1, compact: true)
            b.onClick = { _ in it.2() }
            addSubview(b)
        }
    }

    /// Les coches d'une demande : reprises si ses éléments n'ont pas changé.
    private func items(for p: PendingApproval) -> [ApprovalItem] {
        let fresh = p.request?.items ?? []
        if let old = selections[p.id], old.map({ $0.id }) == fresh.map({ $0.id }) { return old }
        selections[p.id] = fresh
        return fresh
    }

    func refresh() {
        let reqs = ApprovalManager.shared.pending
        selections = selections.filter { k, _ in reqs.contains { $0.id == k } }
        ThemeRegistry.shared.prune()

        let empty = reqs.isEmpty
        emptyIcon.isHidden = !empty
        emptyLabel.isHidden = !empty
        emptyHint.isHidden = !empty
        hero.set(subtitle: empty ? "Aucune validation en attente."
                                 : "\(reqs.count) demande\(reqs.count > 1 ? "s" : "") attend\(reqs.count > 1 ? "ent" : "") votre décision.",
                 trailing: empty ? "" : "\(reqs.count) en attente")

        let W = scroll.bounds.width - 6
        let doc = FlippedView(frame: NSRect(x: 0, y: 0, width: W, height: 10))
        var y: CGFloat = 0
        let hm = DateFormatter(); hm.dateFormat = "HH:mm"
        for p in reqs.reversed() {
            y = card(p, doc, y, W, hm) + 12
        }
        doc.frame.size.height = max(scroll.bounds.height, y)
        scroll.documentView = doc
    }

    private func wrap(_ s: String, _ v: NSView, x: CGFloat, y: CGFloat, w: CGFloat, size: CGFloat,
                      weight: NSFont.Weight = .regular, alpha: CGFloat = 1, maxLines: Int = 0) -> CGFloat {
        let l = NSTextField(wrappingLabelWithString: s)
        l.font = NSFont.systemFont(ofSize: size, weight: weight)
        l.textColor = TH.text.withAlphaComponent(alpha)
        l.maximumNumberOfLines = maxLines
        l.preferredMaxLayoutWidth = w
        let h = l.fittingSize.height
        l.frame = NSRect(x: x, y: y, width: w, height: h)
        v.addSubview(l)
        return y + h
    }

    /// Une demande : en-tête, message, éléments à cocher, décisions.
    private func card(_ p: PendingApproval, _ doc: NSView, _ y0: CGFloat, _ W: CGFloat, _ hm: DateFormatter) -> CGFloat {
        let host = FlippedView(frame: NSRect(x: 0, y: y0, width: W, height: 10))
        var y: CGFloat = 14
        // En-tête : le nœud, la source, l'heure.
        let disc = NSView(frame: NSRect(x: 14, y: y, width: 26, height: 26))
        disc.wantsLayer = true
        disc.layer?.cornerRadius = 13
        disc.layer?.backgroundColor = p.tint.cgColor
        let ic = NSImageView(frame: NSRect(x: 5, y: 5, width: 16, height: 16))
        ic.image = NSImage(systemSymbolName: p.icon, accessibilityDescription: nil)
        ic.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 11, weight: .semibold)
        ic.contentTintColor = .white
        disc.addSubview(ic)
        host.addSubview(disc)
        let meta = "\(p.source) · \(hm.string(from: p.created))"
        let mw = textWidth(meta, size: 10.5, weight: .medium) + 8
        host.addSubview(mkLabel(meta, NSRect(x: W - mw - 14, y: y + 5, width: mw, height: 16), 10.5, .medium, alpha: 0.45, .right))
        y = wrap(p.title, host, x: 48, y: y + 3, w: W - 48 - mw - 22, size: 13.5, weight: .bold) + 6
        if !p.message.isEmpty {
            y = wrap(p.message, host, x: 48, y: y, w: W - 62, size: 11.5, alpha: 0.65, maxLines: 4) + 8
        }

        // Les éléments réels à examiner.
        let list = items(for: p)
        if !list.isEmpty {
            let shown = list.prefix(12)
            for (i, it) in shown.enumerated() {
                let cb = NSButton(checkboxWithTitle: "", target: self, action: #selector(toggled(_:)))
                cb.frame = NSRect(x: 46, y: y + 1, width: 20, height: 20)
                cb.state = it.selected ? .on : .off
                cb.identifier = NSUserInterfaceItemIdentifier(p.id + "\u{1F}" + String(i))
                host.addSubview(cb)
                let size = it.bytes > 0 ? formatBytes(it.bytes) : ""
                let sw = size.isEmpty ? 0 : textWidth(size, size: 11, weight: .semibold) + 10
                host.addSubview(mkLabel(it.label, NSRect(x: 70, y: y + 2, width: (W - 84 - sw) * 0.45, height: 16), 11.5, .semibold))
                let d = mkLabel(it.detail, NSRect(x: 70 + (W - 84 - sw) * 0.45 + 6, y: y + 3, width: (W - 84 - sw) * 0.55 - 6, height: 15),
                                10.5, .medium, alpha: 0.5)
                d.lineBreakMode = .byTruncatingMiddle
                d.toolTip = it.detail
                host.addSubview(d)
                if !size.isEmpty {
                    host.addSubview(mkLabel(size, NSRect(x: W - 14 - sw, y: y + 2, width: sw, height: 16), 11, .semibold, alpha: 0.8, .right))
                }
                y += 24
            }
            if list.count > shown.count {
                let more = list.count - shown.count
                let on = list.dropFirst(12).filter { $0.selected }.count
                y = wrap("… et \(more) autre\(more > 1 ? "s" : "") (\(on) coché\(on > 1 ? "s" : "")) — détail complet dans le Flux.",
                         host, x: 70, y: y, w: W - 84, size: 10.5, alpha: 0.5) + 4
            }
            y += 4
        }

        // Les décisions.
        let chosen = list.filter { $0.selected }
        let req = p.request
        var x: CGFloat = 14
        func button(_ t: String, _ icon: String, prominent: Bool = false, destructive: Bool = false,
                    enabled: Bool = true, _ f: @escaping () -> Void) {
            let b = GlassButton(frame: NSRect(x: x, y: y, width: 100, height: 32), title: t, icon: icon,
                                prominent: prominent, compact: true)
            b.frame.size.width = min(b.idealWidth(), W - 28 - x)
            b.destructive = destructive
            b.enabledFlag = enabled
            b.onClick = { _ in f() }
            host.addSubview(b)
            x += b.frame.width + 8
        }
        if let r = req {
            button(r.confirmLabel + (chosen.isEmpty ? "" : " · \(chosen.count)"), "checkmark", prominent: true,
                   destructive: r.destructive, enabled: !chosen.isEmpty) { [weak self] in self?.confirm(p, chosen) }
        } else {
            button("Valider", "checkmark", prominent: true) { [weak self] in
                ApprovalManager.shared.approve(p.id, items: [])
                self?.onAnswered?("Validé · \(p.title)")
            }
        }
        button("Refuser", "xmark") { [weak self] in
            ApprovalManager.shared.reject(p.id)
            self?.onAnswered?("Refusé · \(p.title) — rien n'a été touché")
        }
        if !list.isEmpty {
            let all = chosen.count == list.count
            button(all ? "Tout décocher" : "Tout cocher", all ? "circle" : "checkmark.circle") { [weak self] in
                guard let s = self else { return }
                s.selections[p.id] = list.map { var i = $0; i.selected = !all; return i }
                s.refresh()
            }
        }
        if let node = p.nodeID {
            button("Voir dans le Flux", "point.3.connected.trianglepath.dotted") { [weak self] in self?.onShowInFlow?(node) }
        } else if case .external(let r) = p.origin, !(r.path ?? "").isEmpty {
            button("Ouvrir", "arrow.up.forward.square") { AgentCenter.shared.reveal(r) }
        }
        y += 32 + 14

        host.frame.size.height = y
        host.wantsLayer = true
        host.layer?.cornerRadius = 16
        host.layer?.backgroundColor = TH.fill(0.06).cgColor
        host.layer?.borderWidth = 1
        host.layer?.borderColor = p.tint.withAlphaComponent(0.35).cgColor
        doc.addSubview(host)
        return y0 + y
    }

    @objc private func toggled(_ b: NSButton) {
        guard let raw = b.identifier?.rawValue, let sep = raw.lastIndex(of: "\u{1F}"),
              let i = Int(raw[raw.index(after: sep)...]) else { return }
        let id = String(raw[raw.startIndex..<sep])
        guard var list = selections[id], list.indices.contains(i) else { return }
        list[i].selected = b.state == .on
        selections[id] = list
        refresh()
    }

    /// Une opération destructive demande une dernière confirmation, qui
    /// nomme ce qui va partir.
    private func confirm(_ p: PendingApproval, _ chosen: [ApprovalItem]) {
        guard let r = p.request else { return }
        if r.destructive {
            let a = NSAlert()
            a.messageText = r.title
            let names = chosen.prefix(8).map { "• " + $0.label }.joined(separator: "\n")
            a.informativeText = "\(p.source)\n\n\(names)" + (chosen.count > 8 ? "\n… et \(chosen.count - 8) autre(s)" : "")
            a.alertStyle = .warning
            a.addButton(withTitle: "Annuler")
            let ok = a.addButton(withTitle: r.confirmLabel)
            ok.hasDestructiveAction = true
            NSApp.activate(ignoringOtherApps: true)
            guard a.runModal() == .alertSecondButtonReturn else { return }
        }
        // Les coches de la file, appliquées à la liste complète.
        var all = items(for: p)
        let ids = Set(chosen.map { $0.id })
        for i in all.indices { all[i].selected = ids.contains(all[i].id) }
        ApprovalManager.shared.approve(p.id, items: all)
        onAnswered?("Validé · \(p.title)")
    }
}
