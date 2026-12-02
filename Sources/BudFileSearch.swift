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
//  Le moteur est Spotlight (mdfind) : l'index existe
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
    //
    //  Par `mdfind` (l'outil en ligne de commande de Spotlight),
    //  lancé hors du fil principal : sa syntaxe de requête est
    //  stable de Monterey à Sequoia, il ne déclenche aucune
    //  demande d'accès (il lit l'index, pas les dossiers), et un
    //  processus se borne et se tue proprement. La version 26.30
    //  passait par NSMetadataQuery, dont la collecte pouvait ne
    //  jamais se terminer : la bulle tournait sans fin.
    //
    //  Garanties : 400 chemins lus au plus par dossier, 8 s au
    //  plus pour Spotlight, 4 s au plus pour le parcours de
    //  secours — et une réponse affichée dans tous les cas.
    // ─────────────────────────────────────────────────────────

    /// Le numéro de la recherche en cours : une réponse tardive d'une
    /// recherche remplacée est ignorée.
    private static var generation = 0

    /// Lance la recherche ; `done` reçoit les fichiers (les plus récents
    /// d'abord) et une note éventuelle, sur le fil principal, toujours.
    static func run(_ q: FileQuery, limit: Int = 40, done: @escaping ([URL], String?) -> Void) {
        generation += 1
        let gen = generation
        DispatchQueue.global(qos: .userInitiated).async {
            var note: String?
            var urls = spotlight(q)
            if urls == nil { note = "Spotlight indisponible : recherche directe" }
            if (urls ?? []).isEmpty {
                let walked = walk(q, limit: limit, budget: 4)
                if !walked.isEmpty && note == nil { note = "recherche directe : l'index Spotlight n'a rien rendu" }
                urls = walked
            }
            let sorted = newestFirst(urls ?? [], limit: limit)
            DispatchQueue.main.async {
                guard gen == generation else { return }
                done(sorted, note)
            }
        }
    }

    /// La requête Spotlight, dans la syntaxe de `mdfind` :
    /// `kMDItemFSName == "*facture*"cd && (kMDItemFSName == "*.pdf"c) …`
    static func mdQuery(_ q: FileQuery) -> String {
        func esc(_ s: String) -> String {
            s.replacingOccurrences(of: "\\", with: "").replacingOccurrences(of: "\"", with: "")
                .replacingOccurrences(of: "*", with: "").replacingOccurrences(of: "?", with: "")
        }
        var parts: [String] = []
        for t in q.terms where !esc(t).isEmpty { parts.append("kMDItemFSName == \"*\(esc(t))*\"cd") }
        let exts = q.exts.map(esc).filter { !$0.isEmpty }
        if !exts.isEmpty {
            parts.append("(" + exts.map { "kMDItemFSName == \"*.\($0)\"c" }.joined(separator: " || ") + ")")
        }
        if let d = q.since {
            let f = ISO8601DateFormatter()
            parts.append("kMDItemFSContentChangeDate >= $time.iso(\(f.string(from: d)))")
        }
        if !q.includeFolders { parts.append("kMDItemContentType != \"public.folder\"") }
        return parts.joined(separator: " && ")
    }

    /// Spotlight : les chemins trouvés, ou nil si `mdfind` n'a pas pu tourner.
    private static func spotlight(_ q: FileQuery) -> [URL]? {
        let query = mdQuery(q)
        guard !query.isEmpty else { return [] }
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let scopes: [String?] = q.everywhere ? [nil] : (q.folders.isEmpty ? [home] : q.folders.map { $0.path })
        var all: [String] = []
        var ran = false
        let lock = NSLock()
        let group = DispatchGroup()
        for scope in scopes {
            group.enter()
            DispatchQueue.global(qos: .userInitiated).async {
                defer { group.leave() }
                if let lines = mdfind(query, onlyIn: scope, cap: 400, timeout: 8) {
                    lock.lock(); all += lines; ran = true; lock.unlock()
                }
            }
        }
        _ = group.wait(timeout: .now() + 10)
        lock.lock(); defer { lock.unlock() }
        guard ran else { return nil }
        var seen = Set<String>()
        return all.filter { visible($0) && seen.insert($0).inserted }.map { URL(fileURLWithPath: $0) }
    }

    /// Lance `mdfind`, lit au plus `cap` lignes, l'arrête au-delà de `timeout`.
    private static func mdfind(_ query: String, onlyIn: String?, cap: Int, timeout: TimeInterval) -> [String]? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/mdfind")
        var args: [String] = []
        if let o = onlyIn { args += ["-onlyin", o] }
        args.append(query)
        p.arguments = args
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        p.standardInput = FileHandle.nullDevice

        var buffer = Data()
        var lines: [String] = []
        let lock = NSLock()
        let finished = DispatchSemaphore(value: 0)
        var signalled = false
        func finishOnce() {
            lock.lock(); defer { lock.unlock() }
            if !signalled { signalled = true; finished.signal() }
        }
        out.fileHandleForReading.readabilityHandler = { h in
            let chunk = h.availableData
            if chunk.isEmpty { finishOnce(); return }
            lock.lock()
            buffer.append(chunk)
            while let nl = buffer.firstIndex(of: 0x0A) {
                let line = String(decoding: buffer[buffer.startIndex..<nl], as: UTF8.self)
                buffer.removeSubrange(buffer.startIndex...nl)
                if !line.isEmpty { lines.append(line) }
            }
            let full = lines.count >= cap
            lock.unlock()
            if full { finishOnce() }
        }
        p.terminationHandler = { _ in
            // Laisse le temps aux dernières lignes d'arriver.
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.1) { finishOnce() }
        }
        do { try p.run() } catch { out.fileHandleForReading.readabilityHandler = nil; return nil }
        _ = finished.wait(timeout: .now() + timeout)
        out.fileHandleForReading.readabilityHandler = nil
        if p.isRunning { p.terminate() }
        lock.lock(); defer { lock.unlock() }
        return Array(lines.prefix(cap))
    }

    /// Les plus récents d'abord.
    private static func newestFirst(_ urls: [URL], limit: Int) -> [URL] {
        let dated = urls.map { u -> (URL, Date) in
            let d = (try? u.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            return (u, d ?? .distantPast)
        }
        return dated.sorted { $0.1 > $1.1 }.prefix(limit).map { $0.0 }
    }

    /// Ce qu'on ne montre jamais : bibliothèques, fichiers cachés, corbeille.
    static func visible(_ path: String) -> Bool {
        !path.contains("/Library/") && !path.contains("/.") && !path.contains("/.Trash")
            && !path.hasPrefix("/System/") && !path.hasPrefix("/private/")
    }

    /// Le parcours de secours : Bureau, Documents, Téléchargements (ou les
    /// dossiers demandés), sans paquets ni fichiers cachés, borné à
    /// 40 000 entrées et à `budget` secondes.
    private static func walk(_ q: FileQuery, limit: Int, budget: TimeInterval) -> [URL] {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser
        let roots = q.folders.isEmpty ? ["Desktop", "Documents", "Downloads"].map { home.appendingPathComponent($0) } : q.folders
        let keys: [URLResourceKey] = [.isDirectoryKey]
        let deadline = Date().addingTimeInterval(budget)
        var out: [URL] = []
        var seen = 0
        outer: for root in roots {
            guard let en = fm.enumerator(at: root, includingPropertiesForKeys: keys,
                                         options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { continue }
            for case let u as URL in en {
                seen += 1
                if seen > 40_000 || (seen % 500 == 0 && Date() > deadline) || out.count >= limit * 3 { break outer }
                let ext = u.pathExtension.lowercased()
                if !q.exts.isEmpty && !q.exts.contains(ext) { continue }
                if !q.terms.isEmpty {
                    let name = u.lastPathComponent.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
                    guard q.terms.allSatisfy({ name.contains($0) }) else { continue }
                }
                let dir = (try? u.resourceValues(forKeys: Set(keys)))?.isDirectory ?? false
                if dir && !q.includeFolders { continue }
                if let since = q.since {
                    let d = (try? u.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
                    if (d ?? .distantPast) < since { continue }
                }
                out.append(u)
            }
        }
        return out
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
