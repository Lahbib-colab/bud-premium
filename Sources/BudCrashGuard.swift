import Cocoa
import Darwin

// ═══════════════════════════════════════════════════════════
//  Fermetures inattendues : les capter, les raconter, relancer
//
//  « BUD se ferme seul au bout d'un certain temps. » Un plantage
//  ne laissait aucune trace dans BUD : il fallait aller chercher
//  le rapport de macOS dans la Console. Désormais :
//
//  · Capture. Dès le lancement, BUD ouvre son journal de plantage
//    et pose ses gestionnaires : signaux (SIGSEGV, SIGBUS, SIGILL —
//    l'erreur interne Swift sur un Mac Intel —, SIGTRAP — la même
//    sur Apple Silicon —, SIGABRT, SIGFPE) et exceptions Objective-C
//    non rattrapées. Le gestionnaire n'écrit que par write(2) dans un
//    descripteur déjà ouvert, sur une pile à part (un débordement de
//    pile se capte aussi), puis rend la main à macOS : son propre
//    rapport de plantage est toujours produit.
//
//  · Récit. Au lancement suivant, BUD sait que la session d'avant
//    ne s'est pas terminée normalement. Il le dit (ligne d'état,
//    tiroir du Workspace) et écrit « Dernier plantage.txt » : le
//    signal, la pile d'appels, et l'essentiel du rapport de macOS
//    (~/Library/Logs/DiagnosticReports) — le fichier à transmettre
//    pour corriger la cause.
//
//  · Relance. Un petit veilleur (/bin/sh, aucun privilège) attend la
//    fin du processus. Si BUD a planté — journal non vide, pas de
//    sortie propre —, il le rouvre. Jamais après « Quitter BUD », une
//    mise à jour ou un arrêt forcé depuis le Moniteur d'activité. Au
//    troisième plantage en 10 minutes, plus de relance : une boucle
//    de plantages ne doit pas tourner indéfiniment.
// ═══════════════════════════════════════════════════════════

private var crashFD: Int32 = -1
private var crashAltStack: UnsafeMutableRawPointer?
private var crashFrames: UnsafeMutablePointer<UnsafeMutableRawPointer?>?
private let crashSignals: [Int32] = [SIGSEGV, SIGBUS, SIGILL, SIGTRAP, SIGABRT, SIGFPE]

/// Écrit une chaîne C statique, sans allocation.
private func crashWrite(_ s: StaticString) {
    guard crashFD >= 0 else { return }
    _ = Darwin.write(crashFD, s.utf8Start, s.utf8CodeUnitCount)
}

/// Écrit un entier, sans allocation (tampon sur la pile).
private func crashWriteNumber(_ v: Int32) {
    guard crashFD >= 0 else { return }
    var n = v < 0 ? -Int(v) : Int(v)
    var buf: (UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8) =
        (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)
    withUnsafeMutableBytes(of: &buf) { p in
        var i = p.count
        repeat {
            i -= 1
            p[i] = UInt8(48 + n % 10)
            n /= 10
        } while n > 0 && i > 0
        _ = Darwin.write(crashFD, p.baseAddress! + i, p.count - i)
    }
}

private func crashSignalHandler(_ sig: Int32) {
    crashWrite("signal ")
    crashWriteNumber(sig)
    crashWrite("\n--- pile ---\n")
    // Tampon réservé à l'installation : aucune allocation ici.
    if let stack = crashFrames {
        let n = backtrace(stack, 64)
        backtrace_symbols_fd(stack, n, crashFD)
    }
    crashWrite("--- fin ---\n")
    // L'exception Objective-C qui a précédé, si c'en est une (AppKit
    // change en SIGILL une exception levée pendant l'affichage).
    if budLastExceptionLength > 0 {
        _ = Darwin.write(crashFD, budLastException, budLastExceptionLength)
    }
    fsync(crashFD)
    // La main à macOS : son rapport de plantage sera écrit comme d'habitude.
    signal(sig, SIG_DFL)
    raise(sig)
}

private func crashExceptionHandler(_ e: NSException) {
    guard crashFD >= 0 else { return }
    var text = "exception \(e.name.rawValue)\nmotif : \(e.reason ?? "—")\n--- pile Objective-C ---\n"
    text += e.callStackSymbols.prefix(40).joined(separator: "\n") + "\n"
    let d = Data(text.utf8)
    d.withUnsafeBytes { p in _ = Darwin.write(crashFD, p.baseAddress, p.count) }
    fsync(crashFD)
    // SIGABRT suit : le gestionnaire de signal ajoute la pile native.
}

/// Ce qu'on sait de la session précédente, quand elle s'est mal terminée.
struct BudCrashReport {
    let date: Date
    /// Le journal de BUD : signal, exception, pile. Vide si macOS a tué
    /// le processus sans signal rattrapable (SIGKILL).
    let journal: String
    /// L'essentiel du rapport de macOS, s'il en a écrit un.
    let system: String?
    let systemURL: URL?
    let reportURL: URL

    var headline: String {
        if let r = journal.range(of: "exception ") {
            let line = journal[r.upperBound...].prefix { $0 != "\n" }
            return "exception \(line)"
        }
        if let r = journal.range(of: "signal "), let n = Int32(journal[r.upperBound...].prefix { $0.isNumber }) {
            return BudCrashGuard.describe(signal: n)
        }
        if let s = system, let first = s.split(separator: "\n").first { return String(first) }
        return "arrêt sans signal rattrapable"
    }
}

enum BudCrashGuard {
    static let dir = budSupportDir.appendingPathComponent("crashes", isDirectory: true)
    private static let journalURL = dir.appendingPathComponent("journal.log")
    private static let sessionURL = dir.appendingPathComponent("session.running")
    private static let cleanURL = dir.appendingPathComponent("session.clean")
    private static let historyURL = dir.appendingPathComponent("history.txt")
    static let reportURL = budSupportDir.appendingPathComponent("Dernier plantage.txt")

    /// La session précédente, lue avant d'armer la nouvelle.
    private(set) static var previous: BudCrashReport?
    private static var installed = false

    /// À appeler le plus tôt possible au lancement.
    static func install() {
        guard !installed else { return }
        installed = true
        let fm = FileManager.default
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)

        // 1. La session d'avant s'est-elle bien terminée ?
        let journal = (try? String(contentsOf: journalURL, encoding: .utf8)) ?? ""
        let hadSession = fm.fileExists(atPath: sessionURL.path)
        let clean = fm.fileExists(atPath: cleanURL.path)
        if !journal.isEmpty || (hadSession && !clean) {
            let since = (try? fm.attributesOfItem(atPath: sessionURL.path)[.modificationDate] as? Date) ?? nil
            previous = buildReport(journal: journal, since: since ?? Date().addingTimeInterval(-86400))
            appendHistory(Date())
        }
        try? fm.removeItem(at: cleanURL)

        // 2. Une nouvelle session.
        try? "\(getpid()) \(ISO8601DateFormatter().string(from: Date()))\n"
            .write(to: sessionURL, atomically: true, encoding: .utf8)
        crashFD = open(journalURL.path, O_WRONLY | O_CREAT | O_TRUNC, 0o600)

        crashFrames = UnsafeMutablePointer<UnsafeMutableRawPointer?>.allocate(capacity: 64)

        // 3. Une pile à part pour le gestionnaire (débordement de pile).
        let size = Int(max(SIGSTKSZ, 64 * 1024))
        crashAltStack = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: 16)
        var ss = stack_t(ss_sp: crashAltStack, ss_size: size, ss_flags: 0)
        sigaltstack(&ss, nil)

        for s in crashSignals {
            var act = sigaction()
            act.__sigaction_u.__sa_handler = crashSignalHandler
            act.sa_flags = SA_ONSTACK
            sigemptyset(&act.sa_mask)
            sigaction(s, &act, nil)
        }
        NSSetUncaughtExceptionHandler(crashExceptionHandler)
        BudGeometryGuard.install()

        armWatcher()
    }

    /// Le dernier rapport enregistré, s'il y en a un.
    static var lastReportText: String? {
        try? String(contentsOf: reportURL, encoding: .utf8)
    }

    /// Copie le rapport dans le presse-papiers, pour le coller où vous
    /// voulez. Rien n'est envoyé : c'est vous qui le collez.
    @discardableResult
    static func copyReport() -> Bool {
        guard let t = lastReportText, !t.isEmpty else { return false }
        NSPasteboard.general.clearContents()
        return NSPasteboard.general.setString(t, forType: .string)
    }

    /// Sortie normale : « Quitter BUD », mise à jour, déconnexion.
    static func markCleanExit() {
        if crashFD >= 0 { close(crashFD); crashFD = -1 }
        try? FileManager.default.removeItem(at: journalURL)
        try? "ok\n".write(to: cleanURL, atomically: true, encoding: .utf8)
        try? FileManager.default.removeItem(at: sessionURL)
    }

    // ── Le veilleur ──

    private static func recentCrashes(within seconds: TimeInterval) -> Int {
        let text = (try? String(contentsOf: historyURL, encoding: .utf8)) ?? ""
        let f = ISO8601DateFormatter()
        return text.split(separator: "\n").compactMap { f.date(from: String($0)) }
            .filter { Date().timeIntervalSince($0) < seconds }.count
    }

    private static func appendHistory(_ d: Date) {
        let f = ISO8601DateFormatter()
        var lines = ((try? String(contentsOf: historyURL, encoding: .utf8)) ?? "")
            .split(separator: "\n").map(String.init)
        lines.append(f.string(from: d))
        try? lines.suffix(20).joined(separator: "\n").appending("\n")
            .write(to: historyURL, atomically: true, encoding: .utf8)
    }

    /// Faut-il relancer BUD s'il plante ? Pas en boucle.
    static var relaunchArmed: Bool { recentCrashes(within: 600) < 3 }

    private static func armWatcher() {
        guard relaunchArmed else { return }
        let app = Bundle.main.bundleURL.path
        guard app.hasSuffix(".app") else { return }
        // Les chemins passent en paramètres positionnels ($1…$4), jamais
        // interpolés dans le script.
        let script = """
        while /bin/kill -0 "$1" 2>/dev/null; do /bin/sleep 3; done
        /bin/sleep 1
        if [ -s "$2" ] && [ ! -f "$3" ]; then /usr/bin/open "$4"; fi
        """
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", script, "bud-watch", String(getpid()), journalURL.path, cleanURL.path, app]
        p.standardInput = FileHandle.nullDevice
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        p.qualityOfService = .background
        try? p.run()
    }

    // ── Le récit ──

    static func describe(signal n: Int32) -> String {
        switch n {
        case SIGILL, SIGTRAP: return "erreur interne (signal \(n)) : une vérification de BUD a échoué"
        case SIGSEGV, SIGBUS: return "accès mémoire invalide (signal \(n))"
        case SIGABRT: return "arrêt demandé par une bibliothèque (signal \(n))"
        case SIGFPE: return "erreur de calcul (signal \(n))"
        default: return "signal \(n)"
        }
    }

    private static func buildReport(journal: String, since: Date) -> BudCrashReport {
        let sys = latestSystemReport(since: since.addingTimeInterval(-60))
        var text = "BUD — fermeture inattendue\n"
        text += "Version : \(budVersion) · macOS \(ProcessInfo.processInfo.operatingSystemVersionString)\n"
        text += "Session ouverte le \(since)\n\n"
        text += journal.isEmpty
            ? "Le journal de BUD est vide : le processus a été arrêté par un signal qu'on ne peut pas rattraper (SIGKILL), ou par macOS.\n"
            : "── Journal de BUD ──\n\(journal)\n"
        if let g = BudGeometryGuard.log, !g.isEmpty {
            text += "\n── Géométries invalides corrigées ──\n" + String(g.suffix(4000)) + "\n"
        }
        if let s = sys {
            text += "\n── Rapport de macOS (\(s.url.lastPathComponent)) ──\n\(s.summary)\n"
        }
        try? text.write(to: reportURL, atomically: true, encoding: .utf8)
        return BudCrashReport(date: since, journal: journal, system: sys?.summary, systemURL: sys?.url, reportURL: reportURL)
    }

    /// Le dernier rapport de macOS concernant BUD, résumé : type
    /// d'exception, motif, et les fonctions du fil qui a planté.
    private static func latestSystemReport(since: Date) -> (url: URL, summary: String)? {
        let fm = FileManager.default
        let dirs = [fm.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/DiagnosticReports"),
                    fm.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/DiagnosticReports/Retired")]
        var best: (URL, Date)?
        for d in dirs {
            guard let items = try? fm.contentsOfDirectory(at: d, includingPropertiesForKeys: [.contentModificationDateKey]) else { continue }
            for u in items where u.lastPathComponent.hasPrefix("BUD") &&
                ["ips", "crash", "diag", "hang"].contains(u.pathExtension) {
                let m = (try? u.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                if m >= since, m > (best?.1 ?? .distantPast) { best = (u, m) }
            }
        }
        guard let url = best?.0, let raw = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        return (url, summarize(raw))
    }

    /// Un .ips = une ligne d'en-tête JSON, puis le corps JSON. Les
    /// anciens .crash sont du texte : on en garde le début.
    static func summarize(_ raw: String) -> String {
        guard let nl = raw.firstIndex(of: "\n"),
              let body = String(raw[raw.index(after: nl)...]).data(using: .utf8),
              let j = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] else {
            return raw.split(separator: "\n").prefix(60).joined(separator: "\n")
        }
        var out: [String] = []
        if let e = j["exception"] as? [String: Any] {
            out.append("Exception : \(e["type"] ?? "?") \(e["signal"] ?? "") \(e["subtype"] ?? "")")
        }
        if let t = j["termination"] as? [String: Any] {
            out.append("Fin : \(t["namespace"] ?? "") \(t["indicator"] ?? "") \(t["reasons"] ?? "")")
        }
        if let a = j["asi"] as? [String: Any] { out.append("Message : \(a)") }
        if let f = j["faultingThread"] as? Int, let threads = j["threads"] as? [[String: Any]], f < threads.count {
            let images = (j["usedImages"] as? [[String: Any]]) ?? []
            out.append("Fil \(f)\((threads[f]["queue"] as? String).map { " (\($0))" } ?? "") :")
            for fr in ((threads[f]["frames"] as? [[String: Any]]) ?? []).prefix(24) {
                let img = (fr["imageIndex"] as? Int).flatMap { $0 < images.count ? images[$0]["name"] as? String : nil } ?? "?"
                let sym = fr["symbol"] as? String ?? String(format: "+0x%llx", (fr["imageOffset"] as? UInt64) ?? 0)
                out.append("  \(img)  \(sym)")
            }
        }
        return out.joined(separator: "\n")
    }
}
