import Cocoa
import UniformTypeIdentifiers

// ═══════════════════════════════════════════════════════════
//  Désinstaller une application, proprement
//
//  On choisit n'importe quelle application. BUD :
//
//    1. refuse les applications protégées — macOS, celles
//       d'Apple, BUD lui-même ;
//    2. cherche ce qu'elle a laissé, et seulement ce qui existe
//       vraiment sur le disque : Application Support,
//       Preferences (et ByHost), Caches, Logs, Saved Application
//       State, HTTPStorages, WebKit, Cookies, Containers, Group
//       Containers, Application Scripts, LaunchAgents — dans
//       votre bibliothèque, et pour quelques dossiers, dans
//       celle du système ;
//    3. dit si elle est ouverte, et propose de la quitter ;
//    4. montre la liste exacte, taille réelle de chaque élément,
//       avec des cases à cocher. Ce qui correspond par
//       identifiant de paquet est coché ; ce qui ne correspond
//       que par le nom ne l'est pas — à vous de voir.
//
//  Rien ne part sans votre validation. Ce qui part va à la
//  Corbeille par le Finder (NSWorkspace.recycle), qui demande
//  lui-même le mot de passe administrateur quand il le faut ;
//  chaque échec garde sa vraie raison.
// ═══════════════════════════════════════════════════════════

struct UninstallItem {
    enum Match { case bundle, identifier, name }
    var url: URL
    var bytes: Int64
    var match: Match
    /// Hors de votre dossier : le Finder demandera le mot de passe.
    var needsAdmin: Bool
    var selected: Bool

    var matchLabel: String {
        switch match {
        case .bundle: return "l'application"
        case .identifier: return "par identifiant"
        case .name: return "par nom — à vérifier"
        }
    }
}

struct UninstallPlan {
    var app: URL
    var name: String
    var bundleID: String
    var version: String
    var items: [UninstallItem]
    var running: [NSRunningApplication]
    var total: Int64 { items.reduce(0) { $0 + $1.bytes } }
}

enum AppUninstaller {

    /// Pourquoi cette application ne peut pas être désinstallée ici, ou nil.
    static func protectedReason(_ url: URL, bundleID: String?) -> String? {
        let p = url.resolvingSymlinksInPath().standardizedFileURL.path
        guard url.pathExtension.lowercased() == "app" else { return "ce n'est pas une application (.app)" }
        if p.hasPrefix("/System/") { return "application du système macOS, protégée" }
        guard let id = bundleID, !id.isEmpty else { return "identifiant de paquet introuvable : BUD ne peut pas en retrouver les fichiers sûrement" }
        if id.hasPrefix("com.apple.") { return "application d'Apple, livrée avec macOS" }
        if id == Bundle.main.bundleIdentifier || p == Bundle.main.bundlePath { return "c'est BUD lui-même" }
        if p.hasPrefix("/Applications/Utilities/") { return "utilitaire du système" }
        return nil
    }

    /// Le scan : bloquant, hors du fil principal.
    static func scan(_ app: URL) -> Result<UninstallPlan, HubError> {
        guard let b = Bundle(url: app) else { return .failure(HubError(message: "paquet illisible")) }
        let id = b.bundleIdentifier
        if let why = protectedReason(app, bundleID: id) { return .failure(HubError(message: why)) }
        let bid = id!
        let name = (b.object(forInfoDictionaryKey: "CFBundleName") as? String)
            ?? (b.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
            ?? app.deletingPathExtension().lastPathComponent
        let fileName = app.deletingPathExtension().lastPathComponent
        let version = (b.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? ""

        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser
        let lib = home.appendingPathComponent("Library")
        let sys = URL(fileURLWithPath: "/Library")
        var found: [URL: UninstallItem.Match] = [:]

        func add(_ u: URL, _ m: UninstallItem.Match) {
            guard fm.fileExists(atPath: u.path) else { return }
            if let old = found[u], old == .identifier { return }
            found[u] = m
        }
        // Les noms : celui du paquet et celui du fichier. Trop courts ou trop
        // communs, ils ne disent rien — on ne s'en sert pas.
        let generic: Set<String> = ["app", "data", "cache", "caches", "logs", "temp", "tmp", "backup", "support", "update", "updates", "helper"]
        let names = Set([name, fileName]).filter { $0.count >= 4 && !generic.contains($0.lowercased()) }

        // Dans votre bibliothèque.
        for dir in ["Application Support", "Caches", "Logs", "HTTPStorages", "WebKit", "Containers",
                    "Application Scripts", "Saved Application State"] {
            let base = lib.appendingPathComponent(dir)
            add(base.appendingPathComponent(bid), .identifier)
            add(base.appendingPathComponent(bid + ".savedState"), .identifier)
            add(base.appendingPathComponent(bid + ".binarycookies"), .identifier)
            if ["Application Support", "Caches", "Logs"].contains(dir) {
                for n in names { add(base.appendingPathComponent(n), .name) }
            }
        }
        add(lib.appendingPathComponent("Cookies/\(bid).binarycookies"), .identifier)
        add(lib.appendingPathComponent("Preferences/\(bid).plist"), .identifier)
        // Les préférences voisines (« id.helper.plist ») et ByHost (« id.<UUID>.plist »).
        for dir in ["Preferences", "Preferences/ByHost", "LaunchAgents"] {
            let base = lib.appendingPathComponent(dir)
            if let list = try? fm.contentsOfDirectory(atPath: base.path) {
                for f in list where f.hasPrefix(bid + ".") && f.hasSuffix(".plist") {
                    add(base.appendingPathComponent(f), .identifier)
                }
            }
        }
        // Les conteneurs de groupe : « TEAMID.id » ou « group.id ».
        let groups = lib.appendingPathComponent("Group Containers")
        if let list = try? fm.contentsOfDirectory(atPath: groups.path) {
            for f in list where f.hasSuffix("." + bid) || f == "group." + bid {
                add(groups.appendingPathComponent(f), .identifier)
            }
        }
        // Les rapports de plantage de cette application.
        let reports = lib.appendingPathComponent("Logs/DiagnosticReports")
        if let list = try? fm.contentsOfDirectory(atPath: reports.path) {
            for f in list where names.contains(where: { f.hasPrefix($0 + "_") || f.hasPrefix($0 + "-") }) {
                add(reports.appendingPathComponent(f), .name)
            }
        }
        // Dans la bibliothèque du système : agents et démons de lancement,
        // supports partagés. Le Finder demandera le mot de passe.
        for dir in ["LaunchAgents", "LaunchDaemons", "PrivilegedHelperTools"] {
            let base = sys.appendingPathComponent(dir)
            if let list = try? fm.contentsOfDirectory(atPath: base.path) {
                for f in list where f.hasPrefix(bid) { add(base.appendingPathComponent(f), .identifier) }
            }
        }
        add(sys.appendingPathComponent("Application Support/\(bid)"), .identifier)
        for n in names { add(sys.appendingPathComponent("Application Support/\(n)"), .name) }

        // Jamais rien de partagé avec une autre application installée : un
        // dossier au nom de l'éditeur peut servir à plusieurs de ses apps.
        var items: [UninstallItem] = [UninstallItem(url: app, bytes: CleanupScan.size(app), match: .bundle,
                                                    needsAdmin: !fm.isWritableFile(atPath: app.deletingLastPathComponent().path),
                                                    selected: true)]
        for (u, m) in found.sorted(by: { $0.key.path < $1.key.path }) {
            let admin = !u.path.hasPrefix(home.path)
            items.append(UninstallItem(url: u, bytes: CleanupScan.size(u), match: m, needsAdmin: admin,
                                       selected: m == .identifier))
        }
        let running = NSWorkspace.shared.runningApplications.filter {
            $0.bundleIdentifier == bid || $0.bundleURL?.standardizedFileURL == app.standardizedFileURL
        }
        return .success(UninstallPlan(app: app, name: name, bundleID: bid, version: version, items: items, running: running))
    }

    /// Quitte l'application proprement, en attendant jusqu'à `timeout`.
    /// Rend nil si elle est fermée, sinon la raison.
    static func quit(_ apps: [NSRunningApplication], timeout: TimeInterval = 8) -> String? {
        for a in apps { a.terminate() }
        let until = Date().addingTimeInterval(timeout)
        while Date() < until {
            if apps.allSatisfy({ $0.isTerminated }) { return nil }
            Thread.sleep(forTimeInterval: 0.25)
        }
        return "l'application n'a pas quitté (document non enregistré ? fenêtre de dialogue ouverte ?)"
    }

    struct Outcome {
        var trashed: [URL] = []
        var freed: Int64 = 0
        var failures: [String] = []
    }

    /// Le bilan réel, en résultat d'agent (nœud Nettoyage & Rangement).
    static func result(_ name: String, _ o: Outcome) -> AgentResult {
        let ok = o.trashed.count
        var cards = [BudCard(icon: "trash.fill", title: "LIBÉRÉ", value: formatBytes(o.freed),
                             detail: "\(ok) élément\(ok > 1 ? "s" : "") à la Corbeille", tint: ThreatLevel.clean.color)]
        if let f = o.failures.first {
            cards.append(BudCard(icon: "exclamationmark.triangle.fill", title: "ÉCHECS", value: "\(o.failures.count)",
                                 detail: f, tint: dangerColor))
        }
        if ok == 0 {
            return AgentResult(status: .failure, expression: .sad,
                               headline: "✕ Échec de la désinstallation de \(name) : \(o.failures.first ?? "rien n'a pu être déplacé")",
                               cards: cards, hold: 5)
        }
        if !o.failures.isEmpty {
            return AgentResult(status: .warning, expression: .annoyed,
                               headline: "\(name) : \(ok) élément\(ok > 1 ? "s" : "") à la Corbeille (\(formatBytes(o.freed))), \(o.failures.count) en échec",
                               cards: cards, hold: 5)
        }
        return AgentResult(status: .success, expression: .happy,
                           headline: "✓ \(name) désinstallée : \(formatBytes(o.freed)) libérés, \(ok) élément\(ok > 1 ? "s" : "") à la Corbeille",
                           cards: cards, hold: 4)
    }

    /// La demande transmise à la file des approbations : les éléments
    /// réellement trouvés, cochés comme dans la fiche.
    static func approval(_ plan: UninstallPlan) -> ApprovalRequest {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let items = plan.items.map { it -> ApprovalItem in
            let shown = it.url.path.hasPrefix(home) ? "~" + it.url.path.dropFirst(home.count) : Substring(it.url.path)
            return ApprovalItem(id: it.url.path, label: it.match == .bundle ? plan.app.lastPathComponent : it.url.lastPathComponent,
                                detail: "\(shown) · \(it.matchLabel)" + (it.needsAdmin ? " · mot de passe" : ""),
                                icon: it.match == .bundle ? "app.fill" : "folder.fill", bytes: it.bytes,
                                selected: it.selected, url: it.url)
        }
        return ApprovalRequest(
            title: "Désinstaller \(plan.name) ?",
            message: "\(plan.bundleID) · \(formatBytes(plan.total)) trouvés. Les éléments cochés partent à la Corbeille par le Finder.",
            items: items, confirmLabel: "Mettre à la Corbeille", destructive: true,
            perform: { chosen, finish in
                // Rouverte entre-temps ? Rien ne part tant qu'elle tourne.
                if NSWorkspace.shared.runningApplications.contains(where: { $0.bundleIdentifier == plan.bundleID }) {
                    return finish(AgentResult(status: .failure, expression: .sad,
                                              headline: "✕ Échec : \(plan.name) est ouverte — quittez-la d'abord, puis relancez la désinstallation.", hold: 5))
                }
                let paths = Set(chosen.map { $0.id })
                let picked = plan.items.filter { paths.contains($0.url.path) }
                DispatchQueue.global(qos: .userInitiated).async {
                    let o = AppUninstaller.recycle(picked) { _ in }
                    finish(AppUninstaller.result(plan.name, o))
                }
            })
    }

    /// Met les éléments choisis à la Corbeille, un par un, par le Finder.
    /// Bloquant : hors du fil principal.
    static func recycle(_ items: [UninstallItem], progress: (String) -> Void) -> Outcome {
        var out = Outcome()
        for (i, it) in items.enumerated() {
            progress("\(i + 1)/\(items.count) · \(it.url.lastPathComponent)")
            let sem = DispatchSemaphore(value: 0)
            var err: Error?
            DispatchQueue.main.async {
                NSWorkspace.shared.recycle([it.url]) { _, e in err = e; sem.signal() }
            }
            if sem.wait(timeout: .now() + 120) == .timedOut {
                out.failures.append("\(it.url.lastPathComponent) : le Finder n'a pas répondu")
                continue
            }
            if let e = err {
                let ns = e as NSError
                let why = ns.code == NSUserCancelledError ? "mot de passe administrateur refusé ou annulé"
                    : (ns.code == NSFileWriteNoPermissionError ? "droits insuffisants" : e.localizedDescription)
                out.failures.append("\(it.url.lastPathComponent) : \(why)")
            } else if FileManager.default.fileExists(atPath: it.url.path) {
                out.failures.append("\(it.url.lastPathComponent) : toujours présent après la mise à la corbeille")
            } else {
                out.trashed.append(it.url)
                out.freed += it.bytes
            }
        }
        return out
    }
}

// ═══════════════════════════════════════════════════════════
//  La fiche de désinstallation
// ═══════════════════════════════════════════════════════════

final class UninstallSheet: NSView {
    var onClose: (() -> Void)?
    var onStatus: ((String) -> Void)?
    var onDone: (() -> Void)?

    private var plan: UninstallPlan
    private let card = NSView()
    private let scroll = NSScrollView()
    private var totalLabel: NSTextField!
    private var goBtn: GlassButton!
    private var runningBar: NSView?
    private var busy = false
    private var resultText: (String, Bool)?
    /// L'identifiant de cette demande dans la file des approbations.
    var queueID: String { "uninstall:" + plan.bundleID }

    init(frame: NSRect, plan: UninstallPlan) {
        self.plan = plan
        super.init(frame: frame)
        wantsLayer = true
        build()
        // Tranchée depuis la section Agents : la fiche n'a plus d'objet.
        NotificationCenter.default.addObserver(self, selector: #selector(resolvedElsewhere(_:)),
                                               name: .budApprovalResolved, object: nil)
    }
    deinit { NotificationCenter.default.removeObserver(self) }

    @objc private func resolvedElsewhere(_ n: Notification) {
        guard (n.object as? String) == queueID, !busy, resultText == nil else { return }
        onStatus?("Désinstallation de \(plan.name) tranchée depuis la section Agents.")
        onClose?()
    }
    required init?(coder: NSCoder) { fatalError() }

    override func mouseDown(with e: NSEvent) {}
    override func draw(_ dirty: NSRect) {
        NSColor.black.withAlphaComponent(TH.dark ? 0.5 : 0.28).setFill()
        bounds.fill()
    }

    private func build() {
        subviews.forEach { $0.removeFromSuperview() }
        card.subviews.forEach { $0.removeFromSuperview() }
        let W = bounds.width - 16, H = bounds.height - 16
        card.frame = NSRect(x: 8, y: 8, width: W, height: H)
        card.wantsLayer = true
        card.layer?.cornerRadius = 20
        card.layer?.backgroundColor = (TH.dark ? NSColor(calibratedWhite: 0.09, alpha: 0.97)
                                               : NSColor(calibratedWhite: 0.98, alpha: 0.97)).cgColor
        card.layer?.borderWidth = 0.8
        card.layer?.borderColor = TH.fill(0.16).cgColor
        addSubview(card)

        let icon = NSImageView(frame: NSRect(x: 18, y: H - 62, width: 46, height: 46))
        icon.image = NSWorkspace.shared.icon(forFile: plan.app.path)
        card.addSubview(icon)
        card.addSubview(mkLabel("Désinstaller \(plan.name)" + (plan.version.isEmpty ? "" : " \(plan.version)"),
                                NSRect(x: 74, y: H - 36, width: W - 190, height: 22), 15.5, .bold))
        card.addSubview(mkLabel("\(plan.bundleID)  ·  \(plan.items.count) élément\(plan.items.count > 1 ? "s" : "") trouvé\(plan.items.count > 1 ? "s" : "") · \(formatBytes(plan.total)) au total",
                                NSRect(x: 74, y: H - 56, width: W - 190, height: 15), 11, .medium, alpha: 0.55))
        let close = GlassButton(frame: NSRect(x: W - 112, y: H - 46, width: 96, height: 30), title: "Fermer", icon: "xmark", compact: true)
        close.onClick = { [weak self] _ in self?.onClose?() }
        card.addSubview(close)

        var top = H - 76
        // Ouverte : on propose de la quitter. Tant qu'elle tourne, rien ne part.
        let stillRunning = plan.running.filter { !$0.isTerminated }
        if !stillRunning.isEmpty {
            let bar = NSView(frame: NSRect(x: 14, y: top - 40, width: W - 28, height: 36))
            bar.wantsLayer = true
            bar.layer?.cornerRadius = 12
            bar.layer?.backgroundColor = warnColor.withAlphaComponent(0.16).cgColor
            let l = mkLabel("\(plan.name) est ouverte : elle doit être quittée avant la désinstallation.",
                            NSRect(x: 12, y: 10, width: W - 200, height: 16), 11.5, .semibold)
            l.textColor = warnColor
            bar.addSubview(l)
            let q = GlassButton(frame: NSRect(x: W - 28 - 150, y: 4, width: 142, height: 28), title: "Quitter l'app", icon: "power", compact: true)
            q.onClick = { [weak self] _ in self?.quitApp() }
            bar.addSubview(q)
            card.addSubview(bar)
            runningBar = bar
            top -= 46
        }

        scroll.frame = NSRect(x: 10, y: 62, width: W - 20, height: top - 66)
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.scrollerStyle = .overlay
        scroll.autohidesScrollers = true
        card.addSubview(scroll)
        rebuildRows()

        totalLabel = mkLabel("", NSRect(x: 18, y: 22, width: W - 300, height: 17), 12, .semibold)
        card.addSubview(totalLabel)
        let cancel = GlassButton(frame: NSRect(x: W - 280, y: 14, width: 100, height: 34), title: "Refuser")
        cancel.toolTip = "Ne rien désinstaller, et retirer la demande de la section Agents."
        cancel.onClick = { [weak self] _ in
            guard let s = self else { return }
            ApprovalManager.shared.withdraw(s.queueID)
            s.onClose?()
        }
        goBtn = GlassButton(frame: NSRect(x: W - 172, y: 14, width: 156, height: 34), title: "Mettre à la corbeille", icon: "trash", prominent: true)
        goBtn.destructive = true
        goBtn.onClick = { [weak self] _ in self?.confirm() }
        card.addSubview(cancel)
        card.addSubview(goBtn)
        updateTotal()
    }

    private func rebuildRows() {
        let w = scroll.bounds.width - 4, rowH: CGFloat = 44
        let doc = FlippedView(frame: NSRect(x: 0, y: 0, width: w, height: max(scroll.bounds.height, CGFloat(plan.items.count) * rowH)))
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        for (i, it) in plan.items.enumerated() {
            let y = CGFloat(i) * rowH
            let cb = NSButton(checkboxWithTitle: "", target: self, action: #selector(toggle(_:)))
            cb.frame = NSRect(x: 6, y: y + 12, width: 20, height: 20)
            cb.tag = i
            cb.state = it.selected ? .on : .off
            cb.isEnabled = !busy
            doc.addSubview(cb)
            let shown = it.url.path.hasPrefix(home) ? "~" + it.url.path.dropFirst(home.count) : it.url.path
            let title = it.match == .bundle ? "\(plan.app.lastPathComponent)" : it.url.lastPathComponent
            doc.addSubview(mkLabel(title, NSRect(x: 32, y: y + 4, width: w - 200, height: 17), 12.5, .semibold))
            let sub = mkLabel(String(shown), NSRect(x: 32, y: y + 22, width: w - 200, height: 15), 10.5, .medium, alpha: 0.5)
            sub.lineBreakMode = .byTruncatingMiddle
            sub.toolTip = it.url.path
            doc.addSubview(sub)
            doc.addSubview(mkLabel(formatBytes(it.bytes), NSRect(x: w - 160, y: y + 4, width: 150, height: 17), 12, .semibold, alpha: 0.85, .right))
            var tag = it.matchLabel
            if it.needsAdmin { tag += " · mot de passe" }
            let tl = mkLabel(tag, NSRect(x: w - 200, y: y + 22, width: 190, height: 15), 10, .medium, alpha: 0.5, .right)
            if it.match == .name { tl.textColor = warnColor }
            doc.addSubview(tl)
        }
        scroll.documentView = doc
    }

    @objc private func toggle(_ b: NSButton) {
        guard plan.items.indices.contains(b.tag) else { return }
        plan.items[b.tag].selected = b.state == .on
        updateTotal()
    }

    private func updateTotal() {
        let chosen = plan.items.filter { $0.selected }
        let running = plan.running.contains { !$0.isTerminated }
        if let r = resultText {
            totalLabel.stringValue = r.0
            totalLabel.textColor = r.1 ? ThreatLevel.clean.color : dangerColor
        } else {
            totalLabel.stringValue = "\(chosen.count) élément\(chosen.count > 1 ? "s" : "") coché\(chosen.count > 1 ? "s" : "") · \(formatBytes(chosen.reduce(0) { $0 + $1.bytes }))"
            totalLabel.textColor = TH.text
        }
        goBtn.enabledFlag = !busy && !chosen.isEmpty && !running && resultText == nil
        goBtn.toolTip = running ? "Quittez d'abord \(plan.name)." : nil
    }

    private func quitApp() {
        let apps = plan.running
        onStatus?("Fermeture de \(plan.name)…")
        BudAgentManager.shared.onExpression?(.working, 12)
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let err = AppUninstaller.quit(apps)
            DispatchQueue.main.async {
                guard let s = self else { return }
                if let e = err {
                    s.onStatus?("✕ Échec : \(e)")
                    BudAgentManager.shared.onExpression?(.sad, 3)
                } else {
                    s.onStatus?("\(s.plan.name) est fermée.")
                    BudAgentManager.shared.onExpression?(.neutral, 1)
                }
                s.build()
            }
        }
    }

    /// La validation explicite : la liste exacte de ce qui part.
    private func confirm() {
        let chosen = plan.items.filter { $0.selected }
        guard !chosen.isEmpty else { return }
        let a = NSAlert()
        a.messageText = "Mettre \(chosen.count) élément\(chosen.count > 1 ? "s" : "") à la Corbeille ?"
        let list = chosen.prefix(8).map { "• " + $0.url.lastPathComponent }.joined(separator: "\n")
        a.informativeText = "\(plan.name) · \(formatBytes(chosen.reduce(0) { $0 + $1.bytes }))\n\n\(list)"
            + (chosen.count > 8 ? "\n… et \(chosen.count - 8) autre\(chosen.count - 8 > 1 ? "s" : "")" : "")
            + "\n\nTout part dans la Corbeille, d'où vous pouvez le remettre en place."
            + (chosen.contains { $0.needsAdmin } ? " Le Finder demandera votre mot de passe pour les éléments du système." : "")
        a.alertStyle = .warning
        a.addButton(withTitle: "Annuler")
        let ok = a.addButton(withTitle: "Mettre à la Corbeille")
        ok.hasDestructiveAction = true
        NSApp.activate(ignoringOtherApps: true)
        guard a.runModal() == .alertSecondButtonReturn else { return }
        execute(chosen)
    }

    private func execute(_ chosen: [UninstallItem]) {
        // Elle a pu être rouverte entre-temps.
        if NSWorkspace.shared.runningApplications.contains(where: { $0.bundleIdentifier == plan.bundleID }) {
            plan.running = NSWorkspace.shared.runningApplications.filter { $0.bundleIdentifier == plan.bundleID }
            onStatus?("✕ Échec : \(plan.name) est ouverte — quittez-la d'abord.")
            BudAgentManager.shared.onExpression?(.sad, 3)
            build()
            return
        }
        busy = true
        // Tranchée ici : elle quitte la file.
        ApprovalManager.shared.withdraw(queueID)
        rebuildRows()
        updateTotal()
        let name = plan.name
        let work: (AgentContext, @escaping (AgentResult) -> Void) -> Void = { ctx, finish in
            DispatchQueue.global(qos: .userInitiated).async {
                let o = AppUninstaller.recycle(chosen) { ctx.progress($0) }
                let r = AppUninstaller.result(name, o)
                finish(r)
            }
        }
        let m = BudAgentManager.shared
        let after: (AgentResult) -> Void = { [weak self] r in
            guard let s = self else { return }
            s.busy = false
            s.resultText = (r.headline, r.status == .success)
            s.onStatus?(r.headline)
            s.onDone?()
            s.rebuildRows()
            s.updateTotal()
        }
        if m.agent("cleanup") != nil, m.state("cleanup").status != .running {
            m.runTask("cleanup", title: "Désinstallation de \(name)", then: after, work)
        } else {
            m.onExpression?(.working, 60)
            work(AgentContext(progress: { _ in })) { r in
                DispatchQueue.main.async {
                    m.onExpression?(r.expression, r.hold)
                    after(r)
                }
            }
        }
    }
}

/// Choisir une application, la scanner, montrer la fiche.
enum UninstallFlow {
    static func choose(in host: NSView, onStatus: @escaping (String) -> Void, onDone: @escaping () -> Void) {
        let p = NSOpenPanel()
        p.directoryURL = URL(fileURLWithPath: "/Applications")
        p.allowedContentTypes = [.applicationBundle]
        p.allowsMultipleSelection = false
        p.message = "Choisissez l'application à désinstaller. BUD montrera tout ce qu'il a trouvé avant de toucher à quoi que ce soit."
        p.prompt = "Analyser"
        NSApp.activate(ignoringOtherApps: true)
        guard p.runModal() == .OK, let u = p.url else { return }
        onStatus("Recherche des fichiers de \(u.deletingPathExtension().lastPathComponent)…")
        BudAgentManager.shared.onExpression?(.working, 20)
        DispatchQueue.global(qos: .userInitiated).async {
            let r = AppUninstaller.scan(u)
            DispatchQueue.main.async {
                switch r {
                case .failure(let e):
                    onStatus("✕ \(u.deletingPathExtension().lastPathComponent) : \(e.message)")
                    BudAgentManager.shared.onExpression?(.sad, 3)
                case .success(let plan):
                    BudAgentManager.shared.onExpression?(.reflection, 2)
                    onStatus("\(plan.items.count) élément\(plan.items.count > 1 ? "s" : "") trouvé\(plan.items.count > 1 ? "s" : "") pour \(plan.name) · \(formatBytes(plan.total)). Rien n'est touché sans votre validation.")
                    // La demande entre dans la file (section Agents) ; la fiche
                    // et la file restent liées.
                    ApprovalManager.shared.submit(id: "uninstall:" + plan.bundleID, node: "cleanup",
                                                  source: "Nettoyage & Rangement",
                                                  title: "Désinstaller \(plan.name)",
                                                  message: "\(plan.items.count) élément\(plan.items.count > 1 ? "s" : "") trouvé\(plan.items.count > 1 ? "s" : "") · \(formatBytes(plan.total))",
                                                  icon: "trash.square.fill",
                                                  tint: NSColor(calibratedRed: 0.36, green: 0.82, blue: 0.62, alpha: 1),
                                                  request: AppUninstaller.approval(plan))
                    let sheet = UninstallSheet(frame: host.bounds, plan: plan)
                    sheet.autoresizingMask = [.width, .height]
                    sheet.onStatus = onStatus
                    sheet.onDone = onDone
                    sheet.onClose = { [weak sheet] in sheet?.removeFromSuperview() }
                    host.addSubview(sheet, positioned: .above, relativeTo: nil)
                }
            }
        }
    }
}
