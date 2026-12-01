import Cocoa

// ═══════════════════════════════════════════════════════════
//  La pilule flottante libre
//
//  Un second mode d'affichage, en complément du notch : BUD
//  devient une pilule de verre que l'on pose où l'on veut sur
//  le bureau.
//
//   rétractée (340 × 46)  [BUD●] Rechercher ou discuter…  [🎤][⌄]
//   déployée  (380 × 440) la même barre + la conversation
//
//  • Elle se déploie vers le bas si elle est dans la moitié
//    haute de l'écran, vers le haut sinon (près du Dock) :
//    jamais hors de l'écran.
//  • Glissée n'importe où (par son fond), elle s'aimante aux
//    bords et aux coins à moins de 18 pt, et sa position est
//    retenue par écran.
//  • « Toujours au premier plan » (niveau flottant) ou
//    « Passer derrière les fenêtres agrandies » (niveau
//    normal) : menu contextuel, clic droit sur la barre.
//  • Le champ est le même chemin que le chat : Entrée ouvre
//    la conversation sur la réponse. Pendant la frappe, une
//    étiquette annonce ce que fera Entrée (« Météo »,
//    « Courrier », « IA ✦ »…).
//  • La conversation est celle du tableau de bord (un seul
//    fil, deux vues).
//
//  Léger : l'avatar ne s'anime (à 20 images/s) que pendant
//  que la pilule est à l'écran ; la surveillance des clics
//  extérieurs n'existe que pendant qu'elle est déployée.
// ═══════════════════════════════════════════════════════════

final class FloatingPillPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    override func performKeyEquivalent(with e: NSEvent) -> Bool {
        if super.performKeyEquivalent(with: e) { return true }
        return StandardEditing.perform(e, in: self)
    }
}

/// Les réglages de la pilule, dans UserDefaults (ce ne sont que des
/// préférences d'affichage).
enum PillPrefs {
    private static let d = UserDefaults.standard
    static var alwaysOnTop: Bool {
        get { d.object(forKey: "pill.onTop") as? Bool ?? true }
        set { d.set(newValue, forKey: "pill.onTop") }
    }
    static var autoCollapse: Bool {
        get { d.object(forKey: "pill.autoCollapse") as? Bool ?? true }
        set { d.set(newValue, forKey: "pill.autoCollapse") }
    }
    static func screenKey(_ s: NSScreen) -> String {
        let n = (s.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.intValue ?? 0
        return "pill.origin.\(n)"
    }
    static func origin(on s: NSScreen) -> NSPoint? {
        guard let a = d.array(forKey: screenKey(s)) as? [Double], a.count == 2 else { return nil }
        return NSPoint(x: a[0], y: a[1])
    }
    static func save(_ p: NSPoint, on s: NSScreen) { d.set([Double(p.x), Double(p.y)], forKey: screenKey(s)) }
}

final class FloatingPillController: NSObject, NSWindowDelegate {

    static let collapsedSize = NSSize(width: 340, height: 46)
    static let expandedSize = NSSize(width: 380, height: 440)
    static let barH: CGFloat = 46

    let panel: FloatingPillPanel
    private let glass = NSVisualEffectView()
    private let tint = NSView()
    private let bar = NSView()
    private let avatar: CompanionView
    private let indicator = NSView()
    let field = NSTextField()
    private let hint = NSTextField(labelWithString: "")
    let mic = MicButton(frame: NSRect(x: 0, y: 0, width: 30, height: 30))
    private var expandBtn: GlassButton!
    private var chatHost = NSView()
    private(set) var chat: ChatPanelView?

    private(set) var expanded = false
    /// Le sens de la dernière ouverture : vers le bas (barre en haut).
    private var opensDown = true
    private var animating = false
    private var clock: Timer?
    private var snapWork: DispatchWorkItem?
    private var outsideMonitors: [Any] = []
    private var noticeUntil = Date.distantPast

    /// Fournis par l'application.
    var actions: () -> ChatActions = { ChatActions() }
    var wire: (ChatPanelView) -> Void = { _ in }
    var onOpenDashboard: (() -> Void)?
    var onBackToNotch: (() -> Void)?

    override init() {
        avatar = CompanionView(frame: NSRect(x: 8, y: 8, width: 30, height: 30))
        panel = FloatingPillPanel(contentRect: NSRect(origin: .zero, size: Self.collapsedSize),
                                  styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        super.init()
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isMovableByWindowBackground = true
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.delegate = self
        applyLevel()
        build()
    }

    // ═════════════ Construction ═════════════

    private func build() {
        let root = NSView(frame: NSRect(origin: .zero, size: Self.collapsedSize))
        root.wantsLayer = true
        panel.contentView = root

        glass.frame = root.bounds
        glass.material = .hudWindow
        glass.blendingMode = .behindWindow
        glass.state = .active
        glass.wantsLayer = true
        glass.layer?.cornerRadius = Self.barH / 2
        glass.layer?.masksToBounds = true
        glass.layer?.borderWidth = 1
        root.addSubview(glass)

        tint.frame = glass.bounds
        tint.autoresizingMask = [.width, .height]
        tint.wantsLayer = true
        glass.addSubview(tint)

        chatHost.wantsLayer = true
        glass.addSubview(chatHost)

        bar.frame = NSRect(x: 0, y: 0, width: Self.collapsedSize.width, height: Self.barH)
        glass.addSubview(bar)

        avatar.onTap = { [weak self] in self?.toggle() }
        bar.addSubview(avatar)
        indicator.frame = NSRect(x: 30, y: 8, width: 9, height: 9)
        indicator.wantsLayer = true
        indicator.layer?.cornerRadius = 4.5
        indicator.layer?.borderWidth = 1.5
        indicator.isHidden = true
        bar.addSubview(indicator)

        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = NSFont.systemFont(ofSize: 13.5, weight: .medium)
        field.placeholderString = "Rechercher ou discuter avec BUD…"
        field.cell?.usesSingleLineMode = true
        field.cell?.lineBreakMode = .byTruncatingTail
        bar.addSubview(field)

        hint.font = NSFont.systemFont(ofSize: 10.5, weight: .semibold)
        hint.alignment = .center
        hint.wantsLayer = true
        hint.layer?.cornerRadius = 9
        hint.isHidden = true
        bar.addSubview(hint)

        bar.addSubview(mic)
        expandBtn = GlassButton(frame: NSRect(x: 0, y: 8, width: 30, height: 30), title: "", icon: "chevron.down", compact: true)
        expandBtn.toolTip = "Déployer la conversation"
        expandBtn.onClick = { [weak self] _ in self?.toggle() }
        bar.addSubview(expandBtn)

        bar.menu = contextMenu()
        layoutBar(width: Self.collapsedSize.width)
        applyTheme()
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil,
                                               queue: .main) { [weak self] _ in self?.keepOnScreen() }
    }

    private func layoutBar(width: CGFloat) {
        let H = Self.barH
        bar.frame.size.width = width
        expandBtn.frame = NSRect(x: width - 38, y: (H - 30) / 2, width: 30, height: 30)
        mic.frame = NSRect(x: expandBtn.frame.minX - 34, y: (H - 30) / 2, width: 30, height: 30)
        let hw = hint.isHidden ? 0 : min(110, textWidth(hint.stringValue, size: 10.5, weight: .semibold) + 18)
        hint.frame = NSRect(x: mic.frame.minX - 6 - hw, y: (H - 18) / 2, width: hw, height: 18)
        let fx: CGFloat = 46
        let fr = (hint.isHidden ? mic.frame.minX : hint.frame.minX) - 8
        let fh = ceil(field.font?.boundingRectForFont.height ?? 18)
        field.frame = NSRect(x: fx, y: (H - fh) / 2, width: max(60, fr - fx), height: fh)
    }

    func applyTheme() {
        panel.appearance = NSAppearance(named: TH.dark ? .darkAqua : .aqua)
        tint.layer?.backgroundColor = (TH.dark ? NSColor(calibratedWhite: 0.05, alpha: 0.55)
                                               : NSColor(calibratedWhite: 1, alpha: 0.45)).cgColor
        glass.layer?.borderColor = TH.fill(0.16).cgColor
        field.textColor = TH.text
        hint.textColor = TH.accent
        hint.layer?.backgroundColor = TH.accent.withAlphaComponent(0.16).cgColor
    }

    private func applyLevel() {
        panel.level = PillPrefs.alwaysOnTop ? .floating : .normal
    }

    // ═════════════ Afficher, cacher ═════════════

    func show() {
        let s = NSScreen.main ?? NSScreen.screens.first
        if let s = s {
            let vf = s.visibleFrame
            let o = PillPrefs.origin(on: s) ?? NSPoint(x: vf.midX - Self.collapsedSize.width / 2, y: vf.maxY - 80)
            panel.setFrame(clamp(NSRect(origin: o, size: Self.collapsedSize), in: vf), display: true)
        }
        expanded = false
        glass.frame = NSRect(origin: .zero, size: panel.frame.size)
        layoutBar(width: Self.collapsedSize.width)
        panel.orderFrontRegardless()
        startClock()
    }

    func hide() {
        if expanded { collapse(animated: false) }
        stopOutsideWatch()
        panel.orderOut(nil)
        clock?.invalidate(); clock = nil
    }

    var isVisible: Bool { panel.isVisible }

    /// Le champ prend le focus (raccourci « Chat », clic sur la pilule).
    func focusField() {
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(field)
    }

    // ═════════════ L'avatar, son indicateur ═════════════

    private func startClock() {
        guard clock == nil else { return }
        let t = Timer(timeInterval: 1.0 / 20, repeats: true) { [weak self] _ in
            guard let s = self, s.panel.isVisible, s.panel.occlusionState.contains(.visible) else { return }
            s.avatar.step(follow: false)
        }
        t.tolerance = 0.02
        RunLoop.main.add(t, forMode: .common)
        clock = t
    }

    /// L'humeur de BUD, aussi dans la pilule.
    func mood(_ m: BudMood, _ seconds: TimeInterval) {
        avatar.sprite.flash(m, for: seconds)
        avatar.needsDisplay = true
        switch m {
        case .listening: setIndicator(NSColor.systemRed)
        case .thinking:  setIndicator(NodeStatus.running.color)
        default:
            if Date() > noticeUntil { setIndicator(nil) }
        }
    }

    private func setIndicator(_ c: NSColor?) {
        indicator.isHidden = c == nil
        indicator.layer?.backgroundColor = c?.cgColor
        indicator.layer?.borderColor = (TH.dark ? NSColor.black : NSColor.white).withAlphaComponent(0.8).cgColor
    }

    /// Une notification de BUD : l'avatar réagit, le point passe à l'orange
    /// et le texte s'affiche quelques secondes à la place de l'invite.
    func notice(_ title: String, _ sub: String, hold: TimeInterval) {
        avatar.react()
        noticeUntil = Date().addingTimeInterval(hold)
        setIndicator(NodeStatus.warning.color)
        guard field.stringValue.isEmpty, panel.firstResponder !== field.currentEditor() else { return }
        field.placeholderString = sub.isEmpty ? title : "\(title) · \(sub)"
        DispatchQueue.main.asyncAfter(deadline: .now() + hold) { [weak self] in
            guard let s = self, Date() >= s.noticeUntil else { return }
            s.field.placeholderString = "Rechercher ou discuter avec BUD…"
            s.setIndicator(nil)
        }
    }

    // ═════════════ L'étiquette « ce que fera Entrée » ═════════════

    private func inputChanged(_ text: String) {
        let t = text.trimmingCharacters(in: .whitespaces)
        var label = ""
        if t.isEmpty {
            label = ""
        } else if t.hasPrefix("$") {
            label = "Terminal"
        } else if ChatPanelView.aiQuestion(t) != nil {
            label = BudAI.shared.settings.enabled ? "IA ✦" : "Discuter"
        } else if BudToolManager.shared.intent(for: t) != nil {
            label = "Outil"
        } else if let d = IntentRouter.shared.domain(of: t) {
            switch d {
            case .weather:  label = "Météo"
            case .focus:    label = "Focus"
            case .tasks:    label = "Tâches"
            case .mail:     label = "Courrier"
            case .settings: label = "Réglages"
            case .music:    label = "Musique"
            case .home:     label = "Maison"
            case .storage:  label = "Stockage"
            }
        } else if t.count > 2 {
            label = BudAI.shared.ready ? "Discuter · IA ✦" : "Discuter"
        }
        hint.stringValue = label.isEmpty ? "" : "↵ " + label
        hint.isHidden = label.isEmpty
        layoutBar(width: bar.frame.width)
    }

    // ═════════════ Déployer, rétracter ═════════════

    func toggle() { expanded ? collapse(animated: true) : expand() }

    private func ensureChat() {
        guard chat == nil else { return }
        let size = NSSize(width: Self.expandedSize.width, height: Self.expandedSize.height - Self.barH - 40)
        let c = ChatPanelView(frame: NSRect(origin: .zero, size: size), compactInput: field, mic: mic)
        c.actions = actions()
        wire(c)
        c.onSend = { [weak self] in if self?.expanded == false { self?.expand() } }
        c.onInputChange = { [weak self] t in self?.inputChanged(t) }
        chat = c

        // L'en-tête du tiroir : le nom, le tableau de bord, rétracter.
        let head = NSView(frame: NSRect(x: 0, y: size.height, width: size.width, height: 40))
        head.addSubview(mkLabel("BUD", NSRect(x: 16, y: 11, width: 60, height: 18), 13, .bold))
        let dash = GlassButton(frame: NSRect(x: size.width - 16 - 30 - 8 - 30, y: 6, width: 30, height: 28),
                               title: "", icon: "square.grid.2x2", compact: true)
        dash.toolTip = "Ouvrir le tableau de bord"
        dash.onClick = { [weak self] _ in self?.onOpenDashboard?() }
        head.addSubview(dash)
        let shrink = GlassButton(frame: NSRect(x: size.width - 16 - 30, y: 6, width: 30, height: 28),
                                 title: "", icon: "capsule", compact: true)
        shrink.toolTip = "Rétracter en pilule"
        shrink.onClick = { [weak self] _ in self?.collapse(animated: true) }
        head.addSubview(shrink)

        chatHost.frame = NSRect(origin: .zero, size: NSSize(width: size.width, height: size.height + 40))
        chatHost.addSubview(c)
        chatHost.addSubview(head)
    }

    func expand() {
        guard !expanded, !animating, let screen = panel.screen ?? NSScreen.main else { return }
        ensureChat()
        chat?.claimVoice()
        let vf = screen.visibleFrame
        let cur = panel.frame
        opensDown = cur.midY > vf.midY
        let E = Self.expandedSize, B = Self.barH
        var target = NSRect(x: cur.minX - (E.width - cur.width) / 2, y: opensDown ? cur.maxY - E.height : cur.minY,
                            width: E.width, height: E.height)
        target = clamp(target, in: vf)

        // La fenêtre prend tout de suite sa taille finale (transparente) ; c'est
        // le verre qui s'anime à l'intérieur, la barre restant à sa place.
        let barInWindow = NSRect(x: cur.minX - target.minX, y: cur.minY - target.minY, width: cur.width, height: B)
        animating = true
        expanded = true
        panel.setFrame(target, display: false)
        glass.frame = barInWindow
        bar.frame = NSRect(x: 0, y: 0, width: cur.width, height: B)
        bar.autoresizingMask = opensDown ? [.width, .minYMargin] : [.width, .maxYMargin]
        // L'hôte du chat est collé à la barre, du côté où l'on s'ouvre : le
        // verre qui grandit le découvre.
        let hostH = chatHost.frame.height
        chatHost.frame.origin = NSPoint(x: 0, y: opensDown ? -hostH : B)
        chatHost.autoresizingMask = opensDown ? [.minYMargin] : [.maxYMargin]
        expandBtn.iconName = opensDown ? "chevron.up" : "chevron.down"
        expandBtn.toolTip = "Rétracter"

        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.25
            ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.32, 0.9, 0.3, 1.0)
            glass.animator().frame = NSRect(origin: .zero, size: E)
            glass.layer?.cornerRadius = 20
        }, completionHandler: { [weak self] in
            guard let s = self else { return }
            s.animating = false
            // Positions finales, sans dépendre des marges.
            s.bar.frame = NSRect(x: 0, y: s.opensDown ? E.height - B : 0, width: E.width, height: B)
            s.chatHost.frame.origin = NSPoint(x: 0, y: s.opensDown ? 0 : B)
            s.layoutBar(width: E.width)
            s.chat?.rebuild()
            s.startOutsideWatch()
        })
        layoutBar(width: cur.width)
    }

    func collapse(animated: Bool) {
        guard expanded, !animating else { return }
        stopOutsideWatch()
        let full = panel.frame
        let C = Self.collapsedSize, B = Self.barH
        // La barre reste où elle est : en haut si on s'était ouvert vers le bas.
        let barY = opensDown ? full.maxY - B : full.minY
        let target = NSRect(x: full.midX - C.width / 2, y: barY, width: C.width, height: B)
        let finish = { [weak self] in
            guard let s = self else { return }
            s.animating = false
            s.expanded = false
            s.panel.setFrame(target, display: true)
            s.glass.frame = NSRect(origin: .zero, size: C)
            s.glass.layer?.cornerRadius = B / 2
            s.bar.autoresizingMask = []
            s.bar.frame = NSRect(x: 0, y: 0, width: C.width, height: B)
            s.layoutBar(width: C.width)
            s.expandBtn.iconName = (target.midY > (s.panel.screen?.visibleFrame.midY ?? 0)) ? "chevron.down" : "chevron.up"
            s.expandBtn.toolTip = "Déployer la conversation"
            s.savePosition()
        }
        guard animated else { return finish() }
        animating = true
        let inWindow = NSRect(x: target.minX - full.minX, y: target.minY - full.minY, width: C.width, height: B)
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.22
            ctx.timingFunction = CAMediaTimingFunction(name: .easeIn)
            glass.animator().frame = inWindow
        }, completionHandler: finish)
    }

    // ═════════════ Clics extérieurs ═════════════

    private func startOutsideWatch() {
        guard PillPrefs.autoCollapse, outsideMonitors.isEmpty else { return }
        if let g = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown], handler: { [weak self] _ in
            self?.collapse(animated: true)
        }) { outsideMonitors.append(g) }
        if let l = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown], handler: { [weak self] e in
            // Un clic dans une autre fenêtre de BUD (tableau de bord…).
            if let s = self, e.window !== s.panel, e.window?.className.contains("Popover") != true {
                s.collapse(animated: true)
            }
            return e
        }) { outsideMonitors.append(l) }
    }

    private func stopOutsideWatch() {
        outsideMonitors.forEach { NSEvent.removeMonitor($0) }
        outsideMonitors.removeAll()
    }

    // ═════════════ Déplacement, aimant, mémoire ═════════════

    func windowDidMove(_ notification: Notification) {
        guard !animating else { return }
        // On attend la fin du glisser pour aimanter et retenir.
        snapWork?.cancel()
        let w = DispatchWorkItem { [weak self] in
            guard NSEvent.pressedMouseButtons & 1 == 0 else {
                self?.windowDidMove(notification); return
            }
            self?.snap()
        }
        snapWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2, execute: w)
    }

    private func snap() {
        guard let s = panel.screen, !animating else { return }
        let vf = s.visibleFrame, f = panel.frame
        let m: CGFloat = 18, inset: CGFloat = 8
        var o = f.origin
        if abs(f.minX - vf.minX) < m + inset { o.x = vf.minX + inset }
        if abs(vf.maxX - f.maxX) < m + inset { o.x = vf.maxX - inset - f.width }
        if abs(f.minY - vf.minY) < m + inset { o.y = vf.minY + inset }
        if abs(vf.maxY - f.maxY) < m + inset { o.y = vf.maxY - inset - f.height }
        // Jamais à moitié hors de l'écran.
        let target = clamp(NSRect(origin: o, size: f.size), in: vf)
        if target.origin != f.origin {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.15
                panel.animator().setFrame(target, display: true)
            }
        }
        if !expanded {
            expandBtn.iconName = target.midY > vf.midY ? "chevron.down" : "chevron.up"
        }
        savePosition(target)
    }

    private func savePosition(_ f: NSRect? = nil) {
        guard let s = panel.screen else { return }
        var r = f ?? panel.frame
        if expanded {
            // On retient l'emplacement de la barre, pas celui du tiroir.
            r = NSRect(x: r.midX - Self.collapsedSize.width / 2, y: opensDown ? r.maxY - Self.barH : r.minY,
                       width: Self.collapsedSize.width, height: Self.barH)
        }
        PillPrefs.save(r.origin, on: s)
    }

    private func clamp(_ r: NSRect, in vf: NSRect) -> NSRect {
        var r = r
        r.origin.x = min(max(r.minX, vf.minX), vf.maxX - r.width)
        r.origin.y = min(max(r.minY, vf.minY), vf.maxY - r.height)
        return r
    }

    private func keepOnScreen() {
        guard let s = panel.screen ?? NSScreen.main else { return }
        panel.setFrame(clamp(panel.frame, in: s.visibleFrame), display: true)
    }

    // ═════════════ Menu contextuel ═════════════

    private func contextMenu() -> NSMenu {
        let m = NSMenu()
        m.delegate = self
        return m
    }

    fileprivate func fillMenu(_ menu: NSMenu) {
        menu.removeAllItems()
        func add(_ title: String, _ icon: String, on: Bool? = nil, _ f: @escaping () -> Void) {
            let t = MenuTarget(f)
            let i = NSMenuItem(title: title, action: #selector(MenuTarget.fire(_:)), keyEquivalent: "")
            i.target = t; i.representedObject = t
            i.image = NSImage(systemSymbolName: icon, accessibilityDescription: nil)
            if let o = on { i.state = o ? .on : .off }
            menu.addItem(i)
        }
        add(expanded ? "Rétracter" : "Déployer la conversation", expanded ? "capsule" : "text.bubble") { [weak self] in
            self?.toggle()
        }
        menu.addItem(.separator())
        add("Toujours au premier plan", "pin.fill", on: PillPrefs.alwaysOnTop) { [weak self] in
            PillPrefs.alwaysOnTop = true; self?.applyLevel()
        }
        add("Passer derrière les fenêtres agrandies", "rectangle.stack", on: !PillPrefs.alwaysOnTop) { [weak self] in
            PillPrefs.alwaysOnTop = false; self?.applyLevel()
        }
        menu.addItem(.separator())
        add("Rétracter quand on clique en dehors", "cursorarrow.click", on: PillPrefs.autoCollapse) { [weak self] in
            PillPrefs.autoCollapse.toggle()
            if !PillPrefs.autoCollapse { self?.stopOutsideWatch() } else if self?.expanded == true { self?.startOutsideWatch() }
        }
        add("Recentrer en haut de l'écran", "arrow.up.to.line") { [weak self] in
            guard let s = self, let sc = s.panel.screen ?? NSScreen.main else { return }
            if s.expanded { s.collapse(animated: false) }
            let vf = sc.visibleFrame
            s.panel.setFrame(NSRect(x: vf.midX - Self.collapsedSize.width / 2, y: vf.maxY - 80,
                                    width: Self.collapsedSize.width, height: Self.barH), display: true)
            s.savePosition()
        }
        menu.addItem(.separator())
        add("Ouvrir le tableau de bord", "square.grid.2x2") { [weak self] in self?.onOpenDashboard?() }
        add("Revenir au notch", "rectangle.topthird.inset.filled") { [weak self] in self?.onBackToNotch?() }
    }
}

extension FloatingPillController: NSMenuDelegate {
    func menuNeedsUpdate(_ menu: NSMenu) { fillMenu(menu) }
}
