import Cocoa

// ═══════════════════════════════════════════════════════════
//  Le hub du notch
//
//  L'aperçu du notch, à la manière de Coucou : un en-tête à
//  onglets — Aperçu, Agents, Chat — et, sous lui, la page
//  choisie. L'île grandit ou rétrécit à la taille de chaque
//  page ; BUD garde sa colonne à gauche, d'une page à l'autre.
//
//  · Aperçu : ce qu'il y avait déjà (salut, pastilles, lecteur),
//    dessiné par NotchChrome sous l'en-tête.
//  · Agents : la carte de l'agent en focus (état, ligne de
//    travail qui scintille, Lancer / Arrêter / Valider) et, à
//    droite, tous les agents et les demandes en attente.
//  · Chat : la même conversation que l'onglet Discussion
//    (ChatStore), et un champ pour écrire. Ce qu'on envoie
//    passe par le même cerveau : outils, IA, confirmations.
//
//  Rien n'est simulé : un agent lancé ici est le vrai agent,
//  et ce qui supprime ou modifie passe toujours par la fiche
//  d'approbation.
//
//  L'île est noire : tout ici est dessiné en clair sur sombre,
//  quel que soit le thème de l'application.
// ═══════════════════════════════════════════════════════════

enum Island {
    /// Le gris des cartes de Coucou (#141518).
    static let card = NSColor(calibratedRed: 0.078, green: 0.082, blue: 0.094, alpha: 1)
    static func white(_ a: CGFloat) -> NSColor { NSColor(calibratedWhite: 1, alpha: a) }

    /// Une teinte éclaircie, lisible sur le noir.
    static func light(_ c: NSColor, _ k: CGFloat = 0.25) -> NSColor {
        c.blended(withFraction: k, of: .white) ?? c
    }

    /// Une carte : fond, voile de couleur montant du bas, bord fin.
    static func drawCard(_ r: NSRect, radius: CGFloat = 16, veil: NSColor? = nil) {
        let p = NSBezierPath(roundedRect: r.insetBy(dx: 0.5, dy: 0.5), xRadius: radius, yRadius: radius)
        card.setFill()
        p.fill()
        if let v = veil {
            NSGradient(starting: v, ending: v.withAlphaComponent(0))?
                .draw(in: p, relativeCenterPosition: NSPoint(x: 0, y: -1.1))
        }
        // Un reflet à peine visible en haut : la carte prend du relief.
        NSGradient(starting: white(0.045), ending: white(0))?.draw(in: p, angle: -90)
        white(0.06).setStroke()
        p.lineWidth = 1
        p.stroke()
    }

    /// Texte sur plusieurs lignes, coupé proprement s'il déborde.
    static func drawWrapped(_ s: String, in r: NSRect, size: CGFloat, weight: NSFont.Weight,
                            color: NSColor, mono: Bool = false, align: NSTextAlignment = .left) {
        let p = NSMutableParagraphStyle()
        p.lineBreakMode = .byWordWrapping
        p.alignment = align
        p.lineSpacing = 1.5
        let font = mono ? NSFont.monospacedSystemFont(ofSize: size, weight: weight)
                        : NSFont.systemFont(ofSize: size, weight: weight)
        NSAttributedString(string: s, attributes: [.font: font, .foregroundColor: color, .paragraphStyle: p])
            .draw(with: r, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
    }

    static func wrappedHeight(_ s: String, width: CGFloat, size: CGFloat, weight: NSFont.Weight,
                              mono: Bool = false) -> CGFloat {
        let p = NSMutableParagraphStyle()
        p.lineBreakMode = .byWordWrapping
        p.lineSpacing = 1.5
        let font = mono ? NSFont.monospacedSystemFont(ofSize: size, weight: weight)
                        : NSFont.systemFont(ofSize: size, weight: weight)
        let r = NSAttributedString(string: s, attributes: [.font: font, .paragraphStyle: p])
            .boundingRect(with: NSSize(width: width, height: 10_000), options: [.usesLineFragmentOrigin])
        return ceil(r.height)
    }

    /// `drawSymbol` dans une vue retournée (`isFlipped`) : l'image serait
    /// dessinée tête en bas ; on retourne le contexte autour de son centre.
    static func symbolFlipped(_ name: String, center: NSPoint, size: CGFloat,
                              weight: NSFont.Weight, color: NSColor) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.saveGState()
        ctx.translateBy(x: 0, y: center.y * 2)
        ctx.scaleBy(x: 1, y: -1)
        drawSymbol(name, center: center, size: size, weight: weight, color: color)
        ctx.restoreGState()
    }

    /// « il y a 3 min », « à 14:05 », « hier ».
    static func ago(_ d: Date?) -> String {
        guard let d = d else { return "Jamais lancé" }
        let s = Int(-d.timeIntervalSinceNow)
        if s < 45 { return "À l'instant" }
        if s < 3600 { return "Il y a \(max(1, s / 60)) min" }
        let f = DateFormatter()
        f.locale = Locale(identifier: "fr_FR")
        f.dateFormat = Calendar.current.isDateInToday(d) ? "'Aujourd''hui à' HH:mm" : "d MMM 'à' HH:mm"
        return f.string(from: d)
    }
}

final class NotchHub: NSView {
    enum Page: Int { case overview = 0, agents, chat }

    static let headerH: CGFloat = 34
    /// La colonne de BUD, à gauche des pages Agents et Chat.
    static let budColumn: CGFloat = 92

    private(set) var page: Page = .overview
    var notchGap: CGFloat = 0 { didSet { header.notchGap = notchGap } }

    var onPage: ((Page) -> Void)?
    /// Une interaction : repousse la fermeture automatique.
    var onActivity: (() -> Void)?
    /// « Agrandir » : la page dans le grand panneau.
    var onExpand: ((Page) -> Void)?
    var onSend: ((String) -> Void)?
    var onEscape: (() -> Void)?
    /// Une demande d'agent externe à trancher (carte d'approbation).
    var onRequest: ((AgentRequest) -> Void)?
    /// Un agent qui attend une validation : la file des approbations.
    var onReview: ((String) -> Void)?

    private let header = HubHeader(frame: .zero)
    let agentsView = HubAgentsView(frame: .zero)
    let chatView = HubChatView(frame: .zero)
    private var timer: Timer?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        addSubview(header)
        addSubview(agentsView)
        addSubview(chatView)
        agentsView.isHidden = true
        chatView.isHidden = true
        header.onSelect = { [weak self] p in self?.onPage?(p) }
        header.onExpand = { [weak self] in
            guard let s = self else { return }
            s.onExpand?(s.page)
        }
        agentsView.onActivity = { [weak self] in self?.onActivity?() }
        agentsView.onRequest = { [weak self] r in self?.onRequest?(r) }
        agentsView.onReview = { [weak self] id in self?.onReview?(id) }
        agentsView.onOpen = { [weak self] in self?.onExpand?(.agents) }
        chatView.onActivity = { [weak self] in self?.onActivity?() }
        chatView.onSend = { [weak self] t in self?.onSend?(t) }
        chatView.onEscape = { [weak self] in self?.onEscape?() }
        chatView.onReview = { [weak self] id in self?.onReview?(id) }
    }
    required init?(coder: NSCoder) { fatalError() }

    /// Change de page. Le conteneur est redimensionné par l'application ;
    /// la page arrive en fondu, un peu après, comme dans Coucou.
    func setPage(_ p: Page) {
        page = p
        header.page = p
        let views: [(Page, NSView)] = [(.agents, agentsView), (.chat, chatView)]
        for (vp, v) in views {
            if vp == p {
                v.alphaValue = 0
                v.isHidden = false
                NSAnimationContext.runAnimationGroup { c in
                    c.duration = 0.26
                    c.timingFunction = CAMediaTimingFunction(name: .easeOut)
                    v.animator().alphaValue = 1
                }
            } else {
                v.isHidden = true
            }
        }
        if p == .agents { agentsView.reload() }
        if p == .chat { chatView.reload() }
        needsLayout = true
    }

    /// Les badges et compteurs de l'en-tête.
    func setCounts(running: Int, waiting: Int) {
        header.running = running
        header.waiting = waiting
    }

    func startAnimating() {
        guard timer == nil else { return }
        let t = Timer(timeInterval: 1.0 / 30.0, repeats: true) { [weak self] _ in self?.frame30() }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    func stopAnimating() {
        timer?.invalidate()
        timer = nil
    }

    private var ticks = 0
    private func frame30() {
        guard !isHidden, window?.isVisible == true else { return }
        ticks += 1
        header.step()
        if page == .agents { agentsView.step(reload: ticks % 15 == 0) }
        if page == .chat { chatView.step() }
    }

    override func layout() {
        super.layout()
        let b = bounds
        let hh = Self.headerH
        header.frame = NSRect(x: 0, y: b.height - hh, width: b.width, height: hh)
        let body = NSRect(x: Self.budColumn, y: 10, width: b.width - Self.budColumn - 12,
                          height: max(0, b.height - hh - 14))
        agentsView.frame = body
        chatView.frame = body
    }

    /// Les zones vides laissent passer le clic jusqu'au dessin de l'île
    /// (pastilles de l'Aperçu, BUD).
    override func hitTest(_ p: NSPoint) -> NSView? {
        let v = super.hitTest(p)
        return v === self ? nil : v
    }
}

// ─────────────────────────────────────────────────────────
//  L'en-tête : onglets à gauche de la caméra, état à droite
// ─────────────────────────────────────────────────────────

final class HubHeader: NSView {
    var page: NotchHub.Page = .overview { didSet { needsDisplay = true } }
    var notchGap: CGFloat = 0 { didSet { needsDisplay = true } }
    var running = 0 { didSet { if running != oldValue { needsDisplay = true } } }
    var waiting = 0 { didSet { if waiting != oldValue { needsDisplay = true } } }
    var onSelect: ((NotchHub.Page) -> Void)?
    var onExpand: (() -> Void)?

    private let tabs: [(NotchHub.Page, String, String)] = [
        (.overview, "square.grid.2x2.fill", "Aperçu"),
        (.agents, "wand.and.stars", "Agents"),
        (.chat, "bubble.left.and.bubble.right.fill", "Chat"),
    ]
    private var tabRects: [(NotchHub.Page, NSRect)] = []
    private var expandRect = NSRect.zero
    private var hover: Int = -1          // index d'onglet, 99 : agrandir
    /// Le fond de l'onglet choisi glisse d'un onglet à l'autre.
    private var pillX: CGFloat = -1, pillW: CGFloat = 0
    private var pulse: CGFloat = 0

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach { removeTrackingArea($0) }
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseMoved, .mouseEnteredAndExited,
                                                               .activeAlways, .inVisibleRect],
                                       owner: self, userInfo: nil))
    }

    private func target(at p: NSPoint) -> Int {
        if expandRect.insetBy(dx: -4, dy: -4).contains(p) { return 99 }
        for (i, t) in tabRects.enumerated() where t.1.insetBy(dx: -2, dy: -4).contains(p) { return i }
        return -1
    }

    override func mouseMoved(with e: NSEvent) {
        let h = target(at: convert(e.locationInWindow, from: nil))
        if h != hover { hover = h; needsDisplay = true }
    }
    override func mouseExited(with e: NSEvent) { hover = -1; needsDisplay = true }

    override func mouseUp(with e: NSEvent) {
        let t = target(at: convert(e.locationInWindow, from: nil))
        if t == 99 { onExpand?(); return }
        if t >= 0, t < tabRects.count, tabRects[t].0 != page { onSelect?(tabRects[t].0) }
    }

    func step() {
        pulse += 0.12
        let sel = tabRects.first { $0.0 == page }?.1 ?? .zero
        if sel.width > 0 {
            if pillX < 0 { pillX = sel.minX; pillW = sel.width }
            let dx = sel.minX - pillX, dw = sel.width - pillW
            if abs(dx) > 0.2 || abs(dw) > 0.2 {
                pillX += dx * 0.28
                pillW += dw * 0.28
                needsDisplay = true
            } else if dx != 0 || dw != 0 {
                pillX = sel.minX; pillW = sel.width
                needsDisplay = true
            }
        }
        if running > 0 { needsDisplay = true }
    }

    override func draw(_ dirty: NSRect) {
        let b = bounds
        let cy = b.midY + 1
        // La caméra occupe le milieu : onglets à gauche, état à droite.
        let side = notchGap > 0 ? (b.width - notchGap) / 2 - 8 : b.width / 2 - 8

        // ── Onglets : l'icône seule, le nom pour celui qui est choisi ──
        tabRects.removeAll()
        var x: CGFloat = 16
        for (p, icon, title) in tabs {
            let on = (p == page)
            let tw = on ? textWidth(title, size: 12, weight: .semibold) : 0
            let w = on ? 30 + tw + 10 : 30
            tabRects.append((p, NSRect(x: x, y: cy - 12, width: w, height: 24)))
            x += w + 4
        }
        // Trop serré à côté de la caméra : on n'écrit plus le nom.
        let compact = (tabRects.last?.1.maxX ?? 0) > side
        if compact {
            tabRects.removeAll()
            x = 16
            for (p, _, _) in tabs {
                tabRects.append((p, NSRect(x: x, y: cy - 12, width: 30, height: 24)))
                x += 34
            }
        }
        let sel = tabRects.first { $0.0 == page }?.1 ?? .zero
        if pillX < 0 || pillW == 0 { pillX = sel.minX; pillW = sel.width }
        let pill = NSRect(x: pillX, y: sel.minY, width: pillW, height: sel.height)
        Island.white(0.11).setFill()
        capsule(pill).fill()

        for (i, t) in tabRects.enumerated() {
            let (p, icon, title) = tabs[i]
            let on = (p == page)
            let r = t.1
            if !on && hover == i {
                Island.white(0.06).setFill()
                capsule(r).fill()
            }
            let col = on ? Island.white(0.96) : Island.white(hover == i ? 0.80 : 0.50)
            drawSymbol(icon, center: NSPoint(x: r.minX + 15, y: r.midY), size: 11.5, weight: .semibold, color: col)
            if on && !compact {
                drawString(title, in: NSRect(x: r.minX + 26, y: r.midY - 8, width: r.width - 30, height: 16),
                           size: 12, weight: .semibold, color: col)
            }
            // Une demande attend : un point violet sur l'onglet Agents.
            if p == .agents && waiting > 0 {
                let d: CGFloat = 7
                NodeStatus.needsApproval.color.setFill()
                NSBezierPath(ovalIn: NSRect(x: r.minX + 19, y: r.midY + 3, width: d, height: d)).fill()
            }
        }

        // ── À droite : « 2 en cours », l'heure, agrandir ──
        var rx = b.width - 14
        expandRect = NSRect(x: rx - 24, y: cy - 12, width: 24, height: 24)
        if hover == 99 {
            Island.white(0.10).setFill()
            capsule(expandRect).fill()
        }
        drawSymbol("arrow.up.left.and.arrow.down.right", center: NSPoint(x: expandRect.midX, y: expandRect.midY),
                   size: 10.5, weight: .bold, color: Island.white(hover == 99 ? 0.95 : 0.55))
        rx = expandRect.minX - 8
        let t = clockString()
        let cw = textWidth(t, size: 12, weight: .semibold, mono: true)
        if rx - cw > b.width - side {
            drawString(t, in: NSRect(x: rx - cw - 2, y: cy - 8, width: cw + 4, height: 16),
                       size: 12, weight: .semibold, color: Island.white(0.62), mono: true)
            rx -= cw + 12
        }
        if running > 0 {
            let label = "\(running) en cours"
            let lw = textWidth(label, size: 11, weight: .semibold)
            let w = lw + 26
            if rx - w > b.width - side {
                let r = NSRect(x: rx - w, y: cy - 10, width: w, height: 20)
                let c = NodeStatus.running.color
                c.withAlphaComponent(0.14).setFill()
                capsule(r).fill()
                let a = 0.6 + 0.4 * abs(sin(pulse))
                c.withAlphaComponent(a).setFill()
                NSBezierPath(ovalIn: NSRect(x: r.minX + 9, y: r.midY - 3, width: 6, height: 6)).fill()
                drawString(label, in: NSRect(x: r.minX + 19, y: r.midY - 7.5, width: lw + 4, height: 15),
                           size: 11, weight: .semibold, color: Island.light(c, 0.35))
            }
        }
    }
}

// ─────────────────────────────────────────────────────────
//  La page Agents
// ─────────────────────────────────────────────────────────

final class HubAgentsView: NSView {
    var onActivity: (() -> Void)?
    var onRequest: ((AgentRequest) -> Void)?
    var onReview: ((String) -> Void)?
    var onOpen: (() -> Void)?

    private enum Row { case request(AgentRequest), agent(BudAgent) }
    private var rows: [Row] = []
    private var rowRects: [NSRect] = []
    private var focusID: String?
    private var hoverRow = -1
    private var scrollY: CGFloat = 0
    private var shimmer: CGFloat = 0
    private var pulse: CGFloat = 0

    private let primary = GlassButton(frame: .zero, title: "Lancer", icon: "play.fill", prominent: true, compact: true)
    private let secondary = GlassButton(frame: .zero, title: "Ouvrir", icon: "arrow.up.forward.square", compact: true)

    override init(frame: NSRect) {
        super.init(frame: frame)
        primary.forceDark = true
        secondary.forceDark = true
        addSubview(primary)
        addSubview(secondary)
        primary.onClick = { [weak self] _ in self?.primaryAction() }
        secondary.onClick = { [weak self] _ in self?.onOpen?() }
    }
    required init?(coder: NSCoder) { fatalError() }

    private var cardRect: NSRect {
        NSRect(x: 0, y: 0, width: floor(bounds.width * 0.58), height: bounds.height)
    }
    private var listRect: NSRect {
        let c = cardRect
        return NSRect(x: c.maxX + 10, y: 0, width: bounds.width - c.maxX - 10, height: bounds.height)
    }

    private var focused: BudAgent? {
        let m = BudAgentManager.shared
        if let id = focusID, let a = m.agent(id) { return a }
        // Comme Coucou : celui qui attend, sinon celui qui travaille,
        // sinon le premier.
        return m.agents.first { m.state($0.id).status == .needsApproval }
            ?? m.agents.first { m.state($0.id).status == .running }
            ?? m.agents.first
    }

    func reload() {
        rows = AgentCenter.shared.requests.reversed().map { Row.request($0) }
            + BudAgentManager.shared.agents.map { Row.agent($0) }
        layoutButtons()
        needsDisplay = true
    }

    func step(reload doReload: Bool) {
        shimmer += 1.0 / (30 * 2.2)
        if shimmer > 1.4 { shimmer = -0.4 }
        pulse += 0.14
        if doReload { reload() } else { needsDisplay = true }
    }

    override func layout() {
        super.layout()
        layoutButtons()
    }

    private func layoutButtons() {
        let c = cardRect
        let bw = floor((c.width - 16 * 2 - 8) * 0.55)
        primary.frame = NSRect(x: c.minX + 16, y: c.minY + 12, width: bw, height: 28)
        secondary.frame = NSRect(x: primary.frame.maxX + 8, y: c.minY + 12,
                                 width: c.width - 32 - bw - 8, height: 28)
        guard let a = focused else {
            primary.isHidden = true
            secondary.isHidden = true
            return
        }
        primary.isHidden = false
        secondary.isHidden = false
        let st = BudAgentManager.shared.state(a.id)
        switch st.status {
        case .running:
            primary.title = "Arrêter"; primary.iconName = "stop.fill"
            primary.destructive = true; primary.accentTint = nil
        case .needsApproval:
            primary.title = "Valider…"; primary.iconName = "hand.raised.fill"
            primary.destructive = false; primary.accentTint = NodeStatus.needsApproval.color
        default:
            primary.title = st.lastRun == nil ? "Lancer" : "Relancer"
            primary.iconName = "play.fill"
            primary.destructive = false; primary.accentTint = a.tint
        }
    }

    private func primaryAction() {
        guard let a = focused else { return }
        let m = BudAgentManager.shared
        onActivity?()
        switch m.state(a.id).status {
        case .running: m.cancel(a.id)
        case .needsApproval: onReview?(a.id)
        default: m.run(a.id)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in self?.reload() }
    }

    // ── Souris ──

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach { removeTrackingArea($0) }
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseMoved, .mouseEnteredAndExited,
                                                               .activeAlways, .inVisibleRect],
                                       owner: self, userInfo: nil))
    }

    private func row(at p: NSPoint) -> Int {
        guard listRect.contains(p) else { return -1 }
        for (i, r) in rowRects.enumerated() where r.contains(p) { return i }
        return -1
    }

    override func mouseMoved(with e: NSEvent) {
        let i = row(at: convert(e.locationInWindow, from: nil))
        if i != hoverRow { hoverRow = i; needsDisplay = true }
        onActivity?()
    }
    override func mouseExited(with e: NSEvent) { hoverRow = -1; needsDisplay = true }

    override func mouseUp(with e: NSEvent) {
        let i = row(at: convert(e.locationInWindow, from: nil))
        guard i >= 0, i < rows.count else { return }
        onActivity?()
        switch rows[i] {
        case .request(let r): onRequest?(r)
        case .agent(let a):
            focusID = a.id
            layoutButtons()
            needsDisplay = true
        }
    }

    override func scrollWheel(with e: NSEvent) {
        let total = CGFloat(rows.count) * 36
        let maxS = max(0, total - listRect.height)
        scrollY = max(0, min(maxS, scrollY - e.scrollingDeltaY))
        needsDisplay = true
    }

    // ── Dessin ──

    override func draw(_ dirty: NSRect) {
        drawCard()
        drawList()
    }

    private func drawCard() {
        let c = cardRect
        guard let a = focused else {
            Island.drawCard(c, veil: Island.white(0.06))
            Island.drawWrapped("Aucun agent n'est installé.", in: c.insetBy(dx: 16, dy: 16),
                               size: 12.5, weight: .medium, color: Island.white(0.6))
            return
        }
        let st = BudAgentManager.shared.state(a.id)
        let sc = st.status.color
        // Le voile reste discret : la carte doit rester sombre et lisible.
        Island.drawCard(c, radius: 18, veil: sc.withAlphaComponent(st.status == .idle ? 0.06 : 0.16))

        // Icône dans un rond teinté, nom, état.
        let top = c.maxY - 14
        let ic = NSRect(x: c.minX + 14, y: top - 34, width: 34, height: 34)
        a.tint.withAlphaComponent(0.18).setFill()
        NSBezierPath(ovalIn: ic).fill()
        a.tint.withAlphaComponent(0.40).setStroke()
        let ring = NSBezierPath(ovalIn: ic.insetBy(dx: 0.5, dy: 0.5))
        ring.lineWidth = 1
        ring.stroke()
        if st.status == .running {
            // Un arc qui tourne autour de l'icône pendant le travail.
            let arc = NSBezierPath()
            let start = -pulse * 60
            arc.appendArc(withCenter: NSPoint(x: ic.midX, y: ic.midY), radius: ic.width / 2 + 2.5,
                          startAngle: start, endAngle: start + 110, clockwise: false)
            arc.lineWidth = 2
            arc.lineCapStyle = .round
            Island.light(a.tint).setStroke()
            arc.stroke()
        }
        drawSymbol(a.icon, center: NSPoint(x: ic.midX, y: ic.midY), size: 14, weight: .semibold,
                   color: Island.light(a.tint, 0.2))

        let tx = ic.maxX + 12
        drawString(a.name, in: NSRect(x: tx, y: top - 17, width: c.maxX - tx - 12, height: 18),
                   size: 14, weight: .bold, color: Island.white(0.95))
        // L'état en petit, avec sa pastille.
        let label = st.status.label
        let lw = textWidth(label, size: 10.5, weight: .semibold)
        let sr = NSRect(x: tx, y: top - 36, width: lw + 20, height: 16)
        sc.withAlphaComponent(0.16).setFill()
        capsule(sr).fill()
        let dotA: CGFloat = st.status == .running ? 0.55 + 0.45 * abs(sin(pulse)) : 1
        sc.withAlphaComponent(dotA).setFill()
        NSBezierPath(ovalIn: NSRect(x: sr.minX + 7, y: sr.midY - 2.5, width: 5, height: 5)).fill()
        drawString(label, in: NSRect(x: sr.minX + 15, y: sr.midY - 7, width: lw + 4, height: 14),
                   size: 10.5, weight: .semibold, color: Island.light(sc, 0.35))
        let when = Island.ago(st.lastRun)
        drawString(when, in: NSRect(x: sr.maxX + 8, y: sr.midY - 7, width: c.maxX - sr.maxX - 20, height: 14),
                   size: 10.5, weight: .medium, color: Island.white(0.38))

        // La ligne de travail : ce que l'agent fait, ou ce qu'il a trouvé.
        let line = st.line.isEmpty ? (a.inputSummary ?? a.summary) : st.line
        let lr = NSRect(x: c.minX + 16, y: c.minY + 50, width: c.width - 32, height: max(0, top - 46 - (c.minY + 50)))
        if st.status == .running {
            drawShimmer(line, in: lr)
        } else {
            Island.drawWrapped(line, in: lr, size: 12.5, weight: .medium,
                               color: Island.white(st.status == .idle ? 0.62 : 0.84))
        }
    }

    /// Le texte scintillant de Coucou : gris, et une lueur blanche qui
    /// le balaie de gauche à droite en 2,2 s.
    private func drawShimmer(_ s: String, in r: NSRect) {
        Island.drawWrapped(s, in: r, size: 12.5, weight: .medium, color: Island.white(0.42))
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let center = r.minX + r.width * shimmer
        let steps = 8
        for k in 0..<steps {
            let off = CGFloat(k - steps / 2) * 9
            let band = NSRect(x: center + off, y: r.minY, width: 9, height: r.height)
            let d = abs(CGFloat(k) - CGFloat(steps) / 2 + 0.5) / (CGFloat(steps) / 2)
            ctx.saveGState()
            ctx.clip(to: band)
            Island.drawWrapped(s, in: r, size: 12.5, weight: .medium,
                               color: Island.white(0.42 + 0.56 * max(0, 1 - d)))
            ctx.restoreGState()
        }
    }

    private func drawList() {
        let L = listRect
        guard L.width > 40 else { return }
        NSGraphicsContext.current?.saveGraphicsState()
        NSBezierPath(rect: L).addClip()
        rowRects.removeAll()
        let m = BudAgentManager.shared
        var y = L.maxY + scrollY
        for (i, row) in rows.enumerated() {
            let r = NSRect(x: L.minX, y: y - 32, width: L.width, height: 32)
            rowRects.append(r)
            y -= 36
            let tint: NSColor, icon: String, title: String, sub: String, dot: NSColor?
            var selected = false
            switch row {
            case .request(let q):
                tint = NodeStatus.needsApproval.color
                icon = q.icon
                title = q.source.isEmpty ? "Demande" : q.source
                sub = q.title
                dot = tint
            case .agent(let a):
                let st = m.state(a.id)
                tint = a.tint
                icon = a.icon
                title = a.name
                sub = st.status == .idle ? "" : st.status.label
                dot = st.status == .idle ? nil : st.status.color
                selected = (a.id == focused?.id)
            }
            let shape = NSBezierPath(roundedRect: r, xRadius: 11, yRadius: 11)
            (selected ? tint.withAlphaComponent(0.13) : Island.white(hoverRow == i ? 0.07 : 0.035)).setFill()
            shape.fill()
            if selected {
                tint.withAlphaComponent(0.32).setStroke()
                shape.lineWidth = 1
                shape.stroke()
            }
            let ic = NSRect(x: r.minX + 6, y: r.midY - 10, width: 20, height: 20)
            tint.withAlphaComponent(0.20).setFill()
            NSBezierPath(ovalIn: ic).fill()
            drawSymbol(icon, center: NSPoint(x: ic.midX, y: ic.midY), size: 10, weight: .semibold,
                       color: Island.light(tint, 0.25))
            let tx = ic.maxX + 8
            let tw = r.maxX - tx - (dot != nil ? 18 : 8)
            if sub.isEmpty {
                drawString(title, in: NSRect(x: tx, y: r.midY - 8, width: tw, height: 16),
                           size: 12, weight: .semibold, color: Island.light(tint, 0.45))
            } else {
                drawString(title, in: NSRect(x: tx, y: r.midY, width: tw, height: 14),
                           size: 11.5, weight: .semibold, color: Island.light(tint, 0.45))
                drawString(sub, in: NSRect(x: tx, y: r.midY - 13, width: tw, height: 13),
                           size: 10, weight: .medium, color: Island.white(0.45))
            }
            if let d = dot {
                let running: Bool
                if case .agent(let a) = row { running = m.state(a.id).status == .running } else { running = true }
                let alpha: CGFloat = running ? 0.5 + 0.5 * abs(sin(pulse + CGFloat(i))) : 1
                d.withAlphaComponent(alpha).setFill()
                NSBezierPath(ovalIn: NSRect(x: r.maxX - 13, y: r.midY - 3, width: 6, height: 6)).fill()
            }
        }
        NSGraphicsContext.current?.restoreGraphicsState()
        // La liste dépasse : un fondu en bas le dit.
        let total = CGFloat(rows.count) * 36 - 4
        if total - scrollY > L.height + 1 {
            NSGradient(starting: NSColor.black.withAlphaComponent(0), ending: NSColor.black)?
                .draw(in: NSRect(x: L.minX, y: L.minY, width: L.width, height: 18), angle: 270)
        }
    }
}

// ─────────────────────────────────────────────────────────
//  La page Chat
// ─────────────────────────────────────────────────────────

final class HubChatView: NSView, NSTextFieldDelegate {
    var onActivity: (() -> Void)?
    var onSend: ((String) -> Void)?
    var onEscape: (() -> Void)?
    /// Un agent attend une validation : la file des approbations.
    var onReview: ((String) -> Void)?

    private let tabs = HubAgentTabs(frame: .zero)
    private let scroll = NSScrollView(frame: .zero)
    private let thread = HubThreadView(frame: .zero)
    private let bar = HubInputBar(frame: .zero)
    private var observer: NSObjectProtocol?
    /// L'agent à qui l'on parle ; nil : BUD, comme l'onglet Discussion.
    private var target: String?
    /// Agent lancé depuis le chat → la bulle qui attend son résultat.
    private var pending: [String: UUID] = [:]
    private static var watching = false

    override init(frame: NSRect) {
        super.init(frame: frame)
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.scrollerKnobStyle = .light
        scroll.borderType = .noBorder
        scroll.documentView = thread
        scroll.contentView.drawsBackground = false
        addSubview(tabs)
        addSubview(scroll)
        addSubview(bar)
        bar.field.delegate = self
        bar.onSend = { [weak self] in self?.send() }
        tabs.onSelect = { [weak self] id in
            guard let s = self else { return }
            s.target = id
            s.bar.target = id.flatMap { BudAgentManager.shared.agent($0) }
            s.window?.makeFirstResponder(s.bar.field)
            s.onActivity?()
        }
        // Le résultat d'un agent lancé d'ici revient dans sa bulle. Un seul
        // abonnement : le gestionnaire ne sait pas en retirer.
        if !Self.watching {
            Self.watching = true
            BudAgentManager.shared.observe { id in HubChatView.live?.agentChanged(id) }
        }
        Self.live = self
        thread.onActivity = { [weak self] in self?.onActivity?() }
        observer = NotificationCenter.default.addObserver(forName: .budChatChanged, object: nil,
                                                          queue: .main) { [weak self] _ in
            guard let s = self, !s.isHidden else { return }
            s.reload()
            s.onActivity?()
        }
    }
    required init?(coder: NSCoder) { fatalError() }
    deinit { if let o = observer { NotificationCenter.default.removeObserver(o) } }
    private static weak var live: HubChatView?

    override func layout() {
        super.layout()
        let b = bounds
        bar.frame = NSRect(x: 0, y: 0, width: b.width, height: 38)
        tabs.frame = NSRect(x: 0, y: b.height - 24, width: b.width, height: 24)
        scroll.frame = NSRect(x: 0, y: 46, width: b.width, height: max(0, b.height - 46 - 30))
        thread.width = scroll.contentSize.width
        reload()
    }

    func reload() {
        thread.width = scroll.contentSize.width
        thread.rebuild(minHeight: scroll.contentSize.height)
        // Toujours le dernier message en vue.
        let y = max(0, thread.frame.height - scroll.contentSize.height)
        scroll.contentView.scroll(to: NSPoint(x: 0, y: y))
        scroll.reflectScrolledClipView(scroll.contentView)
        bar.needsDisplay = true
    }

    func step() {
        thread.step()
        tabs.step()
        bar.needsDisplay = bar.focused
    }

    /// Met le curseur dans le champ.
    func focus() {
        window?.makeFirstResponder(bar.field)
    }

    private func send() {
        let t = bar.field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if let id = target {
            bar.field.stringValue = ""
            bar.needsDisplay = true
            sendToAgent(id, t)
            onActivity?()
            return
        }
        guard !t.isEmpty else { return }
        bar.field.stringValue = ""
        bar.needsDisplay = true
        onSend?(t)
        onActivity?()
    }

    // ── Parler à un agent ──
    //
    // Le vrai agent, comme depuis le Flux : un texte va à son champ s'il
    // en a un (un lien pour Cybersécurité), sinon Entrée le lance. Sa
    // bulle tourne pendant le travail, puis porte son résultat réel. Ce
    // qui demande une décision renvoie à la fiche d'approbation.

    private func sendToAgent(_ id: String, _ text: String) {
        let m = BudAgentManager.shared
        guard let a = m.agent(id) else { return }
        let store = ChatStore.shared
        store.append(ChatMsg(fromBud: false, text: text.isEmpty ? "Lancer « \(a.name) »" : text, date: Date()))
        if m.state(id).status == .running {
            var busy = ChatMsg(fromBud: true, text: "\(a.name) est déjà au travail : son résultat arrive ici.", date: Date())
            busy.tool = ToolBubble(icon: a.icon, tint: a.tint, phase: .working)
            store.append(busy)
            if pending[id] == nil { pending[id] = busy.id }
            return
        }
        var bubble = ChatMsg(fromBud: true, text: "\(a.name) : au travail…", date: Date())
        bubble.tool = ToolBubble(icon: a.icon, tint: a.tint, phase: .working)
        store.append(bubble)
        pending[id] = bubble.id
        if !text.isEmpty && a.inputPrompt != nil {
            a.accept(input: text)
        } else {
            if !text.isEmpty {
                // Cet agent n'a pas de champ : le texte n'est pas transmis,
                // on le dit plutôt que de faire croire qu'il l'a lu.
                store.append(ChatMsg(fromBud: true,
                                     text: "\(a.name) ne prend pas de texte ; je le lance tel quel.", date: Date()))
            }
            m.run(id)
        }
        // Lancement refusé (rien à faire, déjà fini…) : on conclut tout de suite.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in self?.agentChanged(id) }
    }

    fileprivate func agentChanged(_ id: String) {
        tabs.needsDisplay = true
        guard let bid = pending[id] else { return }
        let m = BudAgentManager.shared
        let st = m.state(id)
        if st.status == .running {
            ChatStore.shared.update(bid) { msg in
                if !st.line.isEmpty, let a = m.agent(id) { msg.text = "\(a.name) : \(st.line)" }
            }
            return
        }
        pending[id] = nil
        let name = m.agent(id)?.name ?? "L'agent"
        let r = st.result
        var lines: [String] = [r?.headline ?? (st.line.isEmpty ? "\(name) n'a rien rendu." : st.line)]
        for c in (r?.cards ?? []).prefix(4) {
            var l = "• \(c.title) : \(c.value)"
            if !c.detail.isEmpty { l += " — \(c.detail)" }
            lines.append(l)
        }
        if let out = r?.outputText, !out.isEmpty { lines.append(String(out.prefix(600))) }
        ChatStore.shared.update(bid) { msg in
            msg.text = lines.joined(separator: "\n")
            msg.tool?.phase = (st.status == .failure) ? .failed : .ok
            var acts: [ChatAction] = []
            if st.status == .needsApproval {
                acts.append(ChatAction(title: "Valider…", icon: "hand.raised.fill",
                                       perform: { [weak self] in self?.onReview?(id) }))
            }
            if let u = r?.outputURL {
                acts.append(ChatAction(title: "Ouvrir", icon: "arrow.up.forward.square",
                                       perform: { NSWorkspace.shared.activateFileViewerSelecting([u]) }))
            }
            msg.actions = acts
        }
    }

    // ── Le champ ──

    func controlTextDidChange(_ n: Notification) {
        bar.needsDisplay = true
        onActivity?()
    }

    func controlTextDidBeginEditing(_ n: Notification) {
        (bar.field.currentEditor() as? NSTextView)?.insertionPointColor = .white
        bar.needsDisplay = true
    }

    func controlTextDidEndEditing(_ n: Notification) { bar.needsDisplay = true }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy sel: Selector) -> Bool {
        if sel == #selector(NSResponder.insertNewline(_:)) { send(); return true }
        if sel == #selector(NSResponder.cancelOperation(_:)) { onEscape?(); return true }
        return false
    }
}

/// Le champ, sa puce de modèle et le bouton d'envoi, dans une capsule.
final class HubInputBar: NSView {
    let field = NSTextField(frame: .zero)
    var onSend: (() -> Void)?
    /// L'agent à qui l'on écrit (nil : BUD). Change la puce et l'invite.
    var target: BudAgent? {
        didSet {
            let hint: String
            if let a = target {
                hint = a.inputPrompt ?? "Entrée pour lancer \(a.name)"
            } else {
                hint = "Demander à BUD…"
            }
            field.placeholderAttributedString = NSAttributedString(
                string: hint, attributes: [.foregroundColor: Island.white(0.36), .font: NSFont.systemFont(ofSize: 13)])
            needsLayout = true
            needsDisplay = true
        }
    }
    private var sendRect = NSRect.zero
    private var chipW: CGFloat = 0

    var focused: Bool {
        guard let fe = window?.firstResponder as? NSTextView else { return false }
        return (fe.delegate as? NSTextField) === field
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = NSFont.systemFont(ofSize: 13, weight: .regular)
        field.textColor = Island.white(0.95)
        field.cell?.usesSingleLineMode = true
        field.cell?.lineBreakMode = .byTruncatingHead
        field.placeholderAttributedString = NSAttributedString(
            string: "Demander à BUD…",
            attributes: [.foregroundColor: Island.white(0.36), .font: NSFont.systemFont(ofSize: 13)])
        addSubview(field)
    }
    required init?(coder: NSCoder) { fatalError() }

    /// Qui répond : le service d'IA s'il est prêt, sinon BUD seul.
    private var chipLabel: String {
        if let a = target { return HubAgentTabs.short(a.name) }
        let ai = BudAI.shared
        guard ai.ready else { return "BUD" }
        return ai.settings.provider == .anthropic ? "Claude" : "IA locale"
    }

    override func layout() {
        super.layout()
        chipW = textWidth(chipLabel, size: 10.5, weight: .semibold) + 26
        let b = bounds
        sendRect = NSRect(x: b.maxX - 6 - 28, y: b.midY - 14, width: 28, height: 28)
        let fx = 6 + chipW + 8
        field.frame = NSRect(x: fx, y: b.midY - 9, width: sendRect.minX - 8 - fx, height: 18)
        toolTip = BudAI.shared.ready
            ? "Les questions que BUD ne sait pas traiter vont à \(BudAI.shared.settings.provider.title) (\(BudAI.shared.settings.effectiveModel))."
            : "BUD répond seul. Réglages → IA pour lui donner un renfort."
    }

    override func mouseUp(with e: NSEvent) {
        let p = convert(e.locationInWindow, from: nil)
        if sendRect.insetBy(dx: -4, dy: -4).contains(p) { onSend?(); return }
        window?.makeFirstResponder(field)
    }

    override func draw(_ dirty: NSRect) {
        let b = bounds.insetBy(dx: 0.5, dy: 0.5)
        let shape = capsule(b)
        Island.white(0.07).setFill()
        shape.fill()
        (focused ? TH.accent.withAlphaComponent(0.55) : Island.white(0.10)).setStroke()
        shape.lineWidth = 1
        shape.stroke()

        // La puce : qui va répondre.
        let label = chipLabel
        let cr = NSRect(x: 6, y: b.midY - 12, width: chipW, height: 24)
        let ready = BudAI.shared.ready
        if let a = target {
            a.tint.withAlphaComponent(0.20).setFill()
            capsule(cr).fill()
            drawSymbol(a.icon, center: NSPoint(x: cr.minX + 12, y: cr.midY),
                       size: 10, weight: .semibold, color: Island.light(a.tint, 0.3))
        } else {
            (ready ? TH.accent.withAlphaComponent(0.16) : Island.white(0.08)).setFill()
            capsule(cr).fill()
            drawSymbol(ready ? "sparkles" : "face.smiling", center: NSPoint(x: cr.minX + 12, y: cr.midY),
                       size: 10, weight: .semibold, color: ready ? Island.light(TH.accent, 0.3) : Island.white(0.7))
        }
        drawString(label, in: NSRect(x: cr.minX + 20, y: cr.midY - 7, width: cr.width - 22, height: 14),
                   size: 10.5, weight: .semibold, color: Island.white(0.85))

        // L'envoi : accent dès qu'il y a quelque chose à envoyer.
        // Vers un agent, Entrée suffit à le lancer : le bouton est actif.
        let has = target != nil || !field.stringValue.trimmingCharacters(in: .whitespaces).isEmpty
        (has ? TH.accent : Island.white(0.12)).setFill()
        NSBezierPath(ovalIn: sendRect).fill()
        drawSymbol("arrow.up", center: NSPoint(x: sendRect.midX, y: sendRect.midY), size: 12, weight: .bold,
                   color: has ? TH.onAccent : Island.white(0.45))
    }
}

/// Le fil de la conversation, dessiné : bulles de BUD à gauche, les vôtres
/// à droite, bulles d'outil avec leur pastille, boutons d'action.
final class HubThreadView: NSView {
    var width: CGFloat = 300
    var onActivity: (() -> Void)?
    override var isFlipped: Bool { true }

    private struct Item {
        let msg: ChatMsg
        let bubble: NSRect
        let text: NSRect
        var actions: [(NSRect, String, String, () -> Void)]
    }
    private var items: [Item] = []
    private var spin: CGFloat = 0
    private var hoverAction: (Int, Int)?

    private static let fontSize: CGFloat = 12.5
    private static let maxMessages = 40

    func rebuild(minHeight: CGFloat) {
        items.removeAll()
        let msgs = Array(ChatStore.shared.messages.suffix(Self.maxMessages))
        let maxW = floor(width * 0.80)
        var y: CGFloat = 6
        for m in msgs {
            let text = m.text.trimmingCharacters(in: .whitespacesAndNewlines)
            let toolPad: CGFloat = m.tool != nil ? 22 : 0
            let mono = m.mono
            let measured = Island.wrappedHeight(text.isEmpty ? " " : text, width: maxW - 24 - toolPad,
                                                size: Self.fontSize, weight: .regular, mono: mono)
            // Largeur réelle : la ligne la plus longue, pas toujours le maximum.
            let oneLine = textWidth(text, size: Self.fontSize, weight: .regular, mono: mono)
            let w = min(maxW, max(40, oneLine + 26 + toolPad))
            let h = measured + 14
            let x = m.fromBud ? 0 : width - w
            let bubble = NSRect(x: x, y: y, width: w, height: h)
            let textR = NSRect(x: x + 12 + toolPad, y: y + 7, width: w - 24 - toolPad, height: measured + 2)
            y += h
            var acts: [(NSRect, String, String, () -> Void)] = []
            var labels: [(String, String, () -> Void)] = m.actions.map { ($0.title, $0.icon, $0.perform) }
            if let tl = m.tapLabel, let tap = m.tap { labels.append((tl, "arrow.up.forward", tap)) }
            if !labels.isEmpty {
                var ax = x
                y += 5
                for (t, icon, f) in labels {
                    let aw = textWidth(t, size: 11, weight: .semibold) + 30
                    if ax + aw > width, ax > x { ax = x; y += 28 }
                    acts.append((NSRect(x: ax, y: y, width: aw, height: 24), t, icon, f))
                    ax += aw + 6
                }
                y += 24
            }
            items.append(Item(msg: m, bubble: bubble, text: textR, actions: acts))
            y += 8
        }
        setFrameSize(NSSize(width: width, height: max(minHeight, y)))
        // Peu de messages : on les pose en bas, près du champ, comme une
        // vraie messagerie.
        let slack = max(0, minHeight - y)
        if slack > 0 {
            items = items.map { it in
                Item(msg: it.msg, bubble: it.bubble.offsetBy(dx: 0, dy: slack),
                     text: it.text.offsetBy(dx: 0, dy: slack),
                     actions: it.actions.map { ($0.0.offsetBy(dx: 0, dy: slack), $0.1, $0.2, $0.3) })
            }
        }
        needsDisplay = true
    }

    func step() {
        guard items.contains(where: { $0.msg.tool?.phase == .working }) else { return }
        spin += 0.18
        needsDisplay = true
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach { removeTrackingArea($0) }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited,
                                                              .activeAlways, .inVisibleRect],
                                       owner: self, userInfo: nil))
    }

    private func action(at p: NSPoint) -> (Int, Int)? {
        for (i, it) in items.enumerated() {
            for (j, a) in it.actions.enumerated() where a.0.contains(p) { return (i, j) }
        }
        return nil
    }

    override func mouseMoved(with e: NSEvent) {
        let a = action(at: convert(e.locationInWindow, from: nil))
        if a?.0 != hoverAction?.0 || a?.1 != hoverAction?.1 { hoverAction = a; needsDisplay = true }
        onActivity?()
    }
    override func mouseExited(with e: NSEvent) { hoverAction = nil; needsDisplay = true }

    override func mouseUp(with e: NSEvent) {
        guard let (i, j) = action(at: convert(e.locationInWindow, from: nil)) else { return }
        onActivity?()
        items[i].actions[j].3()
    }

    override func draw(_ dirty: NSRect) {
        if items.isEmpty {
            Island.drawWrapped("Écrivez à BUD : « météo demain », « mes mails », « joue de la musique »… "
                               + "ou n'importe quelle question, avec l'IA en renfort.",
                               in: NSRect(x: 12, y: bounds.height / 2 - 20, width: bounds.width - 24, height: 44),
                               size: 12, weight: .medium, color: Island.white(0.40), align: .center)
            return
        }
        for (i, it) in items.enumerated() where it.bubble.intersects(dirty.insetBy(dx: 0, dy: -40)) {
            let m = it.msg
            let r = it.bubble
            let radius: CGFloat = min(14, r.height / 2)
            let p = NSBezierPath(roundedRect: r, xRadius: radius, yRadius: radius)
            if m.fromBud {
                Island.white(0.075).setFill()
                p.fill()
                Island.white(0.05).setStroke()
                p.lineWidth = 1
                p.stroke()
            } else {
                TH.accent.withAlphaComponent(0.88).setFill()
                p.fill()
            }
            if let tool = m.tool {
                let c = NSPoint(x: r.minX + 18, y: r.minY + 7 + Self.fontSize * 0.62)
                switch tool.phase {
                case .working, .waiting:
                    let arc = NSBezierPath()
                    // Repère retourné : on tourne dans l'autre sens pour
                    // que la rotation paraisse horaire.
                    arc.appendArc(withCenter: c, radius: 6, startAngle: spin * 57, endAngle: spin * 57 + 250,
                                  clockwise: false)
                    arc.lineWidth = 1.8
                    arc.lineCapStyle = .round
                    Island.light(tool.tint, 0.2).setStroke()
                    arc.stroke()
                case .ok:
                    Island.symbolFlipped(tool.icon, center: c, size: 11, weight: .semibold, color: Island.light(tool.tint, 0.2))
                case .failed:
                    Island.symbolFlipped("exclamationmark.triangle.fill", center: c, size: 11, weight: .semibold, color: dangerColor)
                }
            }
            let color = m.fromBud ? Island.white(0.92) : TH.onAccent
            Island.drawWrapped(m.text.trimmingCharacters(in: .whitespacesAndNewlines), in: it.text,
                               size: Self.fontSize, weight: .regular, color: color, mono: m.mono)
            for (j, a) in it.actions.enumerated() {
                let hov = hoverAction?.0 == i && hoverAction?.1 == j
                let ap = capsule(a.0)
                (hov ? TH.accent.withAlphaComponent(0.26) : Island.white(0.08)).setFill()
                ap.fill()
                (hov ? TH.accent.withAlphaComponent(0.6) : Island.white(0.10)).setStroke()
                ap.lineWidth = 1
                ap.stroke()
                Island.symbolFlipped(a.2, center: NSPoint(x: a.0.minX + 13, y: a.0.midY), size: 10, weight: .semibold,
                           color: Island.white(0.85))
                drawString(a.1, in: NSRect(x: a.0.minX + 22, y: a.0.midY - 7.5, width: a.0.width - 26, height: 15),
                           size: 11, weight: .semibold, color: Island.white(0.9))
            }
        }
    }
}

// ─────────────────────────────────────────────────────────
//  Les petits onglets d'agents, en haut du chat
//
//  « BUD » d'abord (la conversation habituelle), puis chaque
//  agent à sa couleur, avec une pastille d'état. On écrit à
//  celui qui est choisi.
// ─────────────────────────────────────────────────────────

final class HubAgentTabs: NSView {
    var onSelect: ((String?) -> Void)?
    private(set) var selected: String?
    private var rects: [(String?, NSRect)] = []
    private var hover = -1
    private var offset: CGFloat = 0
    private var pulse: CGFloat = 0

    /// « Nettoyage & Rangement » → « Nettoyage ».
    static func short(_ name: String) -> String {
        let first = name.split(separator: " ").first.map(String.init) ?? name
        return first.count >= 4 ? first : name
    }

    func step() {
        pulse += 0.14
        if BudAgentManager.shared.anyRunning { needsDisplay = true }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach { removeTrackingArea($0) }
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseMoved, .mouseEnteredAndExited,
                                                               .activeAlways, .inVisibleRect],
                                       owner: self, userInfo: nil))
    }

    private func index(at p: NSPoint) -> Int {
        for (i, r) in rects.enumerated() where r.1.contains(p) { return i }
        return -1
    }
    override func mouseMoved(with e: NSEvent) {
        let i = index(at: convert(e.locationInWindow, from: nil))
        if i != hover { hover = i; needsDisplay = true }
    }
    override func mouseExited(with e: NSEvent) { hover = -1; needsDisplay = true }
    override func mouseUp(with e: NSEvent) {
        let i = index(at: convert(e.locationInWindow, from: nil))
        guard i >= 0 else { return }
        selected = rects[i].0
        needsDisplay = true
        onSelect?(selected)
    }
    override func scrollWheel(with e: NSEvent) {
        let total = (rects.last?.1.maxX ?? 0) + offset
        let maxO = max(0, total - bounds.width + 2)
        let d = abs(e.scrollingDeltaX) > abs(e.scrollingDeltaY) ? e.scrollingDeltaX : e.scrollingDeltaY
        offset = max(0, min(maxO, offset - d))
        needsDisplay = true
    }

    override func draw(_ dirty: NSRect) {
        let m = BudAgentManager.shared
        var list: [(String?, String, String, NSColor, NodeStatus)] =
            [(nil, "BUD", "face.smiling", TH.accent, .idle)]
        for a in m.agents { list.append((a.id, Self.short(a.name), a.icon, a.tint, m.state(a.id).status)) }
        rects.removeAll()
        var x: CGFloat = 1 - offset
        NSGraphicsContext.current?.saveGraphicsState()
        NSBezierPath(rect: bounds).addClip()
        for (i, t) in list.enumerated() {
            let w = textWidth(t.1, size: 11, weight: .semibold) + 34
            let r = NSRect(x: x, y: 1, width: w, height: bounds.height - 2)
            rects.append((t.0, r))
            x += w + 6
            let on = (t.0 == selected)
            let shape = capsule(r)
            (on ? t.3.withAlphaComponent(0.22) : Island.white(hover == i ? 0.09 : 0.055)).setFill()
            shape.fill()
            (on ? t.3.withAlphaComponent(0.55) : Island.white(0.06)).setStroke()
            shape.lineWidth = 1
            shape.stroke()
            drawSymbol(t.2, center: NSPoint(x: r.minX + 13, y: r.midY), size: 10, weight: .semibold,
                       color: on ? Island.light(t.3, 0.3) : Island.white(0.62))
            drawString(t.1, in: NSRect(x: r.minX + 23, y: r.midY - 7.5, width: w - 28, height: 15),
                       size: 11, weight: .semibold, color: on ? Island.white(0.96) : Island.white(0.66))
            // État de l'agent : pastille en haut à droite.
            if t.4 != .idle && t.4 != .success {
                let c = t.4.color
                let a: CGFloat = t.4 == .running ? 0.55 + 0.45 * abs(sin(pulse + CGFloat(i))) : 1
                NSColor.black.setFill()
                NSBezierPath(ovalIn: NSRect(x: r.maxX - 9, y: r.maxY - 8, width: 8, height: 8)).fill()
                c.withAlphaComponent(a).setFill()
                NSBezierPath(ovalIn: NSRect(x: r.maxX - 8, y: r.maxY - 7, width: 6, height: 6)).fill()
            }
        }
        NSGraphicsContext.current?.restoreGraphicsState()
        // Ça déborde à droite : un fondu le dit.
        if x - 6 > bounds.width {
            NSGradient(starting: NSColor.black.withAlphaComponent(0), ending: NSColor.black)?
                .draw(in: NSRect(x: bounds.width - 22, y: 0, width: 22, height: bounds.height), angle: 0)
        }
    }
}
