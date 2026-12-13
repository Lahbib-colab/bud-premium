import Foundation

// ═══════════════════════════════════════════════════════════
//  Ranger les fichiers déposés
//
//  Le moteur du rangement par glisser-déposer, sans interface, testé
//  en CI sur de vrais fichiers (Tests/sort). Les règles :
//
//  · Un dossier déposé compte pour ses fichiers du premier niveau.
//    Ses sous-dossiers restent entiers, à leur place : un projet ou
//    une arborescence de photos n'est jamais éparpillé fichier par
//    fichier dans les catégories.
//  · Un paquet (.app, .pages, .key, .rtfd, .photoslibrary…) est un
//    fichier : on ne descend jamais dedans.
//  · Jamais rien dans un emplacement système (/Applications,
//    /System, /Library, ~/Library, la racine d'un disque) : une app
//    déplacée hors d'Applications ne se met plus à jour.
//  · Un téléchargement en cours (.part, .crdownload, .download…)
//    est laissé en place.
//  · Un fichier déjà à sa place n'est pas renommé « nom 2 » : il est
//    compté « déjà rangé ».
//  · Un homonyme à l'arrivée est numéroté, jamais écrasé.
//  · Une source en lecture seule (disque image, volume réseau
//    verrouillé) est copiée, pas déplacée : le déplacement entre
//    volumes copierait puis échouerait à effacer, laissant un double
//    annoncé comme un échec.
//  · Annuler remet chaque fichier déplacé à sa place ; une copie est
//    mise à la corbeille (jamais effacée).
// ═══════════════════════════════════════════════════════════

struct SortMove: Equatable {
    let from: URL
    let to: URL
    /// Source en lecture seule : copiée, l'original n'a pas bougé.
    var copied: Bool = false
}

struct SortOutcome {
    var moves: [SortMove] = []
    /// Fichier par catégorie.
    var counts: [String: Int] = [:]
    /// Laissés en place, avec la raison.
    var skipped: [(name: String, why: String)] = []
    var errors: [String] = []
    var alreadySorted = 0
    /// Sous-dossiers d'un dossier déposé, laissés entiers.
    var keptFolders = 0
}

enum DropSorter {
    /// Les extensions d'un téléchargement inachevé.
    static let inProgress: Set<String> = ["part", "crdownload", "download", "partial", "opdownload", "tmp"]

    /// Ce qu'un dépôt contient : les fichiers (paquets compris) des
    /// éléments déposés et du premier niveau des dossiers déposés.
    static func expand(_ urls: [URL]) -> (files: [URL], keptFolders: Int) {
        let fm = FileManager.default
        var files: [URL] = []
        var kept = 0
        var seen = Set<String>()
        func add(_ u: URL) {
            let p = u.standardizedFileURL.path
            if seen.insert(p).inserted { files.append(u) }
        }
        for u in urls {
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: u.path, isDirectory: &isDir) else { continue }
            if isDir.boolValue && !isPackage(u) {
                let items = (try? fm.contentsOfDirectory(at: u, includingPropertiesForKeys: [.isDirectoryKey, .isPackageKey],
                                                         options: [.skipsHiddenFiles])) ?? []
                for f in items.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
                    var d: ObjCBool = false
                    guard fm.fileExists(atPath: f.path, isDirectory: &d) else { continue }
                    if d.boolValue && !isPackage(f) { kept += 1 } else { add(f) }
                }
            } else {
                add(u)
            }
        }
        return (files, kept)
    }

    /// Un dossier qui se présente comme un fichier (paquet).
    static func isPackage(_ u: URL) -> Bool {
        if (try? u.resourceValues(forKeys: [.isPackageKey]))?.isPackage == true { return true }
        // Les paquets courants, même quand le système ne les reconnaît pas
        // (application absente qui les déclarerait).
        let known: Set<String> = ["app", "pages", "key", "numbers", "rtfd", "photoslibrary", "bundle", "framework",
                                  "plugin", "kext", "xcodeproj", "xcworkspace", "playground", "band", "logicx",
                                  "fcpbundle", "imovielibrary", "musiclibrary", "tvlibrary", "pkg", "mpkg", "sparsebundle"]
        return known.contains(u.pathExtension.lowercased())
    }

    /// Pourquoi ce fichier ne doit pas bouger, ou nil.
    static func protected(_ u: URL, home: URL = FileManager.default.homeDirectoryForCurrentUser) -> String? {
        let p = u.standardizedFileURL.resolvingSymlinksInPath().path
        let h = home.standardizedFileURL.resolvingSymlinksInPath().path
        // Ce qui vit sous Library mais appartient à l'utilisateur : iCloud
        // Drive, Dropbox / Google Drive (CloudStorage), pièces jointes de
        // Mail glissées, éléments temporaires (vignette de capture d'écran).
        for ok in ["/Library/Mobile Documents/", "/Library/CloudStorage/", "/Mail Downloads/",
                   "/private/var/folders/", "/private/tmp/"] where p.contains(ok) {
            return nil
        }
        for root in ["/Applications", "/System", "/Library", "/usr", "/bin", "/sbin", "/private", "/opt",
                     h + "/Library", h + "/Applications"] {
            if p == root || p.hasPrefix(root + "/") { return "emplacement système" }
        }
        let parent = (p as NSString).deletingLastPathComponent
        if parent == "/" || parent == "/Volumes" { return "racine d'un disque" }
        if p == h { return "dossier personnel" }
        return nil
    }

    /// Range `files` dans `root/<catégorie>[/<mois>]`. `category` donne le
    /// nom de catégorie d'un fichier.
    static func sort(_ files: [URL], into root: URL, month: String?,
                     category: (URL) -> String,
                     progress: (Int, URL) -> Void = { _, _ in }) -> SortOutcome {
        let fm = FileManager.default
        var out = SortOutcome()
        let rootPath = root.standardizedFileURL.resolvingSymlinksInPath().path
        for (i, f) in files.enumerated() {
            progress(i, f)
            let name = f.lastPathComponent
            if let why = protected(f) { out.skipped.append((name, why)); continue }
            if inProgress.contains(f.pathExtension.lowercased()) {
                out.skipped.append((name, "téléchargement en cours")); continue
            }
            let src = f.standardizedFileURL.resolvingSymlinksInPath()
            // Le dossier de rangement lui-même (ou un de ses parents) déposé
            // par erreur : on ne le range pas dans lui-même.
            if rootPath == src.path || rootPath.hasPrefix(src.path + "/") {
                out.skipped.append((name, "contient le dossier de rangement")); continue
            }
            let cat = category(f)
            var dest = root.appendingPathComponent(cat, isDirectory: true)
            if let m = month { dest = dest.appendingPathComponent(m, isDirectory: true) }
            let destPath = dest.standardizedFileURL.resolvingSymlinksInPath().path
            if src.deletingLastPathComponent().path == destPath {
                out.alreadySorted += 1
                continue
            }
            do {
                try fm.createDirectory(at: dest, withIntermediateDirectories: true)
                let target = freeName(name, in: dest)
                if fm.isDeletableFile(atPath: f.path) {
                    try fm.moveItem(at: f, to: target)
                    out.moves.append(SortMove(from: f, to: target))
                } else {
                    try fm.copyItem(at: f, to: target)
                    out.moves.append(SortMove(from: f, to: target, copied: true))
                }
                out.counts[cat, default: 0] += 1
            } catch {
                out.errors.append("\(name) : \(error.localizedDescription)")
            }
        }
        return out
    }

    /// Un nom libre dans `dir` : « nom.ext », sinon « nom 2.ext »…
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

    /// Annule un rangement. Rend (remis en place, erreurs).
    static func undo(_ moves: [SortMove]) -> (restored: Int, errors: [String]) {
        let fm = FileManager.default
        var restored = 0
        var errors: [String] = []
        for m in moves.reversed() {
            let name = m.to.lastPathComponent
            guard fm.fileExists(atPath: m.to.path) else {
                errors.append("\(name) : n'est plus dans le rangement"); continue
            }
            do {
                if m.copied {
                    // L'original n'a jamais bougé : la copie va à la corbeille.
                    try fm.trashItem(at: m.to, resultingItemURL: nil)
                    restored += 1
                    continue
                }
                if fm.fileExists(atPath: m.from.path) {
                    errors.append("\(m.from.lastPathComponent) : un autre fichier occupe déjà sa place d'origine"); continue
                }
                try fm.createDirectory(at: m.from.deletingLastPathComponent(), withIntermediateDirectories: true)
                try fm.moveItem(at: m.to, to: m.from)
                restored += 1
            } catch {
                errors.append("\(name) : \(error.localizedDescription)")
            }
        }
        return (restored, errors)
    }
}
