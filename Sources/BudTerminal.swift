import Cocoa

// ═══════════════════════════════════════════════════════════
//  Le terminal du chat
//
//  « $ commande » dans le chat. Avant toute exécution, BUD lit
//  la commande comme un shell la lirait — guillemets, tubes,
//  enchaînements, redirections, substitutions — et la classe :
//
//    • sûre       lecture seule, programmes connus : exécutée
//                 tout de suite ;
//    • à valider  elle écrit, supprime, déplace, installe,
//                 touche au réseau ou au système, ou BUD ne peut
//                 pas l'analyser entièrement (substitution
//                 `$(…)`) : une carte montre la commande exacte et
//                 ses risques, avec « Approuver » et « Rejeter » ;
//    • root       elle demande `sudo` : seule une approbation
//                 explicite, puis la fenêtre d'authentification de
//                 macOS, l'exécutent avec les privilèges ;
//    • refusée    destruction massive ou script téléchargé exécuté
//                 à l'aveugle : jamais exécutée, même approuvée.
//
//  L'exécution : `zsh -f` (sans fichiers de démarrage), dans un
//  environnement réduit, sans entrée standard (rien d'interactif
//  ne peut attendre un mot de passe en silence), avec un délai
//  maximal et une sortie plafonnée. stdout et stderr arrivent en
//  direct dans la bulle. Chaque commande et la décision prise
//  sont consignées dans terminal.log (jamais la sortie).
// ═══════════════════════════════════════════════════════════

struct CommandAssessment {
    enum Risk: Int, Comparable {
        case safe, review, root, refused
        static func < (a: Risk, b: Risk) -> Bool { a.rawValue < b.rawValue }
    }
    var risk: Risk = .safe
    var reasons: [String] = []
    /// La commande à exécuter : sans le `sudo` de tête pour une élévation.
    var effective: String

    mutating func raise(_ r: Risk, _ why: String) {
        if r > risk { risk = r }
        if !reasons.contains(why) { reasons.append(why) }
    }
}

enum CommandAnalyzer {

    /// Programmes en lecture seule, exécutés sans demander.
    static let readOnly: Set<String> = [
        "ls", "pwd", "cat", "head", "tail", "less", "more", "grep", "egrep", "fgrep", "wc", "sort", "uniq", "cut",
        "tr", "awk", "sed", "file", "stat", "du", "df", "echo", "printf", "which", "whereis", "type", "whoami", "id",
        "groups", "date", "cal", "uptime", "uname", "sw_vers", "hostname", "ps", "top", "vm_stat", "iostat",
        "mdfind", "mdls", "find", "tree", "basename", "dirname", "realpath", "readlink", "md5", "shasum",
        "openssl", "env", "printenv", "true", "false", "test", "[", "history", "jq", "xxd", "hexdump", "strings",
        "otool", "codesign", "spctl", "lsof", "netstat", "ifconfig", "ping", "traceroute", "dig", "nslookup",
        "host", "system_profiler", "sysctl", "ioreg", "pmset", "diskutil", "tmutil", "networksetup", "scutil",
        "defaults", "plutil", "mdutil", "log", "man", "git", "swift", "xcodebuild", "python3", "node", "brew",
        "cd", "sleep", "time", "column", "fold", "nl", "diff", "cmp", "comm", "bc", "expr", "seq", "yes"
    ]

    /// Ces programmes ne sont sûrs qu'avec certains sous-arguments.
    private static func subcommandRisk(_ prog: String, _ args: [String], _ a: inout CommandAssessment) {
        let first = args.first ?? ""
        let all = args.joined(separator: " ")
        switch prog {
        case "sed":
            if args.contains(where: { $0.hasPrefix("-i") }) { a.raise(.review, "sed -i modifie des fichiers sur place") }
        case "awk":
            if all.contains("system(") || all.contains("print >") { a.raise(.review, "awk exécute ou écrit des fichiers") }
        case "find":
            if args.contains("-delete") { a.raise(.review, "find -delete supprime des fichiers") }
            if args.contains(where: { ["-exec", "-execdir", "-ok"].contains($0) }) { a.raise(.review, "find -exec lance d'autres commandes") }
        case "diskutil":
            let destructive = ["erase", "eraseDisk", "eraseVolume", "partitionDisk", "zeroDisk", "randomDisk", "secureErase",
                               "reformat", "apfs", "unmount", "unmountDisk", "eject", "mount", "rename", "repairDisk", "resetUserPermissions"]
            if destructive.contains(where: { first.hasPrefix($0) }) {
                if first.lowercased().contains("erase") || first.lowercased().contains("partition") || first == "zeroDisk"
                    || first == "randomDisk" || first == "reformat" {
                    a.raise(.refused, "diskutil \(first) efface ou repartitionne un disque")
                } else {
                    a.raise(.review, "diskutil \(first) modifie l'état d'un disque")
                }
            }
        case "tmutil":
            if !["listbackups", "latestbackup", "status", "destinationinfo", "machinedirectory", "version"].contains(first) {
                a.raise(.review, "tmutil \(first) agit sur Time Machine")
            }
        case "pmset":
            if !first.hasPrefix("-g") { a.raise(.review, "pmset modifie les réglages d'énergie") }
        case "networksetup":
            if !first.hasPrefix("-get") && !first.hasPrefix("-list") { a.raise(.review, "networksetup modifie le réseau") }
        case "scutil":
            if first.hasPrefix("--set") { a.raise(.review, "scutil --set renomme la machine") }
        case "defaults":
            if !["read", "read-type", "domains", "find", "help"].contains(first) {
                a.raise(.review, "defaults \(first) modifie des préférences")
            }
        case "plutil":
            if args.contains(where: { ["-convert", "-insert", "-replace", "-remove"].contains($0) }) {
                a.raise(.review, "plutil modifie un fichier de propriétés")
            }
        case "mdutil":
            if args.contains(where: { ["-i", "-E", "-X", "-d"].contains($0) }) { a.raise(.review, "mdutil modifie l'index Spotlight") }
        case "git":
            let writes = ["push", "reset", "clean", "checkout", "rebase", "merge", "commit", "rm", "mv", "pull", "fetch",
                          "clone", "init", "stash", "tag", "branch", "restore", "switch", "cherry-pick", "revert", "am", "apply", "config"]
            if writes.contains(first) {
                a.raise(.review, "git \(first) modifie un dépôt" + (first == "push" ? " ou envoie des données" : ""))
                if first == "clean" || (first == "reset" && args.contains("--hard")) {
                    a.raise(.review, "git \(first) peut effacer des modifications non enregistrées")
                }
            }
        case "brew":
            if !["list", "info", "search", "outdated", "config", "doctor", "--version", "leaves", "deps", "uses", "home", "desc"].contains(first) {
                a.raise(.review, "brew \(first) installe, met à jour ou retire des logiciels")
            }
        case "python3", "node", "swift":
            a.raise(.review, "\(prog) exécute du code arbitraire")
        case "xcodebuild":
            a.raise(.review, "xcodebuild compile et écrit des fichiers")
        case "log":
            if first == "erase" || first == "config" { a.raise(.review, "log \(first) modifie la journalisation") }
        case "openssl":
            if args.contains("-out") || first == "enc" { a.raise(.review, "openssl écrit un fichier") }
        case "codesign":
            if args.contains(where: { $0 == "-s" || $0 == "--sign" || $0 == "--remove-signature" || $0 == "-f" }) {
                a.raise(.review, "codesign modifie la signature d'une application")
            }
        case "spctl":
            if args.contains(where: { $0.hasPrefix("--master") || $0 == "--add" || $0 == "--remove" || $0 == "--enable" || $0 == "--disable" }) {
                a.raise(.review, "spctl modifie Gatekeeper")
            }
        default: break
        }
    }

    /// Ce qui ne s'exécute jamais, approuvé ou non.
    private static func refusedPatterns(_ cmd: String, _ a: inout CommandAssessment) {
        let flat = cmd.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression).lowercased()
        let rules: [(String, String)] = [
            (":\\(\\)\\s*\\{.*:\\|:.*\\}", "bombe de processus : sature la machine"),
            ("\\brm\\s+(-[a-z]*\\s+)*-[a-z]*[rf][a-z]*\\s+(-[a-z]*\\s+)*(/|/\\*|~|~/|\\$home|\\$home/|/users|/system|/library|/applications)(\\s|$)",
             "suppression récursive d'un dossier racine, du dossier personnel ou du système"),
            ("\\bmkfs", "formatage d'un système de fichiers"),
            ("\\bdd\\b.*\\bof=/dev/", "écriture brute sur un disque"),
            (">\\s*/dev/(r?disk|sd)", "écriture brute sur un disque"),
            ("\\bcsrutil\\b", "modification de la protection de l'intégrité du système (SIP)"),
            ("\\bnvram\\b", "modification de la NVRAM"),
            ("\\b(curl|wget)\\b[^|]*\\|\\s*(sudo\\s+)?(sh|bash|zsh|dash|python3?|perl|ruby|osascript)\\b",
             "script téléchargé exécuté sans vérification"),
            ("base64\\s+(-d|--decode)[^|]*\\|\\s*(sudo\\s+)?(sh|bash|zsh|python3?|osascript)\\b", "code masqué en base64 exécuté"),
            ("\\bchmod\\s+(-[a-z]+\\s+)*-?r?\\s*[0-7]*777\\s+/(\\s|$)", "droits ouverts à tous sur la racine"),
            ("\\b(chown|chmod)\\s+-r\\b.*\\s/(system|library|usr|bin|sbin)?(\\s|$)", "droits modifiés récursivement sur le système"),
            ("\\blaunchctl\\s+(bootout|disable)\\s+system", "arrêt de services du système")
        ]
        for (pattern, why) in rules where flat.range(of: pattern, options: .regularExpression) != nil {
            a.raise(.refused, why)
        }
    }

    /// Découpe une commande comme un shell : mots, en tenant compte des
    /// guillemets et des échappements ; séparateurs ; redirections.
    struct Lexed {
        var segments: [[String]] = []
        var redirectsToFile: [String] = []
        var substitution = false
        var background = false
        var unclosedQuote = false
    }

    static func lex(_ s: String) -> Lexed {
        var out = Lexed()
        var words: [String] = [], cur = "", quote: Character? = nil
        var i = s.startIndex
        func flushWord() { if !cur.isEmpty { words.append(cur); cur = "" } }
        func flushSeg() { flushWord(); if !words.isEmpty { out.segments.append(words); words = [] } }
        while i < s.endIndex {
            let c = s[i]
            let next = s.index(after: i) < s.endIndex ? s[s.index(after: i)] : nil
            if let q = quote {
                if c == q { quote = nil }
                else if q == "\"" && c == "\\", let n = next { cur.append(n); i = s.index(after: i) }
                else {
                    if q == "\"" && (c == "`" || (c == "$" && next == "(")) { out.substitution = true }
                    cur.append(c)
                }
            } else {
                switch c {
                case "'", "\"": quote = c
                case "\\":
                    if let n = next { cur.append(n); i = s.index(after: i) }
                case " ", "\t": flushWord()
                case "\n", ";": flushSeg()
                case "|":
                    flushSeg()
                    if next == "|" { i = s.index(after: i) }
                case "&":
                    if next == "&" { flushSeg(); i = s.index(after: i) }
                    else if cur.hasSuffix(">") || cur.hasSuffix("<") || cur.hasSuffix("2>") { cur.append(c) }   // 2>&1
                    else { out.background = true; flushSeg() }
                case "`": out.substitution = true; cur.append(c)
                case "$":
                    if next == "(" { out.substitution = true }
                    cur.append(c)
                case ">", "<":
                    // « 2>&1 » et « >/dev/null » ne touchent aucun fichier.
                    var j = s.index(after: i)
                    var op = String(c)
                    if c == ">" && j < s.endIndex && s[j] == ">" { op += ">"; j = s.index(after: j) }
                    flushWord()
                    if c == "<" { i = j; continue }
                    // La cible : le mot qui suit.
                    while j < s.endIndex && (s[j] == " " || s[j] == "\t") { j = s.index(after: j) }
                    var target = ""
                    while j < s.endIndex && !" \t;|&\n".contains(s[j]) { target.append(s[j]); j = s.index(after: j) }
                    if target.hasPrefix("&") || target == "/dev/null" {
                        // vers un descripteur ou nulle part
                    } else {
                        out.redirectsToFile.append(target.isEmpty ? "(fichier)" : target)
                    }
                    i = j
                    continue
                default: cur.append(c)
                }
            }
            i = s.index(after: i)
        }
        out.unclosedQuote = quote != nil
        flushSeg()
        return out
    }

    static func assess(_ raw: String) -> CommandAssessment {
        let cmd = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        var a = CommandAssessment(effective: cmd)
        refusedPatterns(cmd, &a)
        let lx = lex(cmd)
        if lx.unclosedQuote { a.raise(.refused, "guillemets non refermés : la commande est ambiguë") }
        if lx.substitution { a.raise(.review, "substitution de commande ($(…) ou `…`) : son contenu n'est pas analysable d'avance") }
        if lx.background { a.raise(.review, "lancement en arrière-plan (&)") }
        for t in lx.redirectsToFile { a.raise(.review, "écrit dans le fichier « \(t) » (redirection >)") }

        var sudoSegments = 0
        for (n, seg) in lx.segments.enumerated() {
            var words = seg
            // Les affectations de tête (VAR=valeur commande).
            while let w = words.first, w.contains("="), !w.hasPrefix("-"), w.first?.isLetter == true { words.removeFirst() }
            guard var prog = words.first else { continue }
            var args = Array(words.dropFirst())
            if ["sudo", "su", "doas"].contains(prog) {
                sudoSegments += 1
                if prog != "sudo" { a.raise(.refused, "\(prog) : changement d'utilisateur non pris en charge — utilisez sudo") ; continue }
                if lx.segments.count > 1 { a.raise(.refused, "sudo dans une commande composée : écrivez une seule commande élevée") }
                if n != 0 { a.raise(.refused, "sudo ailleurs qu'en tête de commande") }
                if let f = args.first, f.hasPrefix("-") { a.raise(.refused, "options de sudo (\(f)) non prises en charge") ; continue }
                a.raise(.root, "demande les privilèges administrateur (sudo) : mot de passe demandé par macOS")
                guard let p = args.first else { a.raise(.refused, "sudo sans commande"); continue }
                prog = p
                args = Array(args.dropFirst())
            }
            let base = (prog as NSString).lastPathComponent
            switch base {
            case "rm", "rmdir", "unlink", "srm", "shred":
                a.raise(.review, "\(base) supprime définitivement, sans passer par la Corbeille")
                if args.contains(where: { $0.hasPrefix("-") && ($0.contains("r") || $0.contains("R")) }) {
                    a.raise(.review, "suppression récursive (-r) : tout le contenu des dossiers")
                }
                if args.contains(where: { $0.contains("*") }) { a.raise(.review, "motif * : le nombre de fichiers touchés n'est pas connu d'avance") }
            case "mv", "cp", "ditto", "rsync", "ln", "install":
                a.raise(.review, "\(base) crée, remplace ou déplace des fichiers")
            case "chmod", "chown", "chgrp", "chflags", "xattr":
                a.raise(.review, "\(base) modifie les droits ou attributs de fichiers")
            case "kill", "killall", "pkill":
                a.raise(.review, "\(base) arrête des processus")
            case "shutdown", "reboot", "halt":
                a.raise(.review, "\(base) arrête ou redémarre le Mac")
            case "launchctl":
                a.raise(.review, "launchctl modifie les services lancés au démarrage")
            case "curl", "wget", "scp", "sftp", "ssh", "nc", "ftp":
                a.raise(.review, "\(base) communique avec le réseau (envoi ou téléchargement)")
                if args.contains(where: { ["-o", "-O", "--output", "-T", "--upload-file", "-d", "--data", "-F"].contains($0) }) {
                    a.raise(.review, "\(base) écrit un fichier ou envoie des données")
                }
            case "open":
                a.raise(.review, "open lance une application ou ouvre un document")
            case "osascript":
                a.raise(.review, "osascript pilote d'autres applications")
            case "xargs", "eval", "exec", "source", ".", "sh", "bash", "zsh", "dash", "nohup", "caffeinate":
                a.raise(.review, "\(base) exécute d'autres commandes, non analysables d'avance")
            case "env":
                if args.contains(where: { !$0.contains("=") && !$0.hasPrefix("-") }) {
                    a.raise(.review, "env lance une autre commande, non analysable d'avance")
                }
            case "pip", "pip3", "npm", "gem", "port", "softwareupdate", "installer", "mas":
                a.raise(.review, "\(base) installe ou met à jour des logiciels")
            case "touch", "mkdir", "tee", "truncate", "split", "zip", "unzip", "tar", "gzip", "gunzip", "hdiutil", "screencapture":
                a.raise(.review, "\(base) crée ou modifie des fichiers")
            case "crontab", "at", "dscl", "sysadminctl", "pwpolicy", "security", "profiles", "systemsetup", "fdesetup", "bless":
                a.raise(.review, "\(base) modifie la configuration du système ou des comptes")
            default:
                if !readOnly.contains(base) {
                    a.raise(.review, "« \(base) » n'est pas dans la liste des commandes en lecture seule connues de BUD")
                }
            }
            subcommandRisk(base, args, &a)
        }
        if a.risk == .root, sudoSegments == 1 {
            // La commande élevée, sans le « sudo » de tête.
            if let r = cmd.range(of: "^\\s*sudo\\s+", options: .regularExpression) {
                a.effective = String(cmd[r.upperBound...])
            }
        }
        return a
    }
}

// ═══════════════════════════════════════════════════════════
//  L'exécution
// ═══════════════════════════════════════════════════════════

final class TerminalJob {
    let id = UUID()
    let command: String
    let asRoot: Bool
    fileprivate var process: Process?
    fileprivate(set) var stoppedByUser = false
    fileprivate(set) var timedOut = false
    let started = Date()

    init(command: String, asRoot: Bool) {
        self.command = command
        self.asRoot = asRoot
    }

    /// Arrêt demandé : SIGTERM, puis SIGKILL deux secondes plus tard si le
    /// processus l'ignore.
    func stop() {
        guard let p = process, p.isRunning else { return }
        stoppedByUser = true
        p.terminate()
        let pid = p.processIdentifier
        DispatchQueue.global().asyncAfter(deadline: .now() + 2) {
            if p.isRunning { kill(pid, SIGKILL) }
        }
    }
}

final class TerminalManager {
    static let shared = TerminalManager()

    /// Le dossier courant du terminal de BUD (« cd » le change).
    private(set) var cwd = FileManager.default.homeDirectoryForCurrentUser
    let timeout: TimeInterval = 120
    let outputCap = 512 * 1024
    private(set) var running: [UUID: TerminalJob] = [:]
    private let logURL = budSupportDir.appendingPathComponent("terminal.log")

    var cwdShort: String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return cwd.path.hasPrefix(home) ? "~" + cwd.path.dropFirst(home.count) : cwd.path
    }

    /// Consigne une commande et la décision, jamais la sortie.
    func log(_ decision: String, _ cmd: String) {
        let f = ISO8601DateFormatter()
        let line = "\(f.string(from: Date()))\t\(decision)\t\(cwd.path)\t\(cmd.replacingOccurrences(of: "\n", with: " "))\n"
        if let h = try? FileHandle(forWritingTo: logURL) {
            h.seekToEndOfFile()
            h.write(Data(line.utf8))
            try? h.close()
        } else {
            try? line.write(to: logURL, atomically: true, encoding: .utf8)
        }
    }

    /// `cd` seul : géré par BUD, puisque chaque commande a son propre shell.
    /// Rend le message, ou nil si ce n'est pas un `cd` simple.
    func changeDirectory(_ cmd: String) -> (ok: Bool, message: String)? {
        let t = cmd.trimmingCharacters(in: .whitespaces)
        guard t == "cd" || t.hasPrefix("cd ") else { return nil }
        let lx = CommandAnalyzer.lex(t)
        guard lx.segments.count == 1, lx.redirectsToFile.isEmpty, !lx.substitution else { return nil }
        var arg = lx.segments[0].dropFirst().first ?? "~"
        if arg == "~" || arg.hasPrefix("~/") {
            arg = FileManager.default.homeDirectoryForCurrentUser.path + arg.dropFirst()
        }
        let u = (arg.hasPrefix("/") ? URL(fileURLWithPath: arg) : cwd.appendingPathComponent(arg)).standardizedFileURL
        var dir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: u.path, isDirectory: &dir), dir.boolValue else {
            return (false, "cd : « \(arg) » n'est pas un dossier.")
        }
        cwd = u
        return (true, "Dossier courant : \(cwdShort)")
    }

    private static func stripANSI(_ s: String) -> String {
        s.replacingOccurrences(of: "\u{1B}\\[[0-9;?]*[ -/]*[@-~]", with: "", options: .regularExpression)
            .replacingOccurrences(of: "\r\n", with: "\n")
    }

    /// Lance une commande. `output` reçoit des morceaux de texte (stdout et
    /// stderr mêlés, dans l'ordre d'arrivée) sur le fil principal ; `done`
    /// le code de sortie et la raison d'un arrêt anormal.
    @discardableResult
    func run(_ command: String, asRoot: Bool = false,
             output: @escaping (String) -> Void,
             done: @escaping (_ status: Int32, _ note: String?) -> Void) -> TerminalJob {
        let job = TerminalJob(command: command, asRoot: asRoot)
        let p = Process()
        if asRoot {
            // L'élévation passe par la fenêtre d'authentification de macOS :
            // BUD ne voit jamais le mot de passe.
            let script = "cd " + shellQuote(cwd.path) + " && " + command
            let escaped = script.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
            p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
            p.arguments = ["-e", "do shell script \"\(escaped)\" with administrator privileges"]
        } else {
            p.executableURL = URL(fileURLWithPath: "/bin/zsh")
            p.arguments = ["-f", "-c", command]
            p.currentDirectoryURL = cwd
        }
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        p.environment = [
            "PATH": "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin",
            "HOME": home,
            "USER": NSUserName(),
            "LOGNAME": NSUserName(),
            "LANG": "fr_FR.UTF-8",
            "LC_ALL": "fr_FR.UTF-8",
            "TMPDIR": NSTemporaryDirectory(),
            "TERM": "dumb",
            "NO_COLOR": "1",
            "PAGER": "cat",
            "GIT_PAGER": "cat",
            "SUDO_ASKPASS": "/usr/bin/false"
        ]
        p.standardInput = FileHandle.nullDevice
        let outPipe = Pipe(), errPipe = Pipe()
        p.standardOutput = outPipe
        p.standardError = errPipe

        // La sortie : accumulée, plafonnée, rendue au fil principal par
        // paquets d'un dixième de seconde.
        let lock = NSLock()
        var pending = ""
        var total = 0
        var capped = false
        let take: (Data) -> Void = { d in
            guard !d.isEmpty else { return }
            lock.lock(); defer { lock.unlock() }
            total += d.count
            if total > self.outputCap {
                if !capped { pending += "\n[sortie tronquée au-delà de \(self.outputCap / 1024) Ko]\n"; capped = true }
                return
            }
            pending += Self.stripANSI(String(decoding: d, as: UTF8.self))
        }
        outPipe.fileHandleForReading.readabilityHandler = { take($0.availableData) }
        errPipe.fileHandleForReading.readabilityHandler = { take($0.availableData) }
        let flush = {
            lock.lock(); let chunk = pending; pending = ""; lock.unlock()
            if !chunk.isEmpty { output(chunk) }
        }
        let ticker = Timer(timeInterval: 0.12, repeats: true) { _ in flush() }
        RunLoop.main.add(ticker, forMode: .common)

        p.terminationHandler = { [weak self] proc in
            outPipe.fileHandleForReading.readabilityHandler = nil
            errPipe.fileHandleForReading.readabilityHandler = nil
            take(outPipe.fileHandleForReading.readDataToEndOfFile())
            take(errPipe.fileHandleForReading.readDataToEndOfFile())
            DispatchQueue.main.async {
                ticker.invalidate()
                flush()
                self?.running[job.id] = nil
                var note: String?
                if job.timedOut { note = "arrêtée au bout de \(Int(self?.timeout ?? 120)) s" }
                else if job.stoppedByUser { note = "arrêtée à votre demande" }
                else if proc.terminationReason == .uncaughtSignal { note = "interrompue par le signal \(proc.terminationStatus)" }
                done(proc.terminationStatus, note)
            }
        }
        do {
            try p.run()
        } catch {
            ticker.invalidate()
            outPipe.fileHandleForReading.readabilityHandler = nil
            errPipe.fileHandleForReading.readabilityHandler = nil
            DispatchQueue.main.async { done(-1, "lancement impossible : \(error.localizedDescription)") }
            return job
        }
        job.process = p
        running[job.id] = job
        // Le délai maximal (l'élévation attend votre mot de passe : plus long).
        let limit = asRoot ? timeout + 120 : timeout
        DispatchQueue.main.asyncAfter(deadline: .now() + limit) {
            guard p.isRunning else { return }
            job.timedOut = true
            job.stop()
        }
        return job
    }

    private func shellQuote(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }
}
