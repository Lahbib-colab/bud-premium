import Cocoa

// ═══════════════════════════════════════════════════════════
//  Conversation avec BUD
//  Assistant local : aucune requête réseau, aucune clé d'API.
//  BUD comprend des intentions et agit sur la machine.
// ═══════════════════════════════════════════════════════════

struct ChatMsg {
    let fromBud: Bool
    var text: String
    let date: Date

    // ── Les bulles d'outil ──
    //  Une bulle d'outil est une bulle de BUD avec une pastille à gauche,
    //  qui tourne pendant le travail, puis dit oui ou non. Elle peut porter
    //  une miniature, et un geste au clic.
    var id = UUID()
    var tool: ToolBubble? = nil
    var image: NSImage? = nil
    var tapLabel: String? = nil
    var tap: (() -> Void)? = nil
    /// Des boutons sous la bulle : « Texte (OCR) », « Fusionner »… Chacun
    /// lance une vraie opération, qui répond dans sa propre bulle.
    var actions: [ChatAction] = []
    /// Texte en police à chasse fixe : la sortie du terminal.
    var mono = false
}

struct ChatAction {
    let title: String
    let icon: String
    let perform: () -> Void
}

struct ToolBubble {
    enum Phase { case waiting, working, ok, failed }
    var icon: String
    var tint: NSColor
    var phase: Phase
}

/// Actions que le délégué expose au cerveau de BUD.
struct ChatActions {
    var storageReport: () -> String = { "" }
    var agentsReport: () -> String = { "" }
    var vitalsReport: () -> String = { "" }
    var crashReport: () -> String = { "" }
    var focusReport: () -> String = { "" }
    var startFocus: (Int) -> String = { _ in "" }
    var stopFocus: () -> String = { "" }
    var emptyTrash: (@escaping (String) -> Void) -> Void = { _ in }
    var runCleanup: () -> String = { "" }
    var ejectAll: () -> String = { "" }
    var addNote: (String) -> String = { _ in "" }
    var listSnippets: () -> String = { "" }
    var copySnippet: (String) -> String = { _ in "" }
    var openCapture: () -> String = { "" }
    var openFolder: (String) -> String = { _ in "" }
    var tellJoke: () -> String = { "" }
    var mailReport: () -> String = { "" }
    var composeMail: (String, String, String) -> String = { _, _, _ in "" }
    var addReminder: (String) -> String = { _ in "" }
    var remindersReport: () -> String = { "" }
    var music: (String) -> String = { _ in "" }
    var giveTip: () -> String = { "" }
    // ── Ajouts 23.6 ──
    var batteryReport: () -> String = { "" }
    var networkReport: () -> String = { "" }
    var lockScreen: () -> String = { "" }
    var sleepDisplay: () -> String = { "" }
    /// « dark », « light » ou « toggle ».
    var setAppearance: (String) -> String = { _ in "" }
    /// « screen », « window » ou « selection ».
    var screenshot: (String) -> String = { _ in "" }
    /// Durée en minutes, et la phrase d'origine pour l'intitulé.
    var startTimer: (Int, String) -> String = { _, _ in "" }
    var webSearch: (String) -> String = { _ in "" }
    // ── Sous-agents ──
    /// Lance un sous-agent. Le résultat arrive plus tard, par `late`.
    var runAgent: (String, [String: String], @escaping (String) -> Void) -> Void = { _, _, _ in }
    var listAgents: () -> String = { "" }
    // ── Météo et maison (25.3) ──
    /// La météo en une phrase ; `late` reçoit le relevé s'il faut l'attendre.
    var weather: (@escaping (String) -> Void) -> String = { _ in "" }
    /// Lance la commande de la maison qui correspond à la phrase, ou rend
    /// `nil` si aucune ne correspond — la phrase suit alors son chemin.
    var home: (String, @escaping (String) -> Void) -> String? = { _, _ in nil }
    // ── Voix et intentions (26.19) ──
    /// Les prévisions des jours qui viennent.
    var weatherForecast: (@escaping (String) -> Void) -> String = { _ in "" }
    /// Les tâches par statut, et les prochaines.
    var tasksReport: () -> String = { "" }
    /// Une tâche sans alarme, à faire.
    var addTask: (String) -> String = { _ in "" }
    /// La phrase qui nomme la tâche, et le statut visé (Reminder.Status).
    var setTaskStatus: (String, Int) -> String = { _, _ in "" }
    /// L'état réel de la maison : équipements, scènes, ponts en échec.
    var homeReport: () -> String = { "" }
    /// Le mode de réponse vocale (VoiceReplyMode) ; nil : le dire.
    var voiceMode: (Int?) -> String = { _ in "" }
    /// Un cran de débit : +1 plus vif, −1 plus posé.
    var voiceRate: (Int) -> String = { _ in "" }
    var openSettings: () -> String = { "" }
    var uninstallApp: () -> String = { "" }
    /// Règle la ville de la météo (« j'habite à Lyon » → « oui »).
    var setWeatherCity: (String) -> String = { _ in "" }
}

enum BudBrain {

    /// L'aveu d'incompréhension, écrit une seule fois. Le panneau le
    /// compare au début de la réponse pour savoir s'il faut prendre l'air
    /// perplexe : une phrase dupliquée aurait fini par diverger, et le
    /// visage aurait souri en disant « je n'ai pas saisi ».
    static let lostReply = "Je n'ai pas saisi."


    private static func norm(_ s: String) -> String {
        let lowered = s.lowercased()
        let folded = lowered.folding(options: [.diacriticInsensitive], locale: Locale(identifier: "fr_FR"))
        return folded.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func has(_ t: String, _ words: [String]) -> Bool {
        words.contains { t.contains($0) }
    }

    private static func firstNumber(in t: String) -> Int? {
        let parts = t.split(whereSeparator: { !$0.isNumber })
        return parts.first.flatMap { Int($0) }
    }

    static let suggestions = ["Mes mails",
                              "Batterie",
                              "20 % de 480",
                              "Capture la fenêtre",
                              "Que sais-tu faire ?"]

    /// Le menu « Actions rapides » du chat : la phrase envoyée, son icône.
    /// Une entrée vide est un séparateur.
    static let quickActions: [(String, String)] = [
        ("Mes mails", "envelope.fill"),
        ("Météo", "cloud.sun.fill"),
        ("Batterie", "battery.75"),
        ("Combien d'espace reste-t-il ?", "internaldrive.fill"),
        ("", ""),
        ("Capture la fenêtre", "camera.viewfinder"),
        ("Lance un focus de 25 minutes", "timer"),
        ("Mes rappels", "checklist"),
        ("", ""),
        ("20 % de 480", "percent"),
        ("Que sais-tu faire ?", "questionmark.circle")
    ]

    /// Renvoie la réponse de BUD. `async` : certaines actions répondent plus tard.
    static func reply(to raw: String, actions: ChatActions,
                      late: @escaping (String) -> Void) -> String {
        // D'abord ce qui se dit entre deux personnes : saluer, se présenter,
        // remercier, dire comment on va… et ce que BUD apprend de vous.
        let social = SocialBrain.shared.process(raw, actions: actions)
        if let r = social.reply { return r }
        let core = coreReply(to: social.text, actions: actions, late: late)
        // « Bonsoir, quel temps fait-il ? » : la salutation, puis la réponse.
        guard let prefix = social.prefix, !core.isEmpty, !core.hasPrefix(lostReply) else { return core }
        return prefix + " " + core
    }

    private static func coreReply(to raw: String, actions: ChatActions,
                                  late: @escaping (String) -> Void) -> String {
        let t = norm(raw)
        guard !t.isEmpty else { return "Je t'écoute." }

        // La maison d'abord : seule une commande du dossier qui correspond
        // nettement à la phrase la déclenche. « Bonjour » peut être une
        // scène, et doit alors l'emporter sur la salutation.
        if let r = actions.home(raw, late) { return r }
        // Puis les huit domaines du routeur (météo, focus, tâches, courrier,
        // réglages, musique, maison, stockage) : chacun dit à quel point la
        // phrase le concerne, le plus concerné répond. Ce qu'aucun ne
        // réclame continue ci-dessous.
        if let r = IntentRouter.shared.route(raw, actions: actions, late: late) { return r }

        if has(t, ["bonjour", "salut", "coucou", "hello", "bonsoir", "hey"]) {
            let g = timeGreeting()
            return "\(g.0) ! \(g.1)"
        }
        if has(t, ["merci", "super", "parfait", "genial", "bravo"]) {
            return "Avec plaisir. Autre chose ?"
        }
        if has(t, ["aide", "help", "que sais tu", "que sais-tu", "capacites", "tu peux faire", "commandes"]) {
            return """
            Voilà ce que je sais faire, en langage courant :
            • « combien d'espace reste-t-il ? » — état des disques
            • « vide la corbeille » ou « nettoie les résidus »
            • « éjecte les disques externes »
            • « $ ls -la » — terminal : lecture seule exécutée, le reste sur votre validation
            • « lance un focus de 30 minutes » / « arrête le focus »
            • « note : rappeler le dentiste » — ajoute une note
            • « mes snippets » / « copie le snippet signature »
            • « ouvre les téléchargements » (bureau, documents, rangement…)
            • « mes mails », « envoie un mail à paul@exemple.fr pour dire bonjour »
            • « rappelle-moi d'appeler Paul à 17h30 », « mes rappels »
            • « musique », « morceau suivant », « monte le volume », « aléatoire »
            • « où en sont mes agents ? », « cpu », « l'heure », « une blague »
            • « batterie », « mon adresse IP », « verrouille l'écran »
            • « passe en mode sombre », « capture la fenêtre »
            • « préviens-moi dans 15 minutes »
            • « quel temps fait-il ? », « va-t-il pleuvoir ? » — la météo
            • « lumière salon », « bonne nuit » — vos commandes Maison
            • « cherche la recette du pain perdu » — ouvre une recherche web
            • « 23 × 7 », « (120 + 80) / 4 », « 20 % de 480 » — je calcule
            • « prévisions pour demain », « ajoute une tâche : acheter du pain »
            • « qu'est-ce qui joue ? », « état de la maison »
            • « coupe la voix », « active la voix », « parle plus lentement »
            • « je m'appelle Lahbib », « tutoie-moi », « j'aime le jazz », « j'habite à Lyon »
            • « que sais-tu de moi ? », « oublie tout ce que tu sais de moi »
            • « cherche le fichier devis », « trouve les .pdf de cette semaine », « *.dmg dans les téléchargements »
            • « demande à l'IA : … » ou « ? … » si l'IA en renfort est activée (Réglages → IA)
            Et le micro, à côté du champ : je transcris sur votre Mac, \
            sans envoyer votre voix nulle part, et je peux vous répondre à voix haute.
            """
        }
        if has(t, ["heure", "quelle heure"]) {
            return "Il est \(clockString()), nous sommes \(longDateString().lowercased())."
        }
        if has(t, ["blague", "rigole", "drole", "fais moi rire"]) {
            return actions.tellJoke()
        }
        if has(t, ["conseil", "astuce", "motive"]) {
            return actions.giveTip()
        }

        if has(t, ["plantage", "plante", "crash", "redemarr", "ferme seul", "rapport de plantage"]) {
            return actions.crashReport()
        }
        if has(t, ["cpu", "memoire", "ram", "processeur", "charge", "uptime", "veille"]) {
            return actions.vitalsReport()
        }

        // ── Notes et snippets ──
        if t.hasPrefix("note") || has(t, ["note :", "note:", "retiens", "souviens", "rappelle moi", "ajoute une note"]) {
            var body = raw
            for marker in ["note :", "note:", "Note :", "Note:", "retiens", "souviens-toi", "rappelle-moi"] {
                if let r = body.range(of: marker) { body = String(body[r.upperBound...]); break }
            }
            body = body.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !body.isEmpty else { return "Dis-moi quoi noter, par exemple « note : appeler le garage »." }
            return actions.addNote(body)
        }
        if has(t, ["snippet", "extrait", "modele"]) {
            if has(t, ["copie", "colle", "donne", "mets"]) {
                let words = raw.split(separator: " ").map(String.init)
                let key = words.last ?? ""
                return actions.copySnippet(key)
            }
            return actions.listSnippets()
        }
        if has(t, ["dictee", "dicte", "capture", "ecrire vite"]) {
            return actions.openCapture()
        }

        // ── Agents ──
        if has(t, ["agent", "validation", "demande", "approbation", "claude code"]) {
            return actions.agentsReport()
        }

        // ── Dossiers ──
        if has(t, ["ouvre", "montre", "affiche"]) {
            for (keys, name) in [(["telechargement", "download"], "Downloads"),
                                 (["bureau", "desktop"], "Desktop"),
                                 (["document"], "Documents"),
                                 (["image", "photo"], "Pictures"),
                                 (["rangement", "classe"], "SORT"),
                                 (["application"], "Applications")] {
                if has(t, keys) { return actions.openFolder(name) }
            }
        }

        // ── Batterie, réseau, écran ──
        if has(t, ["batterie", "charge restante", "autonomie", "secteur"]) {
            return actions.batteryReport()
        }
        if has(t, ["wifi", "wi-fi", "reseau", "ip", "adresse locale", "connexion"]) {
            return actions.networkReport()
        }
        if has(t, ["verrouille", "verrouiller", "ecran de veille", "bloque l ecran", "bloque la session"]) {
            return actions.lockScreen()
        }
        if has(t, ["eteins l ecran", "veille ecran", "coupe l ecran", "endors l ecran"]) {
            return actions.sleepDisplay()
        }

        // ── Capture ──
        if has(t, ["capture", "copie d ecran", "screenshot", "photo de l ecran"]) {
            if has(t, ["fenetre"]) { return actions.screenshot("window") }
            if has(t, ["selection", "zone", "morceau"]) { return actions.screenshot("selection") }
            return actions.screenshot("screen")
        }

        // ── Compte à rebours ──
        //
        //  « minuteur » appartient déjà au focus, plus haut : employer le
        //  même mot ici ferait une intention morte, que la première
        //  attraperait toujours.
        if has(t, ["chrono", "compte a rebours", "reveille moi", "previens moi"]),
           let n = firstNumber(in: t), n > 0, n <= 600 {
            let unit = has(t, ["heure"]) ? 60 : 1
            return actions.startTimer(n * unit, raw)
        }

        // ── Recherche web ──
        if has(t, ["cherche", "recherche", "google", "trouve moi", "c est quoi"]) {
            // On retire le verbe pour ne pas chercher « cherche la recette ».
            var q = raw
            for w in ["cherche sur le web", "cherche sur internet", "recherche sur le web",
                      "cherche moi", "cherche", "recherche", "google", "trouve moi",
                      "c'est quoi", "c est quoi"] {
                q = q.replacingOccurrences(of: w, with: "", options: .caseInsensitive)
            }
            q = q.trimmingCharacters(in: CharacterSet(charactersIn: " ?!.,:;«»\"'"))
            if q.count >= 2 { return actions.webSearch(q) }
        }

        if has(t, ["comment vas tu", "ca va", "tu vas bien"]) {
            return "Je tourne à \(clockString()) sans un accroc. " + actions.vitalsReport()
        }

        // ── Sous-agents ──
        //
        //  Le chat est la surface de commande de BUD : tout sous-agent
        //  installé s'y lance par son nom, sans qu'il faille ajouter un
        //  bouton ni un panneau. C'est ce qui rend le système extensible
        //  côté utilisateur, et pas seulement côté code.
        if has(t, ["mes actions", "a faire", "ce qui m attend", "actions en attente"]) {
            actions.runAgent("mail-actions", [:]) { late($0) }
            return "Je regarde ce qui attend une réponse…"
        }
        if has(t, ["veille", "verifie mon mac", "etat du mac"]) {
            actions.runAgent("watch-local", [:]) { late($0) }
            return "Je fais le tour…"
        }
        if has(t, ["mes scripts", "mes sous agents", "quels agents", "liste des agents"]) {
            return actions.listAgents()
        }

        // ── Calcul ──
        //
        //  En dernier, et sous condition : une phrase quelconque contenant
        //  un nombre ne doit pas être prise pour une opération. Il faut un
        //  chiffre ET un opérateur, sinon « mes 5 mails » deviendrait un
        //  calcul.
        if let r = Calc.answer(raw) { return r }

        return IntentRouter.fallback()
    }
}

// ═══════════════════════════════════════════════════════════
//  Calcul
//
//  Écrit à la main, et non confié à `NSExpression` : celui-ci
//  évalue bien plus qu'une opération — il sait instancier des
//  classes et appeler des méthodes par leur nom. Lui passer
//  une chaîne venue du champ de saisie serait lui donner les
//  clés de l'application pour additionner deux nombres.
//
//  Grammaire, par priorité croissante :
//      expr   := terme (('+' | '-') terme)*
//      terme  := puiss (('*' | '/' | '%') puiss)*
//      puiss  := unaire ('^' puiss)?        — associatif à droite
//      unaire := '-'? primaire
//      prim   := nombre | '(' expr ')'
// ═══════════════════════════════════════════════════════════

enum Calc {

    /// La réponse en français, ou `nil` si ce n'était pas un calcul.
    static func answer(_ raw: String) -> String? {
        if let (part, whole) = percentOf(raw) {
            return "\(format(part / 100 * whole)) — soit \(format(part)) % de \(format(whole))."
        }
        guard let expr = sanitize(raw), looksLikeMath(expr) else { return nil }
        var p = Parser(Array(expr))
        guard let v = p.parseExpression(), p.atEnd else { return nil }
        guard v.isFinite else { return "Cette opération ne donne pas de nombre fini." }
        return "\(format(v))"
    }

    /// « 20 % de 480 », « 7% du 250 ».
    private static func percentOf(_ raw: String) -> (Double, Double)? {
        let pattern = "(-?[0-9]+(?:[.,][0-9]+)?)\\s*%\\s*(?:de|du|des|of)\\s+(-?[0-9]+(?:[.,][0-9]+)?)"
        guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return nil }
        let r = NSRange(raw.startIndex..., in: raw)
        guard let m = re.firstMatch(in: raw, range: r), m.numberOfRanges >= 3,
              let r1 = Range(m.range(at: 1), in: raw),
              let r2 = Range(m.range(at: 2), in: raw),
              let a = number(String(raw[r1])), let b = number(String(raw[r2])) else { return nil }
        return (a, b)
    }

    private static func number(_ s: String) -> Double? {
        Double(s.replacingOccurrences(of: ",", with: "."))
    }

    /// Traduit les mots en symboles, puis ne garde que ce qui compose une
    /// opération. Tout le reste disparaît — un mot inconnu ne doit pas
    /// pouvoir atteindre l'analyseur.
    private static func sanitize(_ raw: String) -> String? {
        var s = raw.lowercased()
            .folding(options: [.diacriticInsensitive], locale: Locale(identifier: "fr_FR"))
        for (word, sym) in [("multiplie par", "*"), ("multiplier par", "*"),
                            ("divise par", "/"), ("diviser par", "/"),
                            ("puissance", "^"), ("modulo", "%"),
                            ("plus", "+"), ("moins", "-"), ("fois", "*")] {
            s = s.replacingOccurrences(of: word, with: sym)
        }
        s = s.replacingOccurrences(of: ",", with: ".")
        let kept = s.filter { "0123456789.+-*/^%() ".contains($0) }
        let compact = kept.replacingOccurrences(of: " ", with: "")
        return compact.isEmpty ? nil : compact
    }

    /// Un chiffre et un opérateur au minimum : sans cette garde, « mes 5
    /// mails » arriverait ici réduit à « 5 » et serait annoncé comme un
    /// résultat de calcul.
    private static func looksLikeMath(_ s: String) -> Bool {
        let hasDigit = s.contains { $0.isNumber }
        let ops = s.filter { "+-*/^%".contains($0) }
        return hasDigit && !ops.isEmpty && s.count >= 3
    }

    private static func format(_ v: Double) -> String {
        if abs(v.rounded() - v) < 1e-9 && abs(v) < 1e15 {
            let f = NumberFormatter()
            f.numberStyle = .decimal
            f.locale = Locale(identifier: "fr_FR")
            f.maximumFractionDigits = 0
            return f.string(from: NSNumber(value: v)) ?? String(Int(v))
        }
        let f = NumberFormatter()
        f.numberStyle = .decimal
        f.locale = Locale(identifier: "fr_FR")
        f.maximumFractionDigits = 6
        return f.string(from: NSNumber(value: v)) ?? String(v)
    }

    private struct Parser {
        let c: [Character]
        var i = 0
        init(_ chars: [Character]) { c = chars }

        var atEnd: Bool { i >= c.count }
        private func peek() -> Character? { i < c.count ? c[i] : nil }

        mutating func parseExpression() -> Double? {
            guard var lhs = parseTerm() else { return nil }
            while let op = peek(), op == "+" || op == "-" {
                i += 1
                guard let rhs = parseTerm() else { return nil }
                lhs = (op == "+") ? lhs + rhs : lhs - rhs
            }
            return lhs
        }

        mutating func parseTerm() -> Double? {
            guard var lhs = parsePower() else { return nil }
            while let op = peek(), op == "*" || op == "/" || op == "%" {
                i += 1
                guard let rhs = parsePower() else { return nil }
                switch op {
                case "*": lhs *= rhs
                case "/":
                    // On ne rend pas d'infini : la division par zéro fait
                    // échouer le calcul, et l'appelant le dira.
                    guard rhs != 0 else { return nil }
                    lhs /= rhs
                default:
                    guard rhs != 0 else { return nil }
                    lhs = lhs.truncatingRemainder(dividingBy: rhs)
                }
            }
            return lhs
        }

        mutating func parsePower() -> Double? {
            guard let base = parseUnary() else { return nil }
            if let op = peek(), op == "^" {
                i += 1
                guard let e = parsePower() else { return nil }
                // Un exposant démesuré bloquerait le calcul : on refuse.
                guard abs(e) <= 64 else { return nil }
                return pow(base, e)
            }
            return base
        }

        mutating func parseUnary() -> Double? {
            if let op = peek(), op == "-" { i += 1; return parseUnary().map { -$0 } }
            if let op = peek(), op == "+" { i += 1; return parseUnary() }
            return parsePrimary()
        }

        mutating func parsePrimary() -> Double? {
            guard let ch = peek() else { return nil }
            if ch == "(" {
                i += 1
                guard let v = parseExpression(), peek() == ")" else { return nil }
                i += 1
                return v
            }
            var digits = ""
            while let d = peek(), d.isNumber || d == "." {
                digits.append(d)
                i += 1
            }
            return digits.isEmpty ? nil : Double(digits)
        }
    }
}

/// Une action proposée sous une bulle (« Météo », « Mes mails »,
/// « Approuver »…) : une pilule nette, lisible, qui s'éclaire en douceur
/// au survol.
///
/// Le survol est une transition, pas un saut : une progression de 0 à 1
/// sur 0,16 s, interpolée entre la teinte de repos (verre discret) et la
/// teinte active (accent). Le dessin relit les couleurs du thème à
/// chaque image : clair, sombre ou changement d'accent suivent sans rien
/// reconstruire.
final class ChatActionPill: NSView {

    static let height: CGFloat = 28
    static let rowGap: CGFloat = 6
    static let colGap: CGFloat = 8
    private static let padX: CGFloat = 12
    private static let iconW: CGFloat = 13
    private static let iconGap: CGFloat = 6
    private static let fontSize: CGFloat = 12

    let title: String
    let icon: String
    var onClick: (() -> Void)?

    /// 0 au repos, 1 survolé.
    private var hover: CGFloat = 0
    private var target: CGFloat = 0
    private var pressed = false
    private var anim: Timer?
    private var tracking: NSTrackingArea?

    init(frame: NSRect, title: String, icon: String) {
        self.title = title
        self.icon = icon
        super.init(frame: frame)
        setAccessibilityRole(.button)
        setAccessibilityLabel(title)
        toolTip = nil
    }
    required init?(coder: NSCoder) { fatalError() }

    /// La largeur exacte : icône, intitulé, marges. Jamais de troncature.
    static func idealWidth(title: String, icon: String) -> CGFloat {
        padX * 2 + (icon.isEmpty ? 0 : iconW + iconGap) + textWidth(title, size: fontSize, weight: .medium)
    }

    /// Les pilules réparties en rangées dans `width` : cadres depuis le
    /// haut du bloc, et le nombre de rangées. Une pilule plus large que la
    /// rangée entière est réduite à cette largeur (le texte se coupe alors
    /// proprement, au lieu de sortir de la bulle).
    static func flow(_ actions: [ChatAction], width: CGFloat) -> (frames: [NSRect], rows: Int) {
        var frames: [NSRect] = []
        var x: CGFloat = 0, row = 0
        for a in actions {
            let w = min(width, idealWidth(title: a.title, icon: a.icon))
            if x > 0 && x + w > width { row += 1; x = 0 }
            frames.append(NSRect(x: x, y: CGFloat(row) * (height + rowGap), width: w, height: height))
            x += w + colGap
        }
        return (frames, actions.isEmpty ? 0 : row + 1)
    }

    // ── Survol ──

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let t = tracking { removeTrackingArea(t) }
        let t = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                               owner: self, userInfo: nil)
        addTrackingArea(t)
        tracking = t
    }

    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }

    override func mouseEntered(with e: NSEvent) { animate(to: 1) }
    override func mouseExited(with e: NSEvent) { pressed = false; animate(to: 0) }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { anim?.invalidate(); anim = nil }
    }

    private func animate(to value: CGFloat) {
        target = value
        guard anim == nil else { return }
        let step: CGFloat = 1.0 / (0.16 * 60)
        let t = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] tm in
            guard let s = self else { tm.invalidate(); return }
            if s.hover < s.target { s.hover = min(s.target, s.hover + step) }
            else { s.hover = max(s.target, s.hover - step) }
            s.needsDisplay = true
            if s.hover == s.target { tm.invalidate(); s.anim = nil }
        }
        RunLoop.main.add(t, forMode: .common)
        anim = t
    }

    // ── Clic ──

    override func mouseDown(with e: NSEvent) { pressed = true; needsDisplay = true }

    override func mouseUp(with e: NSEvent) {
        let inside = bounds.contains(convert(e.locationInWindow, from: nil))
        pressed = false
        needsDisplay = true
        if inside { onClick?() }
    }

    override func accessibilityPerformPress() -> Bool { onClick?(); return true }

    // ── Dessin ──

    override func draw(_ dirty: NSRect) {
        // Une ease-out : le début de la transition est franc, la fin douce.
        let k = 1 - pow(1 - hover, 3)
        let r = bounds.insetBy(dx: 0.5, dy: 0.5)
        let path = NSBezierPath(roundedRect: r, xRadius: r.height / 2, yRadius: r.height / 2)

        let restFill = TH.fill(0.09)
        let hotFill = TH.accent.withAlphaComponent(TH.dark ? 0.30 : 0.22)
        var fill = restFill.blended(withFraction: k, of: hotFill) ?? restFill
        if pressed { fill = fill.withAlphaComponent(min(1, fill.alphaComponent + 0.12)) }
        fill.setFill()
        path.fill()

        let restEdge = TH.fill(0.16)
        let hotEdge = TH.accent.withAlphaComponent(0.65)
        (restEdge.blended(withFraction: k, of: hotEdge) ?? restEdge).setStroke()
        path.lineWidth = 1
        path.stroke()

        let ink = TH.text.withAlphaComponent(0.80 + 0.20 * k)
        var x = Self.padX
        if !icon.isEmpty {
            let tint = TH.text.withAlphaComponent(0.62).blended(withFraction: k, of: TH.accent) ?? ink
            drawSymbol(icon, center: NSPoint(x: x + Self.iconW / 2, y: bounds.midY), size: 11,
                       weight: .semibold, color: tint)
            x += Self.iconW + Self.iconGap
        }
        let font = NSFont.systemFont(ofSize: Self.fontSize, weight: .medium)
        let textH = ceil(font.ascender - font.descender)
        drawString(title, in: NSRect(x: x, y: (bounds.height - textH) / 2 - 0.5,
                                     width: bounds.width - x - Self.padX + 2, height: textH),
                   size: Self.fontSize, weight: .medium, color: ink)
    }
}

/// Bulle de conversation, hauteur calculée sur le contenu réel.
final class ChatBubble: NSView {
    private let msg: ChatMsg
    private var textRect = NSRect.zero
    private var imageRect = NSRect.zero
    private var tapRect = NSRect.zero
    private var spin: CGFloat = 0
    private var timer: Timer?

    private static let iconW: CGFloat = 34
    private static let imageMaxH: CGFloat = 150

    static func font(_ mono: Bool) -> NSFont {
        mono ? NSFont.monospacedSystemFont(ofSize: 11.5, weight: .regular) : NSFont.systemFont(ofSize: 12.5)
    }

    private static func textHeight(_ text: String, width: CGFloat, mono: Bool = false) -> CGFloat {
        let p = NSMutableParagraphStyle()
        p.lineBreakMode = mono ? .byCharWrapping : .byWordWrapping
        let r = (text as NSString).boundingRect(
            with: NSSize(width: width, height: 100_000),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: [.font: font(mono), .paragraphStyle: p])
        return ceil(r.height)
    }

    private static func imageHeight(_ img: NSImage?, width: CGFloat) -> CGFloat {
        guard let i = img, i.size.width > 0 else { return 0 }
        return min(imageMaxH, width * i.size.height / i.size.width)
    }

    static func height(for m: ChatMsg, width: CGFloat) -> CGFloat {
        let inner = width - 32 - (m.tool == nil ? 0 : iconW)
        // +2 : la mesure et le dessin arrondissent chacun de leur côté ; sans
        // cette marge, la dernière ligne pouvait déborder d'un pixel sous la
        // bulle, sur la suivante ou sur la barre de saisie.
        var h = textHeight(m.text, width: inner, mono: m.mono) + 2 + 26
        let ih = imageHeight(m.image, width: inner)
        if ih > 0 { h += ih + 10 }
        if m.tapLabel != nil { h += 20 }
        if !m.actions.isEmpty {
            let rows = ChatActionPill.flow(m.actions, width: inner).rows
            h += CGFloat(rows) * ChatActionPill.height + CGFloat(rows - 1) * ChatActionPill.rowGap + 12
        }
        return h
    }

    init(frame: NSRect, msg: ChatMsg) {
        self.msg = msg
        super.init(frame: frame)
        wantsLayer = true
        // Du bas vers le haut : le geste, la miniature, le texte.
        let x: CGFloat = 16 + (msg.tool == nil ? 0 : ChatBubble.iconW)
        let w = frame.width - 16 - x
        var y: CGFloat = 13
        if !msg.actions.isEmpty {
            // Les pilules vont à la ligne au lieu de sortir de la bulle : quatre
            // suggestions (« Météo », « Mes mails »…) ne tiennent pas toujours
            // sur une seule rangée.
            let layout = ChatActionPill.flow(msg.actions, width: w)
            let rows = CGFloat(layout.rows)
            let blockH = rows * ChatActionPill.height + (rows - 1) * ChatActionPill.rowGap
            for (a, f) in zip(msg.actions, layout.frames) {
                // `frames` part du haut du bloc ; la bulle compte depuis le bas.
                let b = ChatActionPill(frame: NSRect(x: x + f.minX, y: y + blockH - f.maxY,
                                                     width: f.width, height: f.height),
                                       title: a.title, icon: a.icon)
                b.onClick = { a.perform() }
                addSubview(b)
            }
            y += blockH + 12
        }
        if msg.tapLabel != nil {
            tapRect = NSRect(x: x, y: y - 2, width: w, height: 16)
            y += 20
        }
        let ih = ChatBubble.imageHeight(msg.image, width: w)
        if ih > 0, let img = msg.image {
            let iw = min(w, ih * img.size.width / img.size.height)
            imageRect = NSRect(x: x, y: y, width: iw, height: ih)
            y += ih + 10
        }
        textRect = NSRect(x: x, y: y, width: w, height: frame.height - y - 13)
        if msg.tap != nil { toolTip = msg.tapLabel }
        setAccessibilityLabel(msg.text)
    }
    required init?(coder: NSCoder) { fatalError() }

    // La pastille tourne pendant le travail, et seulement à l'écran.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        let busy = msg.tool?.phase == .working || msg.tool?.phase == .waiting
        if window != nil, busy, timer == nil {
            let t = Timer(timeInterval: 1.0 / 30.0, repeats: true) { [weak self] _ in
                self?.spin += 0.2
                self?.needsDisplay = true
            }
            RunLoop.main.add(t, forMode: .common)
            timer = t
        } else if window == nil {
            timer?.invalidate()
            timer = nil
        }
    }

    override func resetCursorRects() {
        if msg.tap != nil { addCursorRect(bounds, cursor: .pointingHand) }
    }
    override func mouseUp(with e: NSEvent) {
        guard let tap = msg.tap, bounds.contains(convert(e.locationInWindow, from: nil)) else { return }
        tap()
    }

    override func draw(_ dirty: NSRect) {
        let r = bounds
        let path = NSBezierPath(roundedRect: r, xRadius: 14, yRadius: 14)
        if msg.fromBud {
            TH.fill(0.07).setFill()
            path.fill()
            let edge: NSColor
            switch msg.tool?.phase {
            case .some(.failed): edge = dangerColor.withAlphaComponent(0.45)
            case .some(.waiting): edge = (msg.tool?.tint ?? TH.accent).withAlphaComponent(0.45)
            default: edge = TH.fill(0.07)
            }
            edge.setStroke()
            path.lineWidth = 1
            path.stroke()
        } else {
            TH.accent.withAlphaComponent(0.22).setFill()
            path.fill()
            TH.accent.withAlphaComponent(0.35).setStroke()
            path.lineWidth = 1
            path.stroke()
        }

        if let t = msg.tool {
            let c = NSPoint(x: 16 + 11, y: r.maxY - 13 - 10)
            let disc = NSRect(x: c.x - 11, y: c.y - 11, width: 22, height: 22)
            switch t.phase {
            case .working, .waiting:
                t.tint.withAlphaComponent(0.25).setFill()
                NSBezierPath(ovalIn: disc).fill()
                let a = NSBezierPath()
                let start = t.phase == .working ? spin * 57.3 : 90
                a.appendArc(withCenter: c, radius: 8, startAngle: start, endAngle: start + (t.phase == .working ? 260 : 360))
                a.lineWidth = 2
                a.lineCapStyle = .round
                t.tint.setStroke()
                a.stroke()
                if t.phase == .waiting {
                    drawSymbol("hand.raised.fill", center: c, size: 8, weight: .bold, color: t.tint)
                }
            case .ok:
                t.tint.setFill()
                NSBezierPath(ovalIn: disc).fill()
                drawSymbol("checkmark", center: c, size: 9, weight: .bold, color: .white)
            case .failed:
                dangerColor.setFill()
                NSBezierPath(ovalIn: disc).fill()
                drawSymbol("exclamationmark", center: c, size: 9, weight: .bold, color: .white)
            }
        }

        let p = NSMutableParagraphStyle()
        p.lineBreakMode = msg.mono ? .byCharWrapping : .byWordWrapping
        // Le texte ne sort jamais de sa zone, même si une police de
        // substitution (émoji, symbole) mesure un peu plus que prévu.
        NSGraphicsContext.current?.saveGraphicsState()
        NSBezierPath(rect: textRect.insetBy(dx: -2, dy: -1)).addClip()
        (msg.text as NSString).draw(
            with: textRect, options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: [.font: ChatBubble.font(msg.mono),
                         .foregroundColor: TH.text.withAlphaComponent(msg.fromBud ? 0.92 : 1),
                         .paragraphStyle: p])
        NSGraphicsContext.current?.restoreGraphicsState()

        if let img = msg.image, imageRect.width > 0 {
            NSGraphicsContext.current?.saveGraphicsState()
            let clip = NSBezierPath(roundedRect: imageRect, xRadius: 9, yRadius: 9)
            clip.addClip()
            img.draw(in: imageRect, from: .zero, operation: .sourceOver, fraction: 1)
            NSGraphicsContext.current?.restoreGraphicsState()
            TH.fill(0.18).setStroke()
            clip.lineWidth = 0.8
            clip.stroke()
        }
        if let label = msg.tapLabel {
            drawString(label + "  ›", in: tapRect, size: 11.5, weight: .semibold, color: TH.accent)
        }
    }
}

// ═══════════════════════════════════════════════════════════
//  Le fil de conversation, unique
//
//  Le chat du tableau de bord et celui de la pilule flottante
//  montrent la même conversation : les messages vivent ici,
//  chaque vue s'y abonne et se redessine quand elle est
//  visible (sinon au moment où elle le redevient).
// ═══════════════════════════════════════════════════════════

final class ChatStore {
    static let shared = ChatStore()
    private(set) var messages: [ChatMsg] = []

    func append(_ m: ChatMsg) {
        messages.append(m)
        if messages.count > 60 { messages.removeFirst(messages.count - 60) }
        NotificationCenter.default.post(name: .budChatChanged, object: nil)
    }

    func update(_ id: UUID, _ change: (inout ChatMsg) -> Void) {
        guard let i = messages.firstIndex(where: { $0.id == id }) else { return }
        change(&messages[i])
        NotificationCenter.default.post(name: .budChatChanged, object: nil)
    }
}

extension Notification.Name {
    static let budChatChanged = Notification.Name("fr.lahbib.bud.chatChanged")
}

final class ChatPanelView: NSView, NSTextFieldDelegate {
    private let scroll = NSScrollView(frame: .zero)
    private let listHost = NSView(frame: .zero)
    private var input: NSTextField!
    private var bubbles: [NSView] = []
    private var messages: [ChatMsg] { ChatStore.shared.messages }
    /// Variante de la pilule flottante : pas de champ ni de micro propres
    /// (ce sont ceux de la pilule), la conversation occupe la hauteur.
    private let compact: Bool
    /// Des messages sont arrivés pendant que la vue était cachée.
    private var stale = false
    private var chips: [GlassButton] = []
    private var mic: MicButton!
    private var pill: ToolPillView!
    private var toolMenu: ToolMenuView?
    private var menuMonitor: Any?
    private var confirmBar: ToolConfirmBar?
    /// Le mode Terminal : chaque ligne envoyée est une commande.
    private(set) var terminalMode = false
    private var terminalChip: GlassButton!
    /// La pilule de la voix : texte seul, voix quand je parle, voix toujours.
    private var voiceChip: GlassButton!
    /// Jusqu'à quand les réponses de BUD sont lues à voix haute : la durée
    /// d'un tour de parole, réponses tardives comprises (relevé météo,
    /// sous-agent). Nil : le tour en cours est en texte seul.
    private var speakUntil: Date?

    var actions = ChatActions()
    var onStatus: ((String) -> Void)?
    /// BUD vient de répondre. `understood` est faux quand la réponse est
    /// l'aveu d'incompréhension : c'est ce qui permet au compagnon de
    /// prendre l'air perplexe plutôt que de sourire en disant non.
    var onSpoke: ((_ understood: Bool) -> Void)?
    /// « Réglages de la voix… » dans la pastille haut-parleur.
    var onOpenVoiceSettings: (() -> Void)?
    /// L'humeur que la conversation donne à BUD, et sa durée.
    var onMood: ((BudMood, TimeInterval) -> Void)?
    /// Une ligne part du champ (la pilule s'ouvre alors sur la réponse).
    var onSend: (() -> Void)?
    /// Le texte du champ change (la pilule annonce ce que fera Entrée).
    var onInputChange: ((String) -> Void)?

    override init(frame: NSRect) {
        compact = false
        super.init(frame: frame)
        build()
        observeStore()
        guard ChatStore.shared.messages.isEmpty else { rebuild(); return }
        let g = timeGreeting()
        let who = BudPersona.shared.profile.name
        var hello = ChatMsg(fromBud: true,
                            text: "\(g.0)\(who.isEmpty ? "" : " " + who) ! Demandez-moi de l'espace disque, un focus, "
                                + "un nettoyage… ou choisissez :",
                            date: Date())
        hello.actions = IntentRouter.fallbackActions.map { pair in
            ChatAction(title: pair.0, icon: pair.1) { [weak self] in self?.send(pair.0) }
        }
        append(hello)
    }

    /// Le chat de la pilule flottante : son champ et son micro sont ceux de
    /// la barre de la pilule ; la conversation est la même que celle du
    /// tableau de bord.
    init(frame: NSRect, compactInput: NSTextField, mic: MicButton) {
        compact = true
        super.init(frame: frame)
        input = compactInput
        self.mic = mic
        build()
        observeStore()
        rebuild()
    }
    required init?(coder: NSCoder) { fatalError() }

    private func observeStore() {
        NotificationCenter.default.addObserver(forName: .budChatChanged, object: nil, queue: .main) { [weak self] _ in
            guard let s = self else { return }
            if s.window != nil && !s.isHiddenOrHasHiddenAncestor { s.rebuild() } else { s.stale = true }
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil && stale { stale = false; rebuild() }
    }
    override func viewDidUnhide() {
        super.viewDidUnhide()
        if stale { stale = false; rebuild() }
    }

    /// Reprend la dictée pour cette vue (la pilule et le tableau de bord se
    /// partagent un seul micro).
    func claimVoice() { wireVoice() }

    /// Le haut du dock (champ + pilules) plus la marge qui le sépare de la
    /// conversation.
    private static let dockTop: CGFloat = 94 + 14
    /// Dans la pilule : seule la rangée des pilules (6–38) est en dessous.
    private static let compactDockTop: CGFloat = 38 + 10
    /// La hauteur du fondu au bas de la conversation, et la marge laissée
    /// sous la dernière bulle pour qu'elle reste entièrement nette.
    private static let fadeHeight: CGFloat = 10

    private func build() {
        let W = bounds.width, H = bounds.height

        // La conversation s'arrête au-dessus du dock (champ de saisie à
        // 6–50, rangée des pilules à 62–94) avec 14 pt de marge, et elle est
        // découpée nettement à son cadre : aucune bulle ne peut plus passer
        // sous les pilules ou sur le champ.
        let dock = compact ? Self.compactDockTop : Self.dockTop
        let rowY: CGFloat = compact ? 6 : 62
        scroll.frame = compact ? NSRect(x: 8, y: dock, width: W - 16, height: H - dock - 4)
                               : NSRect(x: 0, y: dock, width: W, height: H - 92 - dock - 4)
        scroll.automaticallyAdjustsContentInsets = false
        scroll.contentInsets = NSEdgeInsetsZero
        scroll.wantsLayer = true
        scroll.layer?.masksToBounds = true
        scroll.contentView.wantsLayer = true
        scroll.contentView.layer?.masksToBounds = true
        scroll.hasVerticalScroller = true
        scroll.scrollerStyle = .overlay
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.autohidesScrollers = true
        scroll.documentView = listHost
        addSubview(scroll)
        // Un fondu sur les derniers points du bas : ce qui défile sous le
        // bord s'efface au lieu d'être tranché net contre les pilules.
        let fade = CAGradientLayer()
        fade.frame = CGRect(origin: .zero, size: scroll.frame.size)
        let edge = Self.fadeHeight / max(1, scroll.frame.height)
        fade.colors = [NSColor.clear.cgColor, NSColor.black.cgColor, NSColor.black.cgColor]
        fade.locations = [0, NSNumber(value: Double(edge)), 1]
        fade.startPoint = CGPoint(x: 0.5, y: 0)
        fade.endPoint = CGPoint(x: 0.5, y: 1)
        scroll.layer?.mask = fade

        // La pilule Outils ouvre la rangée ; les suggestions suivent.
        let pw = ToolPillView.idealWidth()
        let x0: CGFloat = compact ? 8 : 0
        pill = ToolPillView(frame: NSRect(x: x0, y: rowY, width: pw, height: 32))
        pill.onClick = { [weak self] in self?.toggleToolMenu() }
        addSubview(pill)
        // Le dépôt de fichiers passe par la zone unique de BUD (DropHost).

        // Le terminal, toujours à portée : il ouvre le mode Terminal.
        terminalChip = GlassButton(frame: NSRect(x: x0 + pw + 8, y: rowY, width: 110, height: 32),
                                   title: "Terminal", icon: "terminal", compact: true)
        terminalChip.frame.size.width = terminalChip.idealWidth()
        terminalChip.toolTip = "Ouvrir le terminal de BUD : lecture seule exécutée, le reste sur votre validation"
        terminalChip.onClick = { [weak self] _ in
            guard let s = self else { return }
            if s.terminalMode { s.closeTerminalMode() } else { s.openTerminalMode() }
        }
        addSubview(terminalChip)

        // Les actions rapides, regroupées dans une seule pilule : une rangée
        // de suggestions finissait coupée au bord (« Q… »). Le menu, lui,
        // tient toujours, et peut grandir sans rien pousser.
        let quick = GlassButton(frame: NSRect(x: terminalChip.frame.maxX + 8, y: rowY, width: 150, height: 32),
                                title: "Actions rapides", icon: "bolt.fill", compact: true)
        quick.frame.size.width = min(quick.idealWidth(), W - quick.frame.minX)
        quick.toolTip = "Les demandes les plus courantes, en un clic"
        quick.onClick = { [weak self] b in self?.showQuickActions(from: b) }
        addSubview(quick)
        chips.append(quick)

        // La voix, à droite de la rangée : une pastille-icône qui dit l'état
        // (muet, auto, toujours) et ouvre ses réglages. Une icône seule
        // plutôt qu'un libellé : la rangée ne doit plus jamais déborder.
        voiceChip = GlassButton(frame: NSRect(x: W - 34 - x0, y: rowY, width: 34, height: 32),
                                title: "", icon: VoiceSynthesizerManager.shared.mode.icon, compact: true)
        voiceChip.onClick = { [weak self] b in self?.showVoiceMenu(from: b) }
        addSubview(voiceChip)
        chips.append(voiceChip)
        if quick.frame.maxX > voiceChip.frame.minX - 8 {
            quick.frame.size.width = max(32, voiceChip.frame.minX - 8 - quick.frame.minX)
        }
        refreshVoiceChip()
        NotificationCenter.default.addObserver(forName: .budVoiceSettingsChanged, object: nil, queue: .main) { [weak self] _ in
            self?.refreshVoiceChip()
        }

        if compact {
            // Le champ et le micro appartiennent à la barre de la pilule.
            input.delegate = self
            input.target = self
            input.action = #selector(sendFromField)
            mic.onClick = { [weak self] in self?.toggleDictation() }
            return
        }

        input = NSTextField(frame: NSRect(x: 0, y: 6, width: W - 158, height: 44))
        input.placeholderString = "Écrivez à BUD, ou dictez…"
        input.font = NSFont.systemFont(ofSize: 13)
        input.bezelStyle = .roundedBezel
        input.focusRingType = .none
        input.delegate = self
        input.target = self
        input.action = #selector(sendFromField)
        addSubview(input)

        mic = MicButton(frame: NSRect(x: W - 148, y: 6, width: 44, height: 44))
        mic.onClick = { [weak self] in self?.toggleDictation() }
        addSubview(mic)

        let sendBtn = GlassButton(frame: NSRect(x: W - 96, y: 6, width: 96, height: 44),
                                  title: "Envoyer", icon: "paperplane.fill", prominent: true)
        sendBtn.onClick = { [weak self] _ in self?.sendFromField() }
        addSubview(sendBtn)

        wireVoice()
    }

    // ═══════════ Dictée ═══════════

    private func wireVoice() {
        let v = BudVoice.shared
        // Le texte reconnu s'écrit dans le champ au fil des mots : on voit
        // ce que BUD a compris avant que ce soit envoyé, et on peut
        // corriger au clavier plutôt que de tout redire.
        v.onPartial = { [weak self] t in self?.input.stringValue = t }
        v.onFinal = { [weak self] t in
            guard let s = self else { return }
            s.input.stringValue = ""
            s.send(t, byVoice: true)
        }
        v.onTrouble = { [weak self] why in
            guard let s = self else { return }
            // Une bulle, jamais une alerte : l'écoute se ferme, le chat reste
            // utilisable au clavier, et le micro barré dit pourquoi.
            var m = ChatMsg(fromBud: true, text: why, date: Date())
            m.tool = ToolBubble(icon: "mic.slash.fill", tint: warnColor, phase: .failed)
            s.append(m)
            s.mic.unavailable = v.unavailableReason()
            VoiceLoop.shared.settle()
        }
        v.onState = { [weak self] in
            guard let s = self else { return }
            s.mic.listening = v.listening
            s.mic.unavailable = v.listening ? nil : v.unavailableReason()
            if v.listening { VoiceLoop.shared.set(.listening) }
            else if VoiceLoop.shared.phase == .listening { VoiceLoop.shared.set(.idle) }
            s.onStatus?(v.listening ? "BUD écoute…" : "")
        }
        mic.unavailable = v.unavailableReason()
    }

    private func toggleDictation() {
        // Reprendre la parole coupe BUD : on n'attend pas qu'il ait fini sa
        // phrase pour lui répondre, et le micro n'entend pas le haut-parleur.
        if VoiceSynthesizerManager.shared.speaking { VoiceSynthesizerManager.shared.stop() }
        if !BudVoice.shared.listening { window?.makeFirstResponder(input) }
        BudVoice.shared.toggle()
    }

    // ═══════════ La voix de BUD ═══════════

    /// L'icône et l'infobulle suivent le mode ; « toujours » s'allume.
    func refreshVoiceChip() {
        guard let c = voiceChip else { return }
        let m = VoiceSynthesizerManager.shared.mode
        c.iconName = m.icon
        c.selected = m == .always
        c.toolTip = "Réponses vocales : \(m.title.lowercased()) · voix \(VoiceSynthesizerManager.shared.voiceLabel)"
    }

    private func showVoiceMenu(from b: NSView) {
        let sp = VoiceSynthesizerManager.shared
        let menu = NSMenu()
        func item(_ title: String, _ icon: String?, on: Bool = false, _ act: @escaping () -> Void) {
            let t = MenuTarget(act)
            let i = NSMenuItem(title: title, action: #selector(MenuTarget.fire(_:)), keyEquivalent: "")
            i.target = t
            i.representedObject = t
            if let ic = icon { i.image = NSImage(systemSymbolName: ic, accessibilityDescription: nil) }
            i.state = on ? .on : .off
            menu.addItem(i)
        }
        for m in VoiceReplyMode.allCases {
            item(m.title, m.icon, on: sp.mode == m) { sp.mode = m }
        }
        menu.addItem(.separator())
        item("Parler plus lentement", "tortoise.fill") { sp.nudgeRate(-1) }
        item("Parler plus vite", "hare.fill") { sp.nudgeRate(1) }
        item("Écouter un exemple", "play.circle.fill") { sp.preview() }
        item("Réglages de la voix…", "slider.horizontal.3") { [weak self] in self?.onOpenVoiceSettings?() }
        menu.addItem(.separator())
        let info = NSMenuItem(title: "Voix : \(sp.voiceLabel)", action: nil, keyEquivalent: "")
        info.isEnabled = false
        menu.addItem(info)
        if sp.voiceIsBasic {
            let tip = NSMenuItem(title: "Voix plus naturelle : Réglages Système → Accessibilité → Contenu énoncé",
                                 action: nil, keyEquivalent: "")
            tip.isEnabled = false
            menu.addItem(tip)
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: b.bounds.height + 4), in: b)
    }

    /// Une réponse de BUD : écrite dans le fil, et lue si le tour est vocal.
    /// `queued` : la suite d'une réponse déjà en cours de lecture.
    private func budSays(_ text: String, lost: Bool = false, queued: Bool = false) {
        var m = ChatMsg(fromBud: true, text: text, date: Date())
        // BUD vient de proposer quelque chose : on peut répondre d'un clic.
        if !queued && Conversation.shared.offerJustMade && Conversation.shared.hasOffer {
            m.actions = [
                ChatAction(title: "Oui", icon: "checkmark") { [weak self] in self?.send("oui") },
                ChatAction(title: "Non", icon: "xmark") { [weak self] in self?.send("non") }
            ]
        }
        if lost {
            // Le repli propose des actions utiles, en boutons.
            m.actions = IntentRouter.fallbackActions.map { pair in
                ChatAction(title: pair.0, icon: pair.1) { [weak self] in self?.send(pair.0) }
            }
        }
        append(m)
        if let until = speakUntil, until > Date(), VoiceSynthesizerManager.shared.mode != .off {
            VoiceLoop.shared.confusedTone = lost
            VoiceSynthesizerManager.shared.speak(text, interrupt: !queued)
        } else {
            VoiceLoop.shared.settle()
        }
    }

    /// Un message que BUD prend l'initiative de dire (automatisation) :
    /// écrit dans le fil, et lu à voix haute si la voix n'est pas coupée.
    func announce(_ text: String) {
        append(ChatMsg(fromBud: true, text: text, date: Date()))
        if VoiceSynthesizerManager.shared.mode != .off {
            VoiceSynthesizerManager.shared.speak(text, force: true)
        }
    }

    // ═══════════ Fichiers ═══════════

    /// Cherche des fichiers par nom ou extension, et les montre dans une
    /// bulle : la liste, « Ouvrir » pour les premiers, « Montrer dans le
    /// Finder » pour tous. Rien ne s'ouvre sans un clic.
    private func searchFiles(_ q: FileQuery, byVoice: Bool) {
        guard !q.label.isEmpty else {
            budSays("Quel fichier ? Donnez un nom, une extension ou un type : « cherche le fichier devis », "
                    + "« trouve les .pdf de cette semaine », « mes photos d'hier ».")
            return
        }
        var m = ChatMsg(fromBud: true, text: "Je cherche \(q.label)…", date: Date())
        m.tool = ToolBubble(icon: "doc.text.magnifyingglass", tint: TH.accent, phase: .working)
        let id = m.id
        append(m)
        if byVoice { VoiceLoop.shared.set(.thinking) }
        onStatus?("Recherche de fichiers…")
        let started = Date()
        FileSearch.run(q) { [weak self] urls, note in
            guard let s = self else { return }
            let where_ = q.scopeLabel.isEmpty ? "" : " dans \(q.scopeLabel)"
            let ms = Int(Date().timeIntervalSince(started) * 1000)
            guard !urls.isEmpty else {
                s.update(id) {
                    $0.text = "Aucun fichier \(q.label)\(where_).\nEssayez un mot plus court, sans l'extension, ou « partout »."
                    $0.tool?.phase = .failed
                }
                s.onStatus?("Aucun fichier trouvé")
                s.onMood?(.confused, 2.5)
                s.speakIfVoiceTurn("Je n'ai trouvé aucun fichier \(q.label).")
                return
            }
            let shown = Array(urls.prefix(8))
            let n = urls.count
            var text = "\(n >= 40 ? "Plus de 40" : String(n)) fichier\(n > 1 ? "s" : "") \(q.label)\(where_) — "
                + "les plus récents d'abord :\n" + shown.map { FileSearch.describe($0) }.joined(separator: "\n")
            if n > shown.count { text += "\n… et \(n - shown.count) autre\(n - shown.count > 1 ? "s" : "")" }
            text += "\n— \(ms) ms" + (note.map { " · " + $0 } ?? "")
            var acts: [ChatAction] = shown.prefix(3).map { u in
                let name = u.deletingPathExtension().lastPathComponent
                let short = name.count > 18 ? String(name.prefix(17)) + "…" : name
                return ChatAction(title: "Ouvrir « \(short) »", icon: "arrow.up.forward.app") { NSWorkspace.shared.open(u) }
            }
            let first = shown[0]
            acts.insert(ChatAction(title: "Analyser « \(String(first.deletingPathExtension().lastPathComponent.prefix(14))) »",
                                   icon: "doc.text.magnifyingglass") { [weak s] in s?.analyzeFile(first) }, at: 1)
            let all = Array(urls.prefix(20))
            acts.append(ChatAction(title: "Montrer dans le Finder", icon: "folder") {
                NSWorkspace.shared.activateFileViewerSelecting(all)
            })
            s.update(id) {
                $0.text = text
                $0.tool?.phase = .ok
                $0.actions = acts
            }
            s.onStatus?("\(n) fichier\(n > 1 ? "s" : "") trouvé\(n > 1 ? "s" : "")")
            s.onMood?(.happy, 1.5)
            s.speakIfVoiceTurn("J'ai trouvé \(n >= 40 ? "plus de quarante" : String(n)) fichier\(n > 1 ? "s" : ""). "
                               + "Le plus récent : \(shown[0].deletingPathExtension().lastPathComponent).")
        }
    }

    // ── Analyse de document : d'où il vient, à quoi il sert ──

    /// « analyse le fichier devis », « d'où vient facture.pdf »,
    /// « à quoi sert ce document X » → le nom cherché.
    static func analyzeTarget(_ raw: String) -> String? {
        let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let n = BudToolManager.normalize(t)
        let heads = ["analyse le fichier ", "analyse le document ", "analyser le fichier ", "analyser le document ",
                     "analyse le ", "analyse la ", "analyse ", "analyser ",
                     "d ou vient le fichier ", "d ou vient le document ", "d ou vient ", "d ou provient le fichier ",
                     "d ou provient le document ", "d ou provient ", "provenance du fichier ", "provenance de ",
                     "a quoi sert le fichier ", "a quoi sert le document ", "a quoi sert ", "a quoi servent ",
                     "c est quoi le fichier ", "c est quoi le document "]
        guard let h = heads.first(where: { n.hasPrefix($0) }) else { return nil }
        // Le nom tel qu'écrit (avec son extension) : on retire autant de mots que la tête.
        let words = t.split(whereSeparator: { $0 == " " || $0 == "'" || $0 == "’" })
        let drop = h.split(separator: " ").count
        var rest = words.dropFirst(drop).joined(separator: " ")
        for w in ["ce fichier ", "ce document ", "le fichier ", "le document ", "fichier ", "document "]
            where rest.lowercased().hasPrefix(w) { rest = String(rest.dropFirst(w.count)) }
        rest = rest.trimmingCharacters(in: CharacterSet(charactersIn: " «»\"'?!.:"))
        // « analyse mes dépenses » n'est pas un fichier : il faut un nom de fichier plausible.
        guard !rest.isEmpty else { return "" }
        // « à quoi sert BUD ? », « analyse mon stockage » : pas un fichier.
        let named = h.contains("fichier") || h.contains("document")
            || n.contains(" ce fichier ") || n.contains(" ce document ")
        let fileLike = rest.range(of: "\\.[A-Za-z0-9]{1,5}$", options: .regularExpression) != nil || rest.contains("/")
        if !named && !fileLike { return nil }
        return rest
    }

    private func analyzeRequest(_ target: String, byVoice: Bool) {
        guard !target.isEmpty else {
            budSays("Quel fichier ? « analyse le fichier devis », « d'où vient facture.pdf », "
                    + "ou déposez-le sur l'encoche et choisissez « Analyser ».")
            return
        }
        // Un chemin donné tel quel.
        let expanded = (target as NSString).expandingTildeInPath
        if expanded.hasPrefix("/"), FileManager.default.fileExists(atPath: expanded) {
            analyzeFile(URL(fileURLWithPath: expanded), byVoice: byVoice)
            return
        }
        guard let q = FileSearch.parse("cherche le fichier " + target) else {
            budSays("Je ne trouve pas de nom de fichier dans « \(target) ».")
            return
        }
        var m = ChatMsg(fromBud: true, text: "Je cherche « \(target) » pour l'analyser…", date: Date())
        m.tool = ToolBubble(icon: "doc.text.magnifyingglass", tint: TH.accent, phase: .working)
        let id = m.id
        append(m)
        if byVoice { VoiceLoop.shared.set(.thinking) }
        FileSearch.run(q, limit: 6) { [weak self] urls, _ in
            guard let s = self else { return }
            guard let u = urls.first else {
                s.update(id) {
                    $0.text = "Aucun fichier « \(target) » trouvé. Essayez un mot du nom, ou déposez le fichier sur l'encoche → « Analyser »."
                    $0.tool?.phase = .failed
                }
                s.onMood?(.confused, 2.5)
                s.speakIfVoiceTurn("Je n'ai pas trouvé ce fichier.")
                return
            }
            s.update(id) {
                $0.text = urls.count > 1
                    ? "\(urls.count) fichiers correspondent ; j'analyse le plus récent : \(u.lastPathComponent)."
                    : "Trouvé : \(u.lastPathComponent)."
                $0.tool?.phase = .ok
                $0.actions = urls.dropFirst().prefix(3).map { o in
                    ChatAction(title: "Analyser « \(String(o.deletingPathExtension().lastPathComponent.prefix(14))) »",
                               icon: "doc.text.magnifyingglass") { [weak s] in s?.analyzeFile(o) }
                }
            }
            s.analyzeFile(u, byVoice: byVoice)
        }
    }

    /// Analyse un fichier et montre le rapport : à quoi il sert, d'où il
    /// vient, les points d'attention. Tout est lu sur le Mac ; le texte
    /// ne part vers l'IA que sur un clic « Résumer avec l'IA ».
    func analyzeFile(_ url: URL, byVoice: Bool = false) {
        var m = ChatMsg(fromBud: true, text: "J'analyse \(url.lastPathComponent)…", date: Date())
        m.tool = ToolBubble(icon: "doc.text.magnifyingglass", tint: NSColor(calibratedRed: 1.0, green: 0.78, blue: 0.30, alpha: 1),
                            phase: .working)
        let id = m.id
        append(m)
        if byVoice { VoiceLoop.shared.set(.thinking) }
        onMood?(.thinking, 20)
        onStatus?("Analyse de \(url.lastPathComponent)…")
        guard FileManager.default.fileExists(atPath: url.path) else {
            update(id) { $0.text = "Le fichier n'existe plus : \(url.path)"; $0.tool?.phase = .failed }
            return
        }
        DocAnalyzer.analyze(url) { [weak self] r in
            guard let s = self else { return }
            var acts = [
                ChatAction(title: "Ouvrir", icon: "arrow.up.forward.app") { NSWorkspace.shared.open(url) },
                ChatAction(title: "Montrer dans le Finder", icon: "folder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
            ]
            if BudAI.shared.ready && !r.text.isEmpty {
                let excerpt = String(r.text.prefix(6000))
                acts.append(ChatAction(title: "Résumer avec l'IA ✦", icon: "sparkles") { [weak s] in
                    s?.askAI("Voici le texte d'un document nommé « \(url.lastPathComponent) ». "
                             + "En français et en 5 lignes maximum : de quoi s'agit-il, qui l'a émis, à quoi il sert, "
                             + "et ce que je dois en faire. Ne recopie aucun numéro de compte ni d'identité.\n\n" + excerpt,
                             byVoice: false, explicit: true)
                })
            }
            s.update(id) {
                $0.text = r.summary
                $0.tool?.phase = .ok
                $0.actions = acts
            }
            s.onStatus?("\(url.lastPathComponent) : \(r.purpose)")
            s.onMood?(r.flags.isEmpty ? .happy : .confused, 2)
            let from = r.origin.first.map { " " + $0 + "." } ?? ""
            s.speakIfVoiceTurn("C'est \(r.purpose.lowercased()).\(from)")
        }
    }

    /// Lit une phrase si le tour est vocal (ou si la voix est sur « toujours »).
    private func speakIfVoiceTurn(_ text: String) {
        if let until = speakUntil, until > Date(), VoiceSynthesizerManager.shared.mode != .off {
            VoiceLoop.shared.confusedTone = false
            VoiceSynthesizerManager.shared.speak(text)
        } else {
            VoiceLoop.shared.settle()
        }
    }

    // ═══════════ L'IA en renfort ═══════════

    /// « demande à l'IA : … », « /ia … », « ? … » → la question ; sinon nil.
    static func aiQuestion(_ text: String) -> String? {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        for p in ["/ia ", "/ai ", "? "] where t.lowercased().hasPrefix(p) {
            let q = String(t.dropFirst(p.count)).trimmingCharacters(in: .whitespaces)
            return q.isEmpty ? nil : q
        }
        let markers = ["demande à l'ia", "demande a l'ia", "demande à l’ia", "demande a l’ia", "demande à claude",
                       "demande a claude", "question pour l'ia", "question pour l’ia"]
        for m in markers {
            if let r = t.range(of: m, options: [.caseInsensitive, .diacriticInsensitive, .anchored]) {
                let q = String(t[r.upperBound...]).trimmingCharacters(in: CharacterSet(charactersIn: " :,-–«»\""))
                return q.isEmpty ? nil : q
            }
        }
        return nil
    }

    /// Pose la question au service d'IA, dans une bulle marquée ✦ qui se
    /// remplit à l'arrivée de la réponse — ou affiche la vraie raison de
    /// l'échec. La réponse est lue à voix haute comme les autres.
    private func askAI(_ question: String, byVoice: Bool, explicit: Bool) {
        let ai = BudAI.shared
        guard ai.settings.enabled else {
            budSays("L'IA en renfort est désactivée. Réglages → IA pour l'activer (Claude, ou un modèle local comme Ollama).")
            return
        }
        if let why = ai.missing {
            budSays(explicit ? AIError.config(why).message
                             : BudBrain.lostReply + " (L'IA en renfort n'est pas prête : \(why). Réglages → IA.)",
                    lost: !explicit)
            return
        }
        var m = ChatMsg(fromBud: true, text: "Je réfléchis…", date: Date())
        m.tool = ToolBubble(icon: "sparkles", tint: TH.accent, phase: .working)
        let id = m.id
        append(m)
        if byVoice { VoiceLoop.shared.set(.thinking) }
        onMood?(.thinking, 30)
        onStatus?("Question transmise à l'IA…")
        ai.ask(question) { [weak self] r in
            guard let s = self else { return }
            switch r {
            case .success(let text):
                s.update(id) { $0.text = text; $0.tool?.phase = .ok }
                s.onStatus?("Réponse de l'IA")
                if let until = s.speakUntil, until > Date(), VoiceSynthesizerManager.shared.mode != .off {
                    VoiceLoop.shared.confusedTone = false
                    VoiceLoop.shared.socialMood = nil
                    VoiceSynthesizerManager.shared.speak(text)
                } else {
                    VoiceLoop.shared.settle()
                    s.onMood?(.happy, 1.5)
                }
            case .failure(let e):
                s.update(id) { $0.text = e.message; $0.tool?.phase = .failed }
                VoiceLoop.shared.settle()
                s.onMood?(.confused, 2.5)
                s.onStatus?("✕ IA indisponible")
            }
        }
    }

    /// Les mots qui font taire BUD pendant qu'il parle, sans autre effet.
    private static let hush: Set<String> = ["stop", "chut", "silence", "tais toi", "arrete", "ca suffit",
                                            "stop bud", "merci c est bon", "c est bon"]

    /// Ouvre la dictée de l'extérieur — raccourci clavier, menu.
    func startDictation() {
        if !BudVoice.shared.listening { toggleDictation() }
    }

    func focusInput() { window?.makeFirstResponder(input) }

    /// Pré-remplit le champ (« Je m'appelle ») et y place le curseur, en fin.
    func prefill(_ text: String) {
        input.stringValue = text
        window?.makeFirstResponder(input)
        input.currentEditor()?.selectedRange = NSRange(location: (text as NSString).length, length: 0)
    }

    @objc private func sendFromField() {
        let t = input.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        input.stringValue = ""
        onSend?()
        onInputChange?("")
        if terminalMode {
            if ["exit", "quit", "logout", "fermer"].contains(t.lowercased()) { closeTerminalMode(); return }
            // En mode Terminal, la ligne est une commande, « $ » ou non.
            send(Self.terminalCommand(t) != nil ? t : "$ " + t)
            return
        }
        send(t)
    }

    // ═══════════ Actions rapides ═══════════

    /// Le menu des actions rapides : chacune envoie sa phrase, comme si on
    /// l'avait tapée — même chemin, mêmes confirmations.
    private func showQuickActions(from b: NSView) {
        let menu = NSMenu()
        for (title, icon) in BudBrain.quickActions {
            if title.isEmpty { menu.addItem(.separator()); continue }
            let t = MenuTarget { [weak self] in self?.send(title) }
            let i = NSMenuItem(title: title, action: #selector(MenuTarget.fire(_:)), keyEquivalent: "")
            i.target = t
            i.representedObject = t
            i.image = NSImage(systemSymbolName: icon, accessibilityDescription: nil)
            menu.addItem(i)
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: b.bounds.height + 4), in: b)
    }

    // ═══════════ Mode Terminal ═══════════

    func openTerminalMode() {
        guard !terminalMode else { focusInput(); return }
        terminalMode = true
        terminalChip.selected = true
        terminalChip.title = "Quitter le terminal"
        terminalChip.iconName = "xmark"
        terminalChip.frame.size.width = terminalChip.idealWidth()
        // Les suggestions laissent la place : elles ne sont pas des commandes.
        chips.forEach { $0.isHidden = true }
        input.font = NSFont.monospacedSystemFont(ofSize: 12.5, weight: .regular)
        input.placeholderString = "\(TerminalManager.shared.cwdShort) $ commande   ·   « exit » ou Échap pour quitter"
        var m = ChatMsg(fromBud: true,
                        text: "Terminal ouvert — dossier \(TerminalManager.shared.cwdShort).\n"
                            + "Tapez une commande (sans « $ ») : la lecture seule s'exécute tout de suite ; ce qui modifie votre Mac "
                            + "passe par une carte Approuver / Rejeter ; « sudo » demande votre mot de passe à macOS ; "
                            + "les destructions massives sont refusées.\n« exit » ou Échap pour revenir au chat.",
                        date: Date())
        m.tool = ToolBubble(icon: "terminal.fill", tint: TH.accent, phase: .ok)
        append(m)
        onStatus?("Terminal ouvert")
        focusInput()
    }

    /// L'invite suit le dossier courant (après un « cd »).
    func refreshTerminalPrompt() {
        guard terminalMode else { return }
        input.placeholderString = "\(TerminalManager.shared.cwdShort) $ commande   ·   « exit » ou Échap pour quitter"
    }

    func closeTerminalMode() {
        guard terminalMode else { return }
        terminalMode = false
        terminalChip.selected = false
        terminalChip.title = "Terminal"
        terminalChip.iconName = "terminal"
        terminalChip.frame.size.width = terminalChip.idealWidth()
        chips.forEach { $0.isHidden = false }
        input.font = NSFont.systemFont(ofSize: 13)
        input.placeholderString = "Écrivez à BUD, ou dictez…"
        append(ChatMsg(fromBud: true, text: "Terminal fermé. On reprend la conversation.", date: Date()))
        onStatus?("Terminal fermé")
    }

    /// Commencer à taper coupe la parole de BUD : on lui répond, il se tait.
    func controlTextDidChange(_ obj: Notification) {
        if VoiceSynthesizerManager.shared.isSpeaking { VoiceSynthesizerManager.shared.stop() }
        onInputChange?(input.stringValue)
    }

    /// Échap dans le champ : quitte le mode Terminal.
    func control(_ control: NSControl, textView: NSTextView, doCommandBy sel: Selector) -> Bool {
        if sel == #selector(NSResponder.cancelOperation(_:)), terminalMode {
            closeTerminalMode()
            return true
        }
        return false
    }

    func send(_ text: String, byVoice: Bool = false) {
        // « terminal », « ouvre le terminal », « $ » seul : le mode Terminal.
        let norm = BudToolManager.normalize(text)
        // « Stop », « chut » pendant que BUD parle : il se tait, c'est tout.
        if VoiceSynthesizerManager.shared.speaking, Self.hush.contains(norm) {
            VoiceSynthesizerManager.shared.stop()
            VoiceLoop.shared.settle()
            onStatus?("BUD se tait")
            return
        }
        // Une nouvelle demande coupe la lecture de la précédente.
        VoiceSynthesizerManager.shared.stop()
        speakUntil = VoiceSynthesizerManager.shared.shouldSpeak(voiceTurn: byVoice) ? Date().addingTimeInterval(45) : nil
        if ["terminal", "ouvre le terminal", "ouvrir le terminal", "lance le terminal", "mode terminal",
            "affiche le terminal", "/terminal", "/sh", "$", "shell", "console", "ouvre la console"].contains(norm)
            || text.trimmingCharacters(in: .whitespaces) == "$" || text.trimmingCharacters(in: .whitespaces) == "/terminal" {
            append(ChatMsg(fromBud: false, text: text, date: Date()))
            VoiceLoop.shared.settle()
            openTerminalMode()
            return
        }
        // « $ commande » : le terminal, sous validation.
        if let cmd = Self.terminalCommand(text) {
            var m = ChatMsg(fromBud: false, text: "$ " + cmd, date: Date())
            m.mono = true
            append(m)
            VoiceLoop.shared.settle()
            terminal(cmd)
            return
        }
        append(ChatMsg(fromBud: false, text: text, date: Date()))
        // « Demande à l'IA … », « ? … » : droit au service d'IA, si activé.
        // « cherche le fichier facture », « trouve les .pdf d'hier » : Spotlight.
        if let target = Self.analyzeTarget(text) {
            analyzeRequest(target, byVoice: byVoice)
            return
        }
        if let q = FileSearch.parse(text) {
            searchFiles(q, byVoice: byVoice)
            return
        }
        var text = text
        if let q = Self.aiQuestion(text) {
            if BudAI.shared.settings.enabled { askAI(q, byVoice: byVoice, explicit: true); return }
            // Sans IA : la question suit le chemin habituel de BUD.
            text = q
        }
        // Un outil demandé en toutes lettres passe par le même chemin que
        // la pilule : même confirmation, même bulle, mêmes expressions.
        if let tool = BudToolManager.shared.intent(for: text) {
            VoiceLoop.shared.settle()
            runTool(tool.id)
            return
        }
        if byVoice { VoiceLoop.shared.set(.thinking) }
        let answer = BudBrain.reply(to: text, actions: actions) { [weak self] late in
            self?.budSays(late, queued: true)
        }
        // Une réponse vide : l'action a déjà parlé dans le fil.
        if answer.isEmpty { VoiceLoop.shared.settle(); return }
        // L'aveu d'incompréhension se reconnaît à sa première phrase, et
        // non au texte entier : elle est écrite une fois, au seul endroit
        // qui la produit, et comparer le début évite qu'un ajout d'exemple
        // à la fin fasse mentir le test.
        let lost = answer.hasPrefix(BudBrain.lostReply)
        // Une question libre que BUD ne sait pas traiter : l'IA prend le
        // relais si vous l'avez activée. Sinon, le repli habituel.
        if lost && BudAI.shared.settings.enabled {
            askAI(text, byVoice: byVoice, explicit: false)
            return
        }
        // L'humeur que la conversation donne à BUD (content qu'on le
        // remercie, fier d'un compliment, triste d'un reproche…).
        let social = Conversation.shared.takeMood()
        VoiceLoop.shared.socialMood = social?.0
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            self?.budSays(answer, lost: lost)
            self?.onSpoke?(!lost)
            if let m = social { self?.onMood?(m.0, m.1) }
        }
        onStatus?("BUD réfléchit…")
    }

    // ═══════════ Fichiers déposés ═══════════
    //
    //  Des PDF ou des images lâchés sur le chat : BUD les prend, dit ce
    //  qu'il a reçu, et propose ce qu'il sait vraiment en faire — fusionner
    //  seulement s'il y a au moins deux PDF. Chaque bouton lance l'agent
    //  Fichiers sur ces fichiers-là, sans repasser par un sélecteur.

    private let dropGlow = DropGlowView()

    private func droppedURLs(_ info: NSDraggingInfo) -> [URL] {
        (info.draggingPasteboard.readObjects(forClasses: [NSURL.self],
                                             options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        let ok = droppedURLs(sender).contains { FileToolkitAgent.usable($0) }
        if ok && dropGlow.superview == nil {
            dropGlow.frame = bounds
            addSubview(dropGlow)
        }
        return ok ? .copy : []
    }
    override func draggingExited(_ sender: NSDraggingInfo?) { dropGlow.removeFromSuperview() }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        dropGlow.removeFromSuperview()
        let all = droppedURLs(sender)
        let fk = FileToolkitAgent.shared
        guard fk.accept(files: all) else {
            append(ChatMsg(fromBud: true, text: "Je ne sais traiter que des PDF et des images.", date: Date()))
            return false
        }
        let kept = fk.files
        let pdfs = kept.filter { FileToolkitAgent.pdfExt.contains($0.pathExtension.lowercased()) }.count
        var ops: [FileOp] = [.ocr]
        if pdfs >= 2 { ops.append(.merge) }
        ops.append(.compress)
        let names = kept.prefix(3).map { $0.lastPathComponent }.joined(separator: ", ")
        var text = "\(kept.count) fichier\(kept.count > 1 ? "s" : "") reçu\(kept.count > 1 ? "s" : "") : \(names)\(kept.count > 3 ? "…" : "")."
        if kept.count < all.count { text += " \(all.count - kept.count) ignoré\(all.count - kept.count > 1 ? "s" : "") (ni PDF ni image)." }
        var m = ChatMsg(fromBud: true, text: text + " Que voulez-vous en faire ?", date: Date())
        m.tool = ToolBubble(icon: "tray.and.arrow.down.fill", tint: fk.tint, phase: .ok)
        m.actions = ops.map { op in
            ChatAction(title: op.title, icon: op.icon, perform: { [weak self] in
                self?.run(BudToolCatalog.agentTool(id: "dropped-\(op.rawValue)", agent: fk.id, title: op.title,
                                                   subtitle: "", icon: op.icon, tint: fk.tint, phrases: [],
                                                   category: .files,
                                                   prepare: { fk.op = op; return !fk.files.isEmpty }))
            })
        }
        append(m)
        BudToolManager.shared.onExpression?(.reflection, 4)
        return true
    }

    // ═══════════ Les outils ═══════════

    private func toggleToolMenu() {
        if toolMenu == nil { openToolMenu() } else { closeToolMenu() }
    }

    private func openToolMenu() {
        guard toolMenu == nil else { return }
        // Vers le haut, par-dessus la conversation, depuis le coin de la
        // pilule. Plafonné à la hauteur du fil : au-delà, le menu défile.
        let maxH = scroll.frame.maxY - pill.frame.maxY - 8
        let h = min(maxH, ToolMenuView.contentHeight())
        let menu = ToolMenuView(frame: NSRect(x: pill.frame.minX, y: pill.frame.maxY + 8,
                                              width: ToolMenuView.width, height: h))
        menu.onPick = { [weak self] t in
            self?.closeToolMenu()
            self?.runTool(t.id)
        }
        addSubview(menu, positioned: .above, relativeTo: nil)
        menu.present()
        toolMenu = menu
        pill.open = true

        // Un clic hors du menu et de la pilule le referme ; Échap aussi.
        menuMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .keyDown]) { [weak self] e in
            guard let s = self, let m = s.toolMenu else { return e }
            if e.type == .keyDown {
                if e.keyCode == 53 { s.closeToolMenu(); return nil }
                return e
            }
            guard e.window == s.window else { s.closeToolMenu(); return e }
            let p = s.convert(e.locationInWindow, from: nil)
            if !m.frame.contains(p) && !s.pill.frame.contains(p) { s.closeToolMenu() }
            return e
        }
    }

    private func closeToolMenu() {
        if let mon = menuMonitor { NSEvent.removeMonitor(mon); menuMonitor = nil }
        guard let m = toolMenu else { return }
        toolMenu = nil
        pill.open = false
        m.dismiss {}
    }

    /// Le point d'entrée unique : pilule, phrase du chat, voix.
    func runTool(_ id: String) {
        guard let t = BudToolManager.shared.tool(id) else { return }
        run(t)
    }

    /// Un outil, inscrit ou fabriqué sur place — les boutons d'une bulle de
    /// fichiers déposés en fabriquent un, sans sélecteur.
    func run(_ t: BudTool) {
        let mgr = BudToolManager.shared
        guard !mgr.isRunning(t.id), confirmBar == nil else {
            append(ChatMsg(fromBud: true, text: "Un instant, « \(t.title) » est déjà en cours.", date: Date()))
            return
        }
        switch t.risk {
        case .none:
            start(t, bubble: nil)
        case .confirm(let q):
            ask(t, question: q, seconds: nil)
        case .countdown(let n):
            ask(t, question: t.title, seconds: n)
        }
    }

    private func ask(_ t: BudTool, question: String, seconds: Int?) {
        var m = ChatMsg(fromBud: true,
                        text: seconds.map { "\(t.title) dans \($0) secondes. Annulez si ce n'est pas le moment." }
                              ?? question,
                        date: Date())
        m.tool = ToolBubble(icon: t.icon, tint: t.tint, phase: .waiting)
        let id = m.id
        append(m)
        // BUDs attend votre réponse : l'air réfléchi, le temps de la question.
        mgr().onExpression?(.reflection, Double(seconds ?? 8) + 1)

        // La barre prend la place des suggestions, juste au-dessus du champ.
        let W = bounds.width
        let bar = ToolConfirmBar(frame: NSRect(x: 0, y: 62, width: W, height: 32),
                                 tool: t, question: question, seconds: seconds)
        bar.onConfirm = { [weak self] in
            self?.dismissConfirm()
            self?.start(t, bubble: id)
        }
        bar.onCancel = { [weak self] in
            guard let s = self else { return }
            s.dismissConfirm()
            s.update(id) {
                $0.text = "\(t.title) : annulé."
                $0.tool?.phase = .ok
                $0.tool?.tint = NSColor(calibratedWhite: 0.55, alpha: 1)
            }
            s.mgr().onExpression?(.neutral, 2)
        }
        pill.isHidden = true
        chips.forEach { $0.isHidden = true }
        bar.alphaValue = 0
        addSubview(bar)
        confirmBar = bar
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.18
            bar.animator().alphaValue = 1
        }
    }

    private func dismissConfirm() {
        confirmBar?.removeFromSuperview()
        confirmBar = nil
        pill.isHidden = false
        chips.forEach { $0.isHidden = terminalMode }
    }

    private func mgr() -> BudToolManager { BudToolManager.shared }

    /// La bulle « au travail », puis la même bulle, transformée en résultat :
    /// le fil ne garde qu'une trace par outil.
    private func start(_ t: BudTool, bubble existing: UUID?) {
        let id: UUID
        if let e = existing {
            id = e
            update(e) {
                $0.text = t.working
                $0.tool = ToolBubble(icon: t.icon, tint: t.tint, phase: .working)
            }
        } else {
            var m = ChatMsg(fromBud: true, text: t.working, date: Date())
            m.tool = ToolBubble(icon: t.icon, tint: t.tint, phase: .working)
            id = m.id
            append(m)
        }
        onStatus?("\(t.title)…")
        mgr().execute(t, progress: { [weak self] line in
            self?.update(id) { $0.text = line }
        }, done: { [weak self] out in
            guard let s = self else { return }
            s.update(id) {
                $0.text = out.text
                $0.tool = ToolBubble(icon: t.icon, tint: t.tint, phase: out.ok ? .ok : .failed)
                $0.image = out.image
                $0.tapLabel = out.tapLabel
                $0.tap = out.tap
            }
            s.onStatus?(out.text.components(separatedBy: "\n").first ?? "")
        })
    }

    func update(_ id: UUID, _ change: (inout ChatMsg) -> Void) {
        ChatStore.shared.update(id, change)
    }

    func append(_ m: ChatMsg) {
        ChatStore.shared.append(m)
    }

    func rebuild() {
        bubbles.forEach { $0.removeFromSuperview() }
        bubbles.removeAll()

        let W = scroll.bounds.width - 6
        let maxW = W * 0.82
        var heights: [CGFloat] = []
        for m in messages { heights.append(ChatBubble.height(for: m, width: maxW)) }
        let gap: CGFloat = 10
        // Une marge sous la dernière bulle, à la hauteur du fondu : la bulle
        // la plus récente n'est jamais rognée par l'effacement du bas.
        let bottomPad = Self.fadeHeight + 2
        let total = max(scroll.bounds.height,
                        heights.reduce(0, +) + gap * CGFloat(max(0, messages.count)) + bottomPad)
        listHost.frame = NSRect(x: 0, y: 0, width: W, height: total)

        var y = total
        for (i, m) in messages.enumerated() {
            let h = heights[i]
            y -= h + gap
            let x = m.fromBud ? 0 : (W - maxW)
            let b = ChatBubble(frame: NSRect(x: x, y: y, width: maxW, height: h), msg: m)
            listHost.addSubview(b)
            bubbles.append(b)
        }
        listHost.scroll(NSPoint(x: 0, y: 0))
        scroll.contentView.scroll(to: NSPoint(x: 0, y: 0))
        scroll.reflectScrolledClipView(scroll.contentView)
    }
}
