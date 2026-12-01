import Cocoa

// ═══════════════════════════════════════════════════════════
//  Chercher des fichiers sur le Mac
//
//  « cherche le fichier facture edf »
//  « trouve les pdf de cette semaine »
//  « où sont mes fichiers .psd »          « *.dmg »
//  « cherche « devis » dans les téléchargements »
//  « montre mes photos d'hier »
//
//  Par le nom (chaque mot doit apparaître, sans tenir compte des
//  majuscules ni des accents), par l'extension (« .pdf », « pdf »,
//  ou une famille : images, vidéos, musique, Word, Excel,
//  présentations, archives, texte), dans un dossier ou partout,
//  et depuis une date (aujourd'hui, hier, cette semaine, ce mois).
//
//  Le moteur est Spotlight (NSMetadataQuery) : l'index existe
//  déjà, la recherche coûte quelques millisecondes et ne lit
//  aucun fichier. Si Spotlight ne rend rien (index désactivé ou
//  en cours de construction), BUD parcourt lui-même Bureau,
//  Documents et Téléchargements, hors du fil principal, borné.
//
//  Rien n'est ouvert ni déplacé sans un clic : les résultats
//  arrivent dans une bulle, avec « Ouvrir » et « Montrer dans le
//  Finder ».
// ═══════════════════════════════════════════════════════════

struct FileQuery {
    var terms: [String] = []
    var exts: [String] = []
    /// Dossiers où chercher ; vide : le dossier personnel (ou tout le Mac).
    var folders: [URL] = []
    var everywhere = false
    var since: Date?
    var includeFolders = false
    /// Pour la phrase de réponse : « facture » · .pdf · Téléchargements.
    var label = ""
    var scopeLabel = ""
}

enum FileSearch {

    // ─────────────────────────────────────────────────────────
    //  Comprendre la demande
    // ─────────────────────────────────────────────────────────

    private static let verbs = ["cherche", "chercher", "recherche", "rechercher", "trouve", "trouver", "retrouve",
                                "retrouver", "ou est", "ou sont", "ou se trouve", "montre", "montre moi", "affiche",
                                "liste", "localise", "ou j ai mis"]
    private static let fileWords = ["fichier", "fichiers", "document", "documents", "doc", "docs", "dossier", "dossiers"]

    /// Les familles de fichiers, et leurs extensions.
    static let families: [(words: [String], exts: [String], label: String)] = [
        (["pdf", "pdfs"], ["pdf"], "PDF"),
        (["image", "images", "photo", "photos", "capture", "captures", "screenshot", "screenshots"],
         ["jpg", "jpeg", "png", "heic", "gif", "tiff", "tif", "webp", "bmp"], "images"),
        (["video", "videos", "film", "films"], ["mov", "mp4", "m4v", "avi", "mkv"], "vidéos"),
        (["musiques", "audio", "audios", "chansons", "mp3"],
         ["mp3", "m4a", "wav", "aac", "flac", "aiff"], "audio"),
        (["word"], ["doc", "docx", "pages", "rtf"], "Word"),
        (["excel", "tableur", "tableurs"], ["xls", "xlsx", "csv", "numbers"], "tableurs"),
        (["powerpoint", "presentation", "presentations", "keynote"], ["ppt", "pptx", "key"], "présentations"),
        (["archive", "archives", "zip", "zips", "compresse", "compresses"], ["zip", "rar", "7z", "tar", "gz", "tgz"], "archives"),
        (["texte", "textes"], ["txt", "md", "rtf"], "texte"),
        (["installeur", "installeurs", "dmg"], ["dmg", "pkg"], "installeurs")
    ]

    /// Des extensions reconnues seules (« les psd », « mes swift »).
    private static let knownExts: Set<String> = [
        "pdf", "doc", "docx", "xls", "xlsx", "csv", "ppt", "pptx", "key", "pages", "numbers", "txt", "md", "rtf",
        "jpg", "jpeg", "png", "heic", "gif", "tiff", "webp", "svg", "psd", "ai", "sketch", "fig", "mp3", "m4a",
        "wav", "flac", "aac", "mov", "mp4", "m4v", "mkv", "avi", "zip", "rar", "7z", "dmg", "pkg", "iso", "epub",
        "ics", "vcf", "eml", "swift", "py", "js", "ts", "html", "css", "json", "xml", "yml", "yaml", "sh", "command",
        "xcodeproj", "plist", "log", "sql", "db", "sqlite", "torrent", "srt"
    ]

    private static let stop: Set<String> = [
        "le", "la", "les", "l", "un", "une", "des", "de", "du", "d", "mes", "mon", "ma", "tes", "ton", "ta", "moi",
        "me", "m", "stp", "svp", "nomme", "nommes", "nommee", "appele", "appelee", "appeles", "qui", "s", "appelle",
        "avec", "extension", "extensions", "en", "format", "type", "sur", "mac", "ordinateur", "dans", "tous",
        "toutes", "tout", "recents", "recent", "recentes", "aujourd", "hui", "cette", "semaine", "hier", "ce", "mois",
        "partout", "disque", "j", "ai", "mis", "est", "sont", "se", "trouve", "a", "au", "aux", "par", "pour",
        "telechargements", "telechargement", "bureau", "images", "musique", "films", "derniers", "dernier",
        "derniere", "dernieres", "s il", "il", "te", "plait", "vous", "contenant", "contient", "nom"
    ]

    /// La demande, si c'en est une de fichiers ; sinon nil (elle suit son
    /// chemin habituel : web, domaines, conversation).
    static func parse(_ raw: String) -> FileQuery? {
        let t = BudToolManager.normalize(raw)
        guard !t.isEmpty else { return nil }
        let padded = " " + t + " "
        func has(_ k: String) -> Bool { padded.contains(" " + k + " ") }
        let words = t.split(separator: " ").map(String.init)

        // Une recherche web n'est pas une recherche de fichiers.
        if ["sur le web", "sur internet", "sur google", "en ligne"].contains(where: { t.contains($0) }) { return nil }

        // Extension écrite : « .pdf », « *.psd ».
        var exts: [String] = []
        if let rx = try? NSRegularExpression(pattern: "(?:^|\\s)\\*?\\.([A-Za-z0-9]{1,10})\\b") {
            let ns = raw as NSString
            for m in rx.matches(in: raw, range: NSRange(location: 0, length: ns.length)) {
                exts.append(ns.substring(with: m.range(at: 1)).lowercased())
            }
        }
        let explicitExt = !exts.isEmpty

        // Familles et extensions nommées.
        var familyLabels: [String] = []
        var typeWords: Set<String> = []
        // Une extension écrite (« *.dmg ») l'emporte sur la famille (« dmg » → dmg et pkg).
        for f in families where !explicitExt && f.words.contains(where: has) {
            exts += f.exts
            familyLabels.append(f.label)
            f.words.forEach { typeWords.insert($0) }
        }
        let fileWord = fileWords.contains(where: has)
        var namedExt = false
        for w in words where knownExts.contains(w) && !typeWords.contains(w) {
            // « les psd », « fichiers swift » : une extension seule, si le
            // contexte parle de fichiers ou commence par un verbe.
            if fileWord || verbs.contains(where: has) { exts.append(w); typeWords.insert(w); namedExt = true }
        }
        exts = Array(NSOrderedSet(array: exts)) as? [String] ?? exts

        let verb = verbs.contains(where: has)
        let quoted = quotedText(raw)
        let onlyExt = raw.trimmingCharacters(in: .whitespaces).hasPrefix("*.")
            || raw.trimmingCharacters(in: .whitespaces).range(of: "^\\.[A-Za-z0-9]{1,10}$", options: .regularExpression) != nil
        // Une famille seule (« photos », « vidéos ») ne suffit qu'avec « mes »,
        // « les »… : « trouve une musique calme » reste une demande de musique.
        let unambiguous = familyLabels.contains("PDF") || familyLabels.contains("archives")
            || familyLabels.contains("installeurs")
        let familyAsks = !familyLabels.isEmpty
            && (unambiguous || fileWord || ["mes", "les", "tous", "toutes"].contains(where: has))
        let isFileSearch = onlyExt
            || (verb && (fileWord || explicitExt || familyAsks || namedExt))
            || (fileWord && (explicitExt || !exts.isEmpty || quoted != nil || verb))
        guard isFileSearch else { return nil }

        var q = FileQuery()
        q.exts = exts
        q.includeFolders = has("dossier") || has("dossiers")

        // Où chercher.
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser
        let places: [(String, String, String)] = [
            ("telechargement", "Downloads", "Téléchargements"), ("bureau", "Desktop", "Bureau"),
            ("dans mes documents", "Documents", "Documents"), ("dans les documents", "Documents", "Documents"),
            ("dans mes images", "Pictures", "Images"), ("dans la musique", "Music", "Musique"),
            ("dans mes films", "Movies", "Films"), ("dans mes videos", "Movies", "Films")
        ]
        for (key, dir, label) in places where t.contains(key) {
            q.folders.append(home.appendingPathComponent(dir))
            q.scopeLabel = q.scopeLabel.isEmpty ? label : q.scopeLabel + ", " + label
        }
        if ["partout", "tout le mac", "sur le disque", "sur tout le disque", "tout l ordinateur"].contains(where: { t.contains($0) }) {
            q.everywhere = true
            q.scopeLabel = "tout le Mac"
        }

        // Depuis quand.
        let cal = Calendar.current
        if t.contains("aujourd hui") { q.since = cal.startOfDay(for: Date()) }
        else if has("hier") { q.since = cal.date(byAdding: .day, value: -1, to: cal.startOfDay(for: Date())) }
        else if t.contains("cette semaine") || has("recents") || has("recentes") || has("recent") || has("derniers") {
            q.since = Date().addingTimeInterval(-7 * 86_400)
        } else if t.contains("ce mois") { q.since = Date().addingTimeInterval(-30 * 86_400) }

        // Le nom : entre guillemets s'il y en a, sinon ce qui reste.
        if let qt = quoted {
            q.terms = BudToolManager.normalize(qt).split(separator: " ").map(String.init)
        } else {
            var rest = t
            for v in verbs.sorted(by: { $0.count > $1.count }) { rest = (" " + rest + " ").replacingOccurrences(of: " \(v) ", with: " ") }
            q.terms = rest.split(separator: " ").map(String.init).filter { w in
                !stop.contains(w) && !fileWords.contains(w) && !typeWords.contains(w) && !exts.contains(w) && w.count >= 2
            }
        }
        guard !q.terms.isEmpty || !q.exts.isEmpty else {
            // « cherche un fichier » sans plus : on ne lance rien d'immense.
            q.label = ""
            return q
        }
        var parts: [String] = []
        if !q.terms.isEmpty { parts.append("« " + (quoted ?? q.terms.joined(separator: " ")) + " »") }
        if !familyLabels.isEmpty { parts.append(familyLabels.joined(separator: ", ")) }
        else if !q.exts.isEmpty { parts.append(q.exts.map { "." + $0 }.joined(separator: ", ")) }
        q.label = parts.joined(separator: " · ")
        return q
    }

    private static func quotedText(_ raw: String) -> String? {
        for pat in ["«\\s*([^»]+?)\\s*»", "\"([^\"]+)\"", "“([^”]+)”"] {
            if let r = raw.range(of: pat, options: .regularExpression) {
                let inner = String(raw[r]).trimmingCharacters(in: CharacterSet(charactersIn: "«»\"“” "))
                if !inner.isEmpty { return inner }
            }
        }
        return nil
    }

    // ─────────────────────────────────────────────────────────
    //  Chercher
    // ─────────────────────────────────────────────────────────

    private static var running: SpotlightSearch?

    /// Lance la recherche ; `done` reçoit les fichiers (les plus récents
    /// d'abord) et une note éventuelle, sur le fil principal.
    static func run(_ q: FileQuery, limit: Int = 40, done: @escaping ([URL], String?) -> Void) {
        running?.cancel()
        let s = SpotlightSearch(q, limit: limit) { urls in
            running = nil
            if !urls.isEmpty { return done(urls, nil) }
            // Spotlight n'a rien rendu : un parcours direct, borné.
            DispatchQueue.global(qos: .userInitiated).async {
                let found = walk(q, limit: limit)
                DispatchQueue.main.async {
                    done(found, found.isEmpty ? nil : "recherche directe : l'index Spotlight n'a rien rendu")
                }
            }
        }
        running = s
        s.start()
    }

    static func predicate(_ q: FileQuery) -> NSPredicate {
        var parts: [NSPredicate] = []
        for term in q.terms {
            let clean = term.replacingOccurrences(of: "*", with: "").replacingOccurrences(of: "?", with: "")
            guard !clean.isEmpty else { continue }
            parts.append(NSPredicate(format: "kMDItemFSName LIKE[cd] %@", "*\(clean)*"))
        }
        if !q.exts.isEmpty {
            parts.append(NSCompoundPredicate(orPredicateWithSubpredicates:
                q.exts.map { NSPredicate(format: "kMDItemFSName LIKE[cd] %@", "*.\($0)") }))
        }
        if let d = q.since { parts.append(NSPredicate(format: "kMDItemFSContentChangeDate >= %@", d as NSDate)) }
        if !q.includeFolders { parts.append(NSPredicate(format: "kMDItemContentType != 'public.folder'")) }
        return NSCompoundPredicate(andPredicateWithSubpredicates: parts)
    }

    /// Ce qu'on ne montre jamais : bibliothèques, fichiers cachés, corbeille.
    static func visible(_ path: String) -> Bool {
        !path.contains("/Library/") && !path.contains("/.") && !path.contains("/.Trash")
            && !path.hasPrefix("/System/") && !path.hasPrefix("/private/")
    }

    /// Le parcours de secours : Bureau, Documents, Téléchargements (ou les
    /// dossiers demandés), sans paquets ni fichiers cachés, 60 000 entrées
    /// au plus.
    private static func walk(_ q: FileQuery, limit: Int) -> [URL] {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser
        let roots = q.folders.isEmpty ? ["Desktop", "Documents", "Downloads"].map { home.appendingPathComponent($0) } : q.folders
        let keys: [URLResourceKey] = [.isDirectoryKey, .contentModificationDateKey]
        var out: [(URL, Date)] = []
        var seen = 0
        for root in roots {
            guard let en = fm.enumerator(at: root, includingPropertiesForKeys: keys,
                                         options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { continue }
            for case let u as URL in en {
                seen += 1
                if seen > 60_000 { break }
                let name = BudToolManager.normalize(u.lastPathComponent)
                guard q.terms.allSatisfy({ name.contains($0) }) else { continue }
                let rv = try? u.resourceValues(forKeys: Set(keys))
                let dir = rv?.isDirectory ?? false
                if dir && !q.includeFolders { continue }
                if !q.exts.isEmpty && !q.exts.contains(u.pathExtension.lowercased()) { continue }
                let d = rv?.contentModificationDate ?? .distantPast
                if let since = q.since, d < since { continue }
                out.append((u, d))
            }
        }
        return out.sorted { $0.1 > $1.1 }.prefix(limit).map { $0.0 }
    }

    // ─────────────────────────────────────────────────────────
    //  Dire les résultats
    // ─────────────────────────────────────────────────────────

    static func describe(_ u: URL) -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        var parent = u.deletingLastPathComponent().path
        if parent.hasPrefix(home) { parent = "~" + parent.dropFirst(home.count) }
        let names = ["~/Downloads": "Téléchargements", "~/Desktop": "Bureau", "~/Documents": "Documents",
                     "~/Pictures": "Images", "~/Movies": "Films", "~/Music": "Musique"]
        let place = names[parent] ?? parent
        let rv = try? u.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        var bits = [place]
        if let s = rv?.fileSize { bits.append(ByteCountFormatter.string(fromByteCount: Int64(s), countStyle: .file)) }
        if let d = rv?.contentModificationDate {
            let f = RelativeDateTimeFormatter()
            f.locale = Locale(identifier: "fr_FR")
            bits.append(f.localizedString(for: d, relativeTo: Date()))
        }
        return "• \(u.lastPathComponent) — " + bits.joined(separator: " · ")
    }
}

/// Une requête Spotlight, le temps d'une recherche. Elle s'arrête dès que
/// la collecte initiale est faite (pas de suivi en direct), ou au bout de
/// six secondes.
final class SpotlightSearch: NSObject {
    private let query = NSMetadataQuery()
    private let limit: Int
    private var done: (([URL]) -> Void)?
    private var timeout: Timer?
    private var observer: Any?

    init(_ q: FileQuery, limit: Int, done: @escaping ([URL]) -> Void) {
        self.limit = limit
        self.done = done
        super.init()
        query.predicate = FileSearch.predicate(q)
        if !q.folders.isEmpty {
            query.searchScopes = q.folders
        } else {
            query.searchScopes = [q.everywhere ? NSMetadataQueryLocalComputerScope : NSMetadataQueryUserHomeScope]
        }
        query.sortDescriptors = [NSSortDescriptor(key: NSMetadataItemFSContentChangeDateKey, ascending: false)]
    }

    func start() {
        observer = NotificationCenter.default.addObserver(forName: .NSMetadataQueryDidFinishGathering, object: query,
                                                          queue: .main) { [weak self] _ in self?.finish() }
        timeout = Timer.scheduledTimer(withTimeInterval: 6, repeats: false) { [weak self] _ in self?.finish() }
        if !query.start() { finish() }
    }

    func cancel() {
        done = nil
        finish()
    }

    private func finish() {
        timeout?.invalidate(); timeout = nil
        if let o = observer { NotificationCenter.default.removeObserver(o); observer = nil }
        query.disableUpdates()
        var urls: [URL] = []
        for i in 0..<query.resultCount {
            guard urls.count < limit,
                  let item = query.result(at: i) as? NSMetadataItem,
                  let path = item.value(forAttribute: NSMetadataItemPathKey) as? String,
                  FileSearch.visible(path) else { continue }
            urls.append(URL(fileURLWithPath: path))
        }
        query.stop()
        let d = done
        done = nil
        d?(urls)
    }
}
