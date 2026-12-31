import Cocoa
import QuartzCore

enum FocusPhase { case idle, focus, rest }

final class BudDelegate: NSObject, NSApplicationDelegate, NSTextViewDelegate, NSMenuDelegate {

    private var panel: NotchPanel!
    private var host: DropHost!
    private var backdrop: Backdrop!
    private var chrome: NotchChrome!
    /// Les onglets de l'aperçu : Aperçu, Agents, Chat.
    private var notchHub: NotchHub!
    private var hubPage: NotchHub.Page = .overview
    /// Les oreilles concaves de l'île, de chaque côté.
    private let ear: CGFloat = 10
    private var runningIDs: [String] = []
    private var content: NSView!
    private var approvalBar: NSView!
    private var approveBtn: GlassButton!
    private var rejectBtn: GlassButton!
    private var detailBtn: GlassButton!
    private var notchState: NotchState = .collapsed

    private let sizeCollapsed = NSSize(width: 214, height: 36)
    /// L'aperçu a trois pages, chacune à sa taille (comme les vues de Coucou).
    private var sizeGlance: NSSize {
        switch hubPage {
        case .overview: return NSSize(width: 600, height: 160 + NotchHub.headerH)
        case .agents:   return NSSize(width: 600, height: 236)
        case .chat:     return NSSize(width: 600, height: 330)
        }
    }
    private let sizeApproval  = NSSize(width: 600, height: 210)
    private let sizeOpen      = NSSize(width: 880, height: 610)
    private let sidebarW: CGFloat = 196

    // Barre latérale
    private var avatar: CompanionView!
    private var sidebarItems: [SidebarItem] = []
    private var navIndicator: NSView!
    private var panelFrame: NSRect = .zero
    private var statusPill: NSTextField!
    private var panels: [NSView] = []

    private struct NavEntry {
        let icon: String; let title: String
        /// L'onglet (son panneau) : l'ordre d'affichage ne le change pas.
        let tab: Int
        /// Gardée pour l'ordre des onglets, mais absente de la barre : l'ancien
        /// onglet Notes vit désormais dans « Tâches & notes ».
        var hidden = false
    }
    /// La barre latérale, rangée comme celle de Coucou : peu de sections,
    /// chacune de trois ou quatre onglets qui vont ensemble. Réglages n'y
    /// est pas : il est épinglé en bas, toujours visible.
    private lazy var nav: [(String, [NavEntry])] = [
        ("Assistant",     [NavEntry(icon: "face.smiling", title: "Compagnon", tab: tabCompanion),
                           NavEntry(icon: "bubble.left.and.bubble.right.fill", title: "Chat", tab: tabChat),
                           NavEntry(icon: "bell.badge.fill", title: "Agents", tab: tabAgents),
                           NavEntry(icon: "point.3.connected.trianglepath.dotted", title: "Flux", tab: tabFlow)]),
        ("Communication", [NavEntry(icon: "envelope.fill", title: "Courrier", tab: tabMail),
                           NavEntry(icon: "iphone", title: "Téléphone", tab: tabPhone)]),
        ("Organisation",  [NavEntry(icon: "checklist", title: "Tâches & notes", tab: tabReminders),
                           NavEntry(icon: "timer", title: "Focus", tab: tabFocus),
                           NavEntry(icon: "note.text", title: "Notes", tab: tabNotes, hidden: true)]),
        ("Maison",        [NavEntry(icon: "house.fill", title: "Maison", tab: tabHome),
                           NavEntry(icon: "cloud.sun.fill", title: "Météo", tab: tabWeather),
                           NavEntry(icon: "music.note", title: "Musique", tab: tabMusic)]),
        // Les onglets d'usage moins fréquent, rangés sous Réglages : la
        // section se replie, et s'ouvre seule si on y choisit un onglet.
        ("Réglages",      [NavEntry(icon: "slider.horizontal.3", title: "Général", tab: tabSettings),
                           NavEntry(icon: "internaldrive.fill", title: "Stockage", tab: tabStorage),
                           NavEntry(icon: "sparkles", title: "Nettoyage", tab: tabClean),
                           NavEntry(icon: "tray.full.fill", title: "Rangement", tab: tabSorting),
                           NavEntry(icon: "text.badge.plus", title: "Snippets", tab: tabSnippets),
                           NavEntry(icon: "doc.on.clipboard", title: "Presse-papiers", tab: tabClipboard)])
    ]
    /// La section repliable (la dernière) et son état.
    private let foldSection = "Réglages"
    private var foldOpen = false
    private var navDoc: NSView!
    private var navHeads: [(String, NSView)] = []
    private var navRows: [(String, NavEntry, SidebarItem)] = []
    private let tabCompanion = 0, tabChat = 1, tabAgents = 2, tabFlow = 3, tabMail = 4,
                tabPhone = 5, tabReminders = 6, tabMusic = 7, tabWeather = 8,
                tabHome = 9, tabStorage = 10, tabClean = 11, tabFocus = 12,
                tabNotes = 13, tabSnippets = 14, tabClipboard = 15, tabSorting = 16,
                tabSettings = 17

    // Modules
    private var storagePanel: StoragePanelView!
    private var agentsPanel: AgentsPanelView!
    private var snippetsPanel: SnippetsPanelView!
    private var cleanPanel: CleanupPanelView!
    private var chatPanel: ChatPanelView!
    private var mailPanel: MailPanelView!
    private var phonePanel: PhonePanelView!
    private var remindersPanel: RemindersPanelView!
    private var musicPanel: MusicPanelView!
    private var weatherPanel: WeatherPanelView!
    private var flowPanel: FlowPanelView!
    private var homePanel: HomeHubView!
    private var capture: CaptureWindow!

    // Panneaux maison
    private var companionHero: HeroHeader!, focusHero: HeroHeader!, notesHero: HeroHeader!
    private var clipHero: HeroHeader!, sortHero: HeroHeader!, settingsHero: HeroHeader!
    private var bubbleLabel: NSTextField!
    private var updateCard: UpdateCardView!
    private var navScroll: NSScrollView!
    /// Le bas de la navigation qui défile : au-dessus de Réglages et de la pastille d'état.
    private let navBottom: CGFloat = 58
    private var updateBanner: BudUpdateView!
    private var focusTime: NSTextField!, focusPhaseLabel: NSTextField!, focusStats: NSTextField!
    private var focusBar: ProgressBar!, focusBtn: GlassButton!
    fileprivate var notesView: NSTextView!
    private var notesCount: NSTextField!
    private var clipButtons: [GlassButton] = []
    private var clipHistory: [String] = []
    private var lastClipChange = NSPasteboard.general.changeCount
    /// Le compte à rebours demandé depuis le chat. Un seul à la fois :
    /// en demander un second remplace le premier, et BUD le dit.
    private var countdown: Timer?
    private var shortcutsWin: ShortcutsWindow?
    // Une seule zone de compte rendu pour tout l'onglet : deux étiquettes
    // de statut dans le même panneau, l'une sous les outils système et
    // l'autre sous la capture, se faisaient concurrence.
    private var sortPathLabel: NSTextField!, sortStatsLabel: NSTextField!
    private var sortLogLabels: [NSTextField] = []
    private var undoBtn: GlassButton!
    private var lastMoves: [SortMove] = []
    private var sortLog: [String] = []
    private var themeSeg: SegmentedBar!
    private var glassSeg: SegmentedBar!
    private var personalitySeg: SegmentedBar!
    private var skinSeg: SegmentedBar!
    private var swatches: [SwatchButton] = []
    private var toggleRows: [String: ToggleRow] = [:]
    private weak var voiceSettingsBtn: GlassButton?
    private var monthRow: ToggleRow!

    private var statusItem: NSStatusItem!
    /// BUD dans la barre des menus : l'icône vivante et son popover de profil.
    private var menuBar: MenuBarController?
    /// La pilule flottante libre, créée à la première utilisation.
    private var pill: FloatingPillController?
    private var menuItems: [String: NSMenuItem] = [:]

    fileprivate var state = BudStore.shared.load()
    private var animTimer: Timer?, tickTimer: Timer?
    private var currentTab = 0, ticks = 0
    private var nowPlayingTitle = ""
    private var musicPollInFlight = false
    fileprivate var phase: FocusPhase = .idle
    fileprivate var phaseEnd: Date?
    private var lastBreak = Date()
    private var lastCoucouHour = Calendar.current.component(.hour, from: Date())
    private var holdUntil = Date.distantPast
    private var dragging = false
    /// Les tuiles d'action, le temps d'un glisser.
    private let dropTargets = DropTargetsView(frame: .zero)
    /// Un clic hors de BUD, en attente : clic simple, ou début d'un glisser ?
    private var outsidePressToken = 0
    private var lowDiskAlerted = false
    fileprivate var pendingAgents = 0
    private var frontRequest: AgentRequest?
    private var firingReminder: Reminder?
    private var alarmBeats = 0
    private var lastUnread = -1
    private var hiddenByFullscreen = false

    private let agentURL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/LaunchAgents/local.lahbib.bud.assistant.plist")

    fileprivate var sortRootURL: URL {
        if !state.sortRoot.isEmpty { return URL(fileURLWithPath: state.sortRoot) }
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Documents/BUD Rangement")
    }

    // ═══════════ Lancement ═══════════

    func applicationDidFinishLaunching(_ n: Notification) {
        // Avant tout le reste : capter un plantage, raconter le précédent.
        BudCrashGuard.install()
        // Le menu Édition, invisible mais consulté : c'est lui qui donne
        // ⌘C ⌘V ⌘X ⌘A ⌘Z à tous les champs de texte de BUD.
        StandardEditing.installMainMenu()
        refreshTheme()
        // Le splash en premier, avant la construction des vues : c'est
        // précisément ce temps-là qu'il couvre. Il ne retient rien — la
        // construction continue derrière lui et il s'efface seul.
        SplashWindow.present(sound: state.soundEnabled)
        normalizeSessions()
        buildWindow()
        buildStatusItem()
        installMonitors()

        MailRouter.account = state.gmailAccount
        GmailAuth.shared.email = state.oauthEmail
        phonePanel.refresh()        // le compte est restauré après buildWindow()
        applyBudStyle()
        capture = CaptureWindow()
        capture.onSubmit = { [weak self] text, target in self?.handleCapture(text, target) }

        // Une seule file d'approbations : les fichiers des agents IA externes
        // y entrent, comme les demandes des agents du Flux et les
        // désinstallations. La section Agents, les badges et le notch la
        // suivent.
        AgentCenter.shared.onChange = { _, _ in ApprovalManager.shared.rebuild() }
        AgentCenter.shared.start()
        ApprovalManager.shared.observe { [weak self] list, fresh in self?.approvalsChanged(list, fresh) }
        ApprovalManager.shared.start()

        updateFocusUI()
        storagePanel.refresh(animated: true)
        agentsPanel.refresh()
        snippetsPanel.refresh()
        refreshClipboardUI()
        refreshSortUI()
        refreshSettingsUI()
        remindersPanel.refresh()
        refreshReminderBadge()
        selectTab(0)
        refreshChips()
        applyTheme()

        panel.orderFrontRegardless()

        // Musique parle d'elle-même : on l'écoute avant de commencer à
        // l'interroger. C'est la source qui ne demande aucune autorisation
        // et qui ne coûte aucun processus.
        MusicFeed.onChange = { [weak self] in self?.musicAnnounced() }
        MusicFeed.start()

        wireWakeWord()
        wireSpeech()
        wireAutomations()
        if state.pillMode {
            DispatchQueue.main.async { [weak self] in self?.setPillMode(true) }
        }

        animTimer = Timer(timeInterval: 1.0 / 30.0, repeats: true) { [weak self] _ in self?.animate() }
        RunLoop.main.add(animTimer!, forMode: .common)
        tickTimer = Timer(timeInterval: 1.0, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(tickTimer!, forMode: .common)

        NotificationCenter.default.addObserver(self, selector: #selector(screenChanged),
                                               name: NSApplication.didChangeScreenParametersNotification, object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(volumesChanged),
                                                          name: NSWorkspace.didMountNotification, object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(volumesChanged),
                                                          name: NSWorkspace.didUnmountNotification, object: nil)
        DistributedNotificationCenter.default.addObserver(
            self, selector: #selector(systemThemeChanged),
            name: NSNotification.Name("AppleInterfaceThemeChangedNotification"), object: nil)

        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
            let g = timeGreeting()
            self?.coucou(g.0, g.1, hold: 4.5)
        }
        if Date().timeIntervalSince1970 - state.lastUpdateCheck > 86400 {
            state.lastUpdateCheck = Date().timeIntervalSince1970
            BudStore.shared.save(state)
            DispatchQueue.main.asyncAfter(deadline: .now() + 6) { [weak self] in
                self?.updateCard.check(silent: true)
            }
        }
    }

    func applicationWillTerminate(_ n: Notification) {
        // Micro coupé net, même au milieu d'une écoute.
        MusicRecognitionService.shared.cancel()
        BudStore.shared.save(state)
        // Sortie voulue : pas de récit au prochain lancement, pas de relance.
        BudCrashGuard.markCleanExit()
    }

    // ═══════════ Thème ═══════════

    private func systemIsDark() -> Bool {
        NSApp.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
    }

    private func refreshTheme() {
        TH.dark = state.themeMode == 0 ? systemIsDark() : (state.themeMode == 2)
        TH.glass = state.glassLevel
        TH.accent = resolvedAccent(state.accentIndex, dark: TH.dark)
    }

    @objc private func systemThemeChanged() {
        guard state.themeMode == 0 else { return }
        applyTheme()
    }

    private func applyTheme() {
        refreshTheme()
        pill?.applyTheme()
        panel.appearance = NSAppearance(named: TH.dark ? .vibrantDark : .vibrantLight)
        backdrop.isHidden = (TH.glass == 0)
        backdrop.material = TH.glass == 2 ? .underWindowBackground : .hudWindow
        backdrop.radius = radiusFor(notchState)
        backdrop.needsLayout = true

        ThemeRegistry.shared.apply()

        notesView?.backgroundColor = TH.fill(0.06)
        notesView?.textColor = TH.text
        notesView?.insertionPointColor = TH.text

        content.subviews.forEach { $0.needsDisplay = true }
        panels.forEach { p in p.subviews.forEach { $0.needsDisplay = true } }
        sidebarItems.forEach { $0.needsDisplay = true }
        navIndicator?.layer?.backgroundColor = TH.accent.withAlphaComponent(0.16).cgColor
        navIndicator?.layer?.borderColor = TH.accent.withAlphaComponent(0.30).cgColor
        avatar?.needsDisplay = true
        chrome.needsDisplay = true
        storagePanel?.refresh()
        snippetsPanel?.refresh()
        agentsPanel?.refresh()
    }

    private func radiusFor(_ s: NotchState) -> CGFloat {
        switch s {
        case .collapsed: return 15
        case .open: return 30
        default: return 26
        }
    }

    // ═══════════ Fenêtre ═══════════

    // ═══════════ Le vrai notch ═══════════
    //
    // Comme Coucou : l'île replié prend la largeur et la hauteur réelles du
    // notch de l'écran, et ce qu'elle montre vit dans deux « ailes » de part
    // et d'autre de la caméra — BUD à gauche, l'heure, la musique ou les
    // alertes à droite. Avant, BUD et l'heure tombaient en partie sous la
    // caméra, invisibles. Sans notch : l'ancienne barre de 214 points.

    /// Largeur et hauteur du notch de l'écran de BUD (0 : pas de notch).
    private var notchGap: CGFloat = 0
    private var notchH: CGFloat = 0
    /// L'île s'écarte un peu quand la souris arrive : BUD sort la tête.
    private var peeking = false
    private let wing: CGFloat = 66
    private let peekExtra: CGFloat = 20

    /// L'écran de l'île : celui qui a un notch, sinon l'écran principal.
    private func islandScreen() -> NSScreen {
        if #available(macOS 12.0, *), let s = NSScreen.screens.first(where: { $0.safeAreaInsets.top > 0 }) { return s }
        return NSScreen.main ?? NSScreen.screens[0]
    }

    private func measureNotch() {
        let sc = islandScreen()
        if #available(macOS 12.0, *), sc.safeAreaInsets.top > 0,
           let l = sc.auxiliaryTopLeftArea, let r = sc.auxiliaryTopRightArea {
            notchGap = max(0, sc.frame.width - l.width - r.width)
            notchH = sc.safeAreaInsets.top
        } else {
            notchGap = 0
            notchH = 0
        }
        chrome?.notchGap = notchGap
        notchHub?.notchGap = notchGap
    }

    private var collapsedSize: NSSize {
        let extra = peeking ? 2 * peekExtra : 0
        if notchGap > 0 {
            return NSSize(width: notchGap + 2 * wing + extra, height: max(28, min(40, notchH)))
        }
        return NSSize(width: sizeCollapsed.width + extra, height: sizeCollapsed.height)
    }

    private func sizeFor(_ s: NotchState) -> NSSize {
        switch s {
        case .collapsed: return collapsedSize
        case .glance: return sizeGlance
        case .approval: return sizeApproval
        case .open: return sizeOpen
        }
    }

    private func frameFor(_ s: NotchState) -> NSRect {
        let sf = islandScreen().frame
        let size = sizeFor(s)
        let w = size.width + 2 * ear
        return NSRect(x: (sf.midX - w / 2).rounded(),
                      y: sf.maxY - size.height, width: w, height: size.height)
    }

    private func buildWindow() {
        measureNotch()
        // Écran branché, débranché, capot fermé, résolution : l'île se
        // remesure et se replace.
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                               object: nil, queue: .main) { [weak self] _ in
            guard let s = self, s.panel != nil else { return }
            s.measureNotch()
            s.panel.setFrame(s.frameFor(s.notchState), display: true)
            s.backdrop?.needsLayout = true
            s.chrome?.needsDisplay = true
        }
        panel = NotchPanel(contentRect: frameFor(.collapsed),
                           styleMask: [.borderless, .nonactivatingPanel],
                           backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        // Au-dessus de la barre des menus, comme Coucou : au niveau « barre
        // d'état », macOS dessine la barre des menus par-dessus l'île et
        // n'en laisse voir que le bas.
        // L'ordre compte : `isFloatingPanel = true` ramène le niveau à
        // « flottant », sous la barre des menus. Il vient donc d'abord, et
        // NotchPanel verrouille ensuite son niveau.
        panel.isFloatingPanel = true
        panel.level = NotchPanel.islandLevel
        panel.hidesOnDeactivate = false
        panel.isMovable = false
        // Sans .fullScreenAuxiliary, le notch ne s'invite pas dans l'espace
        // plein écran d'une autre application.
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]

        host = DropHost(frame: NSRect(origin: .zero, size: sizeCollapsed))
        host.autoresizingMask = [.width, .height]
        host.onEnter = { [weak self] urls in self?.dragEnter(urls) }
        host.onMove = { [weak self] p in self?.dragMove(p) }
        host.onExit = { [weak self] in self?.dragExit() }
        host.onDrop = { [weak self] urls, p in self?.handleDrop(urls, at: p) }
        dropTargets.isHidden = true
        dropTargets.autoresizingMask = [.width, .height]
        panel.contentView = host

        // À la taille réelle de la fenêtre (oreilles comprises) : créées plus
        // petites, les vues gardaient des marges fausses à chaque
        // redimensionnement — l'île décalée, le hub débordant hors du cadre.
        backdrop = Backdrop(frame: host.bounds)
        backdrop.autoresizingMask = [.width, .height]
        backdrop.blendingMode = .behindWindow
        backdrop.material = .hudWindow
        backdrop.state = .active
        backdrop.ear = ear
        host.addSubview(backdrop)

        chrome = NotchChrome(frame: host.bounds)
        chrome.autoresizingMask = [.width, .height]
        chrome.onHover = { [weak self] inside in self?.hover(inside) }
        chrome.onClick = { [weak self] in self?.notchClicked() }
        // Un clic sur BUD lui-même : l'action rapide principale, la
        // discussion dans le notch ; dans l'aperçu, bascule Aperçu ↔ Chat.
        chrome.onAvatarClick = { [weak self] in
            guard let s = self else { return }
            switch s.notchState {
            case .collapsed: s.openHub(.chat)
            case .glance: s.setHubPage(s.hubPage == .chat ? .overview : .chat)
            default: break
            }
        }
        chrome.onChipClick = { [weak self] i in self?.openChip(i) }
        chrome.onPlayer = { [weak self] a in self?.playerAction(a) }
        chrome.notchGap = notchGap
        chrome.ear = ear
        host.addSubview(chrome)

        notchHub = NotchHub(frame: host.bounds.insetBy(dx: ear, dy: 0))
        notchHub.autoresizingMask = [.width, .height]
        notchHub.isHidden = true
        notchHub.notchGap = notchGap
        notchHub.onPage = { [weak self] p in self?.setHubPage(p) }
        notchHub.onActivity = { [weak self] in self?.hubActivity() }
        notchHub.onExpand = { [weak self] p in
            guard let s = self else { return }
            s.openPanel()
            switch p {
            case .overview: break
            case .agents: s.selectTab(s.tabFlow)
            case .chat: s.selectTab(s.tabChat)
            }
        }
        notchHub.onSend = { [weak self] t in
            self?.hubActivity()
            self?.chatPanel.send(t)
        }
        notchHub.onEscape = { [weak self] in self?.setState(.collapsed) }
        notchHub.onRequest = { [weak self] r in
            guard let s = self else { return }
            s.setState(.collapsed, animated: false)
            s.showApproval(r)
        }
        notchHub.onReview = { [weak self] _ in
            guard let s = self else { return }
            s.openPanel()
            s.selectTab(s.tabAgents)
        }
        host.addSubview(notchHub)

        buildApprovalBar()
        host.addSubview(approvalBar)

        content = NSView(frame: NSRect(x: ear, y: 0, width: sizeOpen.width, height: sizeOpen.height))
        content.isHidden = true
        host.addSubview(content)
        buildContent()
    }

    /// Boutons réels de la carte d'approbation affichée dans le notch.
    private func buildApprovalBar() {
        let W = sizeApproval.width, H = sizeApproval.height
        approvalBar = NSView(frame: NSRect(x: ear, y: 0, width: W, height: H))
        approvalBar.isHidden = true

        let left: CGFloat = 98
        let avail = W - left - 22
        let bw = (avail - 24) / 3
        let y: CGFloat = H - 170

        approveBtn = GlassButton(frame: NSRect(x: left, y: y, width: bw, height: 36),
                                 title: "Autoriser", icon: "checkmark", prominent: true)
        approveBtn.onClick = { [weak self] _ in self?.answerFront("approved") }
        rejectBtn = GlassButton(frame: NSRect(x: left + bw + 12, y: y, width: bw, height: 36),
                                title: "Refuser", icon: "xmark")
        rejectBtn.destructive = true
        rejectBtn.onClick = { [weak self] _ in self?.answerFront("dismissed") }
        detailBtn = GlassButton(frame: NSRect(x: left + (bw + 12) * 2, y: y, width: bw, height: 36),
                                title: "Détails", icon: "arrow.up.forward.square")
        detailBtn.onClick = { [weak self] _ in
            guard let s = self else { return }
            s.openPanel()
            s.selectTab(s.firingReminder != nil ? s.tabReminders : s.tabAgents)
        }
        [approveBtn, rejectBtn, detailBtn].forEach { $0.forceDark = true; approvalBar.addSubview($0) }
    }

    private func answerFront(_ reply: String) {
        if let rem = firingReminder {
            if reply == "approved" { ReminderStore.shared.complete(id: rem.id) }
            else { ReminderStore.shared.snooze(id: rem.id, minutes: 10) }
            firingReminder = nil
            alarmBeats = 0
            remindersPanel?.refresh()
            refreshReminderBadge()
            approvalBar.isHidden = true
            setState(.collapsed)
            setStatus(reply == "approved" ? "Rappel terminé" : "Reporté de 10 minutes")
            return
        }
        guard let r = frontRequest else { return }
        AgentCenter.shared.answer(r, reply: reply)
        frontRequest = nil
        approvalBar.isHidden = true
        setState(.collapsed)
    }

    // ═══════════ Rappels et courrier ═══════════

    private func refreshReminderBadge() {
        let due = ReminderStore.shared.alarms.filter { $0.fireAt <= Date().timeIntervalSince1970 }.count
        if sidebarItems.indices.contains(tabReminders) { sidebarItems[tabReminders].badgeCount = due }
    }

    private func fireReminder(_ r: Reminder) {
        firingReminder = r
        alarmBeats = 0
        avatar?.alertCount = max(1, pendingAgents)
        if state.notifyEnabled { notify("Rappel · \(r.title)", r.whenLabel) }
        guard state.notchEnabled else { return }
        chrome.alertCount = max(1, pendingAgents)
        chrome.greeting = r.title
        chrome.subtitle = "Rappel · \(r.repeatLabel)"
        chrome.mono = r.whenLabel
        approveBtn.title = "Terminé"
        approveBtn.iconName = "checkmark"
        rejectBtn.title = "+10 min"
        rejectBtn.iconName = "clock.arrow.circlepath"
        detailBtn.title = "Tâches"
        holdUntil = Date().addingTimeInterval(300)
        setState(.approval)
        if state.alarmSound { NSSound(named: NSSound.Name("Glass"))?.play() }
    }

    private func checkReminders() {
        guard firingReminder == nil else {
            // Alarme en cours : on relance le son toutes les 5 secondes, une minute durant
            alarmBeats += 1
            if state.alarmSound && alarmBeats % 5 == 0 && alarmBeats < 60 {
                NSSound(named: NSSound.Name("Glass"))?.play()
            }
            return
        }
        if let due = ReminderStore.shared.due() { fireReminder(due) }
    }

    private func checkMail() {
        guard state.mailWatch, BudWorkspace.shared.isEnabled(workspaceMailNode),
              MailRouter.gmailReady || MailBridge.mailRunning() else { return }
        DispatchQueue.global(qos: .utility).async {
            let snap = MailRouter.snapshot(1)
            let n = snap.unread
            guard n >= 0, snap.error == nil else { return }
            DispatchQueue.main.async { [weak self] in
                guard let s = self else { return }
                let previous = s.lastUnread
                s.lastUnread = n
                if s.sidebarItems.indices.contains(s.tabMail) {
                    s.sidebarItems[s.tabMail].badgeCount = n
                }
                guard previous >= 0, n > previous else { return }
                let newOnes = n - previous
                let latest = snap.msgs.first
                let who = latest?.shortSender ?? "votre boîte"
                let what = latest?.subject ?? ""
                var title = newOnes == 1 ? "Nouveau message" : "\(newOnes) nouveaux messages"
                // Un message dangereux doit se signaler avant d'être ouvert.
                if let lvl = latest?.threat.level, lvl != .clean {
                    title = lvl == .dangerous ? "Message dangereux" : "Message suspect"
                    s.chrome.alertCount = max(s.chrome.alertCount, 1)
                }
                s.coucou(title, what.isEmpty ? who : "\(who) · \(what)", hold: 7, push: true)
                // Les automatisations « mail prioritaire » regardent chaque arrivée.
                AutomationEngine.shared.mailArrived(sender: who, subject: what)
            }
        }
    }

    /// Relit l'état de Music hors du fil principal : osascript coûte
    /// une centaine de millisecondes, ce qui se verrait sur l'animation.
    ///
    /// Ce sondage n'est plus la source principale. Musique annonce ses
    /// changements d'elle-même, et `MusicFeed` fait suivre le notch dans
    /// la seconde ; le sondage vient derrière, confirmer la position, le
    /// volume et les modes, que l'annonce ne porte pas.
    private func pollMusic() {
        guard MusicBridge.running() else {
            if nowPlayingTitle != "" || chrome.musicPlaying { applyNowPlaying(NowPlaying()) }
            return
        }
        guard !musicPollInFlight else { return }
        musicPollInFlight = true
        MusicBridge.read { [weak self] n in
            guard let s = self else { return }
            s.musicPollInFlight = false
            s.applyNowPlaying(n)
            if s.currentTab == s.tabMusic { s.musicPanel.apply(n) }
        }
    }

    // ═══════════════════════════════════════════════════════════
    //  Les humeurs
    //
    //  Une humeur qui ne dit rien de vrai est un gadget. Chacune
    //  est donc attachée à un fait : BUD réfléchit quand il
    //  travaille vraiment, se fâche quand il a trouvé quelque
    //  chose de dangereux, s'étourdit quand une opération a
    //  échoué. Le reste du temps il est normal, et c'est bien.
    //
    //  Elles sont passagères par construction : rien à remettre
    //  en place après coup, l'échéance s'en charge. Un état
    //  d'humeur qu'il faut penser à annuler finit toujours par
    //  rester allumé.
    // ═══════════════════════════════════════════════════════════

    func mood(_ m: BudMood, _ seconds: TimeInterval = 3) {
        // Chat, Courrier, Flux, OCR, dépôt : leurs humeurs deviennent l'état
        // de tous les avatars et de l'icône de la barre des menus.
        BudAvatarController.shared.express(m, for: seconds)
        pill?.mood(m, seconds)
        menuBar?.mood(m, seconds)
        avatar?.sprite.flash(m, for: seconds)
        chrome.sprite.flash(m, for: seconds)
        avatar?.needsDisplay = true
        chrome.needsDisplay = true
    }

    /// Les quatre humeurs à la suite, pour les voir. Joué une fois quand
    /// vous choisissez l'habillage BUDs : une démonstration qu'on ne
    /// demande pas deux fois vaut mieux qu'un écran de réglages de plus.
    /// La démonstration des expressions : salut, puis une humeur toutes les 2 s.
    private func demoAnimations() {
        avatar?.sprite.wave()
        chrome.sprite.wave()
        chrome.avatarView?.wave()
        setStatus(BudPose.available ? "Animation : Salut (\(BudPose.loadedCount)/\(BudPose.allCases.count) expressions)"
                                    : "Animation : Salut (\(BudLottieLibrary.loadedCount)/7 animations vectorielles)")
        let show: [(BudMood, String)] = [
            (.thinking, "Réfléchit"), (.happy, "Content"), (.sleepy, "Endormi"),
            (.dizzy, "Étourdi"), (.angry, "Contrarié"), (.sad, "Triste"), (.alert, "Surpris"),
            (.proud, "Fier"), (.confused, "Perplexe"), (.wink, "Clin d'œil"), (.calm, "Repos")
        ]
        for (i, s) in show.enumerated() {
            DispatchQueue.main.asyncAfter(deadline: .now() + 3.2 + Double(i) * 2.2) { [weak self] in
                self?.mood(s.0, 2.3)
                self?.setStatus("Animation : \(s.1)")
            }
        }
    }

    private func demoMoods() {
        // Les sept visages, une humeur pour chacun : la démonstration
        // montre les rendus, pas les treize humeurs qui se les partagent.
        let show: [(BudMood, String)] = [
            (.happy, "Content"), (.listening, "Attentif"), (.thinking, "Réfléchi"),
            (.proud, "Cool"), (.sad, "Déçu"), (.angry, "Colère"), (.dizzy, "Étourdi")
        ]
        // Treize dixièmes chacune : le fondu et le petit bond du changement
        // prennent quatre dixièmes, il reste de quoi voir la posture
        // s'installer. Elle se rejoue en recliquant sur l'habillage.
        for (i, s) in show.enumerated() {
            DispatchQueue.main.asyncAfter(deadline: .now() + Double(i) * 1.3) { [weak self] in
                self?.mood(s.0, 1.4)
                self?.setStatus("Humeur : \(s.1)")
            }
        }
    }

    // ═══════════════════════════════════════════════════════════
    //  « Hey Bud »
    //
    //  Le mot d'activation déverrouille, la phrase qui suit est
    //  la commande. Une seule intention est traitée ici — celle
    //  qui ouvre une réponse à un message — parce qu'elle
    //  déclenche une action sur le monde. Tout le reste est
    //  renvoyé au chat, qui sait déjà interpréter une phrase et
    //  qui, lui, ne fait rien d'irréversible.
    // ═══════════════════════════════════════════════════════════

    private func wireWakeWord() {
        let v = BudVoice.shared
        v.onWake = { [weak self] in
            guard let s = self else { return }
            // On montre qu'on écoute avant d'avoir compris : sans ce
            // signe, on répète la phrase en croyant n'avoir pas été
            // entendu, et les deux se mélangent.
            s.mood(.listening, 3.4)
            s.coucou("Je vous écoute", "", hold: 3)
            s.avatar?.needsDisplay = true
        }
        v.onWakeCommand = { [weak self] text in self?.handleWakeCommand(text) }
        if state.wakeWord { v.armWake() }
    }

    // ═══════════════════════════════════════════════════════════
    //  La voix de BUD (26.19)
    //
    //  Les réglages de la voix vivent dans VoiceSynthesizerManager ; l'état les
    //  garde d'un lancement à l'autre. La boucle de dialogue pilote
    //  le visage : attentif pendant l'écoute, songeur pendant la
    //  réflexion, la bouche qui suit les mots pendant la parole.
    // ═══════════════════════════════════════════════════════════

    private func wireSpeech() {
        let sp = VoiceSynthesizerManager.shared
        sp.mode = VoiceReplyMode(rawValue: state.voiceMode) ?? .auto
        sp.voiceID = state.speechVoice
        sp.rate = state.speechRate > 0 ? Float(state.speechRate)
                                       : VoiceSynthesizerManager.defaultRate + Float(state.voiceRate) * 0.02
        sp.pitch = state.speechPitch > 0 ? Float(state.speechPitch) : VoiceSynthesizerManager.defaultPitch
        NotificationCenter.default.addObserver(forName: .budVoiceSettingsChanged, object: nil, queue: nil) { [weak self] _ in
            guard let s = self else { return }
            s.state.voiceMode = sp.mode.rawValue
            s.state.speechRate = Double(sp.rate)
            s.state.speechPitch = Double(sp.pitch)
            s.state.speechVoice = sp.voiceID
            BudStore.shared.save(s.state)
            s.toggleRows["voiceReplies"]?.setOn(sp.mode != .off)
        }
        var last = VoiceLoop.Phase.idle
        VoiceLoop.shared.onPhase = { [weak self] p in
            guard let s = self else { return }
            switch p {
            case .listening:
                s.mood(.listening, 25)
            case .thinking:
                s.mood(.thinking, 12)
                s.setStatus("BUD réfléchit…")
            case .speaking(let confused):
                // Une humeur longue, close par la fin réelle de la parole.
                s.mood(VoiceLoop.shared.socialMood ?? (confused ? .confused : .speaking), 90)
            case .idle:
                if case .speaking(let confused) = last {
                    let social = VoiceLoop.shared.socialMood
                    VoiceLoop.shared.socialMood = nil
                    s.mood(social ?? (confused ? .confused : .happy), social != nil ? 2.0 : (confused ? 1.6 : 1.0))
                } else {
                    s.mood(.calm, 0.01)
                }
            }
            last = p
        }
    }

    // ═══════════════════════════════════════════════════════════
    //  Les automatisations (26.24) : ce que le moteur peut demander
    //  à l'application. Les actions sensibles n'en font pas partie :
    //  elles passent par l'ApprovalManager.
    // ═══════════════════════════════════════════════════════════

    /// Les rappels d'un chat — celui du tableau de bord comme celui de la
    /// pilule : même statut, mêmes humeurs.
    private func wireChatCallbacks(_ c: ChatPanelView) {
        c.onStatus = { [weak self] msg in self?.setStatus(msg) }
        c.onOpenVoiceSettings = { [weak self] in self?.openVoiceSettings() }
        c.onMood = { [weak self] m, hold in self?.mood(m, hold) }
        c.onSpoke = { [weak self] understood in
            // Parler quand il a compris, être perplexe sinon. C'est la
            // seule humeur qui soit déclenchée par une absence de
            // résultat, et elle vaut mieux qu'un sourire poli devant un
            // « je n'ai pas saisi ».
            self?.mood(understood ? .speaking : .confused, understood ? 2.2 : 3.2)
        }
    }

    // ═══════════════════════════════════════════════════════════
    //  Notch ou pilule flottante (26.25)
    //
    //  En mode pilule, le notch disparaît ; la pilule porte la
    //  recherche et la conversation, et le tableau de bord complet
    //  s'ouvre à la demande (puis se range quand on le replie).
    // ═══════════════════════════════════════════════════════════

    private func ensurePill() -> FloatingPillController {
        if let p = pill { return p }
        let p = FloatingPillController()
        p.actions = { [weak self] in self?.chatPanel.actions ?? ChatActions() }
        p.wire = { [weak self] c in self?.wireChatCallbacks(c) }
        p.onOpenDashboard = { [weak self] in
            self?.pill?.collapse(animated: true)
            self?.openPanel()
            self?.selectTab(self?.tabChat ?? 0)
        }
        p.onBackToNotch = { [weak self] in self?.setPillMode(false) }
        pill = p
        return p
    }

    private func setPillMode(_ on: Bool) {
        state.pillMode = on
        BudStore.shared.save(state)
        if on {
            setState(.collapsed, animated: false)
            panel.orderOut(nil)
            ensurePill().show()
            setStatus("BUD en pilule flottante : glissez-la où vous voulez")
        } else {
            pill?.hide()
            if state.notchEnabled { panel.orderFrontRegardless() }
            chatPanel.claimVoice()
        }
        refreshSettingsUI()
    }

    @objc private func togglePillMode() { setPillMode(!state.pillMode) }

    private func wireAutomations() {
        var h = AutomationHooks()
        h.notify = { [weak self] title, text in
            guard let s = self else { return }
            s.coucou(title, text, hold: 6, sound: s.state.soundEnabled)
            if s.state.notifyEnabled { notify(title, text) }
        }
        h.say = { [weak self] text in self?.chatPanel.announce(text) }
        h.startFocus = { [weak self] minutes in self?.chatPanel.actions.startFocus(minutes) ?? "" }
        h.isFocusActive = { [weak self] in (self?.phase ?? .idle) != .idle }
        h.emptyTrash = { [weak self] done in self?.chatPanel.actions.emptyTrash(done) }
        h.briefing = { [weak self] done in self?.buildBriefing(done) }
        AutomationEngine.shared.hooks = h
        AutomationEngine.shared.start()
    }

    /// Le briefing : la météo (relevée si elle date de plus d'une heure),
    /// les mails non lus, les tâches et les rappels du jour. Chaque partie
    /// indisponible est simplement omise ; rien n'est inventé.
    private func buildBriefing(_ done: @escaping (String) -> Void) {
        let w = WeatherService.shared
        let compose: () -> Void = { [weak self] in
            guard let s = self else { return }
            var parts: [String] = []
            let g = timeGreeting().0
            let name = BudPersona.shared.profile.name
            parts.append("\(g)\(name.isEmpty ? "" : " " + name) ! Voici le point.")
            if w.report != nil && w.trouble.isEmpty { parts.append(w.summary()) }
            if MailRouter.gmailReady || MailBridge.mailRunning() {
                let snap = MailRouter.snapshot(3)
                if snap.error == nil {
                    if snap.unread <= 0 { parts.append("Aucun mail non lu.") }
                    else {
                        let who = snap.msgs.prefix(2).map { $0.shortSender }.joined(separator: " et ")
                        parts.append("\(snap.unread) mail\(snap.unread > 1 ? "s" : "") non lu\(snap.unread > 1 ? "s" : "")"
                                     + (who.isEmpty ? "." : ", dont \(who)."))
                    }
                }
            }
            let items = ReminderStore.shared.items
            let open = items.filter { $0.status != .done }
            if !open.isEmpty {
                let today = items.filter { $0.isAlarm && Calendar.current.isDateInToday($0.date) && $0.status != .done }
                var line = "\(open.count) tâche\(open.count > 1 ? "s" : "") en cours ou à faire"
                if !today.isEmpty { line += ", dont \(today.count) rappel\(today.count > 1 ? "s" : "") aujourd'hui" }
                parts.append(line + ".")
            }
            _ = s
            done(parts.count > 1 ? parts.joined(separator: " ") : "")
        }
        if let r = w.report, Date().timeIntervalSince(r.fetchedAt) < 3600 { return compose() }
        let before = w.report?.fetchedAt
        w.refresh(city: state.weatherCity, force: true)
        var tries = 0
        Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { tm in
            tries += 1
            if w.report?.fetchedAt != before || !w.trouble.isEmpty || tries > 20 { tm.invalidate(); compose() }
        }
    }

    /// Une phrase courte dite hors du chat (« Hey Bud » sur le courrier),
    /// si la voix n'est pas coupée.
    private func sayAloud(_ text: String) {
        guard VoiceSynthesizerManager.shared.shouldSpeak(voiceTurn: true) else { return }
        VoiceSynthesizerManager.shared.speak(text)
    }

    /// Les prévisions des trois jours qui suivent aujourd'hui.
    static func forecastLine(_ r: WeatherReport) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "fr_FR")
        f.dateFormat = "EEEE"
        let days = Array(r.days.dropFirst().prefix(3))
        guard !days.isEmpty else { return WeatherService.shared.summary() }
        var parts: [String] = []
        for (i, d) in days.enumerated() {
            let name = i == 0 ? "Demain" : f.string(from: d.date).capitalized
            var line = name + " : " + WeatherCondition(code: d.code, isDay: true).label.lowercased()
            line += ", \(Int(d.tmax.rounded()))° / \(Int(d.tmin.rounded()))°"
            if d.rain >= 30 { line += ", pluie \(d.rain) %" }
            parts.append(line)
        }
        return "Prévisions à \(r.place.name)\n" + parts.map { "• " + $0 }.joined(separator: "\n")
    }

    private func handleWakeCommand(_ said: String) {
        let t = MailReader.fold(said)
        guard !t.isEmpty else { return }

        // « Réponds au mail de Free », « réponse au message de la banque » :
        // on cherche le verbe, puis ce qui suit « de ».
        let wantsReply = ["repond", "reponds", "reponse", "repondre", "reponre"]
            .contains { t.contains($0) }
        let aboutMail = ["mail", "message", "courriel", "courrier", "mel"]
            .contains { t.contains($0) }

        if wantsReply && aboutMail, let who = Self.targetName(in: t) {
            openPanel()
            selectTab(tabMail)
            guard let m = mailPanel.findBySpokenName(who) else {
                mood(.dizzy, 3)
                sayAloud("Je ne trouve aucun message de \(who).")
                coucou("Aucun message trouvé", "Rien de « \(who) » dans la boîte.", hold: 6)
                setStatus("Aucun message de « \(who) » dans les messages relevés.")
                return
            }
            mood(.thinking, 4)
            mailPanel.composeReply(to: m) { [weak self] msg in self?.setStatus(msg) }
            coucou("Réponse préparée", m.shortSender, hold: 5)
            sayAloud("Je prépare la réponse à \(m.shortSender).")
            return
        }

        // Rien de reconnu comme action sur le courrier : au chat, qui
        // répondra ou dira qu'il n'a pas compris.
        openPanel()
        selectTab(tabChat)
        chatPanel.send(said, byVoice: true)
    }

    /// Le nom visé : ce qui suit « de » ou « du », jusqu'à la fin.
    ///
    /// « reponds au mail de free » → « free ». Les articles sont écartés,
    /// et un nom vide vaut mieux qu'un faux : sans nom, BUD le dit au lieu
    /// de répondre au premier message venu.
    static func targetName(in folded: String) -> String? {
        let words = folded.split(separator: " ").map(String.init)
        let markers = ["de", "du", "des", "d"]
        guard let i = words.lastIndex(where: { markers.contains($0) }),
              i + 1 < words.count else { return nil }
        let tail = words[(i + 1)...]
            .filter { !["la", "le", "les", "l", "mon", "ma", "mes"].contains($0) }
        let name = tail.joined(separator: " ").trimmingCharacters(in: .whitespaces)
        return name.isEmpty ? nil : name
    }

    /// Ce que Musique vient d'annoncer, répercuté sans attendre le sondage.
    ///
    /// Le titre et l'état suffisent au notch et à la danse de BUD, et ils
    /// arrivent entiers dans la notification. Le reste — position, volume,
    /// modes — attend la relecture, qu'on déclenche aussitôt puisqu'on sait
    /// maintenant qu'il y a du nouveau.
    private func musicAnnounced() {
        guard let a = MusicFeed.last else {
            applyNowPlaying(NowPlaying())
            return
        }
        var n = NowPlaying()
        n.available = true
        n.source = .feed
        n.title = a.title
        n.artist = a.artist
        n.album = a.album
        n.genre = a.genre
        n.playing = a.playing
        n.duration = a.duration
        n.trackKey = a.trackKey
        applyNowPlaying(n)
        pollMusic()
    }

    /// Répercute la lecture sur le notch et sur le personnage.
    private func applyNowPlaying(_ n: NowPlaying) {
        let line = n.playing ? n.oneLine : ""
        if line != nowPlayingTitle {
            nowPlayingTitle = line
            chrome.nowPlaying = line
        }
        // BUD danse : le style vient du genre, le tempo de la balise BPM
        // (sinon du genre), les temps de la position de lecture.
        BudAvatarController.shared.setMusic(n.playing, genre: n.genre, bpmTag: n.bpm,
                                            position: n.playing && n.positionKnown ? n.position : nil,
                                            track: n.trackKey)
        if chrome.musicPlaying != n.playing {
            chrome.musicPlaying = n.playing
            avatar?.musicPlaying = n.playing
            chrome.needsDisplay = true
        }

        // Le lecteur réduit montre le morceau en pause aussi : c'est
        // justement là qu'on veut le relancer.
        chrome.playerTitle = n.title
        chrome.playerArtist = n.artist
        chrome.setPlayback(position: n.position, duration: n.duration,
                           known: n.positionKnown)

        // La pochette, dès qu'il y a un morceau. Le replié ne la montre
        // que pendant la lecture — il le vérifie lui-même — mais le
        // lecteur réduit en a besoin en pause. Le cache fait le reste :
        // un seul export par morceau, partagé avec le panneau.
        if n.hasTrack {
            chrome.nowPlayingArt = ArtworkStore.request(n.trackKey) { [weak self] img in
                self?.chrome.nowPlayingArt = img
            }
        } else if chrome.nowPlayingArt != nil {
            chrome.nowPlayingArt = nil
        }
    }


    /// Place sections et entrées de haut en bas. La section repliable ne
    /// montre ses entrées qu'ouverte ; le document se règle à la hauteur.
    private func layoutNav(animated: Bool) {
        guard let doc = navDoc else { return }
        let rowH: CGFloat = 28, headH: CGFloat = 26, gap: CGFloat = 6
        func visible(_ sec: String, _ e: NavEntry) -> Bool {
            !e.hidden && (sec != foldSection || foldOpen)
        }
        var total: CGFloat = 6
        for (sec, _) in navHeads {
            total += headH + gap
            total += CGFloat(navRows.filter { $0.0 == sec && visible(sec, $0.1) }.count) * rowH
        }
        let docH = max(total, navScroll.bounds.height)
        doc.frame = NSRect(x: 0, y: 0, width: sidebarW, height: docH)
        var y = docH - 6
        let apply = { (v: NSView, r: NSRect) in
            if animated { v.animator().frame = r } else { v.frame = r }
        }
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = animated ? 0.22 : 0
            ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.32, 0.9, 0.3, 1)
            for (sec, head) in navHeads {
                apply(head, NSRect(x: 12, y: y - headH, width: sidebarW - 26, height: headH))
                (head as? NavSectionHeader)?.open = foldOpen
                y -= headH
                for (rs, e, item) in navRows where rs == sec {
                    let show = visible(sec, e)
                    if show {
                        item.isHidden = false
                        apply(item, NSRect(x: 10, y: y - rowH, width: sidebarW - 24, height: rowH))
                        y -= rowH
                    } else {
                        item.isHidden = true
                        item.frame = NSRect(x: 10, y: y, width: sidebarW - 24, height: 0)
                    }
                }
                y -= gap
            }
        }
        // L'indicateur suit l'entrée choisie, ou disparaît si elle est repliée.
        if sidebarItems.indices.contains(currentTab) {
            let it = sidebarItems[currentTab]
            navIndicator.isHidden = it.isHidden || it.superview !== doc
            if !navIndicator.isHidden {
                let target = NSRect(x: 10, y: it.frame.minY + 1, width: sidebarW - 24, height: it.frame.height - 2)
                apply(navIndicator, target)
            }
        }
    }

    private func buildContent() {
        let W = sizeOpen.width, H = sizeOpen.height

        // ── Barre latérale ──
        // Un fond à peine plus clair la distingue du contenu, comme dans
        // Coucou ; son coin bas gauche suit l'arrondi de l'île.
        let side = NSView(frame: NSRect(x: 0, y: 0, width: sidebarW, height: H))
        side.wantsLayer = true
        side.layer?.backgroundColor = TH.fill(0.03).cgColor
        side.layer?.cornerRadius = 30
        side.layer?.maskedCorners = [.layerMinXMinYCorner]
        ThemeRegistry.shared.register(box: side, alpha: 0.03)
        content.addSubview(side)

        let sep = NSView(frame: NSRect(x: sidebarW, y: 0, width: 1, height: H))
        sep.wantsLayer = true
        sep.layer?.backgroundColor = TH.fill(0.08).cgColor
        ThemeRegistry.shared.register(box: sep, alpha: 0.08)
        content.addSubview(sep)

        avatar = CompanionView(frame: NSRect(x: 14, y: H - 70, width: 46, height: 46))
        avatar.onTap = { [weak self] in self?.cycleTip() }
        content.addSubview(avatar)
        content.addSubview(mkFitLabel("BUD Premium", x: 66, y: H - 50, 14.5, .bold))
        content.addSubview(mkFitLabel("\(budVersion) · \(budSignature)", x: 66, y: H - 66, 10.5, .medium, alpha: 0.42))

        // La navigation défile entre l'en-tête et la pastille d'état.
        navScroll = NSScrollView(frame: NSRect(x: 0, y: navBottom, width: sidebarW, height: H - 92 - navBottom))
        navScroll.hasVerticalScroller = true
        navScroll.scrollerStyle = .overlay
        navScroll.drawsBackground = false
        navScroll.borderType = .noBorder
        navScroll.autohidesScrollers = true
        content.addSubview(navScroll)

        navDoc = NSView(frame: NSRect(x: 0, y: 0, width: sidebarW, height: navScroll.bounds.height))
        navScroll.documentView = navDoc

        navIndicator = NSView(frame: .zero)
        navIndicator.wantsLayer = true
        navIndicator.layer?.cornerRadius = 9
        navIndicator.layer?.backgroundColor = TH.accent.withAlphaComponent(0.16).cgColor
        navIndicator.layer?.borderWidth = 1
        navIndicator.layer?.borderColor = TH.accent.withAlphaComponent(0.30).cgColor
        navDoc.addSubview(navIndicator)

        // Les entrées sont rangées par section, mais indexées par onglet :
        // les badges et la sélection désignent toujours le bon panneau.
        var byTab: [Int: SidebarItem] = [:]
        for (section, entries) in nav {
            let head = NavSectionHeader(frame: .zero, title: section, foldable: section == foldSection)
            head.onToggle = { [weak self] in
                guard let s = self else { return }
                s.foldOpen.toggle()
                s.layoutNav(animated: true)
                if s.foldOpen {
                    // On fait défiler pour montrer ce qui vient de s'ouvrir.
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.22) {
                        s.navScroll.contentView.scroll(to: .zero)
                        s.navScroll.reflectScrolledClipView(s.navScroll.contentView)
                    }
                }
            }
            navDoc.addSubview(head)
            navHeads.append((section, head))
            for e in entries {
                let item = SidebarItem(frame: .zero, icon: e.icon, title: e.title, index: e.tab)
                item.onClick = { [weak self] i in self?.selectTab(i) }
                navDoc.addSubview(item)
                byTab[e.tab] = item
                navRows.append((section, e, item))
            }
        }
        sidebarItems = (0...tabSettings).map { byTab[$0] ?? SidebarItem(frame: .zero, icon: "", title: "", index: $0) }
        layoutNav(animated: false)
        navScroll.contentView.scroll(to: NSPoint(x: 0, y: max(0, navDoc.bounds.height - navScroll.bounds.height)))

        let pill = mkCard(content, NSRect(x: 10, y: 14, width: sidebarW - 20, height: 36), radius: 12, alpha: 0.07)
        let dot = NSView(frame: NSRect(x: 14, y: 16, width: 7, height: 7))
        dot.wantsLayer = true
        dot.layer?.cornerRadius = 3.5
        dot.layer?.backgroundColor = TH.accent.cgColor
        pill.addSubview(dot)
        statusPill = mkLabel("Prêt · ⌘⌥D pour dicter", NSRect(x: 28, y: 10, width: sidebarW - 48, height: 16),
                             11, .medium, alpha: 0.6)
        pill.addSubview(statusPill)

        // La bannière de mise à jour, au-dessus de la pastille d'état. Cachée
        // tant qu'il n'y a rien à dire ; quand elle paraît, la navigation
        // remonte d'autant au lieu d'être recouverte.
        updateBanner = BudUpdateView(frame: NSRect(x: 10, y: 56, width: sidebarW - 20, height: BudUpdateView.height))
        updateBanner.isHidden = true
        updateBanner.onVisibility = { [weak self] shown in
            guard let s = self else { return }
            let lift: CGFloat = shown ? BudUpdateView.height + 6 : 0
            let bottom = s.navBottom + lift
            s.navScroll.frame = NSRect(x: 0, y: bottom, width: s.sidebarW, height: H - 92 - bottom)
            s.layoutNav(animated: false)
        }
        content.addSubview(updateBanner)
        wireUpdates()

        // Pilule et Réduire vivent dans la marge du haut, au-dessus des
        // panneaux : posés à cheval sur leur bord, ils recouvraient la
        // pastille du bandeau (« Vert menthe ») et les boutons de droite
        // de plusieurs onglets (Maison, Flux, tuiles de Courrier…).
        let closeBtn = GlassButton(frame: NSRect(x: W - 58, y: H - 20, width: 34, height: 18),
                                   title: "", icon: "chevron.up", compact: true)
        closeBtn.toolTip = "Réduire BUD dans le notch"
        closeBtn.onClick = { [weak self] _ in self?.collapse() }
        content.addSubview(closeBtn)
        // Détacher BUD en pilule flottante (ou le rattacher au notch).
        let pillBtn = GlassButton(frame: NSRect(x: W - 98, y: H - 20, width: 34, height: 18),
                                  title: "", icon: "capsule", compact: true)
        pillBtn.toolTip = "Pilule flottante libre : détacher BUD du notch"
        pillBtn.onClick = { [weak self] _ in self?.togglePillMode() }
        content.addSubview(pillBtn)

        // ── Panneaux ──
        let pf = NSRect(x: sidebarW + 22, y: 20, width: W - sidebarW - 46, height: H - 40)
        panelFrame = pf

        let companion = NSView(frame: pf)
        chatPanel = ChatPanelView(frame: pf)
        agentsPanel = AgentsPanelView(frame: pf)
        flowPanel = FlowPanelView(frame: pf)
        mailPanel = MailPanelView(frame: pf)
        phonePanel = PhonePanelView(frame: pf)
        remindersPanel = RemindersPanelView(frame: pf)
        musicPanel = MusicPanelView(frame: pf)
        weatherPanel = WeatherPanelView(frame: pf)
        homePanel = HomeHubView(frame: pf)
        storagePanel = StoragePanelView(frame: pf)
        cleanPanel = CleanupPanelView(frame: pf)
        let focus = NSView(frame: pf)
        let notes = NSView(frame: pf)
        snippetsPanel = SnippetsPanelView(frame: pf)
        let clip = NSView(frame: pf)
        let sorting = NSView(frame: pf)
        let settings = NSView(frame: pf)

        panels = [companion, chatPanel, agentsPanel, flowPanel, mailPanel, phonePanel, remindersPanel,
                  musicPanel, weatherPanel, homePanel, storagePanel, cleanPanel, focus, notes, snippetsPanel,
                  clip, sorting, settings]
        panels.forEach { p in
            p.isHidden = true
            content.addSubview(p)
        }

        storagePanel.onEject = { [weak self] msg in self?.setStatus(msg) }
        storagePanel.lowThreshold = state.lowDiskThreshold
        agentsPanel.onShowInFlow = { [weak self] node in
            guard let s = self else { return }
            s.selectTab(s.tabFlow)
            s.flowPanel.focus(agent: node)
        }
        agentsPanel.onAnswered = { [weak self] msg in
            self?.refreshAgentBadges()
            self?.setStatus(msg)
        }
        snippetsPanel.onStatus = { [weak self] msg in
            self?.snippetsPanel.setStatus(msg)
            self?.setStatus(msg)
        }
        snippetsPanel.onCapture = { [weak self] in self?.showCapture() }
        cleanPanel.onStatus = { [weak self] msg in self?.setStatus(msg) }
        cleanPanel.onCleaned = { [weak self] in self?.storagePanel.refresh(animated: true) }
        wireChatCallbacks(chatPanel)
        mailPanel.onStatus = { [weak self] msg in self?.setStatus(msg) }
        // Les opérations réseau réelles du courrier : BUDs au travail pendant,
        // puis content ou déçu selon la réponse du serveur — sur le bureau
        // comme dans le Flux.
        // Les deux fiches de décision, ouvertes depuis le Flux.
        SecurityAgent.openReview = { [weak self] in
            guard let s = self else { return }
            s.openPanel()
            s.selectTab(s.tabMail)
            s.mailPanel.openReview()
        }
        // Les décisions prises depuis le Flux tiennent le Courrier à jour.
        MailDecisions.onRemoved = { [weak self] uids in self?.mailPanel.applyRemoved(uids) }
        MailDecisions.onTrustChanged = { [weak self] in self?.mailPanel.trustChanged() }
        MailDecisions.reveal = { [weak self] uid in
            guard let s = self else { return }
            s.openPanel()
            s.selectTab(s.tabMail)
            s.mailPanel.reveal(uid: uid)
        }
        CleanupAgent.openUninstaller = { [weak self] in
            guard let s = self else { return }
            s.openPanel()
            s.selectTab(s.tabClean)
            s.cleanPanel.chooseApp()
        }
        mailPanel.onMood = { [weak self] e, hold in
            guard let s = self else { return }
            s.mood(e.mood, hold)
            s.flowPanel?.show(e, hold: hold)
        }
        mailPanel.onDanger = { [weak self] n in
            // La colère est réservée à ça : un message dangereux arrivé
            // dans la boîte. Si elle servait aussi pour un relevé qui
            // échoue ou un disque plein, elle ne voudrait plus rien dire.
            self?.mood(.angry, 5)
            self?.coucou(n == 1 ? "Message dangereux" : "\(n) messages dangereux",
                         "Ouvrez Courrier pour voir lesquels.", hold: 8)
        }
        // La boîte se tient à jour d'elle-même : sondage toutes les
        // quatre-vingt-dix secondes, relevé complet seulement si le serveur
        // dit que quelque chose a changé.
        // Les sous-agents d'exemple sont posés une fois, et jamais
        // réécrits : vos modifications survivent aux mises à jour.
        ScriptAgents.shared.installExamples()

        mailPanel.followBackgroundSync()
        MailSync.shared.warmUp()
        // Sondage de secours et session IDLE, si la carte Courrier est
        // active dans le Workspace (sinon, rien ne tourne).
        BudWorkspace.shared.applyMailBackground()
        mailPanel.fromAddress = { [weak self] in self?.state.mailFrom ?? "" }
        mailPanel.onAccountChange = { [weak self] addr in
            guard let s = self else { return }
            MailSync.shared.forget()
            // Nouveau compte : la session IDLE repart avec lui (si Courrier
            // est actif).
            MailIdle.shared.stop()
            BudWorkspace.shared.applyMailBackground()
            if GmailAuth.shared.isConnected {
                s.state.oauthEmail = GmailAuth.shared.email
                s.state.gmailAccount = ""
            } else {
                s.state.oauthEmail = ""
                s.state.gmailAccount = addr
            }
            BudStore.shared.save(s.state)
            s.lastUnread = -1
            s.checkMail()
            s.phonePanel.refresh()
        }
        phonePanel.onStatus = { [weak self] msg in self?.setStatus(msg) }
        phonePanel.prefillAddress = { [weak self] in self?.state.mailFrom ?? "" }
        phonePanel.onAccountChange = { [weak self] addr in
            guard let s = self else { return }
            if GmailAuth.shared.isConnected {
                s.state.oauthEmail = GmailAuth.shared.email
                s.state.gmailAccount = ""
            } else {
                s.state.oauthEmail = ""
                s.state.gmailAccount = addr
            }
            BudStore.shared.save(s.state)
            s.lastUnread = -1
            s.checkMail()
            s.mailPanel.refresh()
        }
        remindersPanel.onStatus = { [weak self] msg in self?.setStatus(msg) }
        remindersPanel.onChanged = { [weak self] in self?.refreshReminderBadge() }
        musicPanel.onStatus = { [weak self] msg in self?.setStatus(msg) }
        wireWeatherAndHome()
        // Le notch suit la lecture dès que le panneau relit l'état.
        musicPanel.onNowPlaying = { [weak self] n in self?.applyNowPlaying(n) }
        wireChat()

        buildCompanion(companion)
        buildFocus(focus)
        // Le bloc-notes vit dans « Tâches & notes » : même texte, même
        // sauvegarde à chaque frappe, mêmes Copier, Markdown et Effacer.
        notesView = remindersPanel.notesText
        notesView.delegate = self
        notesView.string = state.notes
        notesCount = remindersPanel.notesCount
        remindersPanel.onNotes = { [weak self] what in
            switch what {
            case "copy": self?.copyNotes()
            case "markdown": self?.exportNotes()
            default: self?.clearNotes()
            }
        }
        updateNotesCount()
        buildClipboard(clip)
        buildSorting(sorting)
        buildSettings(settings)
    }

    private func addHero(_ p: NSView, _ title: String, _ subtitle: String) -> HeroHeader {
        let h = HeroHeader(frame: NSRect(x: 0, y: p.bounds.height - 92, width: p.bounds.width, height: 92),
                           title: title, subtitle: subtitle)
        p.addSubview(h)
        return h
    }

    /// La mise à jour parle par les mêmes canaux que le reste : la barre
    /// d'état, et le visage de BUDs — au travail pendant le téléchargement,
    /// déçu si le réseau lâche.
    private func wireUpdates() {
        let m = BudUpdateManager.shared
        // L'ancien canal de BUD lui-même (le fichier version.json du dépôt)
        // est oublié : il ne sert qu'aux très vieilles versions, et ne porte
        // ni l'archive .zip ni son empreinte. L'API des releases le remplace.
        let saved = state.updateChannel.lowercased()
        if saved.contains("bud-premium") && saved.contains("version.json") {
            state.updateChannel = ""
            BudStore.shared.save(state)
        }
        m.channel = { [weak self] in
            let c = self?.state.updateChannel ?? ""
            return c.isEmpty ? BudUpdater.defaultChannel : c
        }
        m.onStatus = { [weak self] msg in self?.setStatus(msg) }
        m.onMood = { [weak self] e, hold in
            guard let s = self else { return }
            s.mood(e.mood, hold)
            s.flowPanel?.show(e, hold: hold)
        }
        // Ce que le dernier remplacement a donné, dit une fois.
        if let r = m.consumeLastResult() {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [weak self] in
                self?.setStatus(r.text)
                self?.mood(r.ok ? BudMood.proud : BudMood.sad, 4)
                self?.coucou(r.ok ? "Mis à jour" : "Mise à jour annulée", r.text, hold: 5)
            }
        }
    }

    private func editUpdateChannel() {
        let al = NSAlert()
        al.messageText = "Canal de mise à jour"
        al.informativeText = "Adresse d'un fichier JSON : { \"version\", \"notes\", \"url\" }."
        let f = NSTextField(frame: NSRect(x: 0, y: 0, width: 420, height: 24))
        f.stringValue = state.updateChannel.isEmpty ? BudUpdater.defaultChannel : state.updateChannel
        al.accessoryView = f
        al.addButton(withTitle: "Enregistrer")
        al.addButton(withTitle: "Valeur par défaut")
        al.addButton(withTitle: "Annuler")
        NSApp.activate(ignoringOtherApps: true)
        switch al.runModal() {
        case .alertFirstButtonReturn:
            state.updateChannel = f.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        case .alertSecondButtonReturn:
            state.updateChannel = ""
        default:
            return
        }
        BudStore.shared.save(state)
        updateCard.check()
    }

    private func setStatus(_ s: String) {
        statusPill?.stringValue = s.count > 30 ? String(s.prefix(29)) + "…" : s
    }

    // ═══════════ Panneaux maison ═══════════

    private func buildCompanion(_ p: NSView) {
        let W = p.bounds.width, H = p.bounds.height
        companionHero = addHero(p, "Compagnon", "Votre assistant de bureau, toujours dans le notch.")

        mkCard(p, NSRect(x: 0, y: H - 234, width: W, height: 126), radius: 16)
        bubbleLabel = mkLabel(tipsFor(state.personality)[0],
                              NSRect(x: 20, y: H - 222, width: W - 40, height: 100), 14.5, .medium)
        bubbleLabel.lineBreakMode = .byWordWrapping
        bubbleLabel.maximumNumberOfLines = 4
        bubbleLabel.cell?.usesSingleLineMode = false
        p.addSubview(bubbleLabel)

        let bw = (W - 24) / 3
        let r1 = H - 288
        let specs: [(String, String, Bool, () -> Void)] = [
            ("Conseil", "sparkles", true, { [weak self] in self?.avatarTip() }),
            ("Coucou", "hand.wave.fill", false, { [weak self] in self?.sayHello() }),
            ("Blague", "bubble.left.fill", false, { [weak self] in self?.tellJoke() })
        ]
        for (i, s) in specs.enumerated() {
            let b = GlassButton(frame: NSRect(x: CGFloat(i) * (bw + 12), y: r1, width: bw, height: 44),
                                title: s.0, icon: s.1, prominent: s.2)
            b.onClick = { _ in s.3() }
            p.addSubview(b)
        }

        mkSection(p, r1 - 32, W, "Personnalité")
        personalitySeg = SegmentedBar(frame: NSRect(x: 0, y: r1 - 82, width: W, height: 44),
                                      items: personalityNames.enumerated().map {
                                          SegmentedBar.Item(title: $0.element, icon: personalityIcons[$0.offset])
                                      },
                                      selected: state.personality)
        personalitySeg.onSelect = { [weak self] i in self?.setPersonality(i) }
        p.addSubview(personalitySeg)

        // Sous la personnalité (200·244) viennent l'habillage puis « À propos ».
        // Les hauteurs sont calées à la main pour que tout tienne sans
        // défilement : habillage 126·166, carte de version 32·100, astuce 10·26.
        mkSection(p, 172, W, "Habillage")
        skinSeg = SegmentedBar(frame: NSRect(x: 0, y: 126, width: W, height: 40),
                               items: [SegmentedBar.Item(title: "À plat", icon: "square.fill"),
                                       SegmentedBar.Item(title: "Nacré", icon: "sparkle"),
                                       SegmentedBar.Item(title: "Métal", icon: "cpu"),
                                       SegmentedBar.Item(title: "BUDs", icon: "face.smiling"),
                                       SegmentedBar.Item(title: "Animé", icon: "play.circle.fill")],
                               selected: state.budSkin)
        skinSeg.onSelect = { [weak self] i in self?.setBudSkin(i) }
        p.addSubview(skinSeg)

        mkSection(p, 106, W, "À propos")
        updateCard = UpdateCardView(frame: NSRect(x: 0, y: 32, width: W, height: 68))
        updateCard.onChannelEdit = { [weak self] in self?.editUpdateChannel() }
        p.addSubview(updateCard)

        p.addSubview(mkLabel("Glissez des fichiers sur le notch pour les classer · ⌘⌥D pour la capture rapide.",
                             NSRect(x: 0, y: 10, width: W, height: 16), 11, .regular, alpha: 0.33, .center))
    }

    /// Change l'habillage du personnage et le fait réagir, pour qu'on voie
    /// aussitôt le nouveau rendu bouger.
    private func setBudSkin(_ i: Int) {
        state.budSkin = max(0, min(4, i))
        // L'ancien drapeau v17 reste dans le fichier pour les retours en
        // arrière : on le garde cohérent, sinon la migration au prochain
        // lancement réimposerait le nacré.
        state.budPremium = (state.budSkin == 1)
        BudStore.shared.save(state)
        applyBudStyle()
        avatar?.react()
        if state.budSkin == 4 {
            if BudPose.available || BudLottieLibrary.ready {
                demoAnimations()
            } else {
                setStatus("Animations introuvables : \(BudLottieLibrary.problems.first ?? "ressources absentes"). Logo conservé.")
            }
        } else if state.budSkin == 3 && BudArt.hasCompanion {
            demoMoods()
        } else {
            setStatus(["Compagnon à plat", "Compagnon nacré", "Compagnon métal",
                       "BUDs indisponible dans ce paquet : dessin conservé."][state.budSkin])
        }
    }

    private func buildFocus(_ p: NSView) {
        let W = p.bounds.width, H = p.bounds.height
        focusHero = addHero(p, "Focus", "Des sessions courtes, une tâche à la fois.")

        focusTime = mkLabel("25:00", NSRect(x: 0, y: H - 206, width: W, height: 86), 66, .semibold, alpha: 1, .center, mono: true)
        p.addSubview(focusTime)
        focusPhaseLabel = mkLabel("", NSRect(x: 0, y: H - 232, width: W, height: 18), 12.5, .medium, alpha: 0.7, .center)
        p.addSubview(focusPhaseLabel)
        focusBar = ProgressBar(frame: NSRect(x: 60, y: H - 256, width: W - 120, height: 6))
        p.addSubview(focusBar)
        focusStats = mkLabel("", NSRect(x: 0, y: H - 286, width: W, height: 18), 11, .regular, alpha: 0.45, .center)
        p.addSubview(focusStats)

        let r = H - 352
        focusBtn = GlassButton(frame: NSRect(x: 0, y: r, width: W * 0.44, height: 48),
                               title: "Démarrer", icon: "play.fill", prominent: true)
        focusBtn.onClick = { [weak self] _ in self?.toggleFocus() }
        p.addSubview(focusBtn)
        let sw = (W * 0.56 - 24) / 2
        let b1 = GlassButton(frame: NSRect(x: W * 0.44 + 12, y: r, width: sw, height: 48), title: "−5 min", icon: "minus")
        b1.onClick = { [weak self] _ in self?.changeFocus(-5) }
        let b2 = GlassButton(frame: NSRect(x: W * 0.44 + 24 + sw, y: r, width: sw, height: 48), title: "+5 min", icon: "plus")
        b2.onClick = { [weak self] _ in self?.changeFocus(5) }
        [b1, b2].forEach { p.addSubview($0) }

        p.addSubview(mkLabel("Le compte à rebours reste visible dans le notch replié.",
                             NSRect(x: 0, y: 14, width: W, height: 16), 11, .regular, alpha: 0.33, .center))
    }

    private func buildNotes(_ p: NSView) {
        let W = p.bounds.width, H = p.bounds.height
        notesHero = addHero(p, "Notes", "Un bloc qui se sauvegarde à chaque frappe.")

        let scroll = NSScrollView(frame: NSRect(x: 0, y: 60, width: W, height: H - 164))
        scroll.hasVerticalScroller = true
        scroll.scrollerStyle = .overlay
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.wantsLayer = true
        scroll.layer?.cornerRadius = 14
        scroll.layer?.masksToBounds = true

        let big: CGFloat = 1_000_000
        let tv = NSTextView(frame: NSRect(x: 0, y: 0, width: W, height: H - 164))
        tv.allowsUndo = true   // ⌘Z / ⇧⌘Z
        tv.minSize = NSSize(width: 0, height: H - 164)
        tv.maxSize = NSSize(width: big, height: big)
        tv.isVerticallyResizable = true
        tv.isHorizontallyResizable = false
        tv.autoresizingMask = [.width]
        tv.textContainer?.containerSize = NSSize(width: W, height: big)
        tv.textContainer?.widthTracksTextView = true
        tv.drawsBackground = true
        tv.backgroundColor = TH.fill(0.06)
        tv.textColor = TH.text
        tv.insertionPointColor = TH.text
        tv.font = NSFont.systemFont(ofSize: 13.5)
        tv.isRichText = false
        tv.textContainerInset = NSSize(width: 14, height: 14)
        tv.string = state.notes
        tv.delegate = self
        scroll.documentView = tv
        notesView = tv
        p.addSubview(scroll)

        let bw = (W - 140 - 24) / 3
        let specs: [(String, String, Bool, () -> Void)] = [
            ("Copier", "doc.on.doc.fill", false, { [weak self] in self?.copyNotes() }),
            ("Markdown", "square.and.arrow.down.fill", false, { [weak self] in self?.exportNotes() }),
            ("Effacer", "trash.fill", true, { [weak self] in self?.clearNotes() })
        ]
        for (i, s) in specs.enumerated() {
            let b = GlassButton(frame: NSRect(x: CGFloat(i) * (bw + 12), y: 6, width: bw, height: 42),
                                title: s.0, icon: s.1)
            b.destructive = s.2
            b.onClick = { _ in s.3() }
            p.addSubview(b)
        }
        notesCount = mkLabel("", NSRect(x: W - 136, y: 20, width: 136, height: 16), 11, .medium, alpha: 0.4, .right)
        p.addSubview(notesCount)
        updateNotesCount()
    }

    private func buildClipboard(_ p: NSView) {
        let W = p.bounds.width, H = p.bounds.height
        clipHero = addHero(p, "Presse-papiers", "Les derniers textes copiés, prêts à resservir.")

        mkSection(p, H - 116, W - 130, "Historique")
        let clear = GlassButton(frame: NSRect(x: W - 120, y: H - 128, width: 120, height: 32),
                                title: "Vider", icon: "trash", compact: true)
        clear.onClick = { [weak self] _ in self?.clearClipboard() }
        p.addSubview(clear)

        for i in 0..<6 {
            let b = GlassButton(frame: NSRect(x: 0, y: H - 174 - CGFloat(i) * 48, width: W, height: 42),
                                title: "—", icon: "doc.on.clipboard", alignLeft: true)
            b.idx = i
            b.enabledFlag = false
            b.onClick = { [weak self] btn in self?.pasteBack(btn.idx) }
            p.addSubview(b)
            clipButtons.append(b)
        }
        p.addSubview(mkLabel("Un clic replace l'élément dans le presse-papiers.",
                             NSRect(x: 0, y: 14, width: W, height: 16), 11, .regular, alpha: 0.33, .center))
    }

    private func buildSorting(_ p: NSView) {
        let W = p.bounds.width, H = p.bounds.height
        sortHero = addHero(p, "Rangement", "Glissez des fichiers sur BUD : lâchez sur Ranger, OCR, Fusionner, Compresser ou Flux.")

        mkSection(p, H - 116, W, "Dossier de destination")
        sortPathLabel = mkLabel("", NSRect(x: 2, y: H - 142, width: W - 250, height: 18), 12.5, .semibold)
        sortPathLabel.lineBreakMode = .byTruncatingHead
        p.addSubview(sortPathLabel)

        let bChange = GlassButton(frame: NSRect(x: W - 242, y: H - 148, width: 116, height: 32),
                                  title: "Changer", icon: "folder.badge.gearshape", compact: true)
        bChange.onClick = { [weak self] _ in self?.chooseSortRoot() }
        let bOpen = GlassButton(frame: NSRect(x: W - 118, y: H - 148, width: 118, height: 32),
                                title: "Ouvrir", icon: "folder.fill", compact: true)
        bOpen.onClick = { [weak self] _ in self?.openSortRoot() }
        [bChange, bOpen].forEach { p.addSubview($0) }

        monthRow = ToggleRow(frame: NSRect(x: 0, y: H - 202, width: (W - 12) / 2, height: 46),
                             title: "Sous-dossier par mois", icon: "calendar")
        monthRow.onToggle = { [weak self] in self?.toggleMonth() }
        p.addSubview(monthRow)

        undoBtn = GlassButton(frame: NSRect(x: (W - 12) / 2 + 12, y: H - 202, width: (W - 12) / 2, height: 46),
                              title: "Annuler le rangement", icon: "arrow.uturn.backward")
        undoBtn.enabledFlag = false
        undoBtn.onClick = { [weak self] _ in self?.undoSort() }
        p.addSubview(undoBtn)

        sortStatsLabel = mkLabel("", NSRect(x: 2, y: H - 228, width: W, height: 16), 11, .medium, alpha: 0.5)
        p.addSubview(sortStatsLabel)

        // Le dépôt unifié : lâcher sur une tuile choisit l'action ; lâcher
        // ailleurs applique celle-ci.
        mkSection(p, H - 256, W, "Dépôt sans viser de tuile")
        let acts = DropAction.allCases
        let dropSeg = SegmentedBar(frame: NSRect(x: 0, y: H - 296, width: W, height: 34),
                                   items: acts.map { SegmentedBar.Item(title: $0.title, icon: $0.icon) },
                                   selected: acts.firstIndex(of: DropAction(rawValue: state.dropAction) ?? .sort) ?? 0)
        dropSeg.onSelect = { [weak self] i in
            guard let s = self else { return }
            s.state.dropAction = acts[i].rawValue
            BudStore.shared.save(s.state)
            s.setStatus("Dépôt par défaut : \(acts[i].title)")
        }
        p.addSubview(dropSeg)

        mkSection(p, H - 324, W, "Journal")
        for i in 0..<4 {
            let l = mkLabel("", NSRect(x: 2, y: H - 350 - CGFloat(i) * 23, width: W - 4, height: 18),
                            11.5, .regular, alpha: 0.6)
            l.lineBreakMode = .byTruncatingMiddle
            p.addSubview(l)
            sortLogLabels.append(l)
        }
        p.addSubview(mkLabel("Un dossier entier fonctionne aussi pour le rangement : il est parcouru en profondeur.",
                             NSRect(x: 0, y: 14, width: W, height: 16), 11, .regular, alpha: 0.33, .center))
    }

    /// Quatre groupes titrés, un seul rythme vertical.
    ///
    /// L'onglet mêlait des rangées de 42, 44 et 48 pt, un seul intertitre
    /// pour quatre groupes, un trou de 60 pt au-dessus du pied, et deux
    /// étiquettes de statut qui se faisaient concurrence. Tout passe par
    /// `row(_:)` et `section(_:)`, qui descendent d'un pas constant : les
    /// positions ne sont plus calculées une à une, donc elles ne peuvent
    /// plus se contredire.
    private func buildSettings(_ p: NSView) {
        let W = p.bounds.width, H = p.bounds.height
        settingsHero = addHero(p, "Réglages", "Apparence, matière et comportement de BUD.")

        // Tout tient dans la hauteur du panneau : aucune barre de défilement.
        mkSection(p, H - 122, W, "Apparence")
        themeSeg = SegmentedBar(frame: NSRect(x: 0, y: H - 170, width: W, height: 42),
                                items: [SegmentedBar.Item(title: "Auto", icon: "circle.righthalf.fill"),
                                        SegmentedBar.Item(title: "Clair", icon: "sun.max.fill"),
                                        SegmentedBar.Item(title: "Sombre", icon: "moon.fill")],
                                selected: state.themeMode)
        themeSeg.onSelect = { [weak self] i in self?.setTheme(i) }
        p.addSubview(themeSeg)

        mkSection(p, H - 194, W, "Matière du panneau")
        glassSeg = SegmentedBar(frame: NSRect(x: 0, y: H - 242, width: W, height: 42),
                                items: [SegmentedBar.Item(title: "Opaque", icon: "square.fill"),
                                        SegmentedBar.Item(title: "Verre dépoli", icon: "square.on.square"),
                                        SegmentedBar.Item(title: "Cristal", icon: "sparkles")],
                                selected: state.glassLevel)
        glassSeg.onSelect = { [weak self] i in self?.setGlass(i) }
        p.addSubview(glassSeg)

        mkSection(p, H - 266, W, "Couleur d'accent")
        let sGap = (W - CGFloat(accentPalette.count) * 42) / CGFloat(accentPalette.count)
        for (i, pair) in accentPalette.enumerated() {
            let sw = SwatchButton(frame: NSRect(x: CGFloat(i) * (42 + min(14, sGap)), y: H - 312,
                                                width: 42, height: 42),
                                  color: pair.1, index: i)
            sw.onClick = { [weak self] idx in self?.setAccent(idx) }
            p.addSubview(sw)
            swatches.append(sw)
        }

        mkSection(p, H - 336, W, "Comportement")
        let opts: [(String, String, String)] = [
            ("notch", "Notch actif", "macwindow"),
            ("pill", "Pilule flottante libre", "capsule.fill"),
            ("follow", "Regard souris", "eye.fill"),
            ("agents", "Alertes agents", "bell.badge.fill"),
            ("agentSound", "Son alertes", "speaker.wave.2.fill"),
            ("auto", "Coucou horaire", "clock.badge.checkmark"),
            ("break", "Rappel pause", "figure.walk"),
            ("fullscreen", "Plein écran", "arrow.up.left.and.arrow.down.right"),
            ("paste", "Coller auto", "arrow.right.doc.on.clipboard"),
            ("notify", "Notifications", "bell.fill"),
            ("sound", "Sons", "speaker.wave.2.fill"),
            ("login", "Démarrage", "power"),
            ("mailWatch", "Veille courrier", "envelope.badge.fill"),
            ("alarmSound", "Son des alarmes", "alarm.fill"),
            ("wake", "Écoute « Hey Bud »", "waveform"),
            ("voiceReplies", "Réponses vocales", "speaker.wave.2.fill")
        ]
        // Quatre colonnes et non trois : les treize interrupteurs tiennent
        // alors en quatre rangées au lieu de cinq, et la rangée gagnée
        // laisse la place au bouton des raccourcis, qui n'était accessible
        // que depuis l'onglet Outils.
        let cols: CGFloat = 4
        let ow = (W - 36) / cols
        for (i, o) in opts.enumerated() {
            let col = CGFloat(i % Int(cols)), row = CGFloat(i / Int(cols))
            let t = ToggleRow(frame: NSRect(x: col * (ow + 12), y: H - 380 - row * 46, width: ow, height: 42),
                              title: o.1, icon: o.2)
            t.onToggle = { [weak self] in self?.toggleOption(o.0) }
            p.addSubview(t)
            toggleRows[o.0] = t
        }

        // Trois boutons sur la dernière rangée : raccourcis, voix, IA.
        let kw = (W - 20) * 0.42
        let vw = (W - 20 - kw) / 2
        let keysBtn = GlassButton(frame: NSRect(x: 0, y: 6, width: kw, height: 42),
                                  title: "Raccourcis…",
                                  icon: "keyboard", prominent: true)
        keysBtn.onClick = { [weak self] _ in self?.openShortcuts() }
        p.addSubview(keysBtn)
        let aiBtn = GlassButton(frame: NSRect(x: kw + 20 + vw, y: 6, width: vw, height: 42),
                                title: "IA…", icon: "sparkles")
        aiBtn.onClick = { b in AISettingsController.show(from: b) }
        p.addSubview(aiBtn)
        let voiceBtn = GlassButton(frame: NSRect(x: kw + 10, y: 6, width: vw, height: 42),
                                   title: "Voix…", icon: "waveform")
        voiceBtn.onClick = { b in VoiceSettingsController.show(from: b) }
        p.addSubview(voiceBtn)
        voiceSettingsBtn = voiceBtn
    }

    /// Ouvre les réglages de la voix depuis ailleurs (pastille du chat).
    private func openVoiceSettings() {
        openPanel()
        selectTab(tabSettings)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
            guard let b = self?.voiceSettingsBtn else { return }
            VoiceSettingsController.show(from: b)
        }
    }

    // ═══════════ Chat ═══════════

    /// La météo se relève seule toutes les trente minutes ; la maison se
    /// lit une fois au lancement, pour que la voix trouve les commandes
    /// sans qu'on ait ouvert le panneau.
    private func wireWeatherAndHome() {
        let w = WeatherService.shared
        w.pinned = state.weatherPlace
        let hub = SmartHomeHub.shared
        w.onUpdate = { [weak self] r in
            guard let s = self else { return }
            s.weatherPanel.apply(r, city: s.state.weatherCity, trouble: w.trouble)
            s.weatherChanged(r, trouble: w.trouble)
        }
        weatherPanel.outdoorSensor = { hub.outdoorTemperature }
        weatherPanel.apply(w.report, city: state.weatherCity, trouble: w.trouble)
        // Une ville choisie dans les suggestions : on garde ses coordonnées,
        // elle ne sera plus jamais géocodée.
        weatherPanel.onPlace = { [weak self] p in
            guard let s = self else { return }
            s.state.weatherCity = p.name
            s.state.weatherPlace = p
            BudStore.shared.save(s.state)
            w.pinned = p
            w.refresh(place: p, force: true)
        }
        weatherPanel.onRefresh = { [weak self] in
            guard let s = self else { return }
            w.refresh(city: s.state.weatherCity, force: true)
        }
        w.start { [weak self] in self?.state.weatherCity ?? "Paris" }

        // La maison : les ponts se lisent au lancement, pour que le chat et
        // la voix trouvent les appareils sans ouvrir le panneau.
        hub.onMood = { [weak self] e, hold in
            guard let s = self else { return }
            s.mood(e.mood, hold)
            s.flowPanel?.show(e, hold: hold)
        }
        hub.onStatus = { [weak self] line in self?.setStatus(line) }
        let previous = hub.onChange
        hub.onChange = { [weak self] in
            previous?()
            guard let s = self else { return }
            // Le capteur extérieur peut avoir changé : la carte Météo le suit.
            s.weatherPanel.apply(w.report, city: s.state.weatherCity, trouble: w.trouble)
            if let a = BudAgentManager.shared.agent("weatherhome") as? WeatherHomeAgent, !hub.refreshing {
                BudAgentManager.shared.publish(a.id, a.build(w.report))
            }
        }
        hub.refresh()
        wireFlow()
        wireTools()
    }

    private var lastSky: WeatherScene?

    /// La météo réelle se lit sur le visage de BUDs : lunettes au soleil,
    /// réfléchi sous les nuages, déçu sous la pluie. Seulement quand le ciel
    /// change, pour ne pas lui faire refaire la même tête toutes les
    /// trente minutes. Le nœud Météo du Flux reçoit le même relevé.
    private func weatherChanged(_ r: WeatherReport?, trouble: String) {
        if let a = BudAgentManager.shared.agent("weatherhome") as? WeatherHomeAgent {
            BudAgentManager.shared.publish(a.id, a.build(r, error: trouble.isEmpty ? nil : trouble))
        }
        guard let r = r, trouble.isEmpty else { return }
        let scene = r.condition.scene
        guard scene != lastSky else { return }
        lastSky = scene
        let e: BudExpression
        switch scene {
        case .clear:                 e = r.isDay ? .cool : .happy
        case .partly:                e = .happy
        case .cloudy, .fog:          e = .reflection
        case .drizzle, .rain, .snow: e = .sad
        case .storm:                 e = .dizzy
        }
        mood(e.mood, 4)
        flowPanel?.show(e, hold: 4)
    }

    /// Les outils du chat reçoivent quelques gestes de l'application, et
    /// rien d'autre.
    private func wireTools() {
        var h = ToolHost()
        h.hidePanel = { [weak self] in self?.collapse() }
        h.showChat = { [weak self] in
            guard let s = self else { return }
            s.openPanel()
            s.selectTab(s.tabChat)
        }
        h.openTab = { [weak self] key in
            guard let s = self else { return }
            s.openPanel()
            s.selectTab(key == "flow" ? s.tabFlow : s.tabChat)
        }
        h.lockScreen = { [weak self] in self?.lockScreenNow() ?? "" }
        h.setAppearance = { [weak self] w in self?.setSystemAppearance(w) ?? "" }
        h.emptyTrash = { [weak self] done in self?.cleanPanel.emptyTrashOnly(done) }
        h.openKeyboardShortcuts = { [weak self] in self?.openShortcuts() }
        h.battery = { batteryLine() }
        h.network = { networkLine() }
        let m = BudToolManager.shared
        m.host = h
        m.onExpression = { [weak self] e, hold in
            guard let s = self else { return }
            s.mood(e.mood, hold)
            s.flowPanel.show(e, hold: hold)
        }
        BudToolCatalog.registerDefaults()
    }

    /// Le Flux : les agents s'inscrivent, et leurs expressions passent par
    /// le même chemin que toutes les autres humeurs de BUDs — bureau,
    /// encoche et nœud du graphe ensemble.
    private func wireFlow() {
        BudAgentCatalog.registerDefaults(
            mail: { [weak self] in self?.mailPanel.recentMessages ?? [] },
            city: { [weak self] in self?.state.weatherCity ?? "Paris" },
            openHome: { [weak self] in
                guard let s = self else { return }
                s.openPanel()
                s.selectTab(s.tabHome)
            })
        let m = BudAgentManager.shared
        m.onExpression = { [weak self] e, hold in
            guard let s = self else { return }
            s.mood(e.mood, hold)
            s.flowPanel.show(e, hold: hold)
        }
        m.onStatus = { [weak self] line in self?.setStatus(line) }
        watchAgentsForAvatar()
        let ws = BudWorkspace.shared
        // Santé du Mac reprend le seuil d'espace libre des réglages.
        MacHealthMonitor.shared.diskThreshold = { [weak self] in self?.state.lowDiskThreshold ?? 10 }
        ws.setUp()
        // La session précédente s'est mal terminée : BUD le dit, et garde
        // le rapport à transmettre (« Dernier plantage.txt »).
        if let crash = BudCrashGuard.previous {
            let relaunch = BudCrashGuard.relaunchArmed ? "" : " Plusieurs plantages de suite : pas de relance automatique."
            ws.record(machealthNode, .alert, "BUD a planté puis redémarré",
                      crash.headline + ". Rapport : « Dernier plantage.txt »." + relaunch,
                      [.copyCrashReport, .openFolder(crash.reportURL)])
            // Un redémarrage ne doit pas passer pour « sans raison » : BUD le
            // dit franchement, et dit comment récupérer le rapport.
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [weak self] in
                self?.coucou("J'ai planté, puis redémarré",
                             "Cause : \(crash.headline). Écrivez « plantage » dans le chat pour copier le rapport.",
                             hold: 14, push: true)
                self?.mood(.sad, 4)
            }
        }
        // Le Workspace plein écran (le canevas seul) : il referme d'abord
        // le notch et le popover.
        BudWorkspaceWindowController.onWillOpen = { [weak self] in
            self?.menuBar?.close()
            self?.setState(.collapsed)
        }
        flowPanel.onFullScreen = { BudWorkspaceWindowController.toggle() }
        ws.onOpenMail = { [weak self] m in self?.mailPanel.openMessage(m) }
        ws.onReview = { [weak self] _ in
            guard let s = self else { return }
            s.openPanel()
            s.selectTab(s.tabAgents)
        }
        flowPanel.refresh()
    }

    /// Le Flux, vu par l'avatar : un agent qui travaille → « au travail »
    /// tant qu'il tourne ; un agent qui réussit → un saut joyeux ; la
    /// Cybersécurité qui trouve quelque chose → l'alerte, tenue jusqu'à ce
    /// qu'elle soit vue (clic sur BUD, popover) ou que la menace soit
    /// traitée (nouvelle analyse propre, demande validée).
    private func watchAgentsForAvatar() {
        let m = BudAgentManager.shared
        let avatar = BudAvatarController.shared
        var last: [String: NodeStatus] = [:]
        m.observe { id in
            let now = m.state(id).status
            let before = last[id] ?? .idle
            last[id] = now
            let running = m.agents.contains { m.state($0.id).status == .running }
            avatar.hold(running ? .thinking : nil, source: "agents")
            if before == .running && now == .success { avatar.pulse(.success, for: 2.2) }
            if id == "security" && now != before {
                switch now {
                // Une analyse qui échoue (réseau…) n'est pas une menace.
                case .warning, .needsApproval: avatar.hold(.alert, source: "security")
                case .success, .idle: avatar.hold(nil, source: "security")
                case .running, .failure: break
                }
            }
        }
    }

    private func wireChat() {
        var a = ChatActions()
        a.storageReport = { [weak self] in
            guard let s = self else { return "" }
            let vols = scanVolumes()
            guard let b = vols.first(where: { $0.isBoot }) ?? vols.first else { return "Aucun volume lisible." }
            var txt = "\(b.name) : \(formatBytes(b.free)) libres sur \(formatBytes(b.total)), soit \(b.freePercent) %."
            let ext = vols.filter { !$0.isBoot }
            if !ext.isEmpty {
                txt += "\nAussi monté : " + ext.map { "\($0.name) (\(formatBytes($0.free)) libres)" }
                    .joined(separator: ", ") + "."
            }
            if b.freePercent <= s.state.lowDiskThreshold {
                txt += "\nC'est serré — dis-moi « nettoie les résidus » si tu veux que je regarde."
            }
            return txt
        }
        a.agentsReport = { [weak self] in
            guard let s = self else { return "" }
            if s.pendingAgents == 0 { return "Aucune demande d'agent en attente, tout est calme." }
            let list = ApprovalManager.shared.pending.suffix(3)
                .map { "• \($0.title) (\($0.source))" }.joined(separator: "\n")
            return "\(s.pendingAgents) demande(s) attendent :\n\(list)"
        }
        a.crashReport = {
            guard let text = BudCrashGuard.lastReportText, !text.isEmpty else {
                return "Aucun plantage enregistré depuis la version 26.52 : rien à signaler."
            }
            let head = BudCrashGuard.previous.map { "Dernier plantage : \($0.headline)." } ?? "Un rapport de plantage est enregistré."
            let copied = BudCrashGuard.copyReport()
            return head + (copied
                ? " Le rapport complet est copié dans le presse-papiers : collez-le dans votre conversation avec Claude pour que la cause soit corrigée."
                : " Le rapport est dans « Dernier plantage.txt », dans le dossier de BUD.")
        }
        a.vitalsReport = {
            var l = [Double](repeating: 0, count: 3)
            getloadavg(&l, 3)
            let m = memoryStats()
            let base = String(format: "Charge CPU %.2f, mémoire %.1f Go sur %.0f Go, allumé depuis %@.",
                              l[0], m.used / 1_073_741_824, m.total / 1_073_741_824,
                              formatUptime(ProcessInfo.processInfo.systemUptime))
            return base + "\n" + MacHealthMonitor.shared.chatSummary
        }
        a.focusReport = { [weak self] in
            guard let s = self else { return "" }
            if s.phase == .idle {
                return "Aucun focus en cours. Sessions du jour : \(s.state.focusSessions), \(s.state.focusTotalMinutes) minutes."
            }
            let r = max(0, Int((s.phaseEnd ?? Date()).timeIntervalSinceNow))
            return "\(s.phase == .focus ? "Focus" : "Pause") en cours, il reste \(r / 60) min \(r % 60) s."
        }
        a.startFocus = { [weak self] minutes in
            guard let s = self else { return "" }
            if minutes >= 5 && minutes <= 120 {
                s.state.focusMinutes = minutes
                BudStore.shared.save(s.state)
            }
            if s.phase != .idle { return "Un focus tourne déjà. Dis « arrête le focus » si tu veux changer." }
            s.toggleFocus()
            return "C'est parti pour \(s.state.focusMinutes) minutes. Je garde le compte à rebours dans le notch."
        }
        a.stopFocus = { [weak self] in
            guard let s = self else { return "" }
            guard s.phase != .idle else { return "Il n'y avait pas de focus en cours." }
            s.toggleFocus()
            return "Focus arrêté."
        }
        a.emptyTrash = { [weak self] done in
            self?.cleanPanel.emptyTrashOnly { msg in
                done(msg)
                self?.storagePanel.refresh(animated: true)
            }
        }
        a.runCleanup = { [weak self] in
            guard let s = self else { return "" }
            s.selectTab(s.tabClean)
            s.cleanPanel.scan()
            return "J'analyse les résidus, l'onglet Nettoyage s'ouvre. Coche ce que tu veux libérer puis clique sur Nettoyer."
        }
        a.ejectAll = { [weak self] in self?.storagePanel.ejectAll() ?? "" }
        a.addNote = { [weak self] body in
            guard let s = self else { return "" }
            QuickNotesStore.shared.append(body)
            s.state.notes = s.state.notes.isEmpty ? body : body + "\n\n" + s.state.notes
            BudStore.shared.save(s.state)
            s.notesView?.string = s.state.notes
            s.updateNotesCount()
            return "C'est noté : « \(body) »."
        }
        a.listSnippets = {
            let items = SnippetStore.shared.items
            guard !items.isEmpty else { return "Aucun snippet enregistré pour l'instant." }
            return "Tes snippets : " + items.map { $0.title }.joined(separator: ", ")
                + ".\nDis « copie le snippet <titre> » pour en placer un dans le presse-papiers."
        }
        a.copySnippet = { key in
            let k = key.lowercased()
            let hit = SnippetStore.shared.items.first { $0.title.lowercased().contains(k) }
                   ?? SnippetStore.shared.items.first
            guard let s = hit else { return "Je n'ai aucun snippet à copier." }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(s.body, forType: .string)
            return "« \(s.title) » est dans le presse-papiers."
        }
        a.openCapture = { [weak self] in
            self?.showCapture()
            return "La capture rapide est ouverte — ⌘⌥D la rappelle de n'importe où."
        }
        a.openFolder = { [weak self] name in
            let home = FileManager.default.homeDirectoryForCurrentUser
            let url: URL
            switch name {
            case "Applications": url = URL(fileURLWithPath: "/Applications")
            case "SORT": url = self?.sortRootURL ?? home
            default: url = home.appendingPathComponent(name)
            }
            NSWorkspace.shared.open(url)
            return "J'ouvre \(url.lastPathComponent)."
        }
        a.mailReport = { [weak self] in
            guard let s = self else { return "" }
            guard MailRouter.gmailReady || MailBridge.mailRunning() else {
                MailBridge.openInbox()
                return "Aucune source : j'ouvre Mail. Tu peux aussi connecter ton compte Gmail dans l'onglet Courrier."
            }
            let snap = MailRouter.snapshot(3)
            if let e = snap.error { return "Lecture impossible : \(e)" }
            if snap.unread <= 0 { return "Aucun message non lu, ta boîte est à jour." }
            let list = snap.msgs.map { "• \($0.sender) — \($0.subject)" }.joined(separator: "\n")
            s.lastUnread = snap.unread
            return "\(snap.unread) message(s) non lus via \(snap.source) :\n\(list)"
        }
        a.composeMail = { [weak self] to, subject, body in
            guard let s = self else { return "" }
            s.selectTab(s.tabMail)
            s.mailPanel.prefill(to: to, subject: subject, body: body)
            if to.isEmpty { return "J'ouvre la fenêtre d'écriture, indique le destinataire." }
            return MailRouter.gmailReady
                ? "Brouillon prêt pour \(to) via Gmail — vérifie puis clique sur Envoyer."
                : "Brouillon prêt pour \(to) — vérifie puis clique sur Envoyer."
        }
        a.addReminder = { [weak self] phrase in
            guard let s = self else { return "" }
            guard let p = ReminderParser.parse(phrase) else {
                return "Je n'ai pas compris l'heure. Dis par exemple « rappelle-moi d'appeler Paul à 17h30 »."
            }
            let r = ReminderStore.shared.add(title: p.title, at: p.date)
            s.remindersPanel.refresh()
            s.refreshReminderBadge()
            return "C'est noté : « \(r.title) », \(r.whenLabel)."
        }
        a.remindersReport = { [weak self] in
            guard let s = self else { return "" }
            let items = ReminderStore.shared.alarms
            guard !items.isEmpty else { return "Aucun rappel programmé." }
            let list = items.prefix(4).map { "• \($0.title) — \($0.whenLabel)" }.joined(separator: "\n")
            _ = s
            return "\(items.count) rappel(s) :\n\(list)"
        }
        a.music = { [weak self] cmd in
            guard let s = self else { return "" }
            return s.musicPanel.command(cmd)
        }
        a.weather = { [weak self] late in
            guard let s = self else { return "" }
            let w = WeatherService.shared
            if let r = w.report, Date().timeIntervalSince(r.fetchedAt) < 60 * 60 {
                return w.summary()
            }
            // Pas de relevé, ou trop vieux : on le demande et on répond
            // quand il arrive. `onUpdate` est déjà pris par le panneau.
            let before = w.report?.fetchedAt
            w.refresh(city: s.state.weatherCity, force: true)
            var tries = 0
            Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { tm in
                tries += 1
                if w.report?.fetchedAt != before || !w.trouble.isEmpty || tries > 40 {
                    tm.invalidate(); late(w.summary())
                }
            }
            return "Je regarde le ciel de \(s.state.weatherCity)…"
        }
        // La maison en direct : volets, chauffage, prises, scènes.
        a.home = { phrase, late in SmartHomeHub.shared.handle(phrase, late: late) }
        a.tellJoke = { budJokes.randomElement() ?? "" }
        a.giveTip = { [weak self] in
            let pool = tipsFor(self?.state.personality ?? 0)
            return pool.randomElement() ?? ""
        }
        a.batteryReport = { batteryLine() }
        a.networkReport = { networkLine() }
        // Ces trois-là passent par les outils : même confirmation, même
        // bulle, mêmes expressions que la pilule. La réponse vide dit au
        // chat que l'outil parle lui-même dans le fil.
        a.lockScreen = { [weak self] in self?.chatPanel.runTool("lock"); return "" }
        a.sleepDisplay = { [weak self] in self?.chatPanel.runTool("sleep-display"); return "" }
        a.setAppearance = { [weak self] which in self?.setSystemAppearance(which) ?? "" }
        a.screenshot = { [weak self] kind in
            let id = kind == "window" ? "capture-window" : (kind == "selection" ? "capture-zone" : "capture-screen")
            self?.chatPanel.runTool(id)
            return ""
        }
        a.startTimer = { [weak self] minutes, raw in self?.startCountdown(minutes, raw) ?? "" }
        a.webSearch = { q in
            guard let enc = q.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
                  let url = URL(string: "https://duckduckgo.com/?q=\(enc)") else {
                return "Je n'ai pas pu composer cette recherche."
            }
            NSWorkspace.shared.open(url)
            return "J'ouvre une recherche sur « \(q) »."
        }
        a.runAgent = { name, payload, reply in
            ScriptAgents.shared.run(name, payload: payload) { [weak self] out in
                guard out.ok else {
                    self?.mood(.sad, 3)
                    reply(out.error ?? "Le sous-agent a échoué.")
                    return
                }
                self?.mood(.proud, 2.6)
                var lines = [out.summary]
                for i in out.items.prefix(12) {
                    let mark = i.level == "warning" ? "⚠︎" : (i.level == "action" ? "▸" : "·")
                    lines.append("\(mark) \(i.title)" + (i.detail.isEmpty ? "" : " — \(i.detail)"))
                }
                if out.items.count > 12 {
                    lines.append("… et \(out.items.count - 12) de plus.")
                }
                reply(lines.joined(separator: "\n"))
            }
        }
        a.listAgents = {
            let all = ScriptAgents.shared.discover()
            guard !all.isEmpty else {
                return "Aucun sous-agent installé. Ils vivent dans "
                    + "\(ScriptAgents.shared.dir.path)."
            }
            return "Sous-agents installés :\n"
                + all.map { "• \($0.title) — \($0.detail)" }.joined(separator: "\n")
        }
        // ── Voix et intentions (26.19) ──
        a.weatherForecast = { [weak self] late in
            guard let s = self else { return "" }
            let w = WeatherService.shared
            if let r = w.report, Date().timeIntervalSince(r.fetchedAt) < 60 * 60 {
                return Self.forecastLine(r)
            }
            let before = w.report?.fetchedAt
            w.refresh(city: s.state.weatherCity, force: true)
            var tries = 0
            Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { tm in
                tries += 1
                if w.report?.fetchedAt != before || !w.trouble.isEmpty || tries > 40 {
                    tm.invalidate()
                    if let r = w.report, w.trouble.isEmpty { late(Self.forecastLine(r)) } else { late(w.summary()) }
                }
            }
            return "Je regarde les prévisions pour \(s.state.weatherCity)…"
        }
        a.tasksReport = {
            let items = ReminderStore.shared.items
            guard !items.isEmpty else {
                return "Aucune tâche ni rappel. Dites par exemple « ajoute une tâche : acheter du pain »."
            }
            let todo = items.filter { $0.status == .todo }
            let doing = items.filter { $0.status == .doing }
            let done = items.filter { $0.status == .done }
            var txt = "\(todo.count) à faire, \(doing.count) en cours, \(done.count) terminée\(done.count > 1 ? "s" : "")."
            let next = (doing + todo).prefix(4).map { r in
                "• " + r.title + (r.status == .doing ? " (en cours)" : "") + (r.isAlarm ? " — \(r.whenLabel)" : "")
            }
            if !next.isEmpty { txt += "\n" + next.joined(separator: "\n") }
            return txt
        }
        a.addTask = { [weak self] title in
            guard let s = self else { return "" }
            guard !title.isEmpty else {
                return "Quel intitulé ? Dites par exemple « ajoute une tâche : appeler le garage »."
            }
            let r = ReminderStore.shared.addTask(title: title)
            s.remindersPanel.refresh()
            s.refreshReminderBadge()
            return "Tâche ajoutée : « \(r.title) », à faire."
        }
        a.setTaskStatus = { [weak self] phrase, raw in
            guard let s = self, let st = Reminder.Status(rawValue: raw) else { return "" }
            // La tâche dont l'intitulé apparaît le plus longuement dans la
            // phrase : « marque la tâche courses comme terminée » → « Courses ».
            let said = " " + BudToolManager.normalize(phrase) + " "
            let hit = ReminderStore.shared.items
                .filter { !$0.title.isEmpty && said.contains(" " + BudToolManager.normalize($0.title) + " ") }
                .max { $0.title.count < $1.title.count }
            guard let r = hit else {
                return "Je ne trouve pas cette tâche. Dites son intitulé, par exemple « marque la tâche courses comme terminée »."
            }
            ReminderStore.shared.setStatus(id: r.id, st)
            s.remindersPanel.refresh()
            s.refreshReminderBadge()
            return "« \(r.title) » : \(st.title.lowercased())."
        }
        a.homeReport = {
            let hub = SmartHomeHub.shared
            guard !hub.bridges.isEmpty else {
                return "Aucun pont domotique connecté. Onglet Maison → « Ajouter un pont » (TaHoma, Netatmo, Aqara)."
            }
            let devs = hub.devices
            guard !devs.isEmpty else {
                if let e = hub.errors.values.first { return "La maison ne répond pas : \(e)." }
                hub.refresh()
                return "Je n'ai encore lu aucun équipement : j'interroge la maison, redemandez dans un instant."
            }
            var parts: [String] = []
            let shutters = devs.filter { $0.kind == .shutter }
            if !shutters.isEmpty {
                let open = shutters.filter { ($0.position ?? 0) > 0 }.count
                parts.append("\(shutters.count) volet\(shutters.count > 1 ? "s" : "") (\(open) ouvert\(open > 1 ? "s" : ""))")
            }
            for t in devs.filter({ $0.kind == .thermostat }).prefix(3) {
                var l = "\(t.room.isEmpty ? t.name : t.room) \(String(format: "%.1f", t.measured ?? 0))°"
                if let sp = t.setpoint { l += " (consigne \(String(format: "%.1f", sp))°)" }
                parts.append(l)
            }
            let plugs = devs.filter { $0.kind == .plug }
            if !plugs.isEmpty {
                let on = plugs.filter { $0.isOn == true }.count
                parts.append("\(on) prise\(on > 1 ? "s" : "") allumée\(on > 1 ? "s" : "") sur \(plugs.count)")
            }
            let openings = devs.filter { $0.kind == .contact && $0.isOpen == true }
            if !openings.isEmpty { parts.append("ouvert : " + openings.map { $0.name }.joined(separator: ", ")) }
            var txt = "Maison : " + (parts.isEmpty ? "\(devs.count) équipements" : parts.joined(separator: ", ")) + "."
            let scenes = hub.scenes.map { $0.title }
            if !scenes.isEmpty { txt += "\nScènes : " + scenes.joined(separator: ", ") + "." }
            if devs.contains(where: { $0.stale }) { txt += "\nCertaines valeurs datent du dernier relevé réussi." }
            for (id, e) in hub.errors {
                let name = hub.bridges.first { $0.id == id }?.name ?? id
                txt += "\n⚠︎ \(name) : \(e)"
            }
            return txt
        }
        a.voiceMode = { which in
            let sp = VoiceSynthesizerManager.shared
            if let w = which, let m = VoiceReplyMode(rawValue: w) {
                sp.mode = m
                switch m {
                case .off:    return "Voix coupée : je réponds en texte seul."
                case .auto:   return "Voix automatique : je vous réponds à voix haute quand vous me parlez."
                case .always: return "Voix activée : je lis toutes mes réponses à voix haute."
                }
            }
            return "Réponses vocales : \(sp.mode.title.lowercased()). Voix : \(sp.voiceLabel)."
        }
        a.voiceRate = { delta in
            let sp = VoiceSynthesizerManager.shared
            if !sp.nudgeRate(delta) { return delta > 0 ? "Je parle déjà au plus vite." : "Je parle déjà au plus lent." }
            return delta > 0 ? "Je parle un peu plus vite." : "Je parle un peu plus lentement."
        }
        a.setWeatherCity = { [weak self] city in
            guard let s = self else { return "" }
            s.state.weatherCity = city
            s.state.weatherPlace = nil
            BudStore.shared.save(s.state)
            WeatherService.shared.pinned = nil
            WeatherService.shared.refresh(city: city, force: true)
            return "C'est fait : la météo suit désormais \(city)."
        }
        a.openSettings = { [weak self] in
            guard let s = self else { return "" }
            s.selectTab(s.tabSettings)
            return "Voici les réglages."
        }
        a.uninstallApp = { [weak self] in
            guard let s = self else { return "" }
            s.selectTab(s.tabClean)
            s.cleanPanel.chooseApp()
            return "Choisissez l'application à désinstaller : je vous montrerai tout ce qui partira à la Corbeille avant d'agir."
        }
        chatPanel.actions = a
    }

    // ═══════════ Les pastilles de l'aperçu ═══════════

    /// Ce qu'affiche une pastille. Tout doit tenir en quelques caractères :
    /// quatre capsules se partagent 470 pt, et une valeur tronquée vaut
    /// moins que pas de valeur du tout.
    private func chipValue(_ key: String, boot: VolumeInfo?, ext: Int, focus: String) -> String {
        switch key {
        case "disk":      return boot.map { formatBytes($0.free) } ?? "—"
        case "external":  return ext > 0 ? "\(ext)" : "—"
        case "agents":    return pendingAgents > 0 ? "\(pendingAgents)" : "—"
        case "focus":     return focus
        case "clock":     return clockString()
        case "battery":   return batteryShort()
        case "mail":      return lastUnread >= 0 ? "\(lastUnread)" : "—"
        case "reminders": return nextReminderShort()
        case "music":     return nowPlayingTitle.isEmpty
                                ? "—" : String(nowPlayingTitle.prefix(14))
        case "memory":    return memoryShort()
        case "weather":   return WeatherService.shared.report.map { "\(Int($0.temp.rounded()))°" } ?? "—"
        default:          return "—"
        }
    }

    /// « 87 % » ou « — » sur une machine sans batterie. La phrase complète
    /// de `batteryLine()` ne tiendrait pas dans une capsule.
    private func batteryShort() -> String {
        let out = runShell("/usr/bin/pmset", ["-g", "batt"])
        guard out.contains("InternalBattery"),
              let r = out.range(of: "[0-9]{1,3}%", options: .regularExpression) else { return "—" }
        return String(out[r])
    }

    /// L'heure du prochain rappel non fait, ou « — ».
    private func nextReminderShort() -> String {
        let due = ReminderStore.shared.alarms
            .filter { !$0.done }
            .sorted { $0.date < $1.date }
        guard let n = due.first else { return "—" }
        let f = DateFormatter(); f.locale = Locale(identifier: "fr_FR")
        f.dateFormat = Calendar.current.isDateInToday(n.date) ? "HH:mm" : "d MMM"
        return f.string(from: n.date)
    }

    /// Mémoire libre, en gigaoctets.
    private func memoryShort() -> String {
        let m = memoryStats()
        let free = m.total - m.used
        return free > 0 ? String(format: "%.1f Go", free / 1_073_741_824) : "—"
    }

    /// Les commandes du lecteur réduit.
    ///
    /// Chacune repousse la fermeture de l'aperçu : on ne veut pas qu'il
    /// se replie entre deux « suivant ». Lecture et pause changent l'icône
    /// tout de suite, sans attendre Musique — la relecture qui suit
    /// corrige si elle a refusé.
    private func playerAction(_ a: NotchChrome.PlayerAction) {
        holdUntil = Date().addingTimeInterval(12)
        switch a {
        case .previous:
            MusicBridge.previous()
        case .next:
            MusicBridge.next()
        case .toggle:
            // `playPause` lance Musique si elle est fermée : depuis « Rien
            // en lecture », le bouton fait donc ce qu'il promet.
            MusicBridge.playPause()
            chrome.musicPlaying.toggle()
        case .open:
            chrome.hidePlayer(instant: true)
            openPanel()
            selectTab(tabMusic)
            return
        case .close:
            chrome.hidePlayer()
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { [weak self] in
            self?.pollMusic()
        }
    }

    /// Le clic sur une pastille mène à ce qu'elle montre.
    private func openChip(_ index: Int) {
        let keys = PreviewChips.current(state)
        guard index >= 0, index < keys.count, let c = PreviewChips.chip(keys[index]) else {
            openPanel(); return
        }
        switch c.target {
        case "storage":   openPanel(); selectTab(tabStorage)
        case "agents":    setHubPage(.agents)
        case "mail":      openPanel(); selectTab(tabMail)
        case "reminders": openPanel(); selectTab(tabReminders)
        case "music":
            // Le lecteur réduit, sur place. Le grand panneau reste à un
            // clic : la pochette et le titre y mènent.
            chrome.showPlayer(fromChip: index)
            holdUntil = Date().addingTimeInterval(12)
            pollMusic()
        case "focus":     openPanel(); selectTab(tabFocus)
        case "weather":   openPanel(); selectTab(tabWeather)
        default:          openPanel()
        }
    }

    // ═══════════ Ce que BUD sait faire en plus, depuis le chat ═══════════

    /// Verrouille la session si le Mac en offre le moyen, et dit
    /// honnêtement ce qui s'est passé sinon : mettre l'écran en veille
    /// n'est un verrouillage que si le réglage du mot de passe le veut.
    private func lockScreenNow() -> String {
        let cg = "/System/Library/CoreServices/Menu Extras/User.menu/Contents/Resources/CGSession"
        if FileManager.default.isExecutableFile(atPath: cg) {
            runShell(cg, ["-suspend"])
            return "Session verrouillée."
        }
        runShell("/usr/bin/pmset", ["displaysleepnow"])
        return "Écran mis en veille. Le verrouillage dépend de votre réglage "
            + "« demander le mot de passe après la mise en veille »."
    }

    private func setSystemAppearance(_ which: String) -> String {
        let value: String
        switch which {
        case "dark":  value = "true"
        case "light": value = "false"
        default:      value = "not dark mode"
        }
        runShell("/usr/bin/osascript",
                 ["-e", "tell application \"System Events\" to tell appearance preferences "
                      + "to set dark mode to \(value)"])
        let label = which == "dark" ? "sombre" : (which == "light" ? "clair" : "basculée")
        return "Apparence système : \(label). Sans effet ? Autorisez BUD dans "
            + "Confidentialité et sécurité → Automatisation."
    }

    private func startCountdown(_ minutes: Int, _ raw: String) -> String {
        countdown?.invalidate()
        let fires = Date().addingTimeInterval(TimeInterval(minutes * 60))
        countdown = Timer.scheduledTimer(withTimeInterval: TimeInterval(minutes * 60),
                                         repeats: false) { [weak self] _ in
            self?.coucou("C'est l'heure", "Vous m'aviez dit : « \(String(raw.prefix(70))) »",
                         hold: 8, sound: true)
        }
        let f = DateFormatter(); f.locale = Locale(identifier: "fr_FR"); f.dateFormat = "HH:mm"
        return "Entendu — je vous préviens à \(f.string(from: fires))."
    }

    // ═══════════ Agents ═══════════

    /// La file a changé. Une demande externe nouvelle s'affiche dans le
    /// notch (Autoriser / Refuser) comme avant ; une demande d'un agent du
    /// Flux est annoncée, et se tranche dans la section Agents ou le Flux.
    private func approvalsChanged(_ list: [PendingApproval], _ fresh: PendingApproval?) {
        pendingAgents = list.count
        refreshAgentBadges()
        agentsPanel.refresh()
        let externals = list.filter { if case .external = $0.origin { return true }; return false }
        if externals.isEmpty {
            frontRequest = nil
            approvalBar.isHidden = true
            if notchState == .approval && firingReminder == nil { setState(.collapsed) }
        }
        guard state.agentAlerts, let p = fresh else { return }
        switch p.origin {
        case .external(let r):
            showApproval(r)
        case .flux, .standalone:
            let n = p.request?.items.count ?? 0
            coucou("Validation demandée · \(p.source)",
                   "\(p.title) — \(n) élément\(n > 1 ? "s" : "") à examiner dans Agents", hold: 6,
                   sound: state.soundEnabled && state.agentSound)
            if state.notifyEnabled { notify("Validation demandée · \(p.source)", p.title) }
        }
    }

    private func showApproval(_ r: AgentRequest) {
        frontRequest = r
        approveBtn.title = "Autoriser"
        approveBtn.iconName = "checkmark"
        rejectBtn.title = "Refuser"
        rejectBtn.iconName = "xmark"
        detailBtn.title = "Détails"
        avatar?.react()
        if state.notifyEnabled { notify(r.title, "\(r.source) · \(r.detail)") }
        guard state.notchEnabled, notchState != .open else { return }
        chrome.greeting = r.title
        chrome.subtitle = r.detail.isEmpty ? r.source : "\(r.source) · \(r.detail)"
        chrome.mono = (r.path ?? "").isEmpty ? r.source
                    : URL(fileURLWithPath: r.path!).lastPathComponent
        holdUntil = Date().addingTimeInterval(120)
        setState(.approval)
        if state.soundEnabled && state.agentSound { NSSound(named: NSSound.Name("Glass"))?.play() }
    }

    private func refreshAgentBadges() {
        pendingAgents = ApprovalManager.shared.pending.count
        avatar?.alertCount = pendingAgents
        chrome.alertCount = pendingAgents
        if sidebarItems.indices.contains(tabAgents) { sidebarItems[tabAgents].badgeCount = pendingAgents }
        chrome.needsDisplay = true
        menuBar?.setBadge(pendingAgents)
    }

    // ═══════════ Capture ═══════════

    @objc private func showCapture() { capture.present() }

    private func handleCapture(_ text: String, _ target: CaptureWindow.CaptureTarget) {
        switch target {
        case .clipboard:
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
            if state.pasteToFrontApp {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                    if !pasteIntoFrontApp() {
                        self.coucou("Collage impossible", "Autorisez BUD dans Confidentialité → Accessibilité.", hold: 5)
                    }
                }
            }
            coucou("Capturé", "Texte copié dans le presse-papiers.", hold: 2.5, sound: false)
        case .note:
            QuickNotesStore.shared.append(text)
            state.notes = state.notes.isEmpty ? text : text + "\n\n" + state.notes
            BudStore.shared.save(state)
            notesView?.string = state.notes
            updateNotesCount()
            coucou("Note ajoutée", String(text.prefix(60)), hold: 3, sound: false)
        case .snippet:
            let title = String(text.split(separator: "\n").first ?? "Snippet").trimmingCharacters(in: .whitespaces)
            SnippetStore.shared.add(Snippet(title: String(title.prefix(32)), body: text))
            snippetsPanel.refresh()
            coucou("Snippet enregistré", String(title.prefix(60)), hold: 3, sound: false)
        }
    }

    // ═══════════ Glisser-déposer ═══════════

    // ═══════════ Dépôt de fichiers ═══════════

    private func dragEnter(_ urls: [URL]) {
        if !dragging {
            dragging = true
            // Un fichier au-dessus de BUD : pupilles dilatées, halo qui bat.
            BudAvatarController.shared.hold(.dragTarget, source: "drop")
            chrome.dropActive = true
            approvalBar.isHidden = true
            holdUntil = Date().addingTimeInterval(60)
            if notchState == .collapsed { setState(.glance) }
        }
        // Un dossier compte pour ses fichiers du premier niveau : utile au
        // rangement, et rapide même pour un gros dossier.
        dropTargets.files = DropSorter.expand(urls).files
        dropTargets.defaultAction = DropAction(rawValue: state.dropAction) ?? .sort
        dropTargets.frame = host.bounds.insetBy(dx: ear, dy: 0)
        dropTargets.isHidden = false
        host.addSubview(dropTargets, positioned: .above, relativeTo: nil)
    }

    private func dragMove(_ p: NSPoint) {
        // BUD suit le fichier des yeux.
        BudAvatarController.shared.setDragPoint(panel.convertPoint(toScreen: host.convert(p, to: nil)))
        guard !dropTargets.isHidden else { return }
        dropTargets.frame = host.bounds.insetBy(dx: ear, dy: 0)
        dropTargets.track(host.convert(p, to: dropTargets))
    }

    private func dragExit() {
        dragging = false
        BudAvatarController.shared.hold(nil, source: "drop")
        BudAvatarController.shared.setDragPoint(nil)
        chrome.dropActive = false
        dropTargets.isHidden = true
        holdUntil = Date().addingTimeInterval(0.4)
    }

    /// Le dépôt : l'action visée, sinon celle par défaut. Si celle par
    /// défaut ne s'applique pas (« OCR » sur une archive), le rangement
    /// prend le relais, et on le dit.
    private func handleDrop(_ urls: [URL], at p: NSPoint) {
        let local = host.convert(p, to: dropTargets)
        let aimed = dropTargets.action(at: local)
        // Lâché sur une tuile grisée : on ne fait pas autre chose à la
        // place (l'action par défaut, le rangement) — on dit pourquoi.
        let grey = aimed == nil ? dropTargets.tile(at: local) : nil
        dragExit()
        let expanded = DropSorter.expand(urls)
        let files = expanded.files
        guard !files.isEmpty else {
            coucou("✕ Rien à traiter",
                   expanded.keptFolders > 0 ? "Ce dossier ne contient que des sous-dossiers : rien n'est déplacé."
                                            : "Aucun fichier lisible dans ce dépôt.", hold: 4)
            mood(.sad, 3)
            return
        }
        if let g = grey, let why = g.unavailable(for: files) {
            coucou("\(g.title) impossible", "\(why) — rien n'a été fait.", hold: 4)
            mood(.confused, 2)
            return
        }
        var action = aimed ?? DropAction(rawValue: state.dropAction) ?? .sort
        if let why = action.unavailable(for: files) {
            setStatus("\(action.title) : \(why) — rangement à la place")
            action = .sort
        }
        if action == .sort { sortDropped(files, keptFolders: expanded.keptFolders); return }
        perform(action, on: files)
    }

    private func perform(_ action: DropAction, on files: [URL]) {
        switch action {
        case .sort:
            sortDropped(files)
        case .analyze:
            // Le rapport s'affiche dans le chat (partagé avec la pilule).
            openPanel()
            selectTab(tabChat)
            let picked = Array(files.prefix(3))
            for f in picked { chatPanel.analyzeFile(f) }
            if files.count > picked.count {
                chatPanel.announce("J'analyse les 3 premiers fichiers sur \(files.count) ; déposez les autres ensuite.")
            }
            BudAgentManager.shared.onExpression?(.happy, 2)
        case .ocr, .merge, .compress:
            let fk = FileToolkitAgent.shared
            guard fk.accept(files: files), let op = action.fileOp else {
                coucou("✕ Échec", "Ces fichiers ne sont ni des PDF ni des images.", hold: 4)
                mood(.sad, 3)
                return
            }
            fk.op = op
            // L'agent tourne sous son nœud du Flux ; BUDs au travail pendant,
            // puis l'expression du vrai résultat (gérée par le gestionnaire).
            BudAgentManager.shared.run(fk.id) { [weak self] r in
                guard let s = self else { return }
                let ok = r.status == .success || r.status == .warning
                s.coucou(ok ? "✓ \(action.title)" : "✕ Échec", r.headline, hold: 6, push: true)
                if let u = r.outputURL, ok { NSWorkspace.shared.activateFileViewerSelecting([u]) }
            }
        case .flow:
            guard FileToolkitAgent.shared.accept(files: files) else {
                coucou("✕ Échec", "Le Flux reçoit des PDF ou des images.", hold: 4)
                mood(.sad, 3)
                return
            }
            let n = files.filter { FileToolkitAgent.usable($0) }.count
            openPanel()
            selectTab(tabFlow)
            flowPanel.focus(agent: FileToolkitAgent.shared.id)
            BudAgentManager.shared.onExpression?(.happy, 2)
            setStatus("\(n) fichier\(n > 1 ? "s" : "") dans le Flux — choisissez l'action")
        }
    }

    /// Range les fichiers déposés, sous le nœud « Nettoyage & Rangement »
    /// du Flux. Les règles (premier niveau des dossiers, paquets entiers,
    /// emplacements système intouchables, déjà rangés non renommés…) sont
    /// dans DropSorter. Les déplacements se font hors du fil principal ;
    /// chaque échec garde sa vraie raison.
    private func sortDropped(_ files: [URL], keptFolders: Int = 0) {
        let monthFmt = DateFormatter()
        monthFmt.locale = Locale(identifier: "fr_FR")
        monthFmt.dateFormat = "yyyy-MM"
        let month = state.sortByMonth ? monthFmt.string(from: Date()) : nil
        let root = sortRootURL

        let started = BudAgentManager.shared.runTask("cleanup", title: "Rangement", then: { [weak self] r in
            guard let s = self else { return }
            let ok = r.status == .success || r.status == .warning
            s.coucou(ok ? r.headline : "✕ Échec du rangement", ok ? "" : r.headline, hold: 6, push: true)
        }) { [weak self] ctx, done in
            DispatchQueue.global(qos: .userInitiated).async {
                var o = DropSorter.sort(files, into: root, month: month, category: { categoryFor($0).name },
                                        progress: { i, f in ctx.progress("\(i + 1)/\(files.count) · \(f.lastPathComponent)") })
                o.keptFolders = keptFolders
                DispatchQueue.main.async {
                    guard let s = self else { return }
                    done(s.sortResult(o, root: root))
                }
            }
        }
        if !started {
            // Un rangement déjà en cours : on le dit, au lieu de ne rien faire.
            coucou("Rangement déjà en cours", "Redéposez les fichiers quand il sera terminé.", hold: 4)
        }
    }

    private func sortResult(_ o: SortOutcome, root: URL) -> AgentResult {
        let moves = o.moves
        let summary = o.counts.sorted { $0.value > $1.value }
            .map { "\($0.value) \($0.key.lowercased())" }.joined(separator: ", ")
        if !moves.isEmpty {
            lastMoves = moves
            state.sortedCount += moves.count
            BudStore.shared.save(state)
            let hm = DateFormatter(); hm.dateFormat = "HH:mm"
            for m in moves.prefix(6) {
                sortLog.insert("\(hm.string(from: Date())) · \(m.to.lastPathComponent) → \(m.to.deletingLastPathComponent().lastPathComponent)\(m.copied ? " (copié)" : "")", at: 0)
            }
            if sortLog.count > 30 { sortLog.removeLast(sortLog.count - 30) }
            refreshSortUI()
            storagePanel.refresh()
        }
        var cards = o.counts.sorted { $0.value > $1.value }.prefix(3).map { c in
            BudCard(icon: "folder.fill", title: c.key.uppercased(), value: "\(c.value)",
                    detail: "rangé\(c.value > 1 ? "s" : "") dans \(c.key)", tint: DropAction.sort.tint,
                    open: { _ in NSWorkspace.shared.open(root.appendingPathComponent(c.key)) })
        }
        let copies = moves.filter { $0.copied }.count
        if copies > 0 {
            cards.append(BudCard(icon: "doc.on.doc", title: "COPIÉS", value: "\(copies)",
                                 detail: "source en lecture seule : l'original n'a pas bougé", tint: TH.accent))
        }
        var notes: [String] = []
        if o.alreadySorted > 0 { notes.append("\(o.alreadySorted) déjà rangé\(o.alreadySorted > 1 ? "s" : "")") }
        if o.keptFolders > 0 { notes.append("\(o.keptFolders) sous-dossier\(o.keptFolders > 1 ? "s" : "") laissé\(o.keptFolders > 1 ? "s" : "") entier\(o.keptFolders > 1 ? "s" : "")") }
        if !o.skipped.isEmpty {
            notes.append("\(o.skipped.count) laissé\(o.skipped.count > 1 ? "s" : "") en place")
            cards.append(BudCard(icon: "hand.raised.fill", title: "LAISSÉS EN PLACE", value: "\(o.skipped.count)",
                                 detail: "\(o.skipped[0].name) : \(o.skipped[0].why)", tint: warnColor))
        }
        if let e = o.errors.first {
            cards.append(BudCard(icon: "exclamationmark.triangle.fill", title: "ÉCHECS",
                                 value: "\(o.errors.count)", detail: e, tint: dangerColor))
        }
        let tail = notes.isEmpty ? "" : " · " + notes.joined(separator: ", ")
        if moves.isEmpty {
            if o.errors.isEmpty {
                // Rien à faire n'est pas un échec : tout était déjà rangé, ou à protéger.
                let why = o.skipped.first.map { "\($0.name) : \($0.why)" } ?? "tout est déjà à sa place"
                return AgentResult(status: o.alreadySorted > 0 && o.skipped.isEmpty ? .success : .warning,
                                   expression: .neutral, headline: "Rien à déplacer : \(why)\(tail).", cards: cards, hold: 5)
            }
            return AgentResult(status: .failure, expression: .sad,
                               headline: "✕ Rien n'a pu être rangé : \(o.errors[0])", cards: cards, hold: 5)
        }
        let n = moves.count
        if !o.errors.isEmpty {
            return AgentResult(status: .warning, expression: .annoyed,
                               headline: "\(n) rangé\(n > 1 ? "s" : "") (\(summary)), \(o.errors.count) en échec\(tail)",
                               cards: cards, hold: 5)
        }
        return AgentResult(status: o.skipped.isEmpty ? .success : .warning, expression: .happy,
                           headline: "✓ \(n) fichier\(n > 1 ? "s" : "") rangé\(n > 1 ? "s" : "") : \(summary)\(tail)",
                           cards: cards, hold: 4)
    }

    private func undoSort() {
        guard !lastMoves.isEmpty else { return }
        let moves = lastMoves
        lastMoves.removeAll()
        refreshSortUI()
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let r = DropSorter.undo(moves)
            DispatchQueue.main.async {
                guard let s = self else { return }
                s.state.sortedCount = max(0, s.state.sortedCount - r.restored)
                BudStore.shared.save(s.state)
                s.sortLog.insert("Rangement annulé · \(r.restored) fichier(s) remis en place" +
                                 (r.errors.isEmpty ? "" : " · \(r.errors.count) en échec"), at: 0)
                s.refreshSortUI()
                s.storagePanel.refresh()
                if let e = r.errors.first {
                    s.coucou("Annulation partielle", "\(r.restored) remis en place. \(e)", hold: 6)
                } else {
                    s.setStatus("\(r.restored) fichier(s) restaurés")
                }
            }
        }
    }

    private func refreshSortUI() {
        let short = sortRootURL.path.replacingOccurrences(
            of: FileManager.default.homeDirectoryForCurrentUser.path, with: "~")
        sortPathLabel?.stringValue = short
        sortStatsLabel?.stringValue = "\(state.sortedCount) fichier(s) rangés depuis l'installation"
        sortHero?.set(trailing: state.sortedCount > 0 ? "\(state.sortedCount) rangés" : "")
        monthRow?.setOn(state.sortByMonth, animated: false)
        undoBtn?.enabledFlag = !lastMoves.isEmpty
        for (i, l) in sortLogLabels.enumerated() { l.stringValue = i < sortLog.count ? sortLog[i] : "" }
    }

    private func chooseSortRoot() {
        let p = NSOpenPanel()
        p.canChooseDirectories = true
        p.canChooseFiles = false
        p.canCreateDirectories = true
        p.prompt = "Choisir"
        p.message = "Dossier où BUD rangera les fichiers déposés"
        NSApp.activate(ignoringOtherApps: true)
        if p.runModal() == .OK, let u = p.url {
            state.sortRoot = u.path
            BudStore.shared.save(state)
            refreshSortUI()
        }
    }

    private func openSortRoot() {
        try? FileManager.default.createDirectory(at: sortRootURL, withIntermediateDirectories: true)
        NSWorkspace.shared.open(sortRootURL)
    }

    private func toggleMonth() {
        state.sortByMonth.toggle()
        BudStore.shared.save(state)
        refreshSortUI()
    }

    // ═══════════ Le hub du notch : Aperçu · Agents · Chat ═══════════

    /// Ouvre l'aperçu directement sur une page (raccourci, pastille).
    private func openHub(_ p: NotchHub.Page) {
        guard state.notchEnabled, notchState != .open else { return }
        if notchState == .glance { setHubPage(p); return }
        do {
            let g = timeGreeting()
            chrome.greeting = g.0
            chrome.subtitle = longDateString() + " · " + clockString()
            refreshChips()
            hubPage = p
            chrome.hubPage = p.rawValue
            notchHub.setPage(p)
            setState(.glance)
            hubActivity()
            if p == .chat { focusHubChat() }
        }
    }

    /// Change de page : l'île prend la taille de la nouvelle page sur un
    /// ressort, puis la page arrive en fondu.
    private func setHubPage(_ p: NotchHub.Page) {
        guard notchState == .glance else {
            if notchState != .open { openHub(p) }
            return
        }
        guard p != hubPage else { return }
        let before = sizeGlance
        hubPage = p
        chrome.hubPage = p.rawValue
        chrome.hidePlayer(instant: true)
        notchHub.setPage(p)
        hubActivity()
        let after = sizeGlance
        let growing = after.height > before.height
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = growing ? 0.42 : 0.30
            ctx.timingFunction = growing ? CAMediaTimingFunction(controlPoints: 0.32, 1.18, 0.42, 1.0)
                                         : CAMediaTimingFunction(controlPoints: 0.45, 0.0, 0.2, 1.0)
            self.panel.animator().setFrame(self.frameFor(.glance), display: true)
        }, completionHandler: { [weak self] in
            self?.backdrop.needsLayout = true
            self?.chrome.needsDisplay = true
        })
        if p == .chat { focusHubChat() }
    }

    /// Le champ du chat prend le clavier : le panneau devient la fenêtre
    /// clé (sans activer BUD, il reste « non activant »).
    private func focusHubChat() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
            guard let s = self, s.notchState == .glance, s.hubPage == .chat else { return }
            s.panel.makeKeyAndOrderFront(nil)
            s.notchHub.chatView.focus()
        }
    }

    /// Comme Coucou : ouvert sur Agents ou Chat, l'aperçu ne se replie
    /// qu'après 60 s sans rien faire, même si la souris s'en va.
    private func hubActivity() {
        guard hubPage != .overview else { return }
        holdUntil = max(holdUntil, Date().addingTimeInterval(60))
    }

    private func refreshHubCounts() {
        let m = BudAgentManager.shared
        let running = m.agents.filter { m.state($0.id).status == .running }.count
        let waiting = pendingAgents + m.agents.filter { m.state($0.id).status == .needsApproval }.count
        notchHub?.setCounts(running: running, waiting: waiting)
    }

    /// Les agents qui travaillent s'allument dans l'aile droite du notch.
    private func refreshRunningAgents() {
        let m = BudAgentManager.shared
        let running = m.agents.filter { m.state($0.id).status == .running }
        let ids = running.map { $0.id }
        if ids != runningIDs {
            runningIDs = ids
            chrome?.runningTints = running.map { $0.tint }
        }
        if notchState == .glance { refreshHubCounts() }
    }

    // ═══════════ États du notch ═══════════

    private func setState(_ s: NotchState, animated: Bool = true) {
        guard notchState != s else { return }
        let opening = (s == .open)
        peeking = false
        chrome.peeking = false
        notchState = s
        // En mode pilule, le panneau n'apparaît que déplié, et se range
        // une fois replié.
        if state.pillMode {
            if opening {
                panel.orderFrontRegardless()
            } else if s == .collapsed {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.32) { [weak self] in
                    guard let me = self, me.state.pillMode, me.notchState == .collapsed else { return }
                    me.panel.orderOut(nil)
                    me.pill?.chat?.claimVoice()
                }
            }
            if opening { chatPanel.claimVoice() }
        }
        chrome.state = s
        // Le grand panneau se ferme : une écoute en cours s'arrête avec lui,
        // micro coupé sur-le-champ.
        if s != .open { MusicRecognitionService.shared.cancel() }
        // L'aperçu porte l'en-tête à onglets ; replié, il revient à l'Aperçu.
        if s != .glance && hubPage != .overview {
            hubPage = .overview
            notchHub.setPage(.overview)
            chrome.hubPage = 0
        }
        chrome.hubHeader = s == .glance ? NotchHub.headerH : 0
        // Replié : le champ du chat rend le clavier à l'application d'avant.
        if s == .collapsed, panel.firstResponder is NSTextView { panel.makeFirstResponder(nil) }
        notchHub.isHidden = (s != .glance)
        if s == .glance {
            refreshHubCounts()
            notchHub.startAnimating()
        } else {
            notchHub.stopAnimating()
        }
        // Le lecteur réduit n'existe que dans l'aperçu. Rouvert plus tard,
        // l'aperçu retrouve ses pastilles, pas un lecteur à demi replié.
        if s != .glance { chrome.hidePlayer(instant: true) }
        backdrop.radius = radiusFor(s)

        if !opening { content.isHidden = true }
        approvalBar.isHidden = (s != .approval)
        chrome.needsDisplay = true

        let target = frameFor(s)
        if animated {
            // Comme l'île de Coucou : elle grandit sur un ressort qui dépasse
            // à peine sa taille, et se replie sans rebond, plus vite.
            let growing = target.width * target.height > panel.frame.width * panel.frame.height
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = growing ? (opening ? 0.46 : 0.40) : 0.30
                ctx.timingFunction = growing ? CAMediaTimingFunction(controlPoints: 0.32, 1.18, 0.42, 1.0)
                                             : CAMediaTimingFunction(controlPoints: 0.45, 0.0, 0.2, 1.0)
                self.panel.animator().setFrame(target, display: true)
            }, completionHandler: { [weak self] in
                guard let self = self else { return }
                if self.notchState == .open {
                    self.content.frame = NSRect(x: self.ear, y: 0, width: self.sizeOpen.width, height: self.sizeOpen.height)
                    // Le contenu arrive une fois l'île ouverte, en fondu.
                    self.content.alphaValue = 0
                    self.content.isHidden = false
                    NSAnimationContext.runAnimationGroup { c in
                        c.duration = 0.22
                        c.timingFunction = CAMediaTimingFunction(name: .easeOut)
                        self.content.animator().alphaValue = 1
                    }
                    self.panel.makeKeyAndOrderFront(nil)
                    NSApp.activate(ignoringOtherApps: true)
                    self.avatar.wave()
                }
                self.backdrop.needsLayout = true
                self.chrome.needsDisplay = true
            })
        } else {
            panel.setFrame(target, display: true)
            content.frame = NSRect(x: ear, y: 0, width: sizeOpen.width, height: sizeOpen.height)
            content.isHidden = !opening
            backdrop.needsLayout = true
        }
    }

    private func hover(_ inside: Bool) {
        guard state.notchEnabled else { return }
        if inside {
            if notchState == .collapsed {
                if let r = AgentCenter.shared.requests.last, pendingAgents > 0 {
                    showApproval(r)
                } else {
                    // D'abord BUD sort la tête et salue ; l'aperçu ne s'ouvre
                    // que si la souris reste un instant — passer devant le
                    // notch pour aller au menu n'ouvre plus rien.
                    setPeek(true)
                    chrome.sprite.wave()
                    chrome.avatarView?.wave()
        chrome.avatarView?.wave()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { [weak self] in
                        guard let s = self, s.peeking, s.notchState == .collapsed, s.mouseInside() else { return }
                        let g = timeGreeting()
                        s.chrome.greeting = g.0
                        s.chrome.subtitle = longDateString() + " · " + clockString()
                        s.refreshChips()
                        s.setState(.glance)
                    }
                }
            }
        } else if peeking {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
                guard let s = self, s.peeking, !s.mouseInside() else { return }
                s.setPeek(false)
            }
        } else if (notchState == .glance || notchState == .approval) && Date() > holdUntil {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
                guard let self = self, self.notchState != .open, self.notchState != .collapsed,
                      !self.dragging else { return }
                if !self.mouseInside() && Date() > self.holdUntil { self.setState(.collapsed) }
            }
        }
    }

    private func mouseInside() -> Bool { panel.frame.contains(NSEvent.mouseLocation) }

    /// L'île replié s'écarte (ou se resserre) de quelques points.
    private func setPeek(_ on: Bool) {
        guard peeking != on, notchState == .collapsed else { return }
        peeking = on
        chrome.peeking = on
        let target = frameFor(.collapsed)
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = on ? 0.32 : 0.24
            ctx.timingFunction = on ? CAMediaTimingFunction(controlPoints: 0.32, 1.25, 0.42, 1.0)
                                    : CAMediaTimingFunction(controlPoints: 0.45, 0.0, 0.2, 1.0)
            panel.animator().setFrame(target, display: true)
        }
        backdrop.needsLayout = true
        chrome.needsDisplay = true
    }

    /// Suit un clic fait hors de BUD panneau ouvert. Relâché sans glisser :
    /// c'est un clic, BUD se replie. Bouton tenu et presse-papiers de glisser
    /// renouvelé avec des fichiers : c'est un glisser, BUD reste ouvert pour
    /// recevoir le dépôt, et ne se replie qu'une fois le glisser fini ailleurs.
    private func watchOutsidePress(token: Int, dragStart: Int, since: Date) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { [weak self] in
            guard let s = self, s.outsidePressToken == token, s.notchState == .open else { return }
            let held = NSEvent.pressedMouseButtons & 1 != 0
            let pb = NSPasteboard(name: .drag)
            let fileDrag = pb.changeCount != dragStart
                && (pb.types?.contains(.fileURL) ?? false)
            if held {
                // Encore tenu : on attend la fin, sans limite tant qu'un
                // glisser de fichiers est en cours, 30 s sinon.
                if fileDrag || Date().timeIntervalSince(since) < 30 {
                    s.watchOutsidePress(token: token, dragStart: dragStart, since: since)
                }
                return
            }
            // Relâché. Un dépôt sur BUD l'a déjà traité ; sinon on se replie.
            if fileDrag {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                    guard s.outsidePressToken == token, !s.dragging, !s.mouseInside() else { return }
                    s.collapse()
                }
            } else if !s.mouseInside() {
                s.collapse()
            }
        }
    }

    private func notchClicked() {
        if notchState == .approval { return }   // les boutons de la carte gèrent le clic
        // Toucher BUD pendant qu'il parle le fait taire.
        if VoiceSynthesizerManager.shared.isSpeaking { VoiceSynthesizerManager.shared.stop(); return }
        openPanel()
    }

    private func openPanel() {
        holdUntil = .distantPast
        setState(.open)
        if pendingAgents > 0 { selectTab(tabAgents) }
    }

    @objc private func collapse() { setState(.collapsed) }
    @objc private func togglePanel() { notchState == .open ? collapse() : openPanel() }

    private func coucou(_ title: String, _ sub: String, hold: TimeInterval = 4.0,
                        sound: Bool = true, push: Bool = false) {
        avatar?.react()
        setStatus(title)
        if state.notifyEnabled && push { notify(title, sub) }
        // En mode pilule, c'est elle qui annonce.
        if state.pillMode, let p = pill {
            p.notice(title, sub, hold: hold)
            if state.soundEnabled && sound { NSSound(named: NSSound.Name("Glass"))?.play() }
            return
        }
        guard state.notchEnabled, notchState != .open, notchState != .approval else { return }
        chrome.greeting = title
        chrome.subtitle = sub
        refreshChips()
        holdUntil = Date().addingTimeInterval(hold)
        setState(.glance)
        chrome.wave()
        if state.soundEnabled && sound { NSSound(named: NSSound.Name("Glass"))?.play() }
    }

    private func refreshChips() {
        var focusTxt = "—"
        var ratio: CGFloat = 0
        if phase != .idle, let end = phaseEnd {
            let s = max(0, Int(end.timeIntervalSinceNow))
            focusTxt = String(format: "%02d:%02d", s / 60, s % 60)
            let total = Double((phase == .focus ? state.focusMinutes : state.breakMinutes) * 60)
            ratio = CGFloat(max(0, min(1, 1 - Double(s) / max(1, total))))
        }
        let vols = scanVolumes()
        let boot = vols.first { $0.isBoot } ?? vols.first
        let ext = vols.filter { !$0.isBoot }.count
        // L'heure de l'entête était posée une seule fois, à l'ouverture de
        // l'aperçu, tandis que la pastille se rafraîchissait chaque seconde :
        // après une minute de survol, les deux affichaient une minute
        // différente. Une seule écriture, au même instant, pour les deux.
        if notchState == .glance {
            chrome.subtitle = longDateString() + " · " + clockString()
        }

        chrome.chips = PreviewChips.current(state).map { key -> (String, String, NSColor?) in
            guard let c = PreviewChips.chip(key) else { return ("questionmark", "—", nil) }
            var icon = c.icon
            if key == "weather", let r = WeatherService.shared.report { icon = r.condition.symbol }
            return (icon, chipValue(key, boot: boot, ext: ext, focus: focusTxt), c.color)
        }
        chrome.progress = ratio
        if pendingAgents > 0 { chrome.badge = dangerColor }
        else if let b = boot, b.freePercent <= state.lowDiskThreshold { chrome.badge = warnColor }
        else if phase == .focus { chrome.badge = TH.accent }
        else { chrome.badge = nil }
    }

    @objc private func screenChanged() {
        panel.setFrame(frameFor(notchState), display: true)
        backdrop.needsLayout = true
    }

    @objc private func volumesChanged(_ n: Notification) {
        storagePanel?.refresh(animated: true)
        refreshChips()
        if let p = (n.userInfo?["NSDevicePath"] as? String) {
            let mounted = (n.name == NSWorkspace.didMountNotification)
            coucou(mounted ? "Volume monté" : "Volume éjecté",
                   URL(fileURLWithPath: p).lastPathComponent, hold: 3, sound: false)
        }
    }

    // ═══════════ Moniteurs ═══════════

    private func installMonitors() {
        NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
            guard let self = self else { return e }
            // ⌘⌃F : le Workspace plein écran (Flux, ou Courrier si c'est
            // l'onglet ouvert) — et de nouveau pour en sortir.
            let mods = e.modifierFlags.intersection(.deviceIndependentFlagsMask)
            if mods == [.command, .control], e.charactersIgnoringModifiers?.lowercased() == "f" {
                BudWorkspaceWindowController.toggle()
                return nil
            }
            if e.keyCode == 53 && self.notchState == .open { self.collapse(); return nil }
            return self.handleHotkey(e) ? nil : e
        }
        NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] e in
            _ = self?.handleHotkey(e)
        }
        // Un clic ailleurs referme BUD — sauf s'il commence un glisser de
        // fichiers : c'était le défaut qui empêchait de déposer sur le Flux,
        // puisque saisir un fichier dans le Finder repliait le panneau.
        NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] e in
            guard let self = self, self.notchState == .open else { return }
            if e.type == .rightMouseDown { self.collapse(); return }
            self.outsidePressToken += 1
            let token = self.outsidePressToken
            let dragStart = NSPasteboard(name: .drag).changeCount
            self.watchOutsidePress(token: token, dragStart: dragStart, since: Date())
        }
    }

    /// Les raccourcis ne sont plus écrits en dur : on compare l'événement
    /// à ce que l'utilisateur a choisi, action par action.
    private func handleHotkey(_ e: NSEvent) -> Bool {
        // ⌘C, ⌘V, ⌘X, ⌘A, ⌘Z… appartiennent au champ qui a le focus.
        if StandardEditing.isReserved(e) { return false }
        let mods = e.modifierFlags.intersection([.command, .option, .control, .shift])
        guard !mods.intersection([.command, .control, .option]).isEmpty,
              let ch = e.charactersIgnoringModifiers?.lowercased(), !ch.isEmpty else { return false }

        for action in Shortcuts.actions {
            guard let (m, c) = Shortcuts.decode(Shortcuts.current(action.key, in: state)),
                  c == ch, m == mods else { continue }
            run(shortcut: action.key)
            return true
        }
        return false
    }

    private func run(shortcut key: String) {
        switch key {
        case "panel":     togglePanel()
        case "hello":     sayHello()
        case "focus":     toggleFocus()
        case "capture":   showCapture()
        case "voice" where state.pillMode:
            let p = ensurePill(); p.expand(); p.chat?.startDictation()
        case "chat" where state.pillMode:
            ensurePill().focusField()
        case "voice":     openPanel(); selectTab(tabChat); chatPanel.startDictation()
        case "chat" where state.notchEnabled && notchState != .open:
            openHub(.chat)
        case "chat":      openPanel(); selectTab(tabChat)
        case "mail":      openPanel(); selectTab(tabMail)
        case "reminders": openPanel(); selectTab(tabReminders)
        case "agents" where state.notchEnabled && notchState != .open && pendingAgents == 0:
            openHub(.agents)
        case "agents":    openPanel(); selectTab(tabAgents)
        case "phone":     openPanel(); selectTab(tabPhone)
        default: break
        }
    }

    // ═══════════ Menu ═══════════

    private func buildStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let img = NSImage(systemSymbolName: "face.smiling", accessibilityDescription: "BUD") {
            img.isTemplate = true
            statusItem.button?.image = img
        } else {
            statusItem.button?.title = "BUD"
        }
        let menu = NSMenu()
        menu.delegate = self
        func add(_ key: String, _ title: String, _ sel: Selector?) {
            let it = NSMenuItem(title: title, action: sel, keyEquivalent: "")
            it.target = self
            menu.addItem(it)
            menuItems[key] = it
        }
        add("toggle", "Ouvrir le tableau de bord", #selector(togglePanel))
        add("capture", "Capture rapide…", #selector(showCapture))
        add("agents", "Demandes des agents", #selector(openAgentsTab))
        add("focus", "Démarrer / arrêter un focus", #selector(toggleFocus))
        menu.addItem(.separator())
        add("chat", "Parler à BUD…", #selector(openChatTab))
        add("pill", "Pilule flottante libre", #selector(togglePillMode))
        add("storage", "Stockage", #selector(openStorageTab))
        add("clean", "Nettoyer le Mac…", #selector(openCleanTab))
        add("mail", "Courrier", #selector(openMailTab))
        add("reminders", "Tâches & notes", #selector(openRemindersTab))
        add("music", "Musique", #selector(openMusicTab))
        add("links", "Applications reliées…", #selector(openLinkedApps))
        add("settings", "Réglages…", #selector(openSettings))
        menu.addItem(.separator())
        add("keys", "⌘⌥B · ⌘⌥K · ⌘⌥M · ⌘⌥R · ⌘⌥D · ⌘⌥F", nil)
        add("quit", "Quitter BUD", #selector(quitApp))
        // Le clic gauche ouvre le popover de profil, le clic droit ce menu.
        let mb = MenuBarController(item: statusItem, menu: menu)
        var c = MenuBarContext()
        c.focusLine = { [weak self] in
            guard let s = self, s.phase != .idle, let end = s.phaseEnd else { return nil }
            let r = max(0, Int(end.timeIntervalSinceNow))
            return (s.phase == .focus ? "Focus " : "Pause ") + String(format: "%d:%02d", r / 60, r % 60)
        }
        c.unread = { [weak self] in self?.lastUnread ?? -1 }
        c.pending = { [weak self] in self?.pendingAgents ?? 0 }
        c.pillMode = { [weak self] in self?.state.pillMode ?? false }
        c.togglePill = { [weak self] in self?.togglePillMode() }
        c.openDashboard = { [weak self] key in
            guard let s = self else { return }
            s.openPanel()
            switch key {
            case "mail":      s.selectTab(s.tabMail)
            case "reminders": s.selectTab(s.tabReminders)
            case "flux":      s.selectTab(s.tabFlow)
            case "agents":    s.selectTab(s.tabAgents)
            case "settings":  s.selectTab(s.tabSettings)
            default:          break
            }
        }
        c.openChat = { [weak self] prompt in
            guard let s = self else { return }
            if s.state.pillMode {
                let p = s.ensurePill()
                p.expand()
                if let t = prompt { p.field.stringValue = t; p.focusField() }
            } else {
                s.openPanel()
                s.selectTab(s.tabChat)
                if let t = prompt { s.chatPanel.prefill(t) }
            }
        }
        mb.context = c
        menuBar = mb
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menuItems["toggle"]?.title = notchState == .open ? "Replier le tableau de bord" : "Ouvrir le tableau de bord"
        menuItems["agents"]?.title = pendingAgents > 0 ? "Demandes des agents (\(pendingAgents))" : "Demandes des agents"
        menuItems["keys"]?.isEnabled = false
        menuItems["pill"]?.state = state.pillMode ? .on : .off
        menuBar?.setBadge(pendingAgents)
    }

    @objc private func openSettings() { openPanel(); selectTab(tabSettings) }
    @objc private func openLinkedApps() { BudLinks.shared.showPicker() }
    @objc private func openAgentsTab() { openPanel(); selectTab(tabAgents) }
    @objc private func openStorageTab() { openPanel(); selectTab(tabStorage) }
    @objc private func openChatTab() { openPanel(); selectTab(tabChat) }
    @objc private func openCleanTab() { openPanel(); selectTab(tabClean) }
    @objc private func openMailTab() { openPanel(); selectTab(tabMail) }
    @objc private func openRemindersTab() { openPanel(); selectTab(tabReminders) }
    @objc private func openMusicTab() { openPanel(); selectTab(tabMusic) }

    // ═══════════ Réglages ═══════════

    private func setTheme(_ i: Int) { state.themeMode = i; BudStore.shared.save(state); applyTheme(); refreshSettingsUI() }
    private func setGlass(_ i: Int) { state.glassLevel = i; BudStore.shared.save(state); applyTheme(); refreshSettingsUI() }
    private func setAccent(_ i: Int) { state.accentIndex = i; BudStore.shared.save(state); applyTheme(); refreshSettingsUI() }

    private func toggleOption(_ key: String) {
        switch key {
        case "pill":
            setPillMode(!state.pillMode)
            return
        case "notch":
            state.notchEnabled.toggle()
            if !state.notchEnabled { setState(.collapsed); panel.orderOut(nil) }
            else { panel.orderFrontRegardless() }
        case "follow": state.followMouse.toggle()
        case "agents": state.agentAlerts.toggle()
        case "agentSound": state.agentSound.toggle()
        case "auto": state.autoCoucou.toggle()
        case "break": state.breakReminder.toggle(); lastBreak = Date()
        case "fullscreen":
            state.hideInFullscreen.toggle()
            hiddenByFullscreen = false
            if state.notchEnabled { panel.orderFrontRegardless() }
            updateFullscreenVisibility()
        case "paste":
            state.pasteToFrontApp.toggle()
            if state.pasteToFrontApp { _ = accessibilityGranted(prompt: true) }
        case "sound": state.soundEnabled.toggle()
        case "notify": state.notifyEnabled.toggle()
        case "mailWatch":
            state.mailWatch.toggle()
            if !state.mailWatch, sidebarItems.indices.contains(tabMail) {
                sidebarItems[tabMail].badgeCount = 0
            }
        case "alarmSound": state.alarmSound.toggle()
        case "wake":
            // Un interrupteur, pas un réglage par défaut : le micro reste
            // ouvert et la reconnaissance tourne tant qu'il est armé.
            state.wakeWord.toggle()
            if state.wakeWord { BudVoice.shared.armWake() }
            else { BudVoice.shared.disarmWake() }
            setStatus(state.wakeWord
                      ? "BUD écoute « Hey Bud ». Le micro reste ouvert, et cela consomme."
                      : "Écoute permanente arrêtée.")
        case "voiceReplies":
            // Allumé : la voix répond quand on lui parle (le mode « toujours »
            // se choisit depuis la pastille du chat). Éteint : texte seul.
            let sp = VoiceSynthesizerManager.shared
            sp.mode = sp.mode == .off ? .auto : .off
            state.voiceMode = sp.mode.rawValue
        case "login": toggleLogin(); return
        default: break
        }
        BudStore.shared.save(state)
        refreshSettingsUI()
    }

    private func toggleLogin() {
        let fm = FileManager.default
        if fm.fileExists(atPath: agentURL.path) {
            try? fm.removeItem(at: agentURL)
        } else {
            try? fm.createDirectory(at: agentURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            let d: [String: Any] = ["Label": "local.lahbib.bud.assistant",
                                    "ProgramArguments": [Bundle.main.executablePath ?? ""],
                                    "RunAtLoad": true, "ProcessType": "Interactive"]
            if let data = try? PropertyListSerialization.data(fromPropertyList: d, format: .xml, options: 0) {
                try? data.write(to: agentURL)
            }
        }
        refreshSettingsUI()
    }

    /// L'habillage du personnage est global : on le pose, puis on force
    /// le redessin des deux vues qui montrent BUD.
    private func applyBudStyle() {
        switch state.budSkin {
        case 4:  BudSprite.style = .animated
        case 3:  BudSprite.style = .logo
        case 2:  BudSprite.style = .metal
        case 1:  BudSprite.style = .premium
        default: BudSprite.style = .flat
        }
        skinSeg?.selected = state.budSkin
        avatar?.needsDisplay = true
        chrome?.needsDisplay = true
    }

    private func refreshSettingsUI() {
        themeSeg?.selected = state.themeMode
        glassSeg?.selected = state.glassLevel
        for (i, sw) in swatches.enumerated() { sw.selected = (i == state.accentIndex) }
        let map: [String: Bool] = [
            "notch": state.notchEnabled, "follow": state.followMouse, "pill": state.pillMode,
            "agents": state.agentAlerts, "agentSound": state.agentSound,
            "auto": state.autoCoucou, "break": state.breakReminder,
            "fullscreen": state.hideInFullscreen, "paste": state.pasteToFrontApp,
            "notify": state.notifyEnabled, "sound": state.soundEnabled,
            "login": FileManager.default.fileExists(atPath: agentURL.path),
            "mailWatch": state.mailWatch, "alarmSound": state.alarmSound,
            "wake": state.wakeWord,
            "voiceReplies": state.voiceMode != 0
        ]
        for (k, v) in map { toggleRows[k]?.setOn(v) }
        settingsHero?.set(trailing: accentPalette[state.accentIndex].0)
    }

    // ═══════════ Boucles ═══════════

    @objc private func animate() {
        BudAvatarView.followsGlobalCursor = state.followMouse
        chrome.step(follow: state.followMouse)
        if notchState == .open {
            avatar.step(follow: state.followMouse)
            storagePanel.stepRing()
        }
    }

    private func normalizeSessions() {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"
        let today = f.string(from: Date())
        if state.sessionsDay != today {
            state.sessionsDay = today
            state.focusSessions = 0
            state.focusTotalMinutes = 0
            BudStore.shared.save(state)
        }
    }

    private func tick() {
        ticks += 1
        let now = Date()
        refreshRunningAgents()

        if phase != .idle, let end = phaseEnd {
            if now >= end { phaseFinished() }
            if notchState == .open { updateFocusUI() }
        }

        if notchState != .open && notchState != .collapsed && now > holdUntil
            && !mouseInside() && !dragging { setState(.collapsed) }

        if state.breakReminder && now.timeIntervalSince(lastBreak) > 3000 && phase != .focus {
            lastBreak = now
            coucou("Petite pause", "Levez-vous, étirez-vous, buvez un verre d'eau.", hold: 6, push: true)
        }

        if state.autoCoucou {
            let c = Calendar.current.dateComponents([.hour, .minute], from: now)
            if let h = c.hour, let m = c.minute, m == 0, h != lastCoucouHour {
                lastCoucouHour = h
                coucou("Il est \(h) h", timeGreeting().1, hold: 4)
            }
        }

        watchClipboard()
        checkReminders()
        if ticks % 60 == 0 { checkMail() }
        if ticks % 10 == 0 { refreshReminderBadge() }
        // Musique : toutes les 4 s si Music tourne, sinon rien. Le test
        // d'exécution passe par NSWorkspace, donc sans lancer de processus.
        if ticks % 4 == 0 { pollMusic() }
        updateFullscreenVisibility()
        let hr = Calendar.current.component(.hour, from: now)
        avatar?.sleepy = (hr >= 23 || hr < 5) && pendingAgents == 0
        BudAvatarController.shared.setSleep((hr >= 23 || hr < 5) && pendingAgents == 0)

        if notchState != .collapsed || ticks % 5 == 0 { refreshChips() }
        if ticks % 60 == 0 { checkLowDisk(); normalizeSessions() }
        guard notchState == .open else { return }
        if currentTab == tabStorage && ticks % 5 == 0 { storagePanel.refresh() }
    }

    /// Vrai quand une application occupe l'écran entier : la barre des menus
    /// disparaît, donc la zone visible touche le haut de l'écran.
    private func screenIsFullscreen() -> Bool {
        guard let s = NSScreen.main else { return false }
        return s.visibleFrame.maxY >= s.frame.maxY - 1
    }

    private func updateFullscreenVisibility() {
        guard state.notchEnabled else { return }
        let full = state.hideInFullscreen && screenIsFullscreen()
        if full && !hiddenByFullscreen {
            hiddenByFullscreen = true
            if notchState != .collapsed { setState(.collapsed, animated: false) }
            panel.orderOut(nil)
        } else if !full && hiddenByFullscreen {
            hiddenByFullscreen = false
            panel.orderFrontRegardless()
        }
    }

    private func checkLowDisk() {
        guard let b = bootVolume() else { return }
        if b.freePercent <= state.lowDiskThreshold && !lowDiskAlerted {
            lowDiskAlerted = true
            coucou("Disque presque plein",
                   "\(formatBytes(b.free)) libres sur \(b.name) · \(b.freePercent) %", hold: 8, push: true)
        } else if b.freePercent > state.lowDiskThreshold + 2 {
            lowDiskAlerted = false
        }
    }

    // ═══════════ Navigation ═══════════

    private func selectTab(_ i: Int) {
        // L'ancien onglet Notes (raccourcis, commandes) : la vue Notes de
        // « Tâches & notes ».
        if i == tabNotes {
            selectTab(tabReminders)
            remindersPanel.showNotes()
            return
        }
        let changed = (currentTab != i)
        currentTab = i

        // Activer un mode mérite un accusé de réception, et c'est le
        // personnage qui le donne : il salue quand on vient le voir,
        // il tressaille quand on ouvre un autre panneau. Seulement au
        // changement — rejouer l'animation sur un clic répété donnerait
        // l'air d'une application qui n'a pas compris.
        if changed {
            if i == tabCompanion { avatar?.wave() } else { avatar?.react() }
        }

        // Un onglet rangé sous Réglages : la section s'ouvre d'elle-même.
        if !foldOpen, navRows.contains(where: { $0.0 == foldSection && $0.1.tab == i }) {
            foldOpen = true
            layoutNav(animated: false)
        }
        // L'indicateur de sélection glisse d'une entrée à l'autre
        navIndicator.isHidden = false
        if sidebarItems.indices.contains(i), !sidebarItems[i].isHidden {
            sidebarItems[i].scrollToVisible(sidebarItems[i].bounds.insetBy(dx: 0, dy: -8))
            let target = sidebarItems[i].frame.insetBy(dx: 0, dy: 1)
            if navIndicator.frame == .zero {
                navIndicator.frame = target
            } else {
                NSAnimationContext.runAnimationGroup { ctx in
                    ctx.duration = Motion.base
                    ctx.timingFunction = Motion.enter
                    navIndicator.animator().frame = target
                }
            }
        }
        for (j, t) in sidebarItems.enumerated() { t.selected = (j == i) }

        // Le panneau entrant monte en fondu, les sortants s'effacent
        for (j, p) in panels.enumerated() where j != i {
            if !p.isHidden {
                if changed {
                    NSAnimationContext.runAnimationGroup({ ctx in
                        ctx.duration = 0.12
                        p.animator().alphaValue = 0
                    }, completionHandler: { p.isHidden = true; p.alphaValue = 1 })
                } else {
                    p.isHidden = true
                }
            }
        }

        let panel = panels[i]
        panel.wantsLayer = true
        if changed {
            panel.alphaValue = 0
            panel.frame = NSRect(x: panelFrame.minX, y: panelFrame.minY - 16,
                                 width: panelFrame.width, height: panelFrame.height)
            panel.isHidden = false
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.30
                ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.22, 0.9, 0.25, 1)
                panel.animator().alphaValue = 1
                panel.animator().frame = panelFrame
            }
        } else {
            panel.frame = panelFrame
            panel.alphaValue = 1
            panel.isHidden = false
        }

        switch i {
        case tabCompanion: avatar.react()
        case tabChat: chatPanel.rebuild(); chatPanel.focusInput()
        case tabMail: mailPanel.refresh()
        case tabPhone: phonePanel.refresh()
        case tabReminders: remindersPanel.refresh()
        case tabMusic: musicPanel.refresh()
        case tabFlow: flowPanel.refresh()
        case tabWeather:
            let w = WeatherService.shared
            weatherPanel.apply(w.report, city: state.weatherCity, trouble: w.trouble)
            w.refresh(city: state.weatherCity)
        case tabHome: homePanel.reload()
        case tabStorage: storagePanel.refresh(animated: true)
        case tabAgents: agentsPanel.refresh()
        case tabClean: cleanPanel.scan()
        case tabFocus: updateFocusUI()
        case tabNotes: self.panel.makeFirstResponder(notesView)
        case tabSnippets: snippetsPanel.refresh()
        case tabClipboard: refreshClipboardUI()
        case tabSorting: refreshSortUI()
        case tabSettings: refreshSettingsUI()
        default: break
        }
    }

    // ═══════════ Compagnon ═══════════

    private func cycleTip() {
        if VoiceSynthesizerManager.shared.isSpeaking { VoiceSynthesizerManager.shared.stop(); return }
        let pool = tipsFor(state.personality)
        state.moodIndex = (state.moodIndex + 1) % pool.count
        BudStore.shared.save(state)
        showBubble(pool[state.moodIndex])
    }

    private func showBubble(_ t: String) {
        bubbleLabel.alphaValue = 0.25
        bubbleLabel.stringValue = t
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.25
            self.bubbleLabel.animator().alphaValue = 1
        }
    }

    private func avatarTip() { avatar.react(); cycleTip() }

    private func setPersonality(_ i: Int) {
        state.personality = i
        state.moodIndex = 0
        BudStore.shared.save(state)
        personalitySeg?.selected = i
        companionHero?.set(trailing: personalityNames[i])
        avatar.react()
        showBubble(tipsFor(i)[0])
    }

    @objc private func sayHello() {
        let g = timeGreeting()
        if notchState == .open {
            showBubble("\(g.0) — \(g.1)")
            avatar.wave()
        } else {
            coucou(g.0, g.1, hold: 4.5)
        }
    }

    private func tellJoke() {
        avatar.react()
        showBubble(budJokes.randomElement() ?? "")
    }

    // ═══════════ Focus ═══════════

    private func updateFocusUI() {
        var remaining = Double(state.focusMinutes * 60)
        var ratio: CGFloat = 0
        if phase != .idle {
            remaining = max(0, (phaseEnd ?? Date()).timeIntervalSinceNow)
            let total = Double((phase == .focus ? state.focusMinutes : state.breakMinutes) * 60)
            ratio = CGFloat(max(0, min(1, 1 - remaining / max(1, total))))
        }
        let s = Int(ceil(remaining))
        focusTime?.stringValue = String(format: "%02d:%02d", s / 60, s % 60)
        focusBar?.value = ratio
        switch phase {
        case .idle:
            focusPhaseLabel?.stringValue = "Prêt · \(state.focusMinutes) min de focus, \(state.breakMinutes) min de pause"
            focusBtn?.title = "Démarrer"
            focusBtn?.iconName = "play.fill"
            focusHero?.set(trailing: "")
        case .focus:
            focusPhaseLabel?.stringValue = "Focus en cours"
            focusBtn?.title = "Arrêter"
            focusBtn?.iconName = "stop.fill"
            focusHero?.set(trailing: "En cours")
        case .rest:
            focusPhaseLabel?.stringValue = "Pause en cours"
            focusBtn?.title = "Arrêter"
            focusBtn?.iconName = "stop.fill"
            focusHero?.set(trailing: "Pause")
        }
        focusStats?.stringValue = "Aujourd'hui : \(state.focusSessions) session(s) · \(state.focusTotalMinutes) min concentrées"
    }

    @objc fileprivate func toggleFocus() {
        if phase == .idle {
            phase = .focus
            phaseEnd = Date().addingTimeInterval(Double(state.focusMinutes) * 60)
            if notchState != .open { coucou("Focus lancé", "\(state.focusMinutes) minutes, je veille.", hold: 3) }
        } else {
            phase = .idle
            phaseEnd = nil
        }
        updateFocusUI()
        refreshChips()
    }

    private func changeFocus(_ d: Int) {
        guard phase == .idle else { return }
        state.focusMinutes = max(5, min(120, state.focusMinutes + d))
        BudStore.shared.save(state)
        updateFocusUI()
    }

    private func phaseFinished() {
        if phase == .focus {
            normalizeSessions()
            state.focusSessions += 1
            state.focusTotalMinutes += state.focusMinutes
            BudStore.shared.save(state)
            phase = .rest
            phaseEnd = Date().addingTimeInterval(Double(state.breakMinutes) * 60)
            coucou("Session terminée", "Bravo. Pause de \(state.breakMinutes) min bien méritée.", hold: 6, push: true)
        } else {
            phase = .idle
            phaseEnd = nil
            coucou("Pause terminée", "On repart quand vous voulez.", hold: 5, push: true)
        }
        updateFocusUI()
        refreshChips()
    }

    // ═══════════ Notes ═══════════

    func textDidChange(_ n: Notification) {
        state.notes = notesView.string
        BudStore.shared.save(state)
        updateNotesCount()
    }

    fileprivate func updateNotesCount() {
        let c = notesView?.string.count ?? 0
        notesCount?.stringValue = "\(c) caractères"
        notesHero?.set(trailing: c > 0 ? "\(c) car." : "")
    }

    private func copyNotes() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(notesView.string, forType: .string)
        avatar.react()
        setStatus("Notes copiées")
    }

    private func exportNotes() {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd_HHmm"
        let url = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Desktop/BUD-Notes-\(f.string(from: Date())).md")
        let md = "# Notes BUD\n\n" + notesView.string + "\n"
        if (try? md.write(to: url, atomically: true, encoding: .utf8)) != nil {
            NSWorkspace.shared.activateFileViewerSelecting([url])
            setStatus("Exporté sur le Bureau")
        }
    }

    private func clearNotes() {
        let a = NSAlert()
        a.messageText = "Effacer toutes les notes ?"
        a.informativeText = "Le journal quicknotes.md est conservé."
        a.addButton(withTitle: "Effacer")
        a.addButton(withTitle: "Annuler")
        NSApp.activate(ignoringOtherApps: true)
        if a.runModal() == .alertFirstButtonReturn {
            notesView.string = ""
            state.notes = ""
            BudStore.shared.save(state)
            updateNotesCount()
        }
    }

    // ═══════════ Presse-papiers ═══════════

    private func watchClipboard() {
        let pb = NSPasteboard.general
        guard pb.changeCount != lastClipChange else { return }
        lastClipChange = pb.changeCount
        guard let s = pb.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !s.isEmpty else { return }
        clipHistory.removeAll { $0 == s }
        clipHistory.insert(s, at: 0)
        if clipHistory.count > 20 { clipHistory.removeLast(clipHistory.count - 20) }
        if currentTab == tabClipboard { refreshClipboardUI() }
    }

    private func refreshClipboardUI() {
        clipHero?.set(trailing: clipHistory.isEmpty ? "" : "\(clipHistory.count) éléments")
        for (i, b) in clipButtons.enumerated() {
            if i < clipHistory.count {
                var l = clipHistory[i].replacingOccurrences(of: "\n", with: " ")
                let maxChars = Int((b.bounds.width - 70) / 6.4)
                if l.count > maxChars { l = String(l.prefix(max(10, maxChars))) + "…" }
                b.title = l
                b.enabledFlag = true
            } else {
                b.title = "—"
                b.enabledFlag = false
            }
        }
    }

    private func pasteBack(_ i: Int) {
        guard i < clipHistory.count else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(clipHistory[i], forType: .string)
        lastClipChange = NSPasteboard.general.changeCount
        avatar.react()
        setStatus("Replacé dans le presse-papiers")
    }

    private func clearClipboard() { clipHistory.removeAll(); refreshClipboardUI() }

    // ═══════════ Outils ═══════════




    /// Ouvre la fenêtre des raccourcis, ou la ramène devant si elle est
    /// déjà là. Une seule instance, sinon deux fenêtres se disputeraient
    /// le même état.
    private func openShortcuts() {
        if shortcutsWin == nil {
            let w = ShortcutsWindow(current: { [weak self] key in
                guard let s = self else { return "" }
                return Shortcuts.current(key, in: s.state)
            })
            w.onSet = { [weak self] key, combo in
                guard let s = self else { return }
                s.state.shortcuts[key] = combo
                BudStore.shared.save(s.state)
            }
            w.onReset = { [weak self] in
                guard let s = self else { return }
                s.state.shortcuts = [:]
                BudStore.shared.save(s.state)
            }
            w.chipsNow = { [weak self] in
                guard let s = self else { return PreviewChips.fallback }
                return PreviewChips.current(s.state)
            }
            w.onChipSet = { [weak self] slot, key in
                guard let s = self else { return }
                var keys = PreviewChips.current(s.state)
                guard slot >= 0, slot < keys.count else { return }
                keys[slot] = key
                s.state.previewChips = keys
                BudStore.shared.save(s.state)
                // L'aperçu se redessine au prochain battement, mais on ne
                // fait pas attendre : le réglage doit se voir tout de suite.
                s.refreshChips()
            }
            shortcutsWin = w
        }
        shortcutsWin?.refresh()
        shortcutsWin?.showWindow(nil)
        shortcutsWin?.window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }


    @objc private func quitApp() {
        BudStore.shared.save(state)
        NSApp.terminate(nil)
    }
}
