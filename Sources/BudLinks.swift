import Cocoa

// ═══════════════════════════════════════════════════════════
//  Les applications reliées
//
//  Une application se relie à BUD en déposant un manifeste :
//
//    BUD-Assistant/links/<id>/manifest.json
//
//  BUD ne l'utilise qu'une fois cochée dans « Applications
//  reliées ». La demande part dans links/<id>/inbox, BUD ouvre
//  l'application, qui écrit son avancement dans outbox. Quand
//  elle demande un accord, il entre dans la file des
//  approbations de BUD, élément par élément ; la réponse repart
//  dans inbox. Rien n'est validé sans un clic.
// ═══════════════════════════════════════════════════════════

struct LinkedApp: Decodable {
    struct Command: Decodable {
        let id: String
        let title: String
        let phrases: [String]
    }
    let contract: Int
    let id: String
    let name: String
    let bundleID: String
    let commands: [Command]

    var folder: URL { BudLinks.root.appendingPathComponent(id, isDirectory: true) }
}

private struct LinkState: Decodable {
    struct Item: Decodable {
        let id: String
        let label: String
        let detail: String
        let selected: Bool
    }
    struct Approval: Decodable {
        let n: Int
        let title: String
        let items: [Item]
    }
    let state: String
    let step: String?
    let approval: Approval?
    let summary: [String]?
    let error: String?
}

final class BudLinks: NSObject {
    static let shared = BudLinks()
    static let root = budSupportDir.appendingPathComponent("links", isDirectory: true)

    private static let enabledKey = "budLinkedApps"
    private var jobs: [String: Job] = [:]

    var enabled: Set<String> {
        get { Set(UserDefaults.standard.stringArray(forKey: Self.enabledKey) ?? []) }
        set { UserDefaults.standard.set(Array(newValue), forKey: Self.enabledKey) }
    }

    /// Les manifestes, relus seulement quand le dossier `links` change :
    /// le chat interroge cette liste à chaque phrase.
    private var cachedApps: [LinkedApp] = []
    private var cacheStamp: Date?

    /// Les manifestes lisibles. Le nom du dossier fait foi comme identifiant.
    func apps() -> [LinkedApp] {
        let fm = FileManager.default
        // La date du dossier change quand une application ajoute ou retire
        // son sous-dossier ; celle de chaque manifeste, quand il est
        // réécrit. Les deux réunies suffisent à savoir s'il faut relire.
        let folders = (try? fm.contentsOfDirectory(at: Self.root, includingPropertiesForKeys: nil)) ?? []
        let stamp = ([Self.root] + folders.map { $0.appendingPathComponent("manifest.json") }).compactMap {
            (try? $0.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        }.max() ?? .distantPast
        if let c = cacheStamp, c == stamp { return cachedApps }
        cacheStamp = stamp
        cachedApps = folders.compactMap { folder -> LinkedApp? in
            guard let data = try? Data(contentsOf: folder.appendingPathComponent("manifest.json")), data.count < 65_536,
                  let app = try? JSONDecoder().decode(LinkedApp.self, from: data),
                  app.contract == 1, app.id == folder.lastPathComponent,
                  app.id.range(of: "^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$", options: .regularExpression) != nil else { return nil }
            return app
        }.sorted { $0.name < $1.name }
        return cachedApps
    }

    /// L'application est-elle présente sur ce Mac ? Un manifeste peut
    /// survivre à l'application qui l'a déposé.
    func installed(_ app: LinkedApp) -> Bool {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: app.bundleID) != nil
    }

    /// Prête à recevoir une tâche : cochée et installée. Sinon, BUD fait
    /// la tâche lui-même (« Orkestral d'abord, BUD en secours »).
    func ready(_ app: LinkedApp) -> Bool { enabled.contains(app.id) && installed(app) }

    /// La commande qu'une phrase désigne : un verbe d'action et un mot de la commande.
    func match(_ u: Utterance) -> (app: LinkedApp, command: LinkedApp.Command)? {
        let verbs = ["nettoi", "nettoy", "range", "trie", "trier", "analyse", "lance", "supprime", "fais", "occupe", "menage"]
        for app in apps() {
            let named = u.norm.contains(BudToolManager.normalize(app.name)) || (app.id == "orkestral" && u.norm.contains("orchestral"))
            guard named || u.has(verbs) else { continue }
            if let command = app.commands.first(where: { c in c.phrases.contains { u.norm.contains(BudToolManager.normalize($0)) } }) {
                return (app, command)
            }
            if named, let command = app.commands.first { return (app, command) }
        }
        return nil
    }

    // ── Choix des applications ──

    func showPicker() {
        let apps = self.apps()
        let alert = NSAlert()
        alert.messageText = "Applications reliées à BUD"
        if apps.isEmpty {
            alert.informativeText = "Aucune application ne s'est annoncée. Ouvrez Orkestral, puis Réglages › Relier à BUD."
            alert.addButton(withTitle: "OK")
            NSApp.activate(ignoringOtherApps: true)
            alert.runModal()
            return
        }
        alert.informativeText = "BUD confie ces tâches aux applications cochées ; si l'une n'est pas installée, il les fait lui-même."
        let on = enabled
        let boxes = apps.map { app -> NSButton in
            let missing = self.installed(app) ? "" : " (non installée : BUD fera ces tâches lui-même)"
            let box = NSButton(checkboxWithTitle: "\(app.name) — \(app.commands.map { $0.title }.joined(separator: ", "))\(missing)",
                               target: nil, action: nil)
            box.state = on.contains(app.id) ? .on : .off
            return box
        }
        let stack = NSStackView(views: boxes)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.frame = NSRect(x: 0, y: 0, width: 420, height: CGFloat(boxes.count) * 24)
        alert.accessoryView = stack
        alert.addButton(withTitle: "Enregistrer")
        alert.addButton(withTitle: "Annuler")
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        enabled = Set(zip(apps, boxes).filter { $0.1.state == .on }.map { $0.0.id })
    }

    // ── Une demande ──

    private final class Job {
        let id = UUID().uuidString
        let app: LinkedApp
        let report: (String) -> Void
        var timer: Timer?
        var seen = 0
        var answered: Set<Int> = []
        var started = false
        var age = 0
        var observers: [NSObjectProtocol] = []
        init(_ app: LinkedApp, _ report: @escaping (String) -> Void) { self.app = app; self.report = report }
    }

    func start(_ app: LinkedApp, _ command: LinkedApp.Command, report: @escaping (String) -> Void) -> String {
        guard jobs[app.id] == nil else { return "\(app.name) travaille déjà sur une demande." }
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: app.bundleID) else {
            return "Je ne trouve pas \(app.name) sur ce Mac. Glissez-la dans Applications."
        }
        let job = Job(app, report)
        for name in ["inbox", "outbox"] {
            try? FileManager.default.createDirectory(at: app.folder.appendingPathComponent(name), withIntermediateDirectories: true,
                                                     attributes: [.posixPermissions: 0o700])
        }
        guard write(["job": job.id, "command": command.id], to: app.folder.appendingPathComponent("inbox/\(job.id).json")) else {
            return "Je n'ai pas pu transmettre la demande à \(app.name)."
        }
        let config = NSWorkspace.OpenConfiguration()
        config.activates = false
        NSWorkspace.shared.openApplication(at: url, configuration: config, completionHandler: nil)
        job.timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.poll(job) }
        jobs[app.id] = job
        return "Je confie « \(command.title) » à \(app.name). Je vous demanderai votre accord avant tout changement."
    }

    private func poll(_ job: Job) {
        job.age += 1
        let url = job.app.folder.appendingPathComponent("outbox/\(job.id).json")
        guard let data = try? Data(contentsOf: url), data.count < 1_048_576,
              let state = try? JSONDecoder().decode(LinkState.self, from: data) else {
            if !job.started, job.age > 60 { finish(job, "\(job.app.name) n'a pas répondu. Mettez-la à jour, puis réessayez.") }
            return
        }
        job.started = true
        switch state.state {
        case "approval":
            if let approval = state.approval, approval.n > job.seen {
                job.seen = approval.n
                ask(job, approval)
            }
        case "done":
            let lines = state.summary ?? []
            finish(job, "\(job.app.name) a terminé." + (lines.isEmpty ? "" : "\n" + lines.joined(separator: "\n")))
        case "failed":
            finish(job, "\(job.app.name) : \(state.error ?? "échec")")
        default:
            break
        }
        if job.age > 3600 { finish(job, "\(job.app.name) met trop de temps : j'arrête d'attendre.") }
    }

    private func ask(_ job: Job, _ approval: LinkState.Approval) {
        let id = "link:\(job.id):\(approval.n)"
        let items = approval.items.map {
            ApprovalItem(id: $0.id, label: $0.label, detail: $0.detail, icon: "checkmark.circle", selected: $0.selected)
        }
        let request = ApprovalRequest(title: approval.title, message: "\(items.count) proposition(s) de \(job.app.name).",
                                      items: items, confirmLabel: "Accepter", destructive: false) { [weak self] chosen, done in
            job.answered.insert(approval.n)
            self?.answer(job, approval.n, chosen.map { $0.id })
            done(AgentResult(status: .success, expression: .happy, headline: "Accord transmis à \(job.app.name)."))
        }
        // La file retire la demande avant d'exécuter : on attend un tour avant de conclure au refus.
        let observer = NotificationCenter.default.addObserver(forName: .budApprovalResolved, object: nil, queue: .main) { [weak self] note in
            guard note.object as? String == id else { return }
            DispatchQueue.main.async {
                guard !job.answered.contains(approval.n) else { return }
                job.answered.insert(approval.n)
                self?.answer(job, approval.n, [])
            }
        }
        job.observers.append(observer)
        ApprovalManager.shared.submit(id: id, node: "link-\(job.app.id)", source: job.app.name, title: approval.title,
                                      message: request.message, icon: "link", tint: .systemOrange, request: request)
        job.report("\(job.app.name) attend votre accord : « \(approval.title) ». Ouvrez « Demandes des agents ».")
    }

    private func answer(_ job: Job, _ n: Int, _ accepted: [String]) {
        _ = write(["accepted": accepted], to: job.app.folder.appendingPathComponent("inbox/\(job.id).answer-\(n).json"))
    }

    private func finish(_ job: Job, _ text: String) {
        job.timer?.invalidate()
        job.observers.forEach { NotificationCenter.default.removeObserver($0) }
        jobs[job.app.id] = nil
        if job.seen > 0 { ApprovalManager.shared.withdraw("link:\(job.id):\(job.seen)") }
        try? FileManager.default.removeItem(at: job.app.folder.appendingPathComponent("outbox/\(job.id).json"))
        job.report(text)
    }

    private func write(_ object: [String: Any], to url: URL) -> Bool {
        guard let data = try? JSONSerialization.data(withJSONObject: object) else { return false }
        return (try? data.write(to: url, options: .atomic)) != nil
    }
}

/// « Nettoie ma boîte mail » : confié à une application reliée.
struct LinkedAppsIntent: IntentHandler {
    let domain = IntentDomain.apps

    func score(_ u: Utterance) -> Double {
        if u.has(["applications reliees", "apps reliees", "application reliee"]) { return 1 }
        guard let found = BudLinks.shared.match(u) else { return 0 }
        // Une application non cochée ne prend pas la place de BUD, sauf si on la nomme.
        // Orkestral d'abord quand il est coché et présent ; BUD en secours
        // sinon, sauf si on nomme l'application (on explique alors).
        let named = u.norm.contains(BudToolManager.normalize(found.app.name)) || u.norm.contains("orchestral")
        return named || BudLinks.shared.ready(found.app) ? 1 : 0
    }

    func handle(_ u: Utterance, _ ctx: IntentContext) -> String? {
        if u.has(["applications reliees", "apps reliees", "application reliee"]) {
            DispatchQueue.main.async { BudLinks.shared.showPicker() }
            return "Voici les applications reliées."
        }
        guard let found = BudLinks.shared.match(u) else { return nil }
        guard BudLinks.shared.enabled.contains(found.app.id) else {
            DispatchQueue.main.async { BudLinks.shared.showPicker() }
            return "Cochez d'abord \(found.app.name) dans les applications reliées, puis redemandez."
        }
        return BudLinks.shared.start(found.app, found.command, report: ctx.late)
    }
}
