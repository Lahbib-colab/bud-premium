import Cocoa
import Darwin

// ═══════════════════════════════════════════════════════════
//  Santé du Mac — relevés, surveillance, agent
//
//  ProcessResourceSampler lit, toutes les 2 s, le temps CPU et
//  l'empreinte mémoire (ri_phys_footprint, le chiffre « Mémoire »
//  du Moniteur d'activité) de chaque processus de l'utilisateur,
//  par proc_pid_rusage(RUSAGE_INFO_V4). Les processus auxiliaires
//  (Chrome Helper, WebContent…) sont rattachés à leur app par la
//  filiation proc_pidinfo(PROC_PIDTBSDINFO) : une app = la somme
//  de son arbre.
//
//  MacHealthMonitor ne tourne que si la carte « Santé du Mac » est
//  active dans le Workspace : en veille (ou profil Éco), aucun
//  minuteur, aucun relevé. Une app ne déclenche une alerte qu'après
//  15 s d'affilée au-dessus du seuil ; « Ignorer 1 h » et « Toujours
//  autoriser » sont enregistrés dans le dossier de BUD.
//
//  Rien ne sort du Mac. Quitter une app passe par terminate (l'app
//  peut demander d'enregistrer) ; forcer à quitter n'arrive qu'après
//  confirmation, proposée d'office si l'app ne s'est pas fermée en
//  4 s.
// ═══════════════════════════════════════════════════════════

let machealthNode = "machealth"

/// Une app ouverte, relevée sur le fil principal.
struct HealthAppHandle {
    let pid: pid_t
    let key: String          // identifiant de bundle, ou chemin
    let name: String
    let isSelf: Bool
}

/// Ce que consomme une app (son arbre de processus compris).
struct HealthAppUsage {
    let pid: pid_t
    let key: String
    let name: String
    let isSelf: Bool
    var cpu: Double          // % d'un cœur
    var memory: Double       // octets
    var processes: Int
}

struct HealthSystemUsage {
    var cpu: Double          // 0…100, le Mac entier
    var memUsed: Double
    var memTotal: Double
    var memPercent: Double { memTotal > 0 ? memUsed / memTotal * 100 : 0 }
}

// ─────────────────────────────────────────────────────────
//  Le relevé
// ─────────────────────────────────────────────────────────

final class ProcessResourceSampler {
    private var prevCPU: [pid_t: UInt64] = [:]
    private var prevUptime: Double = 0
    private var prevTicks: [UInt64]?
    private let numer: UInt32
    private let denom: UInt32
    private let host = mach_host_self()
    private let uid = getuid()

    init() {
        var tb = mach_timebase_info_data_t()
        mach_timebase_info(&tb)
        numer = tb.numer
        denom = tb.denom
    }

    func reset() {
        prevCPU = [:]
        prevUptime = 0
        prevTicks = nil
    }

    /// À appeler hors du fil principal. Le premier relevé n'a pas de
    /// référence : ses pourcentages CPU valent 0.
    func sample(apps: [HealthAppHandle]) -> (apps: [HealthAppUsage], system: HealthSystemUsage) {
        let now = ProcessInfo.processInfo.systemUptime
        let wall = prevUptime > 0 ? now - prevUptime : 0
        prevUptime = now

        // La filiation des processus de l'utilisateur.
        var parent: [pid_t: pid_t] = [:]
        for pid in Self.allPIDs() where pid > 0 {
            var info = proc_bsdinfo()
            let size = Int32(MemoryLayout<proc_bsdinfo>.size)
            guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size,
                  info.pbi_uid == uid else { continue }
            parent[pid] = pid_t(info.pbi_ppid)
        }

        let appPIDs = Dictionary(apps.map { ($0.pid, $0) }, uniquingKeysWith: { a, _ in a })
        var usage: [pid_t: HealthAppUsage] = [:]
        for a in apps {
            usage[a.pid] = HealthAppUsage(pid: a.pid, key: a.key, name: a.name, isSelf: a.isSelf,
                                          cpu: 0, memory: 0, processes: 0)
        }
        var seenCPU: [pid_t: UInt64] = [:]
        for pid in parent.keys {
            // Rattacher à l'app la plus proche dans la filiation.
            var p = pid, owner: pid_t? = nil
            for _ in 0..<8 {
                if appPIDs[p] != nil { owner = p; break }
                guard let up = parent[p], up > 1, up != p else { break }
                p = up
            }
            guard let o = owner, let ri = Self.rusage(pid) else { continue }
            let cpuNanos = HealthCPU.nanos(ticks: ri.ri_user_time &+ ri.ri_system_time, numer: numer, denom: denom)
            seenCPU[pid] = cpuNanos
            var u = usage[o]!
            if let before = prevCPU[pid], wall > 0 {
                u.cpu += HealthCPU.percent(prevNanos: before, nowNanos: cpuNanos, wallSeconds: wall)
            }
            u.memory += Double(ri.ri_phys_footprint)
            u.processes += 1
            usage[o] = u
        }
        prevCPU = seenCPU

        let m = memoryStats()
        let sys = HealthSystemUsage(cpu: systemCPU(), memUsed: m.used, memTotal: m.total)
        let list = usage.values.filter { $0.processes > 0 }.sorted { $0.cpu > $1.cpu }
        return (list, sys)
    }

    // ── Appels système ──

    static func allPIDs() -> [pid_t] {
        let n = proc_listallpids(nil, 0)
        guard n > 0 else { return [] }
        var buf = [pid_t](repeating: 0, count: Int(n) + 64)
        let got = buf.withUnsafeMutableBytes { raw -> Int32 in
            proc_listallpids(raw.baseAddress, Int32(raw.count))
        }
        guard got > 0 else { return [] }
        return Array(buf.prefix(Int(got)))
    }

    static func rusage(_ pid: pid_t) -> rusage_info_v4? {
        var ri = rusage_info_v4()
        let r = withUnsafeMutablePointer(to: &ri) { p -> Int32 in
            p.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(pid, RUSAGE_INFO_V4, $0)
            }
        }
        return r == 0 ? ri : nil
    }

    /// Charge de tout le Mac, par les compteurs de ticks du noyau.
    private func systemCPU() -> Double {
        var load = host_cpu_load_info()
        var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info>.size / MemoryLayout<integer_t>.size)
        let kr = withUnsafeMutablePointer(to: &load) { p -> kern_return_t in
            p.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics(host, HOST_CPU_LOAD_INFO, $0, &count)
            }
        }
        guard kr == KERN_SUCCESS else { return 0 }
        let t = load.cpu_ticks
        let ticks = [UInt64(t.0), UInt64(t.1), UInt64(t.2), UInt64(t.3)]   // user, system, idle, nice
        defer { prevTicks = ticks }
        guard let p = prevTicks else { return 0 }
        let d = zip(ticks, p).map { $0 >= $1 ? $0 - $1 : 0 }
        let total = d.reduce(0, +)
        guard total > 0 else { return 0 }
        return Double(total - d[2]) / Double(total) * 100
    }
}

// ─────────────────────────────────────────────────────────
//  Une alerte en cours
// ─────────────────────────────────────────────────────────

struct HealthAlert: Equatable {
    let key: String
    let kind: HealthKind
    let app: String          // clé de l'app (ou « disk »)
    var name: String
    var pid: pid_t
    var level: HealthLevel
    var value: String
    let since: Date

    var title: String {
        switch kind {
        case .cpu: return "\(name) sollicite le processeur"
        case .memory: return "\(name) occupe beaucoup de mémoire"
        case .disk: return "Disque de démarrage presque plein"
        }
    }
}

// ─────────────────────────────────────────────────────────
//  La surveillance
// ─────────────────────────────────────────────────────────

final class MacHealthMonitor {
    static let shared = MacHealthMonitor()

    static let capacity = 60
    static let interval: TimeInterval = 2

    var thresholds = HealthThresholds()
    /// Seuil du disque, repris des réglages de BUD (branché par l'application).
    var diskThreshold: () -> Int = { 10 }

    private(set) var samples = HealthRing<HealthSample>(capacity: MacHealthMonitor.capacity)
    private(set) var apps: [HealthAppUsage] = []
    private(set) var system = HealthSystemUsage(cpu: 0, memUsed: 0, memTotal: 0)
    private(set) var alerts: [HealthAlert] = []
    private(set) var diskFree: Int?
    private(set) var mutes: HealthMuteList
    private(set) var running = false

    private let sampler = ProcessResourceSampler()
    private let queue = DispatchQueue(label: "fr.lahbib.bud.machealth", qos: .utility)
    private var timer: Timer?
    private var tracker = OverloadTracker(window: 15)
    private var tick = 0
    private var busy = false
    private var lastEmit: [String: Date] = [:]
    private var observers: [UUID: () -> Void] = [:]
    private let muteURL = budSupportDir.appendingPathComponent("machealth.json")

    /// Les apps qu'on ne propose jamais de quitter.
    static let protected: Set<String> = ["com.apple.finder", "com.apple.dock", "com.apple.loginwindow",
                                         "com.apple.systemuiserver", "com.apple.controlcenter",
                                         "com.apple.WindowManager", "com.apple.notificationcenterui"]

    private init() {
        mutes = HealthMuteList.load(from: muteURL)
        tracker = OverloadTracker(window: thresholds.confirm)
    }

    // ── Abonnements ──

    @discardableResult
    func observe(_ f: @escaping () -> Void) -> UUID {
        let id = UUID()
        observers[id] = f
        return id
    }

    func remove(_ id: UUID) { observers[id] = nil }
    private func changed() { observers.values.forEach { $0() } }

    // ── Marche / arrêt ──

    /// Suit l'interrupteur de la carte dans le Workspace.
    func setActive(_ on: Bool) { on ? start() : stop() }

    func start() {
        guard !running else { return }
        running = true
        tracker.reset()
        queue.async { [sampler] in sampler.reset() }
        let t = Timer(timeInterval: Self.interval, repeats: true) { [weak self] _ in self?.step() }
        t.tolerance = 0.4
        RunLoop.main.add(t, forMode: .common)
        timer = t
        step()
    }

    func stop() {
        guard running else { return }
        running = false
        timer?.invalidate()
        timer = nil
        tracker.reset()
        samples.removeAll()
        apps = []
        let had = !alerts.isEmpty
        alerts = []
        if had { alertsChanged(newly: []) }
        changed()
    }

    /// Un relevé tout de suite (Exécuter, le chat) ; `then` reçoit la main
    /// une fois les chiffres à jour. Sans historique, deux relevés à 1 s
    /// d'écart pour que les pourcentages veuillent dire quelque chose.
    func refresh(then: @escaping () -> Void) {
        if samples.count >= 2 { step(then: then); return }
        step { [weak self] in
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { self?.step(then: then) }
        }
    }

    private func handles() -> [HealthAppHandle] {
        let me = ProcessInfo.processInfo.processIdentifier
        return NSWorkspace.shared.runningApplications.compactMap { a in
            guard a.activationPolicy != .prohibited, !a.isTerminated, a.processIdentifier > 0 else { return nil }
            let key = a.bundleIdentifier ?? a.bundleURL?.path ?? a.executableURL?.path ?? "pid:\(a.processIdentifier)"
            let name = a.localizedName ?? a.bundleURL?.deletingPathExtension().lastPathComponent ?? key
            return HealthAppHandle(pid: a.processIdentifier, key: key, name: name, isSelf: a.processIdentifier == me)
        }
    }

    private func step(then: (() -> Void)? = nil) {
        guard !busy else { if let t = then { DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: t) }; return }
        busy = true
        let list = handles()
        tick += 1
        let checkDisk = tick % 30 == 1
        queue.async { [weak self, sampler] in
            let r = sampler.sample(apps: list)
            var disk: Int?
            if checkDisk {
                let vols = scanVolumes()
                disk = (vols.first(where: { $0.isBoot }) ?? vols.first)?.freePercent
            }
            DispatchQueue.main.async {
                guard let s = self else { return }
                s.busy = false
                s.ingest(r.apps, r.system, disk: disk)
                then?()
            }
        }
    }

    // ── Analyse ──

    private func ingest(_ list: [HealthAppUsage], _ sys: HealthSystemUsage, disk: Int?) {
        let now = Date()
        apps = list
        system = sys
        if let d = disk { diskFree = d }
        let top = list.first { !$0.isSelf && $0.cpu >= 1 }?.name ?? ""
        samples.append(HealthSample(date: now, cpu: sys.cpu, mem: sys.memPercent, top: top))
        if mutes.prune(at: now) { saveMutes() }

        // Ce qui dépasse, hors apps en sourdine. Rien n'est confirmé
        // avant 15 s d'affilée.
        var over = Set<String>()
        var byKey: [String: (HealthAppUsage, HealthKind, HealthLevel)] = [:]
        for a in list where !a.isSelf && !mutes.isMuted(a.key, at: now) {
            let c = thresholds.cpuLevel(a.cpu)
            if c > .ok { let k = HealthKey.make(.cpu, a.key); over.insert(k); byKey[k] = (a, .cpu, c) }
            let m = thresholds.memLevel(a.memory, physical: sys.memTotal)
            if m > .ok { let k = HealthKey.make(.memory, a.key); over.insert(k); byKey[k] = (a, .memory, m) }
        }
        let change = tracker.update(over: over, at: now)

        var next = alerts.filter { $0.kind != .disk && tracker.confirmed.contains($0.key) }
        for i in next.indices {
            guard let t = byKey[next[i].key] else { continue }
            let (a, kind, lvl) = t
            next[i].level = lvl
            next[i].pid = a.pid
            next[i].value = kind == .cpu ? HealthFormat.percent(a.cpu) : HealthFormat.memory(a.memory)
        }
        var fresh: [HealthAlert] = []
        for k in change.newly.sorted() {
            guard let t = byKey[k] else { continue }
            let (a, kind, lvl) = t
            let al = HealthAlert(key: k, kind: kind, app: a.key, name: a.name, pid: a.pid, level: lvl,
                                 value: kind == .cpu ? HealthFormat.percent(a.cpu) : HealthFormat.memory(a.memory),
                                 since: now.addingTimeInterval(-tracker.elapsed(k, at: now)))
            next.append(al)
            fresh.append(al)
        }

        // Le disque : lent par nature, pas de fenêtre de 15 s.
        var th = thresholds
        th.diskWarningFree = diskThreshold()
        th.diskCriticalFree = max(2, th.diskWarningFree / 2)
        let old = alerts.first { $0.kind == .disk }
        if let free = diskFree, th.diskLevel(freePercent: free) > .ok, !mutes.isMuted("disk", at: now) {
            var d = old ?? HealthAlert(key: "disk:boot", kind: .disk, app: "disk", name: "Disque de démarrage",
                                       pid: 0, level: .warning, value: "", since: now)
            d.level = th.diskLevel(freePercent: free)
            d.value = "\(free) % libres"
            next.append(d)
            if old == nil { fresh.append(d) }
        }

        let changedLevels = next.map { $0.level } != alerts.map { $0.level } || next.count != alerts.count
        alerts = next.sorted { $0.level != $1.level ? $0.level > $1.level : $0.since < $1.since }
        if !fresh.isEmpty || !change.cleared.isEmpty || changedLevels { alertsChanged(newly: fresh) }
        changed()
    }

    var level: HealthLevel { alerts.map { $0.level }.max() ?? .ok }

    // ── Réactions : Workspace, BUD, Flux ──

    private func alertsChanged(newly: [HealthAlert]) {
        let ws = BudWorkspace.shared
        for a in newly {
            var acts: [WorkspaceEvent.Action] = []
            if a.kind == .disk {
                acts = [.muteApp("disk", a.name)]
            } else {
                acts.append(.showApp(a.pid))
                if canQuit(a.app) { acts.append(.quitApp(a.pid, a.name)) }
                acts.append(.muteApp(a.app, a.name))
                acts.append(.allowApp(a.app, a.name))
            }
            let detail = a.kind == .disk ? a.value
                : "\(a.value) depuis \(Int(Date().timeIntervalSince(a.since))) s · \(a.level.label)"
            ws.record(machealthNode, a.level == .critical ? .alert : .action, a.title, detail, acts)
            BudAgentManager.shared.onStatus?("Santé du Mac : " + a.title.lowercased(with: Locale(identifier: "fr_FR")) + ".")
            // Le câble de sortie : une alerte déclenche ce qui est branché
            // (« Nettoyage & Rangement » sur une alerte disque, par
            // exemple). Une fois par alerte et par 10 minutes au plus.
            if lastEmit[a.key].map({ Date().timeIntervalSince($0) > 600 }) ?? true {
                lastEmit[a.key] = Date()
                ws.emit(from: machealthNode)
            }
        }
        let avatar = BudAvatarController.shared
        avatar.hold(alerts.isEmpty ? nil : .alert, source: machealthNode)
        BudAgentManager.shared.publish(machealthNode, MacHealthAgent.result(self))
    }

    func canQuit(_ app: String) -> Bool {
        !Self.protected.contains(app) && app != (Bundle.main.bundleIdentifier ?? "")
    }

    // ── Actions ──

    func show(_ pid: pid_t) {
        guard let a = NSRunningApplication(processIdentifier: pid) else { return }
        a.unhide()
        _ = a.activate(options: [.activateAllWindows, .activateIgnoringOtherApps])
    }

    /// Quitter poliment. Si l'app est toujours là 4 s plus tard, BUD
    /// propose de forcer — avec confirmation.
    func quit(_ pid: pid_t, name: String, from window: NSWindow?) {
        guard let a = NSRunningApplication(processIdentifier: pid), !a.isTerminated else {
            BudWorkspace.shared.record(machealthNode, .info, "\(name) est déjà fermée", "")
            return
        }
        guard canQuit(a.bundleIdentifier ?? "") else { return }
        let asked = a.terminate()
        DispatchQueue.main.asyncAfter(deadline: .now() + (asked ? 4 : 0.1)) { [weak self] in
            if a.isTerminated {
                BudWorkspace.shared.record(machealthNode, .info, "\(name) a été quittée", "")
                self?.step()
                return
            }
            BudWorkspace.shared.record(machealthNode, .action, "\(name) ne s'est pas fermée",
                                       "Elle attend peut-être une réponse (enregistrer ?).",
                                       [.showApp(pid), .forceQuitApp(pid, name)])
            self?.forceQuit(pid, name: name, from: window, reason: "\(name) ne s'est pas fermée en 4 secondes. Elle attend peut-être que vous enregistriez un document : vérifiez-la d'abord si possible.")
        }
    }

    func forceQuit(_ pid: pid_t, name: String, from window: NSWindow?, reason: String? = nil) {
        guard let a = NSRunningApplication(processIdentifier: pid), !a.isTerminated,
              canQuit(a.bundleIdentifier ?? "") else { return }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Forcer « \(name) » à quitter ?"
        alert.informativeText = (reason.map { $0 + "\n\n" } ?? "") + "Les modifications non enregistrées dans cette app seront perdues."
        alert.addButton(withTitle: "Forcer à quitter")
        alert.addButton(withTitle: "Annuler")
        alert.addButton(withTitle: "Afficher l'app")
        let go: (NSApplication.ModalResponse) -> Void = { [weak self] r in
            switch r {
            case .alertFirstButtonReturn:
                let ok = a.forceTerminate()
                BudWorkspace.shared.record(machealthNode, ok ? .info : .alert,
                                           ok ? "\(name) a été forcée à quitter" : "Impossible de forcer \(name) à quitter",
                                           ok ? "" : "macOS a refusé : l'app appartient peut-être à un autre utilisateur.")
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { self?.step() }
            case .alertThirdButtonReturn:
                self?.show(pid)
            default: break
            }
        }
        if let w = window, w.isVisible { alert.beginSheetModal(for: w, completionHandler: go) } else { go(alert.runModal()) }
    }

    func mute(_ app: String, name: String, hours: Double = 1) {
        mutes.mute(app, for: hours * 3600, at: Date())
        saveMutes()
        dropAlerts(for: app)
        BudWorkspace.shared.record(machealthNode, .info, "\(name) ignorée pendant 1 h", "")
    }

    func allow(_ app: String, name: String) {
        mutes.allow(app)
        saveMutes()
        dropAlerts(for: app)
        BudWorkspace.shared.record(machealthNode, .info, "\(name) toujours autorisée",
                                   "Retirable depuis « Santé du Mac » dans le Flux.")
    }

    func forgetExclusions() {
        mutes = HealthMuteList()
        saveMutes()
        BudWorkspace.shared.record(machealthNode, .info, "Exclusions effacées", "Toutes les apps sont de nouveau surveillées.")
        changed()
    }

    private func dropAlerts(for app: String) {
        let before = alerts.count
        alerts.removeAll { $0.app == app }
        if alerts.count != before { alertsChanged(newly: []) }
        changed()
    }

    private func saveMutes() {
        let snapshot = mutes, url = muteURL
        queue.async { try? snapshot.save(to: url) }
    }

    // ── Le chat ──

    var chatSummary: String {
        guard running, !samples.isEmpty else {
            return "La surveillance « Santé du Mac » est en veille (Workspace)."
        }
        var s = String(format: "Processeur %.0f %%, mémoire %.0f %%.", system.cpu, system.memPercent)
        let top = apps.filter { !$0.isSelf }.prefix(3)
        if !top.isEmpty {
            s += " En tête : " + top.map { "\($0.name) (\(HealthFormat.percent($0.cpu)), \(HealthFormat.memory($0.memory)))" }
                .joined(separator: ", ") + "."
        }
        if !alerts.isEmpty {
            s += "\nÀ surveiller : " + alerts.map { "\($0.title) — \($0.value)" }.joined(separator: " ; ") + "."
        }
        return s
    }

    /// La ligne sous le nom de la carte.
    var line: String {
        guard running, let last = samples.last else { return "Démarrage de la surveillance…" }
        if let a = alerts.first { return "\(a.title) · \(a.value)" }
        var s = String(format: "CPU %.0f %% · Mém. %.0f %%", last.cpu, last.mem)
        if !last.top.isEmpty { s += " · \(last.top)" }
        return s
    }
}

// ─────────────────────────────────────────────────────────
//  L'agent, dans le Flux et le Workspace
// ─────────────────────────────────────────────────────────

final class MacHealthAgent: BudAgent {
    let id = machealthNode
    let name = "Santé du Mac"
    let summary = "Processeur, mémoire et disque en continu ; repère les apps trop gourmandes après 15 s."
    let icon = "waveform.path.ecg"
    var tint: NSColor { NSColor(srgbRed: 1.0, green: 0.42, blue: 0.48, alpha: 1) }
    let sources = [
        FlowSource(id: "processes", title: "Apps ouvertes", icon: "cpu",
                   tint: NSColor(srgbRed: 1.0, green: 0.55, blue: 0.45, alpha: 1),
                   note: "Temps processeur et mémoire de vos apps, lus par macOS toutes les 2 s. Rien ne sort du Mac.")
    ]

    var inputSummary: String? {
        let m = MacHealthMonitor.shared
        return m.running && !m.samples.isEmpty ? m.line : nil
    }

    var actions: [AgentAction] {
        let m = MacHealthMonitor.shared
        var out: [AgentAction] = []
        if let a = m.alerts.first(where: { $0.kind != .disk }) {
            out.append(AgentAction(title: "Afficher \(a.name)", icon: "macwindow", perform: { m.show(a.pid) }))
            if m.canQuit(a.app) {
                out.append(AgentAction(title: "Quitter", icon: "xmark.circle", perform: {
                    m.quit(a.pid, name: a.name, from: NSApp.keyWindow)
                }))
            }
            out.append(AgentAction(title: "Ignorer 1 h", icon: "bell.slash", perform: { m.mute(a.app, name: a.name) }))
        }
        if !m.mutes.allowed.isEmpty || !m.mutes.mutedUntil.isEmpty {
            out.append(AgentAction(title: "Effacer les exclusions", icon: "arrow.uturn.backward",
                                   perform: { m.forgetExclusions() }))
        }
        return out
    }

    func run(_ ctx: AgentContext, done: @escaping (AgentResult) -> Void) {
        let m = MacHealthMonitor.shared
        ctx.progress("Relevé des apps ouvertes…")
        DispatchQueue.main.async {
            if !m.running { m.start() }
            m.refresh { done(Self.result(m)) }
        }
    }

    static func result(_ m: MacHealthMonitor) -> AgentResult {
        let sys = m.system
        let lvl = m.level
        var cards: [BudCard] = []
        let cpuTint = sys.cpu >= m.thresholds.systemCPU ? warnColor : NSColor(srgbRed: 0.38, green: 0.78, blue: 1, alpha: 1)
        cards.append(BudCard(icon: "cpu", title: "Processeur", value: HealthFormat.percent(sys.cpu),
                             detail: "Le Mac entier", tint: cpuTint))
        cards.append(BudCard(icon: "memorychip", title: "Mémoire", value: HealthFormat.percent(sys.memPercent),
                             detail: "\(HealthFormat.memory(sys.memUsed)) sur \(HealthFormat.memory(sys.memTotal))",
                             tint: sys.memPercent >= m.thresholds.systemMem ? warnColor : NSColor(srgbRed: 0.72, green: 0.55, blue: 1, alpha: 1)))
        if let d = m.diskFree {
            cards.append(BudCard(icon: "internaldrive", title: "Disque", value: "\(d) %", detail: "libres au démarrage",
                                 tint: d <= m.diskThreshold() ? warnColor : NSColor(srgbRed: 0.30, green: 0.82, blue: 0.55, alpha: 1)))
        }
        for a in m.apps.filter({ !$0.isSelf }).prefix(3) {
            cards.append(BudCard(icon: "app.badge", title: a.name, value: HealthFormat.percent(a.cpu),
                                 detail: "RAM \(HealthFormat.memory(a.memory))" + (a.processes > 1 ? " · \(a.processes) processus" : ""),
                                 tint: m.thresholds.cpuLevel(a.cpu) > .ok ? warnColor : NSColor(white: 0.75, alpha: 1),
                                 open: { _ in m.show(a.pid) }))
        }
        let headline: String
        if let a = m.alerts.first {
            headline = m.alerts.count == 1 ? "\(a.title) (\(a.value))." : "\(m.alerts.count) alertes : \(a.title.lowercased()), …"
        } else {
            headline = String(format: "Tout va bien : processeur %.0f %%, mémoire %.0f %%.", sys.cpu, sys.memPercent)
        }
        return AgentResult(status: lvl == .ok ? .success : .warning,
                           expression: lvl == .critical ? .annoyed : (lvl == .warning ? .reflection : .happy),
                           headline: headline, cards: cards, hold: lvl == .ok ? 2.5 : 5)
    }
}
