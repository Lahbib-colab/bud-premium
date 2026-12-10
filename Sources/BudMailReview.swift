import Cocoa

// ═══════════════════════════════════════════════════════════
//  La décision vous revient
//
//  BUD signale ; il ne bloque ni ne supprime rien de lui-même.
//  Cette fiche montre, pour chaque message signalé :
//
//    • les indices réellement relevés (authentification, liens,
//      domaines, pièces jointes…) ;
//    • ce que BUD sait de l'expéditeur (Contacts, envois,
//      historique, vos choix) — un message étrange d'un proche
//      n'est pas une attaque pour autant ;
//
//  et trois choix :
//
//    • Marquer sain   cette fois, ou en mémorisant l'adresse ou
//                     le domaine comme de confiance ;
//    • Bloquer        l'adresse (ou le domaine) est retenue, et
//                     ses messages présents dans la boîte partent
//                     dans les indésirables du compte ;
//    • Supprimer      après confirmation, à la corbeille du
//                     compte (récupérable).
//
//  Chaque opération sur le serveur tourne sous le nœud
//  « Cybersécurité » du Flux, BUDs au travail ; le résultat
//  affiché est la réponse du serveur, erreur comprise.
// ═══════════════════════════════════════════════════════════

/// Une opération sur le compte, sous le nœud « Cybersécurité » : BUDs au
/// travail, puis content ou déçu selon la vraie réponse. `op` rend nil en
/// cas de succès, sinon l'erreur du serveur.
enum SecurityOps {
    static func run(_ title: String, success: String,
                    _ op: @escaping () -> String?, done: @escaping (String?) -> Void) {
        let m = BudAgentManager.shared
        var err: String?
        let work: (AgentContext, @escaping (AgentResult) -> Void) -> Void = { ctx, finish in
            ctx.progress(title)
            DispatchQueue.global(qos: .userInitiated).async {
                err = op()
                finish(err == nil
                       ? AgentResult(status: .success, expression: .happy, headline: "✓ " + success, hold: 2.5)
                       : AgentResult(status: .failure, expression: .sad, headline: "✕ Échec : \(err!)", hold: 4))
            }
        }
        if m.agent("security") != nil, m.state("security").status != .running {
            m.runTask("security", title: title, then: { _ in done(err) }, work)
        } else {
            m.onExpression?(.working, 30)
            DispatchQueue.global(qos: .userInitiated).async {
                let e = op()
                DispatchQueue.main.async {
                    m.onExpression?(e == nil ? .happy : .sad, e == nil ? 2.5 : 4)
                    done(e)
                }
            }
        }
    }
}

final class MailReviewSheet: NSView {
    /// Des messages ont quitté la boîte (bloqués, supprimés) : le panneau
    /// les retire de sa liste.
    var onRemoved: ((Set<String>) -> Void)?
    /// La confiance a changé : le panneau réanalyse ses messages.
    var onTrustChanged: (() -> Void)?
    var onClose: (() -> Void)?
    var onStatus: ((String) -> Void)?

    private var items: [MailMessage]
    private let inbox: [MailMessage]
    private var know: [String: SenderKnowledge] = [:]
    private var outcome: [String: (String, Bool)] = [:]     // uid → (texte, succès)
    private var busy: Set<String> = []
    private let card = NSView()
    private let scroll = NSScrollView()
    private let sub = NSTextField(labelWithString: "")

    init(frame: NSRect, items: [MailMessage], inbox: [MailMessage]) {
        self.items = items
        self.inbox = inbox
        super.init(frame: frame)
        wantsLayer = true
        build()
        loadKnowledge()
    }
    required init?(coder: NSCoder) { fatalError() }

    override func mouseDown(with e: NSEvent) {}
    override func draw(_ dirty: NSRect) {
        NSColor.black.withAlphaComponent(TH.dark ? 0.5 : 0.28).setFill()
        bounds.fill()
    }

    private func build() {
        let W = bounds.width - 16, H = bounds.height - 16
        card.frame = NSRect(x: 8, y: 8, width: W, height: H)
        card.wantsLayer = true
        card.layer?.cornerRadius = 20
        card.layer?.backgroundColor = (TH.dark ? NSColor(calibratedWhite: 0.09, alpha: 0.97)
                                               : NSColor(calibratedWhite: 0.98, alpha: 0.97)).cgColor
        card.layer?.borderWidth = 0.8
        card.layer?.borderColor = TH.fill(0.16).cgColor
        addSubview(card)

        let icon = NSImageView(frame: NSRect(x: 18, y: H - 44, width: 26, height: 26))
        icon.image = NSImage(systemSymbolName: "hand.raised.fill", accessibilityDescription: nil)
        icon.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 18, weight: .semibold)
        icon.contentTintColor = NodeStatus.needsApproval.color
        card.addSubview(icon)
        card.addSubview(mkLabel("Messages signalés — votre décision", NSRect(x: 52, y: H - 38, width: W - 170, height: 22), 15.5, .bold))
        sub.frame = NSRect(x: 52, y: H - 58, width: W - 170, height: 16)
        sub.font = NSFont.systemFont(ofSize: 11, weight: .medium)
        sub.textColor = TH.dim(0.55)
        sub.stringValue = "Rien n'est bloqué ni supprimé sans votre clic. Lecture de vos Contacts et de vos envois…"
        card.addSubview(sub)
        let close = GlassButton(frame: NSRect(x: W - 112, y: H - 46, width: 96, height: 30), title: "Fermer", icon: "xmark", compact: true)
        close.onClick = { [weak self] _ in self?.onClose?() }
        card.addSubview(close)

        scroll.frame = NSRect(x: 10, y: 10, width: W - 20, height: H - 76)
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.scrollerStyle = .overlay
        scroll.autohidesScrollers = true
        card.addSubview(scroll)
        rebuild()
    }

    /// Contacts et envois : relus hors du fil principal, BUDs au travail.
    private func loadKnowledge() {
        BudAgentManager.shared.onExpression?(.working, 20)
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            MailKnown.shared.refresh()
            DispatchQueue.main.async {
                guard let s = self else { return }
                for m in s.items { s.know[m.uid] = MailKnown.shared.knowledge(of: m, inbox: s.inbox) }
                let gaps = Set(s.know.values.flatMap { $0.gaps })
                let known = s.items.filter { s.know[$0.uid]?.isKnown == true }.count
                s.sub.stringValue = "\(s.items.count) signalé\(s.items.count > 1 ? "s" : "") · \(known) d'expéditeurs connus. Rien n'est bloqué ni supprimé sans votre clic."
                    + (gaps.isEmpty ? "" : "  ⚠︎ " + gaps.joined(separator: " · "))
                s.sub.toolTip = gaps.joined(separator: "\n")
                BudAgentManager.shared.onExpression?(.reflection, 2)
                s.rebuild()
            }
        }
    }

    private func rebuild() {
        let w = scroll.bounds.width - 4
        let rowH: CGFloat = 132, gap: CGFloat = 10
        let doc = FlippedView(frame: NSRect(x: 0, y: 0, width: w, height: max(scroll.bounds.height, CGFloat(items.count) * (rowH + gap))))
        if items.isEmpty {
            doc.addSubview(mkLabel("Aucun message signalé. Rien à décider.", NSRect(x: 0, y: 40, width: w, height: 20), 13, .medium, alpha: 0.5, .center))
        }
        for (i, m) in items.enumerated() {
            doc.addSubview(row(m, NSRect(x: 0, y: CGFloat(i) * (rowH + gap), width: w, height: rowH)))
        }
        scroll.documentView = doc
        ThemeRegistry.shared.prune()
    }

    private func row(_ m: MailMessage, _ f: NSRect) -> NSView {
        let v = NSView(frame: f)
        v.wantsLayer = true
        v.layer?.cornerRadius = 16
        v.layer?.backgroundColor = TH.fill(0.06).cgColor
        v.layer?.borderWidth = 1
        v.layer?.borderColor = m.threat.level.color.withAlphaComponent(0.45).cgColor
        let W = f.width, H = f.height
        let lvl = m.threat.level

        // Le niveau, en capsule.
        let pill = NSView(frame: NSRect(x: 12, y: H - 30, width: 96, height: 20))
        pill.wantsLayer = true
        pill.layer?.cornerRadius = 10
        pill.layer?.backgroundColor = lvl.color.withAlphaComponent(0.2).cgColor
        let pl = mkLabel("\(lvl.label) · \(min(100, m.threat.score))", NSRect(x: 0, y: 2, width: 96, height: 15), 10.5, .bold, alpha: 1, .center)
        pl.textColor = lvl.color
        pill.addSubview(pl)
        v.addSubview(pill)

        v.addSubview(mkLabel(m.shortSender, NSRect(x: 118, y: H - 29, width: W - 230, height: 17), 13, .bold))
        v.addSubview(mkLabel(m.shortDate, NSRect(x: W - 110, y: H - 28, width: 98, height: 15), 10.5, .medium, alpha: 0.45, .right))
        v.addSubview(mkLabel("<\(m.address)>  ·  \(m.subject.isEmpty ? "(sans objet)" : m.subject)",
                             NSRect(x: 12, y: H - 50, width: W - 24, height: 15), 11, .medium, alpha: 0.6))

        // Ce qu'on sait de l'expéditeur.
        let k = know[m.uid]
        let knownText = k.map { $0.labels.joined(separator: " · ") } ?? "Lecture de vos Contacts et envois…"
        let kl = mkLabel("Expéditeur : " + knownText, NSRect(x: 12, y: H - 70, width: W - 24, height: 15), 11, .semibold)
        kl.textColor = k == nil ? TH.dim(0.45) : (k!.isKnown ? ThreatLevel.clean.color : warnColor)
        v.addSubview(kl)

        // Les indices relevés.
        var why = m.threat.reasons.prefix(3).joined(separator: " · ")
        if !m.attachments.isEmpty { why += (why.isEmpty ? "" : " · ") + "pièces jointes : " + m.attachments.prefix(3).joined(separator: ", ") }
        let wl = mkLabel("Indices : " + (why.isEmpty ? "—" : why), NSRect(x: 12, y: H - 89, width: W - 24, height: 15), 11, .regular, alpha: 0.75)
        wl.toolTip = m.threat.reasons.joined(separator: "\n")
        v.addSubview(wl)

        // Les choix, ou leur résultat.
        if let o = outcome[m.uid] {
            let (text, ok) = o
            let l = mkLabel(text, NSRect(x: 12, y: 12, width: W - 24, height: 17), 12, .semibold)
            l.textColor = ok ? ThreatLevel.clean.color : dangerColor
            v.addSubview(l)
            return v
        }
        if busy.contains(m.uid) {
            v.addSubview(mkLabel("Opération en cours sur le serveur…", NSRect(x: 12, y: 12, width: W - 24, height: 17), 12, .semibold, alpha: 0.6))
            return v
        }
        let safe = GlassButton(frame: NSRect(x: 12, y: 8, width: 150, height: 30), title: "Marquer sain", icon: "checkmark.shield", compact: true)
        safe.toolTip = "Ce message est légitime. Vous pourrez mémoriser l'adresse ou le domaine."
        safe.onClick = { [weak self] b in self?.safeMenu(m, from: b) }
        let block = GlassButton(frame: NSRect(x: W - 240, y: 8, width: 110, height: 30), title: "Bloquer", icon: "hand.raised.slash", compact: true)
        block.toolTip = "Retenir l'expéditeur comme bloqué et déplacer ses messages dans les indésirables du compte."
        block.onClick = { [weak self] b in self?.blockMenu(m, from: b) }
        let del = GlassButton(frame: NSRect(x: W - 122, y: 8, width: 110, height: 30), title: "Supprimer", icon: "trash", compact: true)
        del.destructive = true
        del.onClick = { [weak self] _ in self?.delete(m) }
        [safe, block, del].forEach { $0.frame.size.width = max($0.frame.width, $0.idealWidth()); v.addSubview($0) }
        del.frame.origin.x = W - 12 - del.frame.width
        block.frame.origin.x = del.frame.minX - 8 - block.frame.width
        let canAct = MailRouter.gmailReady && !m.uid.isEmpty
        block.enabledFlag = canAct
        del.enabledFlag = canAct
        if !canAct { block.toolTip = "Demande un compte relié (Gmail)"; del.toolTip = block.toolTip }
        return v
    }

    // ── Marquer sain ──

    private func safeMenu(_ m: MailMessage, from b: NSView) {
        let a = m.address.lowercased(), d = MailGuard.domain(of: a)
        let menu = NSMenu()
        func item(_ t: String, _ f: @escaping () -> Void) {
            let i = NSMenuItem(title: t, action: #selector(MenuTarget.fire(_:)), keyEquivalent: "")
            let tg = MenuTarget(f)
            i.target = tg
            i.representedObject = tg
            menu.addItem(i)
        }
        item("Sain cette fois (sans mémoriser)") { [weak self] in
            self?.finish(m, "✓ Marqué sain pour cette fois.", ok: true)
        }
        item("Toujours faire confiance à \(a)") { [weak self] in
            MailTrust.shared.trust(address: a, domain: nil)
            self?.finish(m, "✓ \(a) est désormais de confiance (si l'envoi est authentifié).", ok: true)
            self?.onTrustChanged?()
        }
        if !d.isEmpty && !MailTrust.publicDomains.contains(d) {
            item("Toujours faire confiance à tout @\(d)") { [weak self] in
                MailTrust.shared.trust(address: nil, domain: d)
                self?.finish(m, "✓ Le domaine \(d) est désormais de confiance (si l'envoi est authentifié).", ok: true)
                self?.onTrustChanged?()
            }
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: b.bounds.height + 4), in: b)
    }

    // ── Bloquer ──

    private func blockMenu(_ m: MailMessage, from b: NSView) {
        let a = m.address.lowercased(), d = MailGuard.domain(of: a)
        let menu = NSMenu()
        func item(_ t: String, _ f: @escaping () -> Void) {
            let i = NSMenuItem(title: t, action: #selector(MenuTarget.fire(_:)), keyEquivalent: "")
            let tg = MenuTarget(f)
            i.target = tg
            i.representedObject = tg
            menu.addItem(i)
        }
        item("Bloquer l'adresse \(a)") { [weak self] in self?.block(m, address: a, domain: nil) }
        if !d.isEmpty && !MailTrust.publicDomains.contains(d) {
            item("Bloquer tout le domaine @\(d)") { [weak self] in self?.block(m, address: nil, domain: d) }
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: b.bounds.height + 4), in: b)
    }

    private func block(_ m: MailMessage, address: String?, domain: String?) {
        // Les messages présents de cet expéditeur (ou domaine) : ils partent
        // dans les indésirables du compte, sur votre décision.
        let targets = inbox.filter { x in
            let xa = x.address.lowercased()
            if let a = address { return xa == a }
            if let d = domain { return MailGuard.domain(of: xa) == d }
            return false
        }.map { $0.uid }.filter { !$0.isEmpty }
        let uids = Array(Set(targets + [m.uid]))
        let who = address ?? "@" + (domain ?? "")
        busy.insert(m.uid)
        rebuild()
        SecurityOps.run("Blocage de \(who)…", success: "\(who) bloqué · \(uids.count) message\(uids.count > 1 ? "s" : "") en indésirables",
                        { MailRouter.quarantine(uids) }) { [weak self] err in
            guard let s = self else { return }
            s.busy.remove(m.uid)
            if let e = err {
                // Le serveur a refusé : rien n'est retenu, pour ne pas
                // afficher un blocage qui n'a pas eu lieu.
                s.finish(m, "✕ Échec : \(e)", ok: false)
            } else {
                MailTrust.shared.block(address: address, domain: domain)
                s.finish(m, "✓ \(who) bloqué : \(uids.count) message\(uids.count > 1 ? "s" : "") déplacé\(uids.count > 1 ? "s" : "") dans les indésirables ; ses prochains messages y iront aussi.", ok: true)
                s.onRemoved?(Set(uids))
                s.onTrustChanged?()
            }
        }
    }

    // ── Supprimer ──

    private func delete(_ m: MailMessage) {
        let a = NSAlert()
        a.messageText = "Mettre ce message à la corbeille ?"
        a.informativeText = "« \(m.subject) »\nde \(m.shortSender) <\(m.address)>\n\nIl part dans la corbeille de votre compte, d'où vous pouvez le récupérer."
        a.alertStyle = .warning
        a.addButton(withTitle: "Annuler")
        let ok = a.addButton(withTitle: "Mettre à la corbeille")
        ok.hasDestructiveAction = true
        NSApp.activate(ignoringOtherApps: true)
        guard a.runModal() == .alertSecondButtonReturn else { return }
        busy.insert(m.uid)
        rebuild()
        SecurityOps.run("Suppression du message…", success: "Message mis à la corbeille",
                        { MailRouter.trash([m.uid]) }) { [weak self] err in
            guard let s = self else { return }
            s.busy.remove(m.uid)
            if let e = err {
                s.finish(m, "✕ Échec : \(e)", ok: false)
            } else {
                s.finish(m, "✓ Mis à la corbeille du compte.", ok: true)
                s.onRemoved?([m.uid])
            }
        }
    }

    private func finish(_ m: MailMessage, _ text: String, ok: Bool) {
        outcome[m.uid] = (text, ok)
        onStatus?(text)
        rebuild()
    }
}

/// Une entrée de menu portée par une fermeture.
final class MenuTarget: NSObject {
    private let f: () -> Void
    init(_ f: @escaping () -> Void) { self.f = f }
    @objc func fire(_ sender: Any?) { f() }
}
