import Cocoa

// ═══════════════════════════════════════════════════════════
//  BUD Workspace — l'état partagé
//
//  La disposition (positions, câbles, actifs/en veille) est
//  enregistrée dans `workspace.json`, à côté des autres
//  réglages locaux de BUD. Le reste de l'application la lit :
//
//  · Activer ou mettre en veille a des effets réels. Courrier
//    en veille : sondage, relevé de fond et session IDLE
//    arrêtés — plus aucune connexion. Un agent en veille : son
//    exécution en cours est interrompue, et le portier du
//    gestionnaire refuse de le lancer, d'où que vienne la
//    demande (Flux, chat, notch, câbles). Les autres agents ne
//    tournent que sur demande : en veille, ils ne coûtent rien.
//
//  · Un câble déclenche : un message qui arrive lance ce que
//    Courrier relie (Cybersécurité par défaut) ; un agent qui
//    finit lance le suivant. Une impulsion parcourt le câble.
//
//  · Le journal des événements alimente le tiroir du bas :
//    messages arrivés (et dangereux), résultats des agents,
//    actions rapides.
// ═══════════════════════════════════════════════════════════

struct WorkspaceEvent {
    enum Level { case info, action, alert }
    enum Action {
        case openMail(MailMessage)
        case quarantine(MailMessage)
        case openFolder(URL)
        case review(String)          // un agent attend une validation
        // Santé du Mac
        case showApp(pid_t)
        case quitApp(pid_t, String)
        case forceQuitApp(pid_t, String)
        case muteApp(String, String)     // clé de l'app, nom
        case allowApp(String, String)
        case copyCrashReport
    }
    let id = UUID()
    let date: Date
    let node: String
    let level: Level
    let title: String
    let detail: String
    var actions: [Action]
}

final class BudWorkspace {
    static let shared = BudWorkspace()

    private(set) var layout: WorkspaceLayout
    private let url = budSupportDir.appendingPathComponent("workspace.json")
    private var observers: [UUID: () -> Void] = [:]
    private var pulseObservers: [UUID: (WorkspaceLink) -> Void] = [:]
    private var saveWork: DispatchWorkItem?
    private var lastStatus: [String: NodeStatus] = [:]

    private(set) var events: [WorkspaceEvent] = []
    private static let maxEvents = 300

    /// Ouvrir un message, la file des validations : l'application.
    var onOpenMail: ((MailMessage) -> Void)?
    var onReview: ((String) -> Void)?

    private init() {
        layout = WorkspaceLayout.load(from: url) ?? WorkspaceLayout()
    }

    /// À appeler une fois les agents enregistrés.
    func setUp() {
        let ids = nodes
        if layout.positions.isEmpty {
            let enabled = layout.enabled
            layout = WorkspaceLayout.standard(nodes: ids)
            layout.enabled = enabled
        }
        ids.forEach { layout.place($0) }
        layout.prune(keeping: Set(ids))
        save()

        let m = BudAgentManager.shared
        m.gate = { [weak self] id in
            guard let s = self, !s.layout.isEnabled(id) else { return nil }
            let name = m.agent(id)?.name ?? id
            return "\(name) est en veille : pas de lancement automatique (activez-le dans le Workspace, ou changez de profil)."
        }
        m.observe { [weak self] id in self?.agentChanged(id) }
        NotificationCenter.default.addObserver(forName: .budMailSynced, object: nil, queue: .main) { [weak self] _ in
            self?.mailSynced()
        }
        NotificationCenter.default.addObserver(forName: .budMailIdleChanged, object: nil, queue: .main) { [weak self] _ in
            self?.notify()
        }
        MailIdle.shared.onNewMail = { MailSync.shared.syncNew() }
        MailIdle.shared.onChange = { MailSync.shared.sync(force: true) }
        applyMailBackground()
        MacHealthMonitor.shared.setActive(isEnabled(machealthNode))
        MacHealthMonitor.shared.observe { [weak self] in self?.healthTicked() }
    }

    /// La surveillance tourne toutes les 2 s : la carte se redessine (sa
    /// ligne, son point) sans reconstruire le tiroir à chaque relevé.
    private var lastHealth: (HealthLevel, Int) = (.ok, 0)
    var onHealthTick: (() -> Void)?
    private func healthTicked() {
        let m = MacHealthMonitor.shared
        let now = (m.level, m.alerts.count)
        onHealthTick?()
        if now != lastHealth { lastHealth = now; notify() }
    }

    // ═════════ Cartes ═════════

    /// Courrier, puis les agents dans l'ordre du registre.
    var nodes: [String] { [workspaceMailNode] + BudAgentManager.shared.agents.map { $0.id } }

    func name(_ id: String) -> String {
        id == workspaceMailNode ? "Courrier" : (BudAgentManager.shared.agent(id)?.name ?? id)
    }

    func icon(_ id: String) -> String {
        id == workspaceMailNode ? "envelope.fill" : (BudAgentManager.shared.agent(id)?.icon ?? "circle")
    }

    func tint(_ id: String) -> NSColor {
        id == workspaceMailNode ? NSColor(srgbRed: 0.36, green: 0.62, blue: 1, alpha: 1)
            : (BudAgentManager.shared.agent(id)?.tint ?? TH.accent)
    }

    /// La ligne sous le nom : ce que fait la carte, ou ce qu'elle a fait.
    func line(_ id: String) -> String {
        if !isEnabled(id) { return "En veille — rien ne tourne." }
        if id == workspaceMailNode {
            let n = MailSync.shared.cached.unread
            switch MailIdle.shared.state {
            case .listening: return "En direct (IDLE) · \(n) non lu\(n > 1 ? "s" : "")"
            case .connecting: return "Connexion au serveur…"
            case .waitingNetwork: return "En attente du réseau"
            case .failed(let e): return e
            case .off: return MailRouter.gmailReady ? "Relevé périodique · \(n) non lu\(n > 1 ? "s" : "")"
                                                    : "Aucun compte Gmail relié"
            }
        }
        if id == machealthNode { return MacHealthMonitor.shared.line }
        let st = BudAgentManager.shared.state(id)
        if !st.line.isEmpty { return st.line }
        return BudAgentManager.shared.agent(id)?.summary ?? ""
    }

    func status(_ id: String) -> WorkspaceStatus {
        let on = isEnabled(id)
        if id == workspaceMailNode {
            let sync = MailSync.shared
            let running = sync.syncing || MailIdle.shared.state == .connecting
            var failed = sync.lastError != nil
            if case .failed = MailIdle.shared.state { failed = true }
            let danger = sync.cached.messages.contains { $0.unread && $0.threat.level != .clean }
            return WorkspaceStatus(enabled: on, running: running, needsAction: danger, alert: failed)
        }
        if id == machealthNode {
            // Ambre : une app gourmande ; rouge : critique.
            let m = MacHealthMonitor.shared
            let running = BudAgentManager.shared.state(id).status == .running
            return WorkspaceStatus(enabled: on, running: running, needsAction: m.level == .warning,
                                   alert: m.level == .critical)
        }
        let st = BudAgentManager.shared.state(id).status
        let alert = st == .failure || (id == "security" && st == .warning)
        return WorkspaceStatus(enabled: on, running: st == .running,
                               needsAction: st == .needsApproval || st == .warning, alert: alert)
    }

    func isEnabled(_ id: String) -> Bool { layout.isEnabled(id) }

    // ═════════ Activation ═════════

    func setEnabled(_ id: String, _ on: Bool) {
        guard layout.isEnabled(id) != on else { return }
        layout.enabled[id] = on
        layout.profile = nil
        sideEffects(id, on)
        log(id, on ? .info : .info, on ? "\(name(id)) activé" : "\(name(id)) en veille",
            on ? "Prêt." : "Plus rien ne tourne pour cette carte.")
        save()
        notify()
    }

    func apply(_ p: WorkspaceProfile) {
        let before = layout.enabled
        p.apply(to: &layout, nodes: nodes)
        for id in nodes where (before[id] ?? true) != layout.isEnabled(id) {
            sideEffects(id, layout.isEnabled(id))
        }
        let on = nodes.filter { layout.isEnabled($0) }.map { name($0) }
        log("workspace", .info, "Profil « \(p.label) »",
            on.isEmpty ? "Tout est en veille." : "Actifs : " + on.joined(separator: ", ") + ".")
        save()
        notify()
    }

    var currentProfile: WorkspaceProfile? { layout.profile.flatMap { WorkspaceProfile(rawValue: $0) } }

    private func sideEffects(_ id: String, _ on: Bool) {
        if id == workspaceMailNode {
            applyMailBackground()
        } else if id == machealthNode {
            MacHealthMonitor.shared.setActive(on)
            if !on { BudAgentManager.shared.cancel(id) }
        } else if !on {
            BudAgentManager.shared.cancel(id)
        }
    }

    /// Courrier actif et compte relié : sondage de secours et session IDLE.
    /// Sinon, tout s'arrête.
    func applyMailBackground() {
        if isEnabled(workspaceMailNode) && MailRouter.gmailReady {
            MailSync.shared.startPolling()
            MailIdle.shared.start()
        } else {
            MailSync.shared.stopPolling()
            MailIdle.shared.stop()
        }
    }

    // ═════════ Disposition ═════════

    func position(_ id: String) -> CGPoint { layout.positions[id] ?? .zero }

    func move(_ id: String, to p: CGPoint) {
        layout.positions[id] = WorkspaceLayout.snap(p)
        save()
    }

    func connect(_ from: String, _ to: String) -> WorkspaceConnectResult {
        let r = layout.connect(from, to)
        if r == .added {
            log("workspace", .info, "Câble ajouté", "\(name(from)) → \(name(to))")
            save()
            notify()
        }
        return r
    }

    func disconnect(_ l: WorkspaceLink) {
        layout.disconnect(l)
        log("workspace", .info, "Câble supprimé", "\(name(l.from)) → \(name(l.to))")
        save()
        notify()
    }

    func resetLayout() {
        let enabled = layout.enabled, profile = layout.profile
        layout = WorkspaceLayout.standard(nodes: nodes)
        layout.enabled = enabled
        layout.profile = profile
        save()
        notify()
    }

    /// Enregistrement différé : un glissement en produit des dizaines.
    private func save() {
        saveWork?.cancel()
        let snapshot = layout, target = url
        let w = DispatchWorkItem { try? snapshot.save(to: target) }
        saveWork = w
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 0.4, execute: w)
    }

    // ═════════ Abonnements ═════════

    @discardableResult
    func observe(_ f: @escaping () -> Void) -> UUID {
        let id = UUID()
        observers[id] = f
        return id
    }

    @discardableResult
    func observePulses(_ f: @escaping (WorkspaceLink) -> Void) -> UUID {
        let id = UUID()
        pulseObservers[id] = f
        return id
    }

    func remove(_ id: UUID) {
        observers[id] = nil
        pulseObservers[id] = nil
    }

    private func notify() { observers.values.forEach { $0() } }

    // ═════════ Les câbles déclenchent ═════════

    /// `from` a produit quelque chose : impulsion le long de chaque câble
    /// sortant, et lancement de la carte d'arrivée si elle est active.
    private func propagate(from: String) {
        for to in layout.downstream(of: from) {
            let link = WorkspaceLink(from: from, to: to)
            pulseObservers.values.forEach { $0(link) }
            guard isEnabled(to), to != workspaceMailNode else { continue }
            let m = BudAgentManager.shared
            guard m.state(to).status != .running else { continue }
            // Le temps que l'impulsion arrive.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { m.run(to, automatic: true) }
        }
    }

    private func mailSynced() {
        let fresh = MailSync.shared.lastFresh
        for msg in fresh.prefix(20) {
            let level: WorkspaceEvent.Level = msg.threat.level == .dangerous ? .alert
                : (msg.threat.level == .clean ? .info : .action)
            var acts: [WorkspaceEvent.Action] = [.openMail(msg)]
            if msg.threat.level != .clean && !msg.uid.isEmpty { acts.append(.quarantine(msg)) }
            log(workspaceMailNode, level, msg.subject.isEmpty ? "(sans objet)" : msg.subject,
                msg.shortSender + (msg.threat.level == .clean ? "" : " · " + msg.threat.level.label), acts)
        }
        if !fresh.isEmpty && isEnabled(workspaceMailNode) { propagate(from: workspaceMailNode) }
        notify()
    }

    private func agentChanged(_ id: String) {
        let st = BudAgentManager.shared.state(id)
        let before = lastStatus[id]
        lastStatus[id] = st.status
        defer { notify() }
        guard before == .running, st.status != .running else { return }
        let r = st.result
        let level: WorkspaceEvent.Level
        switch st.status {
        case .failure: level = .alert
        case .warning: level = id == "security" ? .alert : .action
        case .needsApproval: level = .action
        default: level = .info
        }
        var acts: [WorkspaceEvent.Action] = []
        if st.status == .needsApproval { acts.append(.review(id)) }
        if let u = r?.outputURL { acts.append(.openFolder(u)) }
        let detail = (r?.cards ?? []).prefix(3).map { "\($0.title) : \($0.value)" }.joined(separator: " · ")
        log(id, level, "\(name(id)) — \(r?.headline ?? st.line)", detail, acts)
        if st.status == .success || st.status == .warning || st.status == .needsApproval {
            propagate(from: id)
        }
    }

    /// Un événement venu d'ailleurs que d'un agent (la surveillance),
    /// affiché tout de suite.
    func record(_ node: String, _ level: WorkspaceEvent.Level, _ title: String, _ detail: String,
                _ actions: [WorkspaceEvent.Action] = []) {
        log(node, level, title, detail, actions)
        notify()
    }

    /// Une carte a produit une sortie hors exécution (une alerte de la
    /// surveillance) : elle part dans ses câbles.
    func emit(from id: String) {
        guard isEnabled(id) else { return }
        propagate(from: id)
    }

    func log(_ node: String, _ level: WorkspaceEvent.Level, _ title: String, _ detail: String,
             _ actions: [WorkspaceEvent.Action] = []) {
        events.insert(WorkspaceEvent(date: Date(), node: node, level: level, title: title, detail: detail,
                                     actions: actions), at: 0)
        if events.count > Self.maxEvents { events.removeLast(events.count - Self.maxEvents) }
    }

    // ═════════ Actions rapides du tiroir ═════════

    func perform(_ a: WorkspaceEvent.Action, from window: NSWindow?) {
        switch a {
        case .openMail(let m):
            onOpenMail?(m)
        case .openFolder(let u):
            NSWorkspace.shared.activateFileViewerSelecting([u])
        case .review(let id):
            onReview?(id)
        case .quarantine(let m):
            // Déplacer vers les indésirables se reprend, mais se confirme.
            let alert = NSAlert()
            alert.messageText = "Déplacer vers les indésirables ?"
            alert.informativeText = "« \(m.subject) » de \(m.shortSender) sera déplacé dans le dossier des indésirables du compte. Vous pourrez l'en sortir depuis votre messagerie."
            alert.addButton(withTitle: "Déplacer")
            alert.addButton(withTitle: "Annuler")
            let go: (NSApplication.ModalResponse) -> Void = { [weak self] r in
                guard r == .alertFirstButtonReturn else { return }
                DispatchQueue.global(qos: .userInitiated).async {
                    let err = MailRouter.quarantine([m.uid])
                    DispatchQueue.main.async {
                        self?.log(workspaceMailNode, err == nil ? .info : .alert,
                                  err == nil ? "Déplacé vers les indésirables" : "Déplacement impossible",
                                  err ?? m.subject)
                        if err == nil { MailSync.shared.sync(force: true) }
                        self?.notify()
                    }
                }
            }
            if let w = window { alert.beginSheetModal(for: w, completionHandler: go) } else { go(alert.runModal()) }
        case .showApp(let pid):
            MacHealthMonitor.shared.show(pid)
        case .quitApp(let pid, let name):
            MacHealthMonitor.shared.quit(pid, name: name, from: window)
        case .forceQuitApp(let pid, let name):
            MacHealthMonitor.shared.forceQuit(pid, name: name, from: window)
        case .muteApp(let key, let name):
            MacHealthMonitor.shared.mute(key, name: name)
        case .allowApp(let key, let name):
            MacHealthMonitor.shared.allow(key, name: name)
        case .copyCrashReport:
            record(machealthNode, .info,
                   BudCrashGuard.copyReport() ? "Rapport de plantage copié" : "Aucun rapport de plantage",
                   BudCrashGuard.lastReportText == nil ? "" : "Collez-le dans votre conversation avec Claude pour corriger la cause.")
        }
    }
}
