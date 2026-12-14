import Cocoa

// ═══════════════════════════════════════════════════════════
//  BUD Workspace — la fenêtre plein écran
//
//  « Plein écran » (bouton de l'en-tête Flux, ou ⌘⌃F) referme
//  le notch et le popover, et ouvre une fenêtre dédiée qui passe
//  aussitôt en plein écran :
//
//    ┌ barre : profils · synchro auto · zoom ─────────────┐
//    │                                                    │
//    │   le canevas façon n8n                             │
//    │                                        BUD ◐       │
//    ├ tiroir : alertes et événements, filtres, actions ──┤
//
//  Le plein écran est réservé au canevas : la boîte mail reste
//  dans son onglet. Quitter le plein écran (bouton vert, ⌘⌃F,
//  Échap) referme la fenêtre.
//
//  BUD, application de la barre des menus, n'a ni Dock ni ⌘⇥
//  d'habitude ; le temps du Workspace, il en prend, pour que la
//  fenêtre plein écran se retrouve comme n'importe quelle autre.
// ═══════════════════════════════════════════════════════════

final class BudWorkspaceWindowController: NSWindowController, NSWindowDelegate {
    private(set) static var current: BudWorkspaceWindowController?

    /// Avant d'ouvrir : refermer le notch et le popover.
    static var onWillOpen: (() -> Void)?

    private let root = WorkspaceRootView()
    private var closing = false

    /// Ouvre le Workspace, ou le referme s'il est déjà ouvert (⌘⌃F).
    static func toggle() {
        if let c = current {
            c.leave()
            return
        }
        onWillOpen?()
        let c = BudWorkspaceWindowController()
        current = c
        c.present()
    }

    private init() {
        let screen = NSScreen.main ?? NSScreen.screens.first
        let frame = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1280, height: 800)
        let w = NSWindow(contentRect: frame,
                         styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                         backing: .buffered, defer: false)
        w.titlebarAppearsTransparent = true
        w.titleVisibility = .hidden
        w.title = "BUD Workspace"
        w.collectionBehavior = [.fullScreenPrimary]
        w.appearance = NSAppearance(named: .darkAqua)
        w.backgroundColor = NSColor(srgbRed: 0.027, green: 0.031, blue: 0.039, alpha: 1)
        w.isReleasedWhenClosed = false
        w.minSize = NSSize(width: 900, height: 600)
        super.init(window: w)
        w.delegate = self
        root.frame = NSRect(origin: .zero, size: frame.size)
        root.autoresizingMask = [.width, .height]
        root.onLeave = { [weak self] in self?.leave() }
        w.contentView = root
    }
    required init?(coder: NSCoder) { fatalError() }

    private func present() {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
        root.showCanvas()
        // Le temps que la fenêtre soit à l'écran, puis plein écran.
        DispatchQueue.main.async { [weak self] in
            guard let w = self?.window, !w.styleMask.contains(.fullScreen) else { return }
            w.toggleFullScreen(nil)
        }
    }

    /// Sortir : quitter le plein écran d'abord (la fenêtre se fermera à la
    /// fin de l'animation), sinon fermer directement.
    func leave() {
        guard let w = window else { return }
        if w.styleMask.contains(.fullScreen) {
            w.toggleFullScreen(nil)
        } else {
            w.close()
        }
    }

    // ═════════ NSWindowDelegate ═════════

    func windowWillExitFullScreen(_ n: Notification) {
        closing = true
    }

    func windowDidExitFullScreen(_ n: Notification) {
        guard closing else { return }
        window?.close()
    }

    func windowWillClose(_ n: Notification) {
        root.tearDown()
        Self.current = nil
        // Plus de fenêtre : BUD redevient une application de la barre des
        // menus, sans icône dans le Dock.
        DispatchQueue.main.async { NSApp.setActivationPolicy(.accessory) }
    }

    func window(_ window: NSWindow, willUseFullScreenPresentationOptions o: NSApplication.PresentationOptions)
        -> NSApplication.PresentationOptions {
        [.fullScreen, .autoHideMenuBar, .autoHideToolbar]
    }
}

// ─────────────────────────────────────────────────────────
//  Le contenu
// ─────────────────────────────────────────────────────────

final class WorkspaceRootView: NSView {
    var onLeave: (() -> Void)?

    private let ws = BudWorkspace.shared
    private let bar = NSView()
    private let content = NSView()
    private let canvas = WorkspaceCanvasView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
    private let drawer = WorkspaceDrawer(frame: .zero)
    private let avatar = BudAvatarView(frame: NSRect(x: 0, y: 0, width: 150, height: 150))
    private let hint = NSTextField(labelWithString: "")

    private var profileSeg: SegmentedBar!
    private var syncLabel: NSTextField!
    private var zoomButton: GlassButton!
    private var flowOnly: [NSView] = []
    private var token: UUID?
    private var observers: [NSObjectProtocol] = []
    private var clock: Timer?


    private static let barH: CGFloat = 60

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = NSColor(srgbRed: 0.027, green: 0.031, blue: 0.039, alpha: 1).cgColor
        addSubview(content)
        content.addSubview(canvas)
        addSubview(bar)
        addSubview(drawer)
        addSubview(avatar)
        hint.font = NSFont.systemFont(ofSize: 12.5, weight: .semibold)
        hint.textColor = .white
        hint.alignment = .center
        hint.wantsLayer = true
        hint.layer?.cornerRadius = 12
        hint.layer?.backgroundColor = NSColor(white: 0.12, alpha: 0.92).cgColor
        hint.alphaValue = 0
        addSubview(hint)
        buildBar()
        canvas.onHint = { [weak self] t in self?.flash(t) }
        canvas.onZoom = { [weak self] z in self?.zoomButton?.title = "\(Int((z * 100).rounded())) %" }
        canvas.onSelectNode = { [weak self] id in self?.drawer.filter = id }
        drawer.onToggle = { [weak self] in self?.needsLayout = true }
        avatar.onClick = { [weak self] in
            // Un clic sur BUD : il dit où en est le flux.
            guard let s = self else { return }
            let running = s.ws.nodes.filter { s.ws.status($0) == .running }.map { s.ws.name($0) }
            let alerts = s.ws.nodes.filter { s.ws.status($0) == .alert }.map { s.ws.name($0) }
            if !alerts.isEmpty { s.flash("À regarder : " + alerts.joined(separator: ", ") + ".") }
            else if !running.isEmpty { s.flash("Au travail : " + running.joined(separator: ", ") + ".") }
            else { s.flash("Tout est calme. \(s.ws.nodes.filter { s.ws.isEnabled($0) }.count) carte(s) active(s).") }
        }
        token = ws.observe { [weak self] in self?.refresh() }
        observers.append(NotificationCenter.default.addObserver(forName: .budMailSynced, object: nil, queue: .main) { [weak self] _ in
            self?.refresh()
        })
        observers.append(NotificationCenter.default.addObserver(forName: .budMailIdleChanged, object: nil, queue: .main) { [weak self] _ in
            self?.refresh()
        })
        // L'heure relative (« il y a 2 min ») se met à jour d'elle-même.
        let t = Timer(timeInterval: 20, repeats: true) { [weak self] _ in self?.refresh() }
        RunLoop.main.add(t, forMode: .common)
        clock = t
        refresh()
    }
    required init?(coder: NSCoder) { fatalError() }

    func tearDown() {
        if let t = token { ws.remove(t) }
        observers.forEach { NotificationCenter.default.removeObserver($0) }
        clock?.invalidate()
    }

    // Échap quitte le plein écran (et donc le Workspace).
    override func cancelOperation(_ sender: Any?) { onLeave?() }
    override var acceptsFirstResponder: Bool { true }

    override func keyDown(with e: NSEvent) {
        if e.keyCode == 53 { onLeave?(); return }
        super.keyDown(with: e)
    }

    // ═════════ La barre ═════════

    private func buildBar() {
        bar.wantsLayer = true
        bar.layer?.backgroundColor = NSColor(white: 1, alpha: 0.03).cgColor

        let title = mkLabel("BUD Workspace", NSRect(x: 0, y: 0, width: 160, height: 22), 16, .bold)
        title.textColor = .white
        title.identifier = NSUserInterfaceItemIdentifier("title")
        bar.addSubview(title)


        profileSeg = SegmentedBar(frame: NSRect(x: 0, y: 0, width: 360, height: 32),
                                  items: WorkspaceProfile.allCases.map { .init(title: $0.label, icon: $0.icon) },
                                  selected: -1)
        profileSeg.forceDark = true
        profileSeg.toolTip = "Profils : seules les cartes du profil restent actives ; les autres passent en veille et ne consomment rien."
        profileSeg.onSelect = { [weak self] i in
            guard let s = self else { return }
            let p = WorkspaceProfile.allCases[i]
            s.ws.apply(p)
            s.flash("Profil « \(p.label) » appliqué.")
        }
        bar.addSubview(profileSeg)

        syncLabel = mkLabel("", NSRect(x: 0, y: 0, width: 330, height: 18), 12, .semibold, alpha: 1, .right)
        syncLabel.lineBreakMode = .byTruncatingTail
        bar.addSubview(syncLabel)

        let syncBtn = icon("arrow.clockwise", "Synchroniser le courrier maintenant") { [weak self] in
            MailSync.shared.sync(force: true)
            self?.flash("Synchronisation du courrier…")
        }
        bar.addSubview(syncBtn)

        let zOut = icon("minus.magnifyingglass", "Zoom arrière (⌘−)") { [weak self] in self?.canvas.zoomOut() }
        let zIn = icon("plus.magnifyingglass", "Zoom avant (⌘+)") { [weak self] in self?.canvas.zoomIn() }
        let z100 = GlassButton(frame: NSRect(x: 0, y: 0, width: 70, height: 30), title: "100 %", icon: nil, compact: true)
        z100.forceDark = true
        z100.toolTip = "Taille réelle (⌘0)"
        z100.onClick = { [weak self] _ in self?.canvas.zoomActual() }
        zoomButton = z100
        let fit = icon("arrow.up.left.and.down.right.magnifyingglass", "Tout afficher") { [weak self] in self?.canvas.fit() }
        let reset = GlassButton(frame: NSRect(x: 0, y: 0, width: 200, height: 30),
                                title: "Réinitialiser la disposition", icon: "square.grid.3x3", compact: true)
        reset.forceDark = true
        reset.onClick = { [weak self] _ in
            self?.ws.resetLayout()
            self?.canvas.fit()
            self?.flash("Disposition d'origine rétablie.")
        }
        [zOut, z100, zIn, fit, reset].forEach { bar.addSubview($0) }
        flowOnly = [zOut, z100, zIn, fit, reset]

        let exit = GlassButton(frame: NSRect(x: 0, y: 0, width: 150, height: 30), title: "Quitter (Échap)",
                               icon: "arrow.down.right.and.arrow.up.left", compact: true)
        exit.forceDark = true
        exit.identifier = NSUserInterfaceItemIdentifier("exit")
        exit.onClick = { [weak self] _ in self?.onLeave?() }
        bar.addSubview(exit)
    }

    private func icon(_ symbol: String, _ tip: String, _ f: @escaping () -> Void) -> GlassButton {
        let b = GlassButton(frame: NSRect(x: 0, y: 0, width: 34, height: 30), title: "", icon: symbol, compact: true)
        b.forceDark = true
        b.toolTip = tip
        b.onClick = { _ in f() }
        return b
    }

    // ═════════ Mise en page ═════════

    override func layout() {
        super.layout()
        let b = bounds
        let barH = Self.barH
        // En plein écran, plus de boutons de fenêtre : la barre commence au bord.
        let fullscreen = window?.styleMask.contains(.fullScreen) ?? false
        bar.frame = NSRect(x: 0, y: b.height - barH, width: b.width, height: barH)
        var x: CGFloat = fullscreen ? 20 : 84
        let cy = barH / 2 - 2
        for v in bar.subviews where v.identifier?.rawValue == "title" {
            v.frame = NSRect(x: x, y: cy - 11, width: 150, height: 22)
            x += 158
        }
        profileSeg.frame = NSRect(x: x, y: cy - 16, width: 380, height: 32)

        var rx = b.width - 16
        for v in bar.subviews where v.identifier?.rawValue == "exit" {
            v.frame = NSRect(x: rx - 150, y: cy - 15, width: 150, height: 30)
            rx -= 158
        }
        let flowButtons = flowOnly.reversed()
        for v in flowButtons {
            v.frame = NSRect(x: rx - v.frame.width, y: cy - 15, width: v.frame.width, height: 30)
            rx -= v.frame.width + 6
        }
        rx -= 8
        for v in bar.subviews {
            guard let g = v as? GlassButton, g.toolTip == "Synchroniser le courrier maintenant" else { continue }
            g.frame = NSRect(x: rx - 34, y: cy - 15, width: 34, height: 30)
            rx -= 42
        }
        let syncW = max(120, min(360, rx - profileSeg.frame.maxX - 16))
        syncLabel.frame = NSRect(x: rx - syncW, y: cy - 9, width: syncW, height: 18)

        drawer.frame = NSRect(x: 0, y: 0, width: b.width, height: drawer.preferredHeight)
        content.frame = NSRect(x: 0, y: drawer.frame.maxY, width: b.width, height: b.height - barH - drawer.frame.maxY)
        canvas.frame = content.bounds
        avatar.frame = NSRect(x: b.width - 170, y: drawer.frame.maxY + 14, width: 150, height: 150)
        hint.frame = NSRect(x: b.midX - 260, y: drawer.frame.maxY + 24, width: 520, height: 34)
    }

    func showCanvas() {
        needsLayout = true
        window?.makeFirstResponder(canvas)
    }

    // ═════════ État ═════════

    private func refresh() {
        // Profil : surligné tant qu'il est celui appliqué.
        if let p = ws.currentProfile, let i = WorkspaceProfile.allCases.firstIndex(of: p) {
            profileSeg.selected = i
        } else {
            profileSeg.selected = -1
        }
        // « Synchro auto : Actif · Synchronisé à 14:05 »
        let on = ws.isEnabled(workspaceMailNode)
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        var parts: [String] = []
        var color = NSColor(white: 1, alpha: 0.55)
        if !on {
            parts.append("Synchro auto : en veille")
        } else if !MailRouter.gmailReady {
            parts.append("Synchro auto : aucun compte Gmail relié")
        } else {
            switch MailIdle.shared.state {
            case .listening:
                parts.append("● Synchro auto : Actif (direct)")
                color = NSColor(srgbRed: 0.30, green: 0.84, blue: 0.50, alpha: 1)
            case .connecting: parts.append("Synchro auto : connexion…")
            case .waitingNetwork:
                parts.append("Synchro auto : en attente du réseau")
                color = NSColor(srgbRed: 1, green: 0.7, blue: 0.22, alpha: 1)
            case .failed:
                parts.append("Synchro auto : relevé périodique")
                color = NSColor(srgbRed: 1, green: 0.7, blue: 0.22, alpha: 1)
            case .off: parts.append("Synchro auto : relevé périodique")
            }
        }
        if let d = MailSync.shared.lastSync { parts.append("Synchronisé à \(f.string(from: d))") }
        if let e = MailSync.shared.lastError, on { parts.append(e); color = NSColor(srgbRed: 1, green: 0.4, blue: 0.36, alpha: 1) }
        syncLabel.stringValue = parts.joined(separator: " · ")
        syncLabel.textColor = color
        syncLabel.toolTip = MailIdle.shared.isListening
            ? "Le serveur prévient BUD à l'instant où un message arrive (IMAP IDLE, renouvelé toutes les 24 min)."
            : "BUD relève la boîte toutes les 90 s en attendant que le direct reprenne."
        drawer.reload()
        canvas.needsDisplay = true
    }

    private var hintWork: DispatchWorkItem?

    func flash(_ text: String) {
        hint.stringValue = text
        hintWork?.cancel()
        NSAnimationContext.runAnimationGroup { c in
            c.duration = 0.18
            hint.animator().alphaValue = 1
        }
        let w = DispatchWorkItem { [weak self] in
            NSAnimationContext.runAnimationGroup { c in
                c.duration = 0.4
                self?.hint.animator().alphaValue = 0
            }
        }
        hintWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.8, execute: w)
    }
}

// ─────────────────────────────────────────────────────────
//  Le tiroir : alertes et événements
// ─────────────────────────────────────────────────────────

final class WorkspaceDrawer: NSView {
    var onToggle: (() -> Void)?
    /// Filtre posé par la sélection d'une carte (nil : tout).
    var filter: String? { didSet { reload() } }
    /// Les cartes que montre le mode courant (nil : toutes).
    var scope: [String]? { didSet { reload() } }

    private(set) var open = true
    var preferredHeight: CGFloat { open ? 250 : 40 }

    private let header = NSView()
    private let title = NSTextField(labelWithString: "")
    private let chevron = NSImageView()
    private var chips: [GlassButton] = []
    private let scroll = NSScrollView()
    private let list = FlippedView()
    private let ws = BudWorkspace.shared
    /// Santé du Mac sélectionnée : la courbe et les 3 apps en tête, à gauche.
    private let health = MacHealthPanelView(frame: NSRect(x: 0, y: 0, width: 470, height: 198))
    private var showsHealth: Bool { open && filter == machealthNode }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = NSColor(srgbRed: 0.05, green: 0.055, blue: 0.065, alpha: 0.98).cgColor
        let top = NSView()
        top.wantsLayer = true
        top.layer?.backgroundColor = NSColor(white: 1, alpha: 0.07).cgColor
        top.identifier = NSUserInterfaceItemIdentifier("rule")
        addSubview(top)
        addSubview(header)
        title.font = NSFont.systemFont(ofSize: 13, weight: .bold)
        title.textColor = .white
        header.addSubview(title)
        chevron.contentTintColor = NSColor(white: 1, alpha: 0.6)
        header.addSubview(chevron)
        let click = NSClickGestureRecognizer(target: self, action: #selector(toggle))
        header.addGestureRecognizer(click)
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.documentView = list
        addSubview(scroll)
        health.isHidden = true
        addSubview(health)
    }
    required init?(coder: NSCoder) { fatalError() }

    @objc private func toggle() {
        open.toggle()
        onToggle?()
        reload()
    }

    override func layout() {
        super.layout()
        let b = bounds
        for v in subviews where v.identifier?.rawValue == "rule" { v.frame = NSRect(x: 0, y: b.height - 1, width: b.width, height: 1) }
        header.frame = NSRect(x: 0, y: b.height - 40, width: b.width, height: 40)
        chevron.frame = NSRect(x: 18, y: 12, width: 16, height: 16)
        title.frame = NSRect(x: 42, y: 11, width: 320, height: 18)
        var x: CGFloat = 370
        for c in chips {
            c.frame = NSRect(x: x, y: 6, width: c.idealWidth(), height: 28)
            x += c.frame.width + 6
        }
        scroll.isHidden = !open
        let side: CGFloat = showsHealth ? min(480, b.width * 0.42) : 0
        if showsHealth && health.superview == nil { addSubview(health) }
        health.isHidden = !showsHealth
        health.frame = NSRect(x: 14, y: 8, width: max(0, side - 14), height: max(0, b.height - 52))
        scroll.frame = NSRect(x: 12 + side, y: 8, width: b.width - 24 - side, height: max(0, b.height - 52))
        layoutRows()
    }

    private var visibleNodes: [String] { scope ?? ws.nodes }

    private var shown: [WorkspaceEvent] {
        ws.events.filter { e in
            let inScope = scope == nil || scope!.contains(e.node) || e.node == "workspace"
            let matches = filter == nil || e.node == filter
            return inScope && matches
        }
    }

    func reload() {
        let events = shown
        let alerts = events.filter { $0.level != .info }.count
        title.stringValue = "Détails des alertes / Événements · \(events.count)" + (alerts > 0 ? " · \(alerts) à traiter" : "")
        chevron.image = NSImage(systemSymbolName: open ? "chevron.down" : "chevron.up", accessibilityDescription: nil)

        // Les filtres : Tous, puis une puce par carte.
        chips.forEach { $0.removeFromSuperview() }
        chips = []
        let all = GlassButton(frame: .zero, title: "Tous", icon: nil, prominent: filter == nil, compact: true)
        all.forceDark = true
        all.onClick = { [weak self] _ in self?.filter = nil }
        chips.append(all)
        for id in visibleNodes {
            let c = GlassButton(frame: .zero, title: ws.name(id), icon: ws.icon(id), prominent: filter == id, compact: true)
            c.forceDark = true
            c.onClick = { [weak self] _ in self?.filter = (self?.filter == id) ? nil : id }
            chips.append(c)
        }
        chips.forEach { header.addSubview($0) }
        buildRows(events)
        needsLayout = true
    }

    private var rows: [NSView] = []

    private func buildRows(_ events: [WorkspaceEvent]) {
        rows.forEach { $0.removeFromSuperview() }
        rows = []
        guard open else { return }
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        if events.isEmpty {
            let empty = mkLabel("Rien pour l'instant : les messages qui arrivent, les résultats des agents et les changements de profil s'afficheront ici.",
                                NSRect(x: 8, y: 0, width: 900, height: 18), 12, .regular, alpha: 0.5)
            list.addSubview(empty)
            rows.append(empty)
            return
        }
        for e in events.prefix(120) {
            let row = NSView()
            let c: NSColor
            switch e.level {
            case .alert: c = NSColor(srgbRed: 1, green: 0.33, blue: 0.30, alpha: 1)
            case .action: c = NSColor(srgbRed: 1, green: 0.70, blue: 0.22, alpha: 1)
            case .info: c = NSColor(white: 1, alpha: 0.35)
            }
            let dot = NSView(frame: NSRect(x: 6, y: 14, width: 8, height: 8))
            dot.wantsLayer = true
            dot.layer?.cornerRadius = 4
            dot.layer?.backgroundColor = c.cgColor
            row.addSubview(dot)
            let time = mkLabel(f.string(from: e.date), NSRect(x: 22, y: 10, width: 44, height: 16), 11.5, .semibold, alpha: 0.5, .left, mono: true)
            row.addSubview(time)
            let who = mkLabel(e.node == "workspace" ? "Workspace" : ws.name(e.node), NSRect(x: 70, y: 10, width: 130, height: 16),
                              11.5, .bold, alpha: 0.7)
            who.lineBreakMode = .byTruncatingTail
            row.addSubview(who)
            let t = mkLabel(e.title, NSRect(x: 206, y: 10, width: 420, height: 16), 12.5, .semibold)
            t.textColor = .white
            t.lineBreakMode = .byTruncatingTail
            row.addSubview(t)
            let d = mkLabel(e.detail, NSRect(x: 632, y: 10, width: 400, height: 16), 11.5, .regular, alpha: 0.5)
            d.lineBreakMode = .byTruncatingTail
            d.identifier = NSUserInterfaceItemIdentifier("detail")
            row.addSubview(d)
            for a in e.actions {
                let label: String, icon: String
                switch a {
                case .openMail: label = "Ouvrir le mail"; icon = "envelope.open"
                case .quarantine: label = "Indésirables"; icon = "xmark.bin"
                case .openFolder: label = "Ouvrir le dossier"; icon = "folder"
                case .review: label = "Valider…"; icon = "hand.raised.fill"
                case .showApp: label = "Afficher l'app"; icon = "macwindow"
                case .quitApp: label = "Quitter"; icon = "xmark.circle"
                case .forceQuitApp: label = "Forcer à quitter…"; icon = "exclamationmark.octagon"
                case .muteApp: label = "Ignorer 1 h"; icon = "bell.slash"
                case .allowApp: label = "Toujours autoriser"; icon = "checkmark.shield"
                case .copyCrashReport: label = "Copier le rapport"; icon = "doc.on.clipboard"
                }
                let b = GlassButton(frame: NSRect(x: 0, y: 4, width: 100, height: 26), title: label, icon: icon, compact: true)
                b.forceDark = true
                b.frame.size.width = b.idealWidth()
                b.identifier = NSUserInterfaceItemIdentifier("action")
                b.onClick = { [weak self] _ in self?.ws.perform(a, from: self?.window) }
                row.addSubview(b)
            }
            list.addSubview(row)
            rows.append(row)
        }
    }

    private func layoutRows() {
        let w = scroll.contentSize.width
        let rowH: CGFloat = 34
        list.frame = NSRect(x: 0, y: 0, width: w, height: max(scroll.contentSize.height, CGFloat(rows.count) * rowH))
        for (i, r) in rows.enumerated() {
            r.frame = NSRect(x: 0, y: CGFloat(i) * rowH, width: w, height: rowH)
            // Les boutons d'action, alignés à droite.
            var x = w - 8
            for b in r.subviews.reversed() where b.identifier?.rawValue == "action" {
                x -= b.frame.width
                b.frame.origin = NSPoint(x: x, y: 4)
                x -= 6
            }
            for d in r.subviews where d.identifier?.rawValue == "detail" {
                d.frame.size.width = max(80, x - d.frame.minX - 8)
            }
        }
    }
}
