import Cocoa

// ═══════════════════════════════════════════════════════════
//  Les agents du Flux
//
//  Tous lisent le vrai Mac, hors du fil principal, et rendent
//  ce qu'ils ont réellement trouvé. Il n'y a ni mode démo ni
//  données d'exemple : un agent sans entrée dit qu'il attend,
//  un agent qui échoue dit pourquoi. Aucun ne supprime ni ne
//  déplace quoi que ce soit de lui-même : ce qui toucherait au
//  disque revient en fiche d'approbation, et c'est
//  l'utilisateur qui coche.
// ═══════════════════════════════════════════════════════════

private let tintCleanup  = NSColor(calibratedRed: 0.36, green: 0.84, blue: 0.62, alpha: 1)
private let tintSecurity = NSColor(calibratedRed: 1.00, green: 0.46, blue: 0.42, alpha: 1)
private let tintSky      = NSColor(calibratedRed: 0.42, green: 0.70, blue: 1.00, alpha: 1)

// ═══════════════════════════════════════════════════════════
//  1. Nettoyage & Rangement
// ═══════════════════════════════════════════════════════════

/// Une application qui dort, et ce qu'elle a laissé dans la bibliothèque.
struct DormantApp {
    var url: URL
    var name: String
    var bundleID: String
    var lastUsed: Date?
    var bytes: Int64
    var fromAppStore: Bool
    var leftovers: [URL]
}

/// Le nom que l'on donne, dans le plan, à une application proposée à la
/// désinstallation.
typealias AppUninstallCandidate = DormantApp

/// Un fichier posé sur le Bureau depuis longtemps, et le dossier où le
/// ranger.
struct DeskItem {
    var url: URL
    var category: String
    var bytes: Int64
    var age: Int
}

/// Ce que l'agent a réellement trouvé, avant toute décision.
struct CleanupPlan {
    var downloads: [ClutterFile] = []
    var desktop: [DeskItem] = []
    var apps: [AppUninstallCandidate] = []
    var isEmpty: Bool { downloads.isEmpty && desktop.isEmpty && apps.isEmpty }
}

/// Un fichier des téléchargements qui mérite un regard.
struct ClutterFile {
    var url: URL
    var reason: String
    var bytes: Int64
    /// Coché d'avance dans la fiche : seulement les installeurs anciens,
    /// le cas où l'on ne regrette jamais.
    var preselect: Bool
}

enum CleanupScan {
    static let day: TimeInterval = 86_400

    static func size(_ u: URL) -> Int64 {
        var dir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: u.path, isDirectory: &dir) else { return 0 }
        if dir.boolValue { return Cleaner.sizeOf(u, limit: 20_000).bytes }
        return Int64((try? u.resourceValues(forKeys: [.totalFileAllocatedSizeKey]))?
                        .totalFileAllocatedSize ?? 0)
    }

    static func downloads(limit: Int = 40) -> [ClutterFile] {
        let fm = FileManager.default
        guard let dl = fm.urls(for: .downloadsDirectory, in: .userDomainMask).first,
              let items = try? fm.contentsOfDirectory(
                at: dl, includingPropertiesForKeys: [.contentAccessDateKey, .contentModificationDateKey],
                options: [.skipsHiddenFiles]) else { return [] }
        let now = Date()
        var out: [ClutterFile] = []
        let suspects = Dictionary(MailGuard.scanDownloads().map { ($0.url.path, $0.reason) },
                                  uniquingKeysWith: { a, _ in a })
        for u in items {
            let v = try? u.resourceValues(forKeys: [.contentAccessDateKey, .contentModificationDateKey])
            let touched = max(v?.contentAccessDate ?? .distantPast, v?.contentModificationDate ?? .distantPast)
            let age = now.timeIntervalSince(touched) / day
            let ext = u.pathExtension.lowercased()

            if let why = suspects[u.path] {
                out.append(ClutterFile(url: u, reason: "Suspect : \(why)", bytes: size(u), preselect: false))
            } else if ["dmg", "pkg", "mpkg"].contains(ext), age > 7 {
                out.append(ClutterFile(url: u, reason: "Installeur, ouvert il y a \(Int(age)) j",
                                       bytes: size(u), preselect: true))
            } else if age > 90 {
                let b = size(u)
                // Les petits fichiers anciens ne valent pas une ligne : la
                // fiche serait longue, et le gain nul.
                if b > 50_000_000 {
                    out.append(ClutterFile(url: u, reason: "Pas ouvert depuis \(Int(age)) j",
                                           bytes: b, preselect: false))
                }
            }
            if out.count >= limit { break }
        }
        return out.sorted { $0.bytes > $1.bytes }
    }

    /// Applications non ouvertes depuis `days` jours.
    ///
    /// Exclues d'office : celles d'Apple, celles du système, celles qui
    /// tournent en ce moment, et BUD lui-même. La date d'usage vient de
    /// Spotlight ; sans elle, on prend la date d'accès du paquet, et sans
    /// aucune des deux, on ne propose rien — on ne désinstalle pas sur
    /// une supposition.
    static func dormantApps(excluding running: Set<String>, days: Double = 120) -> [DormantApp] {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser
        let roots = [URL(fileURLWithPath: "/Applications"), home.appendingPathComponent("Applications")]
        let lib = home.appendingPathComponent("Library")
        let now = Date()
        var out: [DormantApp] = []

        for root in roots {
            guard let items = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil,
                                                          options: [.skipsHiddenFiles]) else { continue }
            for u in items where u.pathExtension == "app" {
                let path = u.standardizedFileURL.path
                if running.contains(path) || path.hasPrefix("/System/") { continue }
                guard let b = Bundle(url: u), let id = b.bundleIdentifier,
                      !id.hasPrefix("com.apple.") else { continue }

                var last = NSMetadataItem(url: u)?.value(forAttribute: "kMDItemLastUsedDate") as? Date
                if last == nil {
                    last = (try? u.resourceValues(forKeys: [.contentAccessDateKey]))?.contentAccessDate
                }
                guard let used = last, now.timeIntervalSince(used) / day > days else { continue }

                let name = (b.object(forInfoDictionaryKey: "CFBundleName") as? String)
                    ?? u.deletingPathExtension().lastPathComponent
                let candidates = [
                    lib.appendingPathComponent("Application Support/\(name)"),
                    lib.appendingPathComponent("Application Support/\(id)"),
                    lib.appendingPathComponent("Caches/\(id)"),
                    lib.appendingPathComponent("Preferences/\(id).plist"),
                    lib.appendingPathComponent("Saved Application State/\(id).savedState")
                ]
                let left = candidates.filter { fm.fileExists(atPath: $0.path) }
                let mas = fm.fileExists(atPath: u.appendingPathComponent("Contents/_MASReceipt").path)
                out.append(DormantApp(url: u, name: name, bundleID: id, lastUsed: used,
                                      bytes: size(u), fromAppStore: mas, leftovers: left))
            }
        }
        return out.sorted { $0.bytes > $1.bytes }
    }

    /// Où ranger le Bureau : un dossier à part dans Documents, une
    /// sous-catégorie par nature de fichier. Rien n'y est écrasé.
    static var deskTarget: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Documents/Bureau rangé par BUD")
    }

    static func category(of u: URL) -> String {
        let n = u.lastPathComponent.lowercased(), e = u.pathExtension.lowercased()
        if n.hasPrefix("capture d") || n.hasPrefix("screenshot") || n.hasPrefix("capture bud") { return "Captures" }
        switch e {
        case "png", "jpg", "jpeg", "heic", "gif", "tiff", "webp", "bmp": return "Images"
        case "pdf": return "PDF"
        case "doc", "docx", "pages", "txt", "rtf", "md", "odt", "xls", "xlsx", "numbers", "csv",
             "ppt", "pptx", "key": return "Documents"
        case "zip", "rar", "7z", "tar", "gz", "tgz", "dmg", "pkg": return "Archives"
        case "mov", "mp4", "m4v", "avi", "mkv": return "Vidéos"
        case "mp3", "m4a", "wav", "aiff", "flac": return "Audio"
        default: return "Autres"
        }
    }

    /// Les fichiers du Bureau qu'on n'a pas touchés depuis `days` jours.
    /// Les dossiers et les alias restent : un dossier sur le Bureau est
    /// presque toujours un choix.
    static func desktop(days: Double = 30, limit: Int = 60) -> [DeskItem] {
        let fm = FileManager.default
        guard let desk = fm.urls(for: .desktopDirectory, in: .userDomainMask).first,
              let items = try? fm.contentsOfDirectory(
                at: desk, includingPropertiesForKeys: [.contentAccessDateKey, .contentModificationDateKey,
                                                       .isDirectoryKey, .isAliasFileKey, .isPackageKey],
                options: [.skipsHiddenFiles]) else { return [] }
        let now = Date()
        var out: [DeskItem] = []
        for u in items {
            guard let v = try? u.resourceValues(forKeys: [.contentAccessDateKey, .contentModificationDateKey,
                                                          .isDirectoryKey, .isAliasFileKey, .isPackageKey]),
                  v.isDirectory != true || v.isPackage == true, v.isAliasFile != true else { continue }
            let touched = max(v.contentAccessDate ?? .distantPast, v.contentModificationDate ?? .distantPast)
            let age = now.timeIntervalSince(touched) / day
            guard age > days else { continue }
            out.append(DeskItem(url: u, category: category(of: u), bytes: size(u), age: Int(age)))
            if out.count >= limit { break }
        }
        return out.sorted { $0.category < $1.category }
    }

    /// Un nom libre dans `dir` : « rapport.pdf », puis « rapport 2.pdf »…
    static func freeName(_ name: String, in dir: URL) -> URL {
        let fm = FileManager.default
        var u = dir.appendingPathComponent(name)
        let base = (name as NSString).deletingPathExtension, ext = (name as NSString).pathExtension
        var i = 2
        while fm.fileExists(atPath: u.path) {
            u = dir.appendingPathComponent(ext.isEmpty ? "\(base) \(i)" : "\(base) \(i).\(ext)")
            i += 1
        }
        return u
    }

    /// Applique les éléments cochés : corbeille, jamais destruction — une
    /// erreur reste réparable depuis le Finder —, ou rangement sans
    /// écrasement. Chaque échec garde sa vraie raison.
    static func apply(_ items: [ApprovalItem]) -> (freed: Int64, trashed: Int, moved: Int, failures: [String]) {
        let fm = FileManager.default
        var freed: Int64 = 0, trashed = 0, moved = 0
        var failures: [String] = []
        for it in items {
            guard let u = it.url else { continue }
            guard fm.fileExists(atPath: u.path) else {
                failures.append("\(it.label) : n'existe plus"); continue
            }
            do {
                if let dir = it.moveTo {
                    try fm.createDirectory(at: dir, withIntermediateDirectories: true)
                    try fm.moveItem(at: u, to: freeName(u.lastPathComponent, in: dir))
                    moved += 1
                } else {
                    try fm.trashItem(at: u, resultingItemURL: nil)
                    freed += it.bytes; trashed += 1
                }
            } catch {
                let e = error as NSError
                let why = e.code == NSFileWriteNoPermissionError || e.code == NSFileReadNoPermissionError
                    ? "droits insuffisants" : e.localizedDescription
                failures.append("\(it.label) : \(why)")
            }
        }
        return (freed, trashed, moved, failures)
    }
}

final class CleanupAgent: BudAgent {
    let id = "cleanup"
    let name = "Nettoyage & Rangement"
    let summary = "Téléchargements oubliés, Bureau encombré, applications dormantes. Rien ne bouge sans votre accord."
    let icon = "sparkles"
    var tint: NSColor { tintCleanup }
    let sources = [
        FlowSource(id: "downloads", title: "Téléchargements", icon: "arrow.down.circle.fill",
                   tint: NSColor(calibratedRed: 0.42, green: 0.66, blue: 1.00, alpha: 1),
                   note: "Noms, tailles et dates du dossier, lus sur place. Le contenu n'est pas ouvert."),
        FlowSource(id: "desktop", title: "Bureau", icon: "menubar.dock.rectangle",
                   tint: NSColor(calibratedRed: 0.40, green: 0.80, blue: 0.85, alpha: 1),
                   note: "Fichiers non ouverts depuis 30 jours, proposés au rangement dans Documents."),
        FlowSource(id: "apps", title: "Applications", icon: "square.grid.2x2.fill",
                   tint: NSColor(calibratedRed: 0.74, green: 0.52, blue: 1.00, alpha: 1),
                   note: "Date de dernier usage selon Spotlight. Apps d'Apple et apps ouvertes exclues."),
        FlowSource.dropped
    ]

    /// Ouvre le désinstalleur de l'onglet Nettoyage (branché par l'application).
    static var openUninstaller: (() -> Void)?
    var actions: [AgentAction] {
        [AgentAction(title: "Désinstaller une app…", icon: "trash.square.fill",
                     perform: { CleanupAgent.openUninstaller?() })]
    }

    func run(_ ctx: AgentContext, done: @escaping (AgentResult) -> Void) {
        // Lu sur le fil principal : la liste des applications ouvertes.
        var running = Set(NSWorkspace.shared.runningApplications
                            .compactMap { $0.bundleURL?.standardizedFileURL.path })
        running.insert(Bundle.main.bundleURL.standardizedFileURL.path)
        DispatchQueue.global(qos: .utility).async {
            ctx.progress("Lecture des téléchargements…")
            let files = CleanupScan.downloads()
            if ctx.cancelled { return done(Self.empty) }
            ctx.progress("Lecture du Bureau…")
            let desk = CleanupScan.desktop()
            if ctx.cancelled { return done(Self.empty) }
            ctx.progress("Applications dormantes…")
            let apps = CleanupScan.dormantApps(excluding: running)
            done(Self.result(CleanupPlan(downloads: files, desktop: desk, apps: apps)))
        }
    }

    private static let empty = AgentResult(status: .idle, expression: .neutral, headline: "Interrompu.")

    static func result(_ plan: CleanupPlan) -> AgentResult {
        let files = plan.downloads, apps = plan.apps, desk = plan.desktop
        let fileBytes = files.reduce(Int64(0)) { $0 + $1.bytes }
        let appBytes = apps.reduce(Int64(0)) { $0 + $1.bytes }
        let suspects = files.filter { $0.reason.hasPrefix("Suspect") }.count

        var cards = [
            BudCard(icon: "arrow.down.circle.fill", title: "TÉLÉCHARGEMENTS",
                    value: files.isEmpty ? "Rangés" : formatBytes(fileBytes),
                    detail: "\(files.count) élément\(files.count > 1 ? "s" : "") à revoir",
                    tint: NSColor(calibratedRed: 0.42, green: 0.66, blue: 1.00, alpha: 1)),
            BudCard(icon: "menubar.dock.rectangle", title: "BUREAU",
                    value: desk.isEmpty ? "Dégagé" : "\(desk.count)",
                    detail: desk.isEmpty ? "Rien d'ancien" : "fichier\(desk.count > 1 ? "s" : "") à ranger",
                    tint: NSColor(calibratedRed: 0.40, green: 0.80, blue: 0.85, alpha: 1)),
            BudCard(icon: "square.grid.2x2.fill", title: "APPS DORMANTES",
                    value: apps.isEmpty ? "Aucune" : "\(apps.count)",
                    detail: apps.isEmpty ? "Tout sert" : "\(formatBytes(appBytes)) · 120 j sans usage",
                    tint: NSColor(calibratedRed: 0.74, green: 0.52, blue: 1.00, alpha: 1))
        ]
        if suspects > 0 {
            cards.append(BudCard(icon: "exclamationmark.shield.fill", title: "SUSPECTS",
                                 value: "\(suspects)", detail: "Dans les téléchargements",
                                 tint: dangerColor))
        }

        guard !plan.isEmpty else {
            return AgentResult(status: .success, expression: .happy,
                               headline: "Rien à ranger : tout est propre.", cards: cards)
        }

        // La fiche. Les installeurs anciens sont cochés ; tout le reste —
        // fichiers, applications, restes — attend votre coche.
        var items: [ApprovalItem] = files.map {
            ApprovalItem(id: $0.url.path, label: $0.url.lastPathComponent, detail: $0.reason,
                         icon: $0.reason.hasPrefix("Suspect") ? "exclamationmark.shield.fill" : "doc.fill",
                         bytes: $0.bytes, selected: $0.preselect, url: $0.url)
        }
        // Le Bureau se range, il ne se jette pas.
        for d in desk {
            items.append(ApprovalItem(id: d.url.path, label: d.url.lastPathComponent,
                                      detail: "Bureau → Documents/Bureau rangé par BUD/\(d.category) · \(d.age) j",
                                      icon: "arrow.right.doc.on.clipboard", bytes: d.bytes, selected: false,
                                      url: d.url,
                                      moveTo: CleanupScan.deskTarget.appendingPathComponent(d.category)))
        }
        let df = DateFormatter()
        df.locale = Locale(identifier: "fr_FR")
        df.dateFormat = "d MMM yyyy"
        for a in apps {
            let used = a.lastUsed.map { "ouverte le \(df.string(from: $0))" } ?? "jamais ouverte"
            items.append(ApprovalItem(id: a.url.path, label: a.name,
                                      detail: "Application, \(used)" + (a.fromAppStore ? " · réinstallable depuis l'App Store" : ""),
                                      icon: "app.fill", bytes: a.bytes, selected: false, url: a.url))
            for l in a.leftovers {
                items.append(ApprovalItem(id: l.path, label: "Restes de \(a.name)",
                                          detail: "~/Library/" + l.pathComponents.suffix(2).joined(separator: "/"),
                                          icon: "folder.fill", bytes: CleanupScan.size(l),
                                          selected: false, url: l))
            }
        }

        let total = fileBytes + appBytes
        let req = ApprovalRequest(
            title: desk.isEmpty ? "Mettre à la corbeille ?" : "Appliquer le plan ?",
            message: "Ce qui est jeté part à la corbeille, d'où vous pouvez le récupérer ; ce qui est rangé "
                + "quitte le Bureau pour Documents. Les applications ouvertes et celles d'Apple ne sont jamais proposées.",
            items: items,
            confirmLabel: desk.isEmpty ? "Mettre à la corbeille" : "Appliquer",
            destructive: true,
            perform: { chosen, finish in
                DispatchQueue.global(qos: .userInitiated).async {
                    let r = CleanupScan.apply(chosen)
                    let done = r.trashed + r.moved
                    let expr: BudExpression = r.failures.isEmpty ? .happy : (done == 0 ? .sad : .dizzy)
                    let status: NodeStatus = r.failures.isEmpty ? .success : (done == 0 ? .failure : .warning)
                    var parts: [String] = []
                    if r.trashed > 0 { parts.append("\(r.trashed) à la corbeille (\(formatBytes(r.freed)))") }
                    if r.moved > 0 { parts.append("\(r.moved) rangé\(r.moved > 1 ? "s" : "")") }
                    var line = parts.isEmpty ? "Rien n'a pu être fait." : parts.joined(separator: ", ") + "."
                    if let first = r.failures.first {
                        line += " \(r.failures.count) échec\(r.failures.count > 1 ? "s" : "") — \(first)"
                    }
                    finish(AgentResult(status: status, expression: expr, headline: line))
                }
            })

        // Plus de cinq gigaoctets de désordre : BUDs en a la tête qui tourne.
        let expr: BudExpression = total > 5_000_000_000 ? .dizzy : .reflection
        return AgentResult(status: .needsApproval, expression: expr,
                           headline: "\(items.count) élément\(items.count > 1 ? "s" : "") à examiner, \(formatBytes(total)) récupérables.",
                           cards: cards, approval: req, hold: 5)
    }
}

// ═══════════════════════════════════════════════════════════
//  2. Cybersécurité — liens, domaines, courrier
// ═══════════════════════════════════════════════════════════

/// L'analyse d'un lien, entièrement locale. Les règles complètent celles
/// du courrier (`MailGuard`) et en reprennent le vocabulaire : marques
/// usurpées, raccourcisseurs, écritures mélangées.
enum LinkGuard {
    static let riskyTLDs: Set<String> = [
        "zip", "mov", "xyz", "top", "click", "country", "gq", "tk", "ml", "cf", "ga",
        "work", "support", "rest", "cam", "icu", "sbs", "buzz", "monster", "cfd"
    ]
    static let lureWords = ["login", "signin", "verify", "verif", "secure", "update", "account",
                            "compte", "connexion", "identifiant", "paiement", "facture", "colis",
                            "douane", "remboursement", "banque", "suspendu"]

    static func analyze(_ url: String) -> MailThreat {
        var t = MailThreat()
        let lower = url.lowercased()
        let host = MailGuard.host(ofURL: url)
        guard !host.isEmpty else { return t }

        if lower.hasPrefix("http://") { t.add(15, "connexion non chiffrée (http)") }
        let afterScheme = lower.components(separatedBy: "://").dropFirst().first ?? lower
        let authority = afterScheme.split(separator: "/").first.map(String.init) ?? afterScheme
        if authority.contains("@") { t.add(40, "adresse déguisée par un « @ »") }
        if host.range(of: "^[0-9.]+$", options: .regularExpression) != nil {
            t.add(35, "adresse IP au lieu d'un nom")
        }
        if host.contains("xn--") { t.add(35, "nom de domaine en punycode") }
        // Un port explicite autre que ceux du web : un serveur monté à la
        // main, rarement celui d'une banque.
        if let p = URLComponents(string: url)?.port, p != 80, p != 443 {
            t.add(20, "port inhabituel (\(p))")
        }
        if MailGuard.hasMixedScript(host) { t.add(50, "lettres cyrilliques ou grecques mêlées") }
        if MailGuard.shorteners.contains(host) { t.add(20, "lien raccourci : destination cachée") }

        let parts = host.split(separator: ".")
        if let tld = parts.last, riskyTLDs.contains(String(tld)) {
            t.add(20, "extension « .\(tld) » très prisée des fraudeurs")
        }
        if parts.count >= 5 { t.add(15, "nombreux sous-domaines") }
        if host.filter({ $0 == "-" }).count >= 3 { t.add(10, "nom fait de mots accolés") }

        // Les marques : le nom apparaît dans l'adresse, mais l'adresse
        // n'est pas la sienne. On teste aussi la version « déchiffrée » —
        // paypa1 → paypal, micros0ft → microsoft.
        let swaps: [Character: Character] = ["0": "o", "1": "l", "3": "e", "5": "s", "4": "a"]
        let decodedHost = String(host.replacingOccurrences(of: "rn", with: "m").map { swaps[$0] ?? $0 })
        // Un nom court — « ups », « sfr », « free » — n'est cherché que comme
        // mot entier de l'adresse : « groups » n'imite pas UPS.
        func mentions(_ h: String, _ token: String) -> Bool {
            if token.count >= 5 { return h.contains(token) }
            return h.split(whereSeparator: { $0 == "." || $0 == "-" }).contains { String($0) == token }
        }
        for b in MailGuard.brands {
            let token = MailGuard.fold(b.name).replacingOccurrences(of: " ", with: "")
            guard token.count >= 3 else { continue }
            if b.domains.contains(where: { MailGuard.domain(host, isOrSub: $0) }) { break }
            if mentions(host, token) {
                t.add(45, "imite \(b.name.capitalized) sans en être")
                break
            }
            if mentions(decodedHost, token) {
                t.add(55, "sosie de \(b.name.capitalized) (chiffres à la place des lettres)")
                break
            }
        }

        if t.score > 0, lureWords.contains(where: { lower.contains($0) }) {
            t.add(10, "vocabulaire d'identification ou de paiement")
        }
        if url.count > 160 { t.add(5, "adresse anormalement longue") }
        return t
    }
}

/// Le complément en ligne, facultatif : Google Safe Browsing, API
/// Lookup v4, gratuite pour un usage non commercial. Sans clé, rien ne
/// part. Avec une clé — rangée dans le trousseau, jamais sur disque —
/// seules les adresses des liens sont envoyées, pas le courrier.
enum SafeBrowsing {
    static let account = "safebrowsing-key"
    static var key: String? {
        guard let k = BudKeychain.get(account), !k.isEmpty else { return nil }
        return k
    }

    /// Rend l'ensemble des liens signalés, ou `nil` si la question n'a pas
    /// pu être posée — ce qui n'est pas la même chose que « aucun ».
    static func check(_ urls: [String], done: @escaping (Set<String>?) -> Void) {
        guard let k = key, !urls.isEmpty,
              var c = URLComponents(string: "https://safebrowsing.googleapis.com/v4/threatMatches:find")
        else { done(nil); return }
        c.queryItems = [URLQueryItem(name: "key", value: k)]
        guard let url = c.url else { done(nil); return }
        let body: [String: Any] = [
            "client": ["clientId": "bud-premium", "clientVersion": budVersion],
            "threatInfo": [
                "threatTypes": ["MALWARE", "SOCIAL_ENGINEERING", "UNWANTED_SOFTWARE",
                                "POTENTIALLY_HARMFUL_APPLICATION"],
                "platformTypes": ["ANY_PLATFORM"],
                "threatEntryTypes": ["URL"],
                "threatEntries": urls.prefix(100).map { ["url": $0] }
            ]
        ]
        var req = URLRequest(url: url, timeoutInterval: 10)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)
        URLSession.shared.dataTask(with: req) { data, resp, _ in
            guard (resp as? HTTPURLResponse)?.statusCode == 200, let data = data,
                  let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            else { done(nil); return }
            let hits = (o["matches"] as? [[String: Any]] ?? []).compactMap {
                ($0["threat"] as? [String: Any])?["url"] as? String
            }
            done(Set(hits))
        }.resume()
    }
}

/// VirusTotal, API v3, consultation seule : BUD demande ce que la base
/// sait déjà d'une adresse, il ne la soumet jamais — soumettre enverrait le
/// lien à des dizaines de moteurs. Facultatif, avec votre clé, rangée dans
/// le trousseau. La clé gratuite permet quatre requêtes par minute : BUD
/// s'en tient à quatre liens par analyse et garde les réponses en cache.
enum VirusTotal {
    static let account = "virustotal-key"
    static var key: String? {
        guard let k = BudKeychain.get(account), !k.isEmpty else { return nil }
        return k
    }

    enum Verdict { case known(malicious: Int, suspicious: Int, engines: Int), unknown, failed(String) }

    /// Appelée hors du fil principal ; l'attente est voulue.
    static func lookup(_ url: String) -> Verdict {
        guard let k = key else { return .failed("pas de clé") }
        // L'identifiant d'une adresse est son encodage base64 « url-safe »,
        // sans le remplissage final.
        let id = Data(url.utf8).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        guard let u = URL(string: "https://www.virustotal.com/api/v3/urls/\(id)") else { return .failed("adresse invalide") }
        var req = URLRequest(url: u, timeoutInterval: 10)
        req.setValue(k, forHTTPHeaderField: "x-apikey")
        var out: Verdict = .failed("pas de réponse")
        let sem = DispatchSemaphore(value: 0)
        URLSession.shared.dataTask(with: req) { data, resp, err in
            defer { sem.signal() }
            if let e = err as NSError? {
                out = .failed(e.code == NSURLErrorNotConnectedToInternet ? "hors ligne" : "réseau : \(e.localizedDescription)")
                return
            }
            switch (resp as? HTTPURLResponse)?.statusCode ?? 0 {
            case 200: break
            case 404: out = .unknown; return
            case 401, 403: out = .failed("clé refusée"); return
            case 429: out = .failed("quota atteint"); return
            case let c: out = .failed("code \(c)"); return
            }
            guard let d = data,
                  let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
                  let stats = ((o["data"] as? [String: Any])?["attributes"] as? [String: Any])?["last_analysis_stats"] as? [String: Any]
            else { out = .failed("réponse illisible"); return }
            func n(_ k: String) -> Int { (stats[k] as? NSNumber)?.intValue ?? 0 }
            out = .known(malicious: n("malicious"), suspicious: n("suspicious"),
                         engines: n("malicious") + n("suspicious") + n("harmless") + n("undetected"))
        }.resume()
        _ = sem.wait(timeout: .now() + 12)
        return out
    }
}

/// Où mène un lien raccourci, sans y aller : BUD demande au raccourcisseur
/// sa redirection et s'arrête là. La destination n'est jamais contactée.
final class RedirectProbe: NSObject, URLSessionTaskDelegate {
    private var location: String?

    func urlSession(_ s: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        location = request.url?.absoluteString
        completionHandler(nil)
    }

    /// Jusqu'à trois sauts, tant qu'on reste chez des raccourcisseurs.
    static func resolve(_ url: String) -> String? {
        var current = url
        for _ in 0..<3 {
            guard MailGuard.shorteners.contains(MailGuard.host(ofURL: current)),
                  let u = URL(string: current) else { break }
            let probe = RedirectProbe()
            let cfg = URLSessionConfiguration.ephemeral
            cfg.timeoutIntervalForRequest = 6
            let s = URLSession(configuration: cfg, delegate: probe, delegateQueue: nil)
            var req = URLRequest(url: u)
            req.httpMethod = "HEAD"
            let sem = DispatchSemaphore(value: 0)
            s.dataTask(with: req) { _, _, _ in sem.signal() }.resume()
            _ = sem.wait(timeout: .now() + 7)
            s.invalidateAndCancel()
            guard let next = probe.location, next != current else { break }
            current = next
        }
        return current == url ? nil : current
    }
}

/// Le cache des vérifications en ligne : une adresse déjà consultée ne
/// coûte ni requête ni quota pendant vingt-quatre heures. Seuls les
/// verdicts en ligne y sont gardés ; l'analyse locale, instantanée, est
/// refaite à chaque fois pour suivre les règles à jour.
final class LinkVerdictCache {
    static let shared = LinkVerdictCache()
    struct Entry: Codable {
        var date: Date
        var safeBrowsingHit: Bool?
        var vtMalicious: Int?
        var vtSuspicious: Int?
        var vtEngines: Int?
        var resolved: String?
    }
    private var entries: [String: Entry] = [:]
    private let file = budSupportDir.appendingPathComponent("link-verdicts.json")
    private let q = DispatchQueue(label: "fr.lahbib.bud.linkcache")

    private init() {
        if let d = try? Data(contentsOf: file),
           let e = try? JSONDecoder().decode([String: Entry].self, from: d) { entries = e }
    }
    func get(_ url: String) -> Entry? {
        q.sync {
            guard let e = entries[url], Date().timeIntervalSince(e.date) < 86_400 else { return nil }
            return e
        }
    }
    func put(_ url: String, _ e: Entry) {
        q.sync {
            entries[url] = e
            // Au-delà de cinq cents adresses, on oublie les plus anciennes.
            if entries.count > 500 {
                for (k, _) in entries.sorted(by: { $0.value.date < $1.value.date }).prefix(entries.count - 500) {
                    entries[k] = nil
                }
            }
            if let d = try? JSONEncoder().encode(entries) { try? d.write(to: file, options: .atomic) }
        }
    }
}

final class SecurityAgent: BudAgent {
    let id = "security"
    let name = "Cybersécurité"
    let summary = "Liens, domaines et courrier : hameçonnage, sosies de marques, adresses truquées."
    let icon = "lock.shield.fill"
    var tint: NSColor { tintSecurity }
    let sources = [
        FlowSource(id: "mail", title: "Courrier", icon: "envelope.fill",
                   tint: NSColor(calibratedRed: 0.42, green: 0.66, blue: 1.00, alpha: 1),
                   note: "Les trente derniers messages déjà relevés par BUD. Analyse sur place."),
        FlowSource(id: "clipboard", title: "Presse-papiers", icon: "doc.on.clipboard.fill",
                   tint: NSColor(calibratedRed: 1.00, green: 0.70, blue: 0.30, alpha: 1),
                   note: "Lu seulement au lancement de l'agent, jamais en continu.")
    ]

    private let mail: () -> [MailMessage]
    /// Un lien tapé dans l'inspecteur : analysé en plus, puis oublié.
    var input: String?
    /// Messages signalés au dernier passage, qui attendent votre décision.
    private var pendingReview = 0
    /// Ouvre la fiche de décision du Courrier (branché par l'application).
    static var openReview: (() -> Void)?

    init(mail: @escaping () -> [MailMessage]) {
        self.mail = mail
        SecurityAgent.current = self
    }

    var inputPrompt: String? { "Coller un lien ou un domaine à vérifier…" }
    func accept(input: String) {
        self.input = input
        BudAgentManager.shared.run(id)
    }
    var actions: [AgentAction] {
        var list: [AgentAction] = []
        if pendingReview > 0 {
            list.append(AgentAction(title: "Décider · \(pendingReview)", icon: "hand.raised.fill", prominent: true,
                                    perform: { SecurityAgent.openReview?() }))
        }
        list.append(AgentAction(title: "Confiance & blocages…", icon: "person.crop.circle.badge.checkmark",
                                perform: { SecurityAgent.manageLists() }))
        return list + [AgentAction(title: SafeBrowsing.key == nil ? "Safe Browsing…" : "Safe Browsing ✓", icon: "key.fill",
                     perform: { BudKeyPrompt.ask(title: "Clé Google Safe Browsing (facultative)",
                                                 account: SafeBrowsing.account,
                                                 info: "Avec une clé, les adresses des liens — et seulement elles — sont aussi vérifiées auprès de Google.") }),
         AgentAction(title: VirusTotal.key == nil ? "VirusTotal…" : "VirusTotal ✓", icon: "key.fill",
                     perform: { BudKeyPrompt.ask(title: "Clé VirusTotal (facultative)",
                                                 account: VirusTotal.account,
                                                 info: "BUD consulte ce que VirusTotal sait déjà d'une adresse, sans jamais la soumettre. Clé gratuite : quatre consultations par minute.") })]
    }

    func run(_ ctx: AgentContext, done: @escaping (AgentResult) -> Void) {
        let clip = NSPasteboard.general.string(forType: .string) ?? ""
        let typed = input ?? ""
        input = nil
        let messages = mail()
        DispatchQueue.global(qos: .userInitiated).async {
            ctx.progress("Analyse locale…")
            var links = MailGuard.urls(in: typed + "\n" + clip)
            // Un domaine nu, tapé sans « https:// », est un lien aussi.
            let bare = typed.trimmingCharacters(in: .whitespacesAndNewlines)
            if !bare.isEmpty, !bare.contains(" "), bare.contains("."), !bare.contains("://") {
                links.append("https://" + bare)
            }
            // D'où vient chaque lien : le message qui le contient.
            var linkFrom: [String: String] = [:]
            for m in messages.prefix(30) {
                for u in MailGuard.urls(in: m.snippet) {
                    links.append(u)
                    if linkFrom[u] == nil, !m.uid.isEmpty { linkFrom[u] = m.uid }
                }
            }
            var seen = Set<String>()
            links = Array(links.filter { seen.insert($0).inserted }.prefix(60))
            let mails = Array(messages.prefix(30).map { ($0, MailGuard.analyze($0)) })

            guard !links.isEmpty || !mails.isEmpty else {
                return done(AgentResult(status: .idle, expression: .neutral,
                                        headline: "En attente d'URL ou de lien à analyser.",
                                        cards: [BudCard(icon: "link", title: "LIENS", value: "0",
                                                        detail: "Collez un lien ou copiez-le", tint: tintSecurity)]))
            }

            // ── Les liens raccourcis : où mènent-ils ? ──
            var resolved: [String: String] = [:]
            let short = links.filter { MailGuard.shorteners.contains(MailGuard.host(ofURL: $0)) }
            if !short.isEmpty { ctx.progress("Destination des liens raccourcis…") }
            for u in short.prefix(5) {
                if let c = LinkVerdictCache.shared.get(u), let r = c.resolved { resolved[u] = r; continue }
                if let r = RedirectProbe.resolve(u) {
                    resolved[u] = r
                    var e = LinkVerdictCache.shared.get(u) ?? LinkVerdictCache.Entry(date: Date())
                    e.resolved = r; e.date = Date()
                    LinkVerdictCache.shared.put(u, e)
                }
            }

            // ── L'analyse locale, destination comprise ──
            var analyzed: [(String, MailThreat)] = links.map { u in
                var t = LinkGuard.analyze(u)
                if let r = resolved[u] {
                    let d = LinkGuard.analyze(r)
                    t.add(d.score, "mène à \(MailGuard.host(ofURL: r))")
                    for why in d.reasons { t.reasons.append(why) }
                }
                return (u, t)
            }

            // ── En ligne, si une clé est là ──
            var online: [BudCard] = []
            if SafeBrowsing.key != nil {
                ctx.progress("Vérification Safe Browsing…")
                let targets = links + resolved.values
                let sem = DispatchSemaphore(value: 0)
                var hits: Set<String>?
                SafeBrowsing.check(targets) { h in hits = h; sem.signal() }
                _ = sem.wait(timeout: .now() + 15)
                if let h = hits {
                    analyzed = analyzed.map { (u, t) in
                        var t = t
                        if h.contains(u) || (resolved[u].map { h.contains($0) } ?? false) {
                            t.add(80, "signalé par Google Safe Browsing")
                        }
                        return (u, t)
                    }
                    online.append(BudCard(icon: "globe", title: "SAFE BROWSING",
                                          value: h.isEmpty ? "Rien signalé" : "\(h.count) signalé\(h.count > 1 ? "s" : "")",
                                          detail: "\(targets.count) adresse\(targets.count > 1 ? "s" : "") vérifiée\(targets.count > 1 ? "s" : "")",
                                          tint: h.isEmpty ? tintSky : dangerColor))
                } else {
                    online.append(BudCard(icon: "wifi.exclamationmark", title: "SAFE BROWSING", value: "Injoignable",
                                          detail: "Réseau ou clé : analyse locale seule", tint: warnColor))
                }
            }
            if VirusTotal.key != nil {
                ctx.progress("Consultation VirusTotal…")
                // Les plus suspects d'abord : le quota gratuit est petit.
                let order = analyzed.sorted { $0.1.score > $1.1.score }.map { $0.0 }.prefix(4)
                var flagged = 0, unknown = 0, failure: String?
                for u in order {
                    let target = resolved[u] ?? u
                    if let c = LinkVerdictCache.shared.get(target), let m = c.vtMalicious {
                        if m > 0 { flagged += 1; Self.mark(&analyzed, u, m, c.vtEngines ?? 0) }
                        continue
                    }
                    switch VirusTotal.lookup(target) {
                    case .known(let m, let s, let n):
                        var e = LinkVerdictCache.shared.get(target) ?? LinkVerdictCache.Entry(date: Date())
                        e.vtMalicious = m; e.vtSuspicious = s; e.vtEngines = n; e.date = Date()
                        LinkVerdictCache.shared.put(target, e)
                        if m > 0 { flagged += 1; Self.mark(&analyzed, u, m, n) }
                    case .unknown: unknown += 1
                    case .failed(let why): failure = why
                    }
                    if failure != nil { break }
                }
                online.append(BudCard(icon: "shield.lefthalf.filled", title: "VIRUSTOTAL",
                                      value: failure.map { _ in "Échec" } ?? (flagged > 0 ? "\(flagged) signalé\(flagged > 1 ? "s" : "")" : "Rien signalé"),
                                      detail: failure ?? (unknown > 0 ? "\(unknown) adresse\(unknown > 1 ? "s" : "") inconnue\(unknown > 1 ? "s" : "") de la base" : "\(order.count) consultée\(order.count > 1 ? "s" : "")"),
                                      tint: failure != nil ? warnColor : (flagged > 0 ? dangerColor : tintSky)))
            }
            // ── Ce qu'on sait des expéditeurs signalés ──
            // Un message étrange d'un proche n'est pas une attaque : l'agent
            // le dit, et n'agit pas. La décision vous revient.
            let flagged = mails.filter { $0.1.level != .clean }
            var know: [String: SenderKnowledge] = [:]
            if !flagged.isEmpty {
                ctx.progress("Ce que vous savez des expéditeurs…")
                MailKnown.shared.refresh()
                for (m, _) in flagged { know[m.uid] = MailKnown.shared.knowledge(of: m, inbox: messages) }
            }
            let f = SecurityFindings(
                links: analyzed.map { SecurityFindings.Link(url: $0.0, threat: $0.1, resolved: resolved[$0.0], fromUID: linkFrom[$0.0]) },
                mails: flagged.map { SecurityFindings.Flagged(message: $0.0, threat: $0.1) },
                knowledge: know,
                online: online.map { "\($0.title.capitalized) : \($0.value) — \($0.detail)" },
                scannedLinks: analyzed.count, scannedMails: mails.count)
            DispatchQueue.main.async { [weak self] in
                guard let s = self else { return }
                s.findings = f
                s.pendingReview = f.mails.count
                done(Self.compose(f))
            }
        }
    }

    // ═══════════ Constats et cartes ═══════════

    /// Les constats du dernier passage : ce que les cartes résument et que
    /// leurs popovers détaillent.
    private(set) var findings: SecurityFindings?
    /// L'agent enregistré, pour que les popovers et le Courrier le tiennent
    /// à jour après une décision.
    static weak var current: SecurityAgent?

    /// Le résultat, en trois cartes cliquables : niveau de risque,
    /// expéditeurs, domaines.
    static func compose(_ f: SecurityFindings, note: String? = nil) -> AgentResult {
        let badLinks = f.links.filter { $0.threat.level != .clean }
        let dangerous = badLinks.filter { $0.threat.level == .dangerous }.count
            + f.mails.filter { $0.threat.level == .dangerous }.count
        let suspect = badLinks.filter { $0.threat.level == .suspect }.count
            + f.mails.filter { $0.threat.level == .suspect }.count
        let worst: ThreatLevel = dangerous > 0 ? .dangerous : (suspect > 0 ? .suspect : .clean)
        let senders = f.senders
        let known = senders.filter { $0.knowledge?.isKnown == true }.count
        let domains = f.domainGroups

        let cards = [
            BudCard(icon: worst.icon, title: "NIVEAU DE RISQUE", value: worst.label,
                    detail: worst == .clean ? "Rien sur \(f.scannedLinks + f.scannedMails) éléments"
                                            : "\(dangerous) dangereux · \(suspect) suspect\(suspect > 1 ? "s" : "")",
                    tint: worst.color,
                    open: { v in SecurityDetail.show(.risk, from: v) }),
            BudCard(icon: "person.crop.circle.badge.questionmark", title: "EXPÉDITEURS",
                    value: senders.isEmpty ? "Aucun" : "\(known)/\(senders.count) connu\(known > 1 ? "s" : "")",
                    detail: senders.isEmpty ? "Aucun message signalé"
                        : "\(senders.count - known) inconnu\(senders.count - known > 1 ? "s" : "") parmi les signalés",
                    tint: senders.isEmpty || known == senders.count ? ThreatLevel.clean.color : warnColor,
                    open: { v in SecurityDetail.show(.senders, from: v) }),
            BudCard(icon: "globe", title: "DOMAINES",
                    value: domains.isEmpty ? "Aucun" : "\(domains.count)",
                    detail: domains.first.map { $0.domain } ?? "Aucun domaine à risque",
                    tint: domains.first.map { ThreatLevel(rawValue: $0.score >= 60 ? 2 : ($0.score >= 25 ? 1 : 0))!.color } ?? ThreatLevel.clean.color,
                    open: { v in SecurityDetail.show(.domains, from: v) })
        ]
        let lead = note.map { $0 + " " } ?? ""
        if !f.mails.isEmpty {
            let n = f.mails.count
            return AgentResult(status: .needsApproval, expression: worst == .dangerous ? .annoyed : .reflection,
                               headline: lead + "\(n) message\(n > 1 ? "s" : "") signalé\(n > 1 ? "s" : "") attend\(n > 1 ? "ent" : "") votre décision — rien n'est bloqué ni supprimé sans vous.",
                               cards: cards, approval: approval(f), hold: 5)
        }
        switch worst {
        case .dangerous:
            return AgentResult(status: .warning, expression: .annoyed,
                               headline: lead + "\(dangerous) lien\(dangerous > 1 ? "s" : "") dangereux. Ne les ouvrez pas.", cards: cards, hold: 6)
        case .suspect:
            return AgentResult(status: .warning, expression: .reflection,
                               headline: lead + "\(suspect) lien\(suspect > 1 ? "s" : "") suspect\(suspect > 1 ? "s" : "") : prudence.", cards: cards, hold: 5)
        case .clean:
            return AgentResult(status: .success, expression: .happy,
                               headline: lead + "Rien de suspect dans \(f.scannedLinks + f.scannedMails) élément\(f.scannedLinks + f.scannedMails > 1 ? "s" : "").",
                               cards: cards)
        }
    }

    /// La demande transmise à la file des approbations (section Agents) et à
    /// la fiche du Flux : les messages réellement signalés, un par élément.
    /// Sont pré-cochés seulement les dangereux d'expéditeurs inconnus — un
    /// proche n'est jamais coché d'office. Rien ne part sans « Valider ».
    static func approval(_ f: SecurityFindings) -> ApprovalRequest? {
        guard MailRouter.gmailReady else { return nil }
        let items: [ApprovalItem] = f.mails.sorted { $0.threat.score > $1.threat.score }.compactMap { x in
            let m = x.message
            guard !m.uid.isEmpty else { return nil }
            let k = f.knowledge[m.uid]
            let who = k?.labels.first ?? "expéditeur inconnu"
            return ApprovalItem(id: m.uid,
                                label: "\(x.threat.level.label) · \(m.shortSender) <\(m.address)>",
                                detail: "« \(m.subject) » — \(who) — \(x.threat.reasons.first ?? "")",
                                icon: x.threat.level.icon,
                                selected: x.threat.level == .dangerous && !(k?.isKnown ?? false))
        }
        guard !items.isEmpty else { return nil }
        return ApprovalRequest(
            title: "Mettre en indésirables les messages cochés ?",
            message: "Ils partent dans les indésirables de votre compte, d'où vous pouvez les reprendre. "
                + "Pour bloquer un expéditeur, lui faire confiance ou supprimer un message, ouvrez le détail des cartes ou la fiche du Courrier.",
            items: items, confirmLabel: "Mettre en indésirables", destructive: true,
            perform: { chosen, finish in
                let uids = chosen.map { $0.id }
                DispatchQueue.global(qos: .userInitiated).async {
                    let err = MailRouter.quarantine(uids)
                    DispatchQueue.main.async {
                        if err == nil { MailDecisions.onRemoved?(Set(uids)) }
                        let n = uids.count
                        let note = err.map { "✕ Échec : \($0)." }
                            ?? "✓ \(n) message\(n > 1 ? "s" : "") en indésirables."
                        if let r = SecurityAgent.current?.consume(err == nil ? Set(uids) : [], note: note, failed: err != nil) {
                            finish(r)
                        } else {
                            finish(AgentResult(status: err == nil ? .success : .failure, expression: err == nil ? .happy : .sad,
                                               headline: note))
                        }
                    }
                }
            })
    }

    /// Après une exécution validée : retire les messages traités et rend le
    /// résultat recalculé (avec la demande restante, s'il en reste).
    func consume(_ uids: Set<String>, note: String, failed: Bool) -> AgentResult {
        guard var f = findings else {
            return AgentResult(status: failed ? .failure : .success, expression: failed ? .sad : .happy, headline: note)
        }
        f.mails.removeAll { uids.contains($0.message.uid) }
        findings = f
        pendingReview = f.mails.count
        var r = Self.compose(f, note: note)
        r.expression = failed ? .sad : .happy
        r.hold = 3
        return r
    }

    /// Après une décision : les messages traités quittent les constats, la
    /// confiance est réappliquée, les cartes et le nœud se recalculent.
    func update(removing uids: Set<String> = [], dismissing: Set<String> = [], note: String? = nil) {
        guard var f = findings else { return }
        f.mails = f.mails.compactMap { x in
            guard !uids.contains(x.message.uid), !dismissing.contains(x.message.uid) else { return nil }
            var y = x
            y.threat = MailGuard.analyze(x.message)
            return y.threat.level == .clean ? nil : y
        }
        for x in f.mails { f.knowledge[x.message.uid] = MailKnown.shared.knowledge(of: x.message, inbox: mail()) }
        findings = f
        pendingReview = f.mails.count
        BudAgentManager.shared.publish(id, Self.compose(f, note: note))
    }

    /// Les messages de la boîte, pour bloquer tout un expéditeur.
    var inbox: [MailMessage] { mail() }

    /// Vos listes de confiance et de blocage, et de quoi en retirer une entrée.
    static func manageLists() {
        let t = MailTrust.shared
        let entries = t.trustedList.map { ("✓ " + $0, $0) } + t.blockedList.map { ("⛔︎ " + $0, $0) }
        let a = NSAlert()
        a.messageText = "Confiance & blocages"
        guard !entries.isEmpty else {
            a.informativeText = "Aucune décision mémorisée. Elles se prennent dans la fiche « Décider » du Courrier."
            a.addButton(withTitle: "OK")
            NSApp.activate(ignoringOtherApps: true)
            a.runModal()
            return
        }
        a.informativeText = "De confiance : \(t.trustedList.count) · Bloqués : \(t.blockedList.count).\nChoisissez une entrée à retirer. Un expéditeur de confiance n'est blanchi que si son envoi est authentifié (SPF, DMARC)."
        let pop = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 320, height: 26), pullsDown: false)
        entries.forEach { pop.addItem(withTitle: $0.0) }
        a.accessoryView = pop
        a.addButton(withTitle: "Fermer")
        a.addButton(withTitle: "Retirer l'entrée")
        NSApp.activate(ignoringOtherApps: true)
        guard a.runModal() == .alertSecondButtonReturn else { return }
        let e = entries[pop.indexOfSelectedItem].1
        t.forget(e.hasPrefix("@") ? String(e.dropFirst()) : e)
        BudAgentManager.shared.onStatus?("« \(e) » retiré de vos listes")
        BudAgentManager.shared.touch("security")
    }

    private static func mark(_ a: inout [(String, MailThreat)], _ u: String, _ m: Int, _ n: Int) {
        guard let i = a.firstIndex(where: { $0.0 == u }) else { return }
        a[i].1.add(min(90, 40 + m * 10), "\(m) moteur\(m > 1 ? "s" : "") sur \(n) le signalent (VirusTotal)")
    }

}

/// La saisie d'une clé d'API : jamais affichée en clair, jamais écrite sur
/// disque, rangée au trousseau. Vide : la clé est retirée.
enum BudKeyPrompt {
    static func ask(title: String, account: String, info: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = info + " Sans clé, l'analyse reste entièrement locale. Laissez vide pour retirer la clé."
        let field = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 300, height: 24))
        field.placeholderString = BudKeychain.get(account) == nil ? "Clé d'API" : "•••••••• (enregistrée)"
        alert.accessoryView = field
        alert.addButton(withTitle: "Enregistrer")
        alert.addButton(withTitle: "Annuler")
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let k = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if k.isEmpty { BudKeychain.delete(account) } else { BudKeychain.set(k, account: account) }
        BudAgentManager.shared.touch("security")
    }
}

// ═══════════════════════════════════════════════════════════
//  3. Météo & Maison
//
//  Il ne refait ni la météo ni la maison : il lit le service
//  météo et les raccourcis déjà chargés, et les rend en cartes.
//  Rien de plus à télécharger, rien de plus à garder en
//  mémoire.
// ═══════════════════════════════════════════════════════════

final class WeatherHomeAgent: BudAgent {
    let id = "weatherhome"
    let name = "Météo & Maison"
    let summary = "Le ciel du moment, et vos commandes de chauffage, de lumières et de caméra."
    let icon = "cloud.sun.fill"
    var tint: NSColor { tintSky }
    let sources = [
        FlowSource(id: "sky", title: "Open-Meteo", icon: "cloud.sun.fill", tint: tintSky,
                   note: "Seules les coordonnées de la ville partent, arrondies au kilomètre."),
        FlowSource(id: "home", title: "Ponts maison", icon: "house.fill",
                   tint: NSColor(calibratedRed: 1.00, green: 0.62, blue: 0.25, alpha: 1),
                   note: "TaHoma en local, Aqara et Netatmo par leurs API, la caméra G3 en RTSP. Secrets au trousseau.")
    ]

    private let city: () -> String
    private let openHome: () -> Void

    init(city: @escaping () -> String, openHome: @escaping () -> Void) {
        self.city = city
        self.openHome = openHome
    }

    func run(_ ctx: AgentContext, done: @escaping (AgentResult) -> Void) {
        let w = WeatherService.shared
        if let r = w.report, Date().timeIntervalSince(r.fetchedAt) < 35 * 60 {
            done(build(r))
            return
        }
        ctx.progress("Relevé du ciel…")
        let before = w.report?.fetchedAt
        w.refresh(city: city(), force: true)
        var tries = 0
        Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] tm in
            tries += 1
            guard let s = self else { tm.invalidate(); return }
            let updated = w.report?.fetchedAt != before
            if updated || !w.trouble.isEmpty || tries > 30 || ctx.cancelled {
                tm.invalidate()
                // Pas de relevé neuf : c'est un échec, dit avec sa vraie
                // raison — jamais l'ancien relevé présenté comme frais.
                let why: String? = updated ? nil
                    : (w.trouble.isEmpty ? "Le service météo n'a pas répondu en 15 s." : w.trouble)
                done(s.build(w.report, error: why))
            }
        }
    }


    func build(_ r: WeatherReport?, error: String? = nil) -> AgentResult {
        var cards: [BudCard] = []
        var expr: BudExpression
        var headline: String

        if let why = error {
            expr = .sad
            headline = why
            var detail = "Aucun relevé"
            if let old = r {
                let h = Int(Date().timeIntervalSince(old.fetchedAt) / 3600)
                detail = "Dernier : \(old.place.name), \(Int(old.temp.rounded()))°, il y a \(max(1, h)) h"
            }
            cards.append(BudCard(icon: "exclamationmark.icloud.fill", title: "MÉTÉO", value: "Échec",
                                 detail: detail, tint: dangerColor))
        } else if let r = r {
            let c = r.condition
            var detail = c.label
            if let d = r.days.first { detail += " · \(Int(d.tmin.rounded()))° / \(Int(d.tmax.rounded()))°" }
            cards.append(BudCard(style: .weather, icon: c.symbol, title: r.place.name.uppercased(),
                                 value: "\(Int(r.temp.rounded()))°", detail: detail, tint: tintSky,
                                 weatherCode: r.code, isDay: r.isDay))
            switch c.scene {
            case .clear:                  expr = .cool
            case .partly, .cloudy:        expr = .happy
            case .fog:                    expr = .reflection
            case .drizzle, .rain, .snow:  expr = .sad
            case .storm:                  expr = .dizzy
            }
            headline = "\(r.place.name) : \(Int(r.temp.rounded()))°, \(c.label.lowercased())."
        } else {
            expr = .sad
            headline = WeatherService.shared.trouble.isEmpty ? "Météo indisponible." : WeatherService.shared.trouble
            cards.append(BudCard(icon: "cloud.fill", title: "MÉTÉO", value: "—", detail: headline, tint: tintSky))
        }

        // La maison, telle que les ponts l'ont réellement rendue.
        let hub = SmartHomeHub.shared
        let open: (@escaping (Bool, String) -> Void) -> Void = { [weak self] finish in
            self?.openHome()
            finish(true, "Maison ouverte.")
        }
        let heat = hub.devices.filter { $0.kind == .thermostat }
        if let t = heat.first {
            cards.append(BudCard(style: .control, icon: "thermometer", title: "CHAUFFAGE",
                                 value: t.measured.map { String(format: "%.1f°", $0) } ?? "—",
                                 detail: "\(t.room) · consigne \(t.setpoint.map { String(format: "%.1f°", $0) } ?? "—")"
                                     + (heat.count > 1 ? " · +\(heat.count - 1)" : ""),
                                 tint: NSColor(calibratedRed: 1.00, green: 0.45, blue: 0.30, alpha: 1), action: open))
        }
        let shutters = hub.devices.filter { $0.kind == .shutter }
        if !shutters.isEmpty {
            let openN = shutters.filter { ($0.position ?? 0) > 0 }.count
            cards.append(BudCard(style: .control, icon: "rectangle.split.3x1.fill", title: "VOLETS",
                                 value: "\(openN)/\(shutters.count) ouverts", detail: "Somfy TaHoma",
                                 tint: NSColor(calibratedRed: 0.45, green: 0.72, blue: 1, alpha: 1), action: open))
        }
        let sensors = hub.devices.filter { $0.kind == .sensor || $0.kind == .contact || $0.kind == .plug }
        if !sensors.isEmpty {
            let openDoors = sensors.filter { $0.isOpen == true }.count
            cards.append(BudCard(style: .control, icon: "dot.radiowaves.left.and.right", title: "CAPTEURS",
                                 value: "\(sensors.count)", detail: openDoors > 0 ? "\(openDoors) ouverture\(openDoors > 1 ? "s" : "")" : "Aqara",
                                 tint: NSColor(calibratedRed: 0.40, green: 0.80, blue: 0.85, alpha: 1), action: open))
        }
        if hub.devices.contains(where: { $0.kind == .camera }) {
            cards.append(BudCard(style: .control, icon: "video.fill", title: "CAMÉRA", value: "G3",
                                 detail: "Image et flux dans Maison",
                                 tint: NSColor(calibratedRed: 0.95, green: 0.40, blue: 0.45, alpha: 1), action: open))
        }
        if hub.bridges.isEmpty {
            cards.append(BudCard(style: .control, icon: "plus.circle.fill", title: "MAISON", value: "Aucun pont",
                                 detail: "Ajouter TaHoma, Aqara, Netatmo…",
                                 tint: NSColor(calibratedWhite: 0.6, alpha: 1), action: open))
        } else if let e = hub.errors.first {
            let n = hub.bridges.first { $0.id == e.key }?.name ?? "Pont"
            cards.append(BudCard(icon: "exclamationmark.triangle.fill", title: n.uppercased(), value: "Échec",
                                 detail: e.value, tint: dangerColor))
        }
        let failed = error != nil || r == nil
        return AgentResult(status: failed ? .failure : .success, expression: expr,
                           headline: headline, cards: cards, hold: failed ? 5 : 4)
    }
}
