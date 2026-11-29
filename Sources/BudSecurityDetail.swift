import Cocoa

// ═══════════════════════════════════════════════════════════
//  Le détail derrière les trois cartes de Cybersécurité
//
//  Un clic sur « Niveau de risque », « Expéditeurs » ou
//  « Domaines » ouvre un popover vitré : les éléments réellement
//  relevés au dernier passage, et les décisions qui vous
//  reviennent. Aucune adresse n'y est cliquable — un lien
//  dangereux ne s'ouvre pas par accident ; on peut le copier.
//
//  Bloquer et Supprimer agissent sur le compte, sous le nœud
//  du Flux (BUDs au travail, puis le vrai résultat), puis les
//  constats, les cartes, le Courrier et le popover se mettent à
//  jour.
// ═══════════════════════════════════════════════════════════

struct SecurityFindings {
    struct Link {
        var url: String
        var threat: MailThreat
        var resolved: String?
        var fromUID: String?
    }
    struct Flagged {
        var message: MailMessage
        var threat: MailThreat
    }
    struct Sender {
        var address: String
        var name: String
        var messages: [Flagged]
        var knowledge: SenderKnowledge?
    }
    struct DomainGroup {
        var domain: String
        var hosts: Set<String>
        var score: Int
        /// Raison → points (nil si l'analyse ne les a pas gardés).
        var reasons: [(String, Int?)]
        var senders: Set<String>
        var links: Int
    }

    var links: [Link]
    var mails: [Flagged]
    var knowledge: [String: SenderKnowledge]
    var online: [String]
    var scannedLinks: Int
    var scannedMails: Int

    /// Les expéditeurs des messages signalés, regroupés par adresse.
    var senders: [Sender] {
        var by: [String: Sender] = [:]
        for x in mails {
            let a = x.message.address.lowercased()
            var s = by[a] ?? Sender(address: a, name: MailGuard.displayName(in: x.message.sender), messages: [],
                                    knowledge: knowledge[x.message.uid])
            s.messages.append(x)
            by[a] = s
        }
        return by.values.sorted { ($0.messages.map { $0.threat.score }.max() ?? 0) > ($1.messages.map { $0.threat.score }.max() ?? 0) }
    }

    /// Le domaine enregistrable d'un hôte : « secure.paypal.com.xyz.top »
    /// → « xyz.top » ; « mail.example.co.uk » → « example.co.uk ».
    static func registrable(_ host: String) -> String {
        let h = host.lowercased()
        if h.range(of: "^[0-9.]+$", options: .regularExpression) != nil { return h }
        let p = h.split(separator: ".").map(String.init)
        guard p.count > 2 else { return h }
        let second = p[p.count - 2], top = p[p.count - 1]
        if top.count == 2 && ["co", "com", "gouv", "org", "net", "ac", "gov", "edu"].contains(second) {
            return p.suffix(3).joined(separator: ".")
        }
        return p.suffix(2).joined(separator: ".")
    }

    /// Les domaines en cause : ceux des liens à risque (et de leur vraie
    /// destination) et ceux des expéditeurs signalés.
    var domainGroups: [DomainGroup] {
        var by: [String: DomainGroup] = [:]
        func merge(_ host: String, _ t: MailThreat, sender: String?, link: Bool) {
            guard !host.isEmpty else { return }
            let d = Self.registrable(host)
            var g = by[d] ?? DomainGroup(domain: d, hosts: [], score: 0, reasons: [], senders: [], links: 0)
            g.hosts.insert(host)
            g.score = max(g.score, t.score)
            for r in t.reasons where !g.reasons.contains(where: { $0.0 == r }) {
                g.reasons.append((r, t.weights?[r]))
            }
            if let s = sender { g.senders.insert(s) }
            if link { g.links += 1 }
            by[d] = g
        }
        for l in links where l.threat.level != .clean {
            merge(MailGuard.host(ofURL: l.url), l.threat, sender: nil, link: true)
            if let r = l.resolved { merge(MailGuard.host(ofURL: r), l.threat, sender: nil, link: true) }
        }
        for x in mails {
            merge(MailGuard.domain(of: x.message.address.lowercased()), x.threat, sender: x.message.address.lowercased(), link: false)
        }
        return by.values.sorted { $0.score > $1.score }
    }
}

// ═══════════════════════════════════════════════════════════
//  Les décisions sur le compte
// ═══════════════════════════════════════════════════════════

enum MailDecisions {
    /// Branché par l'application : le Courrier retire des messages, relit la
    /// confiance, ouvre un message.
    static var onRemoved: ((Set<String>) -> Void)?
    static var onTrustChanged: (() -> Void)?
    static var reveal: ((String) -> Void)?

    static func trust(address: String?, domain: String?) {
        MailTrust.shared.trust(address: address, domain: domain)
        onTrustChanged?()
    }

    /// Bloque une adresse (ou un domaine) : ses messages présents partent
    /// dans les indésirables du compte. Rien n'est retenu si le serveur
    /// refuse. `done(erreur, uids déplacés)`.
    static func block(address: String?, domain: String?, also extra: [String] = [],
                      inbox: [MailMessage], done: @escaping (String?, Set<String>) -> Void) {
        let uids = Array(Set(inbox.filter { m in
            let a = m.address.lowercased()
            if let x = address { return a == x }
            if let d = domain { return MailGuard.domain(of: a) == d }
            return false
        }.map { $0.uid } + extra).filter { !$0.isEmpty })
        let who = address ?? "@" + (domain ?? "")
        guard !uids.isEmpty else {
            MailTrust.shared.block(address: address, domain: domain)
            onTrustChanged?()
            return done(nil, [])
        }
        SecurityOps.run("Blocage de \(who)…",
                        success: "\(who) bloqué · \(uids.count) message\(uids.count > 1 ? "s" : "") en indésirables",
                        { MailRouter.quarantine(uids) }) { err in
            if err == nil {
                MailTrust.shared.block(address: address, domain: domain)
                onRemoved?(Set(uids))
                onTrustChanged?()
            }
            done(err, err == nil ? Set(uids) : [])
        }
    }

    /// Supprime un message après confirmation. `done(nil)` : annulé ;
    /// `done(.some(nil))` : fait ; `done(.some(erreur))` : refusé.
    static func delete(_ m: MailMessage, done: @escaping (String??) -> Void) {
        let a = NSAlert()
        a.messageText = "Mettre ce message à la corbeille ?"
        a.informativeText = "« \(m.subject) »\nde \(m.shortSender) <\(m.address)>\n\nIl part dans la corbeille de votre compte, d'où vous pouvez le récupérer."
        a.alertStyle = .warning
        a.addButton(withTitle: "Annuler")
        let ok = a.addButton(withTitle: "Mettre à la corbeille")
        ok.hasDestructiveAction = true
        NSApp.activate(ignoringOtherApps: true)
        guard a.runModal() == .alertSecondButtonReturn else { return done(nil) }
        SecurityOps.run("Suppression du message…", success: "Message mis à la corbeille",
                        { MailRouter.trash([m.uid]) }) { err in
            if err == nil { onRemoved?([m.uid]) }
            done(.some(err))
        }
    }
}

// ═══════════════════════════════════════════════════════════
//  Le popover
// ═══════════════════════════════════════════════════════════

enum SecurityDetail {
    enum Kind { case risk, senders, domains }

    private static var popover: NSPopover?

    static func show(_ kind: Kind, from anchor: NSView) {
        popover?.close()
        guard let agent = SecurityAgent.current, agent.findings != nil else {
            BudAgentManager.shared.onStatus?("Lancez d'abord l'agent Cybersécurité.")
            return
        }
        let vc = SecurityDetailController(kind: kind, agent: agent)
        let p = NSPopover()
        p.contentViewController = vc
        // Fermé par son bouton ou Échap : une confirmation de suppression
        // ne doit pas le refermer sous vos yeux.
        p.behavior = .applicationDefined
        p.appearance = NSAppearance(named: TH.dark ? .darkAqua : .aqua)
        p.animates = true
        vc.close = { [weak p] in p?.close() }
        p.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .maxY)
        popover = p
    }
}

final class SecurityDetailController: NSViewController {
    let kind: SecurityDetail.Kind
    weak var agent: SecurityAgent?
    var close: (() -> Void)?
    /// Le résultat d'une décision, par message ou par adresse.
    private var outcome: [String: (String, Bool)] = [:] {
        didSet {
            for (k, v) in outcome where oldValue[k] == nil { log.append(v) }
        }
    }
    private var log: [(String, Bool)] = []
    private var busy: Set<String> = []
    private let W: CGFloat = 500

    init(kind: SecurityDetail.Kind, agent: SecurityAgent) {
        self.kind = kind
        self.agent = agent
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        let v = NSVisualEffectView(frame: NSRect(x: 0, y: 0, width: W, height: 300))
        v.material = TH.dark ? .hudWindow : .popover
        v.blendingMode = .behindWindow
        v.state = .active
        view = v
        rebuild()
    }

    override func cancelOperation(_ sender: Any?) { close?() }

    private var heading: String {
        switch kind {
        case .risk: return "Niveau de risque — éléments relevés"
        case .senders: return "Expéditeurs des messages signalés"
        case .domains: return "Domaines et sous-domaines en cause"
        }
    }

    // ── Construction ──

    private func rebuild() {
        view.subviews.forEach { $0.removeFromSuperview() }
        guard let f = agent?.findings else { return }
        let doc = FlippedView(frame: NSRect(x: 0, y: 0, width: W - 28, height: 10))
        var y: CGFloat = 0

        // Les décisions prises dans ce popover : un message bloqué ou
        // supprimé quitte la liste, son résultat reste lisible ici.
        if !log.isEmpty {
            y = para("VOS DÉCISIONS", doc, y + 2, size: 10, weight: .bold, color: TH.dim(0.5))
            for (t, ok) in log { y = para(t, doc, y, size: 11.5, weight: .semibold, color: ok ? ThreatLevel.clean.color : dangerColor) }
            y += 8
        }
        switch kind {
        case .risk:    y = buildRisk(f, doc, y)
        case .senders: y = buildSenders(f, doc, y)
        case .domains: y = buildDomains(f, doc, y)
        }
        doc.frame.size.height = max(y, 40)

        // L'en-tête, puis la liste — défilante dans le popover seulement si
        // elle dépasse 460 pt.
        let listH = min(460, doc.frame.height)
        let H = listH + 74
        view.setFrameSize(NSSize(width: W, height: H))
        preferredContentSize = NSSize(width: W, height: H)

        let t = mkLabel(heading, NSRect(x: 16, y: H - 34, width: W - 130, height: 20), 14, .bold)
        view.addSubview(t)
        let n = mkLabel("Rien n'est bloqué ni supprimé sans votre clic. Les adresses ne sont pas cliquables.",
                        NSRect(x: 16, y: H - 52, width: W - 32, height: 15), 10.5, .medium, alpha: 0.55)
        view.addSubview(n)
        let cl = GlassButton(frame: NSRect(x: W - 100, y: H - 40, width: 86, height: 28), title: "Fermer", icon: "xmark", compact: true)
        cl.onClick = { [weak self] _ in self?.close?() }
        view.addSubview(cl)

        if doc.frame.height > listH {
            let sc = NSScrollView(frame: NSRect(x: 14, y: 12, width: W - 28, height: listH))
            sc.drawsBackground = false
            sc.hasVerticalScroller = true
            sc.scrollerStyle = .overlay
            sc.autohidesScrollers = true
            sc.documentView = doc
            view.addSubview(sc)
        } else {
            doc.frame.origin = NSPoint(x: 14, y: 12)
            view.addSubview(doc)
        }
        ThemeRegistry.shared.prune()
    }

    /// Un texte qui passe à la ligne : jamais tronqué.
    @discardableResult
    private func para(_ s: String, _ doc: NSView, _ y: CGFloat, x: CGFloat = 12, size: CGFloat = 11.5,
                      weight: NSFont.Weight = .regular, color: NSColor? = nil, selectable: Bool = false) -> CGFloat {
        let l = NSTextField(wrappingLabelWithString: s)
        l.font = NSFont.systemFont(ofSize: size, weight: weight)
        l.textColor = color ?? TH.text
        l.isSelectable = selectable
        l.preferredMaxLayoutWidth = doc.bounds.width - x - 12
        let h = l.fittingSize.height
        l.frame = NSRect(x: x, y: y, width: doc.bounds.width - x - 12, height: h)
        doc.addSubview(l)
        return y + h + 3
    }

    private func box(_ doc: NSView, from y0: CGFloat, to y1: CGFloat, tint: NSColor) {
        let b = NSView(frame: NSRect(x: 0, y: y0, width: doc.bounds.width, height: y1 - y0))
        b.wantsLayer = true
        b.layer?.cornerRadius = 14
        b.layer?.backgroundColor = TH.fill(0.06).cgColor
        b.layer?.borderWidth = 1
        b.layer?.borderColor = tint.withAlphaComponent(0.4).cgColor
        doc.addSubview(b, positioned: .below, relativeTo: nil)
    }

    private func pill(_ title: String, _ icon: String, _ doc: NSView, x: inout CGFloat, y: CGFloat,
                      destructive: Bool = false, _ act: @escaping (NSView) -> Void) {
        let b = GlassButton(frame: NSRect(x: x, y: y, width: 100, height: 28), title: title, icon: icon, compact: true)
        b.frame.size.width = b.idealWidth()
        b.destructive = destructive
        b.onClick = { v in act(v) }
        doc.addSubview(b)
        x += b.frame.width + 6
    }

    private func reasonsText(_ t: MailThreat) -> String {
        t.reasons.map { r in "• " + r + (t.weights?[r].map { "  (+\($0))" } ?? "") }.joined(separator: "\n")
    }

    // ── Niveau de risque ──

    private func buildRisk(_ f: SecurityFindings, _ doc: NSView, _ y0: CGFloat) -> CGFloat {
        var y = y0
        let bad = f.links.filter { $0.threat.level != .clean }.sorted { $0.threat.score > $1.threat.score }
        if f.mails.isEmpty && bad.isEmpty {
            y = para("Rien de suspect dans les \(f.scannedLinks) liens et \(f.scannedMails) messages analysés.", doc, y + 8, color: ThreatLevel.clean.color)
        }
        for x in f.mails.sorted(by: { $0.threat.score > $1.threat.score }) {
            let m = x.message, start = y
            y += 10
            y = para("\(x.threat.level.label) · \(min(100, x.threat.score))/100  —  \(m.shortSender) <\(m.address)>", doc, y,
                     size: 12, weight: .bold, color: x.threat.level.color, selectable: true)
            y = para(m.subject.isEmpty ? "(sans objet)" : "« \(m.subject) »", doc, y, weight: .medium)
            y = para(reasonsText(x.threat), doc, y + 2, size: 11, color: TH.dim(0.8))
            if !m.attachments.isEmpty {
                y = para("Pièces jointes : " + m.attachments.joined(separator: ", "), doc, y, size: 11, color: TH.dim(0.7))
            }
            y = actions(for: m, doc, y + 4)
            box(doc, from: start, to: y + 8, tint: x.threat.level.color)
            y += 16
        }
        if !bad.isEmpty {
            y = para("LIENS", doc, y + 4, size: 10, weight: .bold, color: TH.dim(0.5))
        }
        for l in bad.prefix(12) {
            let start = y
            y += 10
            y = para("\(l.threat.level.label) · \(min(100, l.threat.score))/100", doc, y, size: 12, weight: .bold, color: l.threat.level.color)
            // L'adresse en texte sélectionnable, jamais en lien.
            y = para(l.url, doc, y, size: 11, weight: .medium, color: TH.dim(0.85), selectable: true)
            if let r = l.resolved { y = para("→ mène en réalité à : \(r)", doc, y, size: 11, color: warnColor, selectable: true) }
            y = para(reasonsText(l.threat), doc, y + 2, size: 11, color: TH.dim(0.8))
            var x: CGFloat = 12
            let url = l.url
            pill("Copier l'adresse", "doc.on.doc", doc, x: &x, y: y + 4) { [weak self] _ in
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(url, forType: .string)
                self?.status("Adresse copiée — ne l'ouvrez que si vous êtes sûr.")
            }
            if let uid = l.fromUID {
                pill("Voir le message", "envelope.open", doc, x: &x, y: y + 4) { [weak self] _ in
                    MailDecisions.reveal?(uid)
                    self?.close?()
                }
            }
            y += 36
            box(doc, from: start, to: y + 6, tint: l.threat.level.color)
            y += 14
        }
        if !f.online.isEmpty {
            y = para("VÉRIFICATIONS EN LIGNE", doc, y + 4, size: 10, weight: .bold, color: TH.dim(0.5))
            for o in f.online { y = para(o, doc, y, size: 11, color: TH.dim(0.8)) }
        }
        return y + 4
    }

    /// Les décisions sur un message : voir, marquer sain, bloquer, supprimer.
    private func actions(for m: MailMessage, _ doc: NSView, _ y: CGFloat) -> CGFloat {
        if let o = outcome[m.uid] {
            return para(o.0, doc, y + 4, size: 12, weight: .semibold, color: o.1 ? ThreatLevel.clean.color : dangerColor)
        }
        if busy.contains(m.uid) {
            return para("Opération en cours sur le serveur…", doc, y + 4, size: 12, weight: .semibold, color: TH.dim(0.6))
        }
        let canAct = MailRouter.gmailReady && !m.uid.isEmpty
        var x: CGFloat = 12
        pill("Voir dans Courrier", "envelope.open", doc, x: &x, y: y) { [weak self] _ in
            MailDecisions.reveal?(m.uid)
            self?.close?()
        }
        pill("Marquer sain", "checkmark.shield", doc, x: &x, y: y) { [weak self] v in self?.safeMenu(m, v) }
        if canAct {
            pill("Bloquer", "hand.raised.slash", doc, x: &x, y: y) { [weak self] v in self?.blockMenu(address: m.address.lowercased(), key: m.uid, extra: [m.uid], v) }
            pill("Supprimer", "trash", doc, x: &x, y: y, destructive: true) { [weak self] _ in self?.delete(m) }
        }
        return y + 32
    }

    // ── Expéditeurs ──

    private func buildSenders(_ f: SecurityFindings, _ doc: NSView, _ y0: CGFloat) -> CGFloat {
        var y = y0
        let list = f.senders
        if list.isEmpty { return para("Aucun message signalé : aucun expéditeur à examiner.", doc, y + 8, color: ThreatLevel.clean.color) }
        for s in list {
            let start = y
            y += 10
            let k = s.knowledge
            let known = k?.isKnown == true
            y = para(s.address, doc, y, size: 12.5, weight: .bold, selectable: true)
            if !s.name.isEmpty, s.name.lowercased() != s.address { y = para("Nom affiché : \(s.name)", doc, y, size: 11, color: TH.dim(0.7)) }
            y = para((known ? "Connu — " : "Inconnu — ") + (k?.labels.joined(separator: " · ") ?? "pas d'information"),
                     doc, y, size: 11.5, weight: .semibold, color: known ? ThreatLevel.clean.color : warnColor)
            let worst = s.messages.map { $0.threat }.max { $0.score < $1.score }
            y = para("\(s.messages.count) message\(s.messages.count > 1 ? "s" : "") signalé\(s.messages.count > 1 ? "s" : "")"
                     + (worst.map { " · pire : \($0.level.label) \(min(100, $0.score))/100" } ?? ""), doc, y, size: 11, color: TH.dim(0.75))
            if let g = k?.gaps, !g.isEmpty { y = para("⚠︎ " + g.joined(separator: " · "), doc, y, size: 10.5, color: warnColor) }
            if let o = outcome[s.address] {
                y = para(o.0, doc, y + 4, size: 12, weight: .semibold, color: o.1 ? ThreatLevel.clean.color : dangerColor)
            } else if busy.contains(s.address) {
                y = para("Opération en cours sur le serveur…", doc, y + 4, size: 12, weight: .semibold, color: TH.dim(0.6))
            } else {
                var x: CGFloat = 12
                let a = s.address, d = MailGuard.domain(of: a)
                pill("Ajouter à la confiance", "person.crop.circle.badge.checkmark", doc, x: &x, y: y + 4) { [weak self] v in
                    self?.trustMenu(address: a, domain: d, key: a, uids: s.messages.map { $0.message.uid }, v)
                }
                if MailRouter.gmailReady {
                    pill("Bloquer", "hand.raised.slash", doc, x: &x, y: y + 4) { [weak self] v in
                        self?.blockMenu(address: a, key: a, extra: s.messages.map { $0.message.uid }, v)
                    }
                }
                y += 36
            }
            box(doc, from: start, to: y + 6, tint: known ? ThreatLevel.clean.color : warnColor)
            y += 14
        }
        return y
    }

    // ── Domaines ──

    private func buildDomains(_ f: SecurityFindings, _ doc: NSView, _ y0: CGFloat) -> CGFloat {
        var y = y0
        let groups = f.domainGroups
        if groups.isEmpty { return para("Aucun domaine à risque au dernier passage.", doc, y + 8, color: ThreatLevel.clean.color) }
        for g in groups {
            let start = y
            let lvl: ThreatLevel = g.score >= 60 ? .dangerous : (g.score >= 25 ? .suspect : .clean)
            y += 10
            // Le domaine en entier, sans troncature.
            y = para(g.domain, doc, y, size: 13, weight: .bold, selectable: true)
            y = para("Score : \(min(100, g.score))/100 · \(lvl.label)", doc, y, size: 11.5, weight: .semibold, color: lvl.color)
            let subs = g.hosts.sorted().filter { $0 != g.domain }
            y = para(subs.isEmpty ? "Sous-domaines : aucun (domaine nu)"
                                  : "Sous-domaines (\(subs.count)) : " + subs.joined(separator: ", "),
                     doc, y, size: 11, color: TH.dim(0.8), selectable: true)
            var origin: [String] = []
            if g.links > 0 { origin.append("\(g.links) lien\(g.links > 1 ? "s" : "")") }
            if !g.senders.isEmpty { origin.append("\(g.senders.count) expéditeur\(g.senders.count > 1 ? "s" : "") : " + g.senders.sorted().joined(separator: ", ")) }
            if !origin.isEmpty { y = para("Vu dans : " + origin.joined(separator: " · "), doc, y, size: 11, color: TH.dim(0.75), selectable: true) }
            y = para("Détail du score :", doc, y + 2, size: 10.5, weight: .bold, color: TH.dim(0.55))
            y = para(g.reasons.map { "• \($0.0)" + ($0.1.map { "  (+\($0))" } ?? "") }.joined(separator: "\n"),
                     doc, y, size: 11, color: TH.dim(0.85))
            box(doc, from: start, to: y + 8, tint: lvl.color)
            y += 16
        }
        return y
    }

    // ── Décisions ──

    private func status(_ s: String) { BudAgentManager.shared.onStatus?(s) }

    private func menu(_ items: [(String, () -> Void)], from v: NSView) {
        let m = NSMenu()
        for (t, f) in items {
            let i = NSMenuItem(title: t, action: #selector(MenuTarget.fire(_:)), keyEquivalent: "")
            let tg = MenuTarget(f)
            i.target = tg
            i.representedObject = tg
            m.addItem(i)
        }
        m.popUp(positioning: nil, at: NSPoint(x: 0, y: v.bounds.height + 4), in: v)
    }

    private func safeMenu(_ m: MailMessage, _ v: NSView) {
        let a = m.address.lowercased(), d = MailGuard.domain(of: a)
        var items: [(String, () -> Void)] = [
            ("Sain cette fois (sans mémoriser)", { [weak self] in
                self?.outcome[m.uid] = ("✓ Marqué sain pour cette fois.", true)
                self?.agent?.update(dismissing: [m.uid], note: "Marqué sain.")
                self?.rebuild()
            }),
            ("Toujours faire confiance à \(a)", { [weak self] in
                MailDecisions.trust(address: a, domain: nil)
                self?.outcome[m.uid] = ("✓ \(a) est de confiance (si l'envoi est authentifié).", true)
                self?.agent?.update(note: "\(a) ajouté à la confiance.")
                self?.rebuild()
            })
        ]
        if !d.isEmpty && !MailTrust.publicDomains.contains(d) {
            items.append(("Toujours faire confiance à tout @\(d)", { [weak self] in
                MailDecisions.trust(address: nil, domain: d)
                self?.outcome[m.uid] = ("✓ Le domaine \(d) est de confiance (si l'envoi est authentifié).", true)
                self?.agent?.update(note: "@\(d) ajouté à la confiance.")
                self?.rebuild()
            }))
        }
        menu(items, from: v)
    }

    private func trustMenu(address a: String, domain d: String, key: String, uids: [String], _ v: NSView) {
        var items: [(String, () -> Void)] = [
            ("Faire confiance à \(a)", { [weak self] in
                MailDecisions.trust(address: a, domain: nil)
                self?.outcome[key] = ("✓ \(a) est de confiance (si l'envoi est authentifié).", true)
                self?.agent?.update(note: "\(a) ajouté à la confiance.")
                self?.rebuild()
            })
        ]
        if !d.isEmpty && !MailTrust.publicDomains.contains(d) {
            items.append(("Faire confiance à tout @\(d)", { [weak self] in
                MailDecisions.trust(address: nil, domain: d)
                self?.outcome[key] = ("✓ Le domaine \(d) est de confiance (si l'envoi est authentifié).", true)
                self?.agent?.update(note: "@\(d) ajouté à la confiance.")
                self?.rebuild()
            }))
        }
        menu(items, from: v)
    }

    private func blockMenu(address a: String, key: String, extra: [String], _ v: NSView) {
        let d = MailGuard.domain(of: a)
        var items: [(String, () -> Void)] = [("Bloquer l'adresse \(a)", { [weak self] in self?.block(address: a, domain: nil, key: key, extra: extra) })]
        if !d.isEmpty && !MailTrust.publicDomains.contains(d) {
            items.append(("Bloquer tout le domaine @\(d)", { [weak self] in self?.block(address: nil, domain: d, key: key, extra: extra) }))
        }
        menu(items, from: v)
    }

    private func block(address: String?, domain: String?, key: String, extra: [String]) {
        guard let agent = agent else { return }
        busy.insert(key)
        rebuild()
        MailDecisions.block(address: address, domain: domain, also: extra, inbox: agent.inbox) { [weak self] err, moved in
            guard let s = self else { return }
            s.busy.remove(key)
            let who = address ?? "@" + (domain ?? "")
            if let e = err {
                s.outcome[key] = ("✕ Échec : \(e)", false)
                s.agent?.update(note: "✕ Échec du blocage de \(who) : \(e).")
            } else {
                s.outcome[key] = ("✓ \(who) bloqué : \(moved.count) message\(moved.count > 1 ? "s" : "") en indésirables.", true)
                s.agent?.update(removing: moved, note: "✓ \(who) bloqué.")
            }
            s.rebuild()
        }
    }

    private func delete(_ m: MailMessage) {
        busy.insert(m.uid)
        rebuild()
        MailDecisions.delete(m) { [weak self] res in
            guard let s = self else { return }
            s.busy.remove(m.uid)
            switch res {
            case .none: break
            case .some(.none):
                s.outcome[m.uid] = ("✓ Mis à la corbeille du compte.", true)
                s.agent?.update(removing: [m.uid], note: "✓ Message mis à la corbeille.")
            case .some(.some(let e)):
                s.outcome[m.uid] = ("✕ Échec : \(e)", false)
                s.agent?.update(note: "✕ Échec de la suppression : \(e).")
            }
            s.rebuild()
        }
    }
}
