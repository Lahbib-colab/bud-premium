import Cocoa

// ═══════════════════════════════════════════════════════════
//  Courrier
//  BUD s'appuie sur Mail.app, déjà configuré avec votre compte
//  Gmail : aucun mot de passe ne transite par BUD, aucune clé
//  d'API, aucune connexion sortante de notre fait.
// ═══════════════════════════════════════════════════════════

/// Une partie d'un message, telle que `BODYSTRUCTURE` la décrit.
struct MailPart: Codable {
    /// Le numéro de section IMAP : « 2 », « 1.2 »… C'est ce qu'il faut
    /// pour aller chercher cette partie précise, et rien d'autre.
    var section = "1"
    var type = ""          // TEXT, IMAGE, APPLICATION…
    var subtype = ""       // PLAIN, PNG, PDF…
    var name = ""          // nom de fichier, vide pour le corps
    var encoding = ""      // BASE64, QUOTED-PRINTABLE…
    var size = 0

    /// Une pièce jointe est une partie qui porte un nom de fichier. Le
    /// corps du message n'en a pas, et c'est exactement ce qui les sépare.
    var isAttachment: Bool { !name.isEmpty }

    /// Le symbole qui va avec le type de fichier.
    var icon: String {
        switch type.uppercased() {
        case "IMAGE": return "photo"
        case "AUDIO": return "waveform"
        case "VIDEO": return "film"
        case "TEXT":  return "doc.text"
        default:
            switch subtype.uppercased() {
            case "PDF":  return "doc.richtext"
            case "ZIP", "X-ZIP-COMPRESSED", "GZIP": return "doc.zipper"
            default:     return "paperclip"
            }
        }
    }

    var readableSize: String {
        guard size > 0 else { return "" }
        return formatBytes(Int64(size))
    }
}

struct MailMessage: Codable {
    let subject: String
    let sender: String
    let date: String

    // Enrichissements IMAP. Valeurs par défaut : la passerelle Mail.app
    // ne les fournit pas, et l'initialiseur à trois champs reste valable.
    var uid: String = ""
    var messageID: String = ""
    var replyTo: String = ""
    var returnPath: String = ""
    var authResults: String = ""
    var spf: String = ""
    var snippet: String = ""
    var attachments: [String] = []
    var unread: Bool = true
    var threat = MailThreat()

    /// Adresse seule, sans le nom affiché.
    var address: String { MailGuard.address(in: sender) }

    /// Ce qu'on montre dans la liste : le nom s'il existe, sinon l'adresse.
    var shortSender: String {
        let n = MailGuard.displayName(in: sender)
        return n.isEmpty ? address : n
    }

    /// La date telle qu'une liste la montre.
    var shortDate: String { MailDate.short(header: date) }

    /// Première ligne du corps, pour l'aperçu : les retours à la ligne, les
    /// tabulations et les espaces insécables d'un courriel HTML converti
    /// deviennent un seul espace, sinon l'aperçu affiche des trous.
    var preview: String {
        let flat = MailMessage.entities(snippet.prefix(6000)
            .replacingOccurrences(of: "<(style|script|head|title)\\b[^>]*>[\\s\\S]*?</\\1\\s*>", with: " ",
                                  options: [.regularExpression, .caseInsensitive])
            .replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression))
            // Les caractères invisibles que les envois en masse glissent
            // après l'objet pour remplir l'aperçu de Gmail.
            .replacingOccurrences(of: "[\u{200B}-\u{200F}\u{034F}\u{FEFF}\u{00AD}\u{2060}]", with: "",
                                  options: .regularExpression)
            // L'espace insécable est écrit en échappement Swift, et non en
            // « \u » d'expression régulière, qu'ICU n'accepte pas entre
            // accolades : la classe reçoit donc le caractère lui-même.
            .replacingOccurrences(of: "[\\s\u{00A0}]+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return String(flat.prefix(200))
    }

    /// Les en-têtes d'envoi en masse réunis : List-Unsubscribe, List-Id,
    /// Precedence. Trois façons de dire la même chose.
    var bulkHeaders: String = ""
    /// Les parties du message, telles que le serveur les décrit. Permet
    /// d'afficher une pièce jointe avec son type et son poids, et d'aller
    /// la chercher par son numéro de section.
    var parts: [MailPart] = []
    /// Le type auquel BUD rattache ce message.
    var category: MailCategory = .principal

    /// Les deux lettres de la pastille : initiales du nom si on en a un,
    /// sinon les deux premières de l'adresse.
    var initials: String {
        let src = MailGuard.displayName(in: sender)
        let words = src.split(whereSeparator: { $0 == " " || $0 == "." || $0 == "-" || $0 == "_" })
            .filter { $0.first?.isLetter == true }
        if words.count >= 2, let a = words[0].first, let b = words[1].first {
            return String(a).uppercased() + String(b).uppercased()
        }
        let base = words.first.map(String.init) ?? address
        let letters = base.filter { $0.isLetter }
        return letters.isEmpty ? "?" : String(letters.prefix(2)).uppercased()
    }

    /// La teinte de la pastille, tirée de l'adresse : le même correspondant
    /// garde sa couleur d'une session à l'autre, ce qui est tout l'intérêt —
    /// on reconnaît l'expéditeur avant d'avoir lu son nom.
    ///
    /// Les teintes sont prises dans une roue de douze, et non en continu :
    /// deux adresses voisines sur le cercle donneraient deux couleurs
    /// qu'on ne distingue pas.
    var tint: NSColor {
        let key = address.isEmpty ? sender : address
        var h: UInt64 = 5381
        for b in key.lowercased().utf8 { h = (h << 5) &+ h &+ UInt64(b) }
        let hue = CGFloat(h % 12) / 12.0
        return NSColor(calibratedHue: hue, saturation: 0.52, brightness: 0.92, alpha: 1)
    }

    /// Les entités HTML, nommées et numériques (« &#233; », « &#xE9; »).
    static func entities(_ input: String) -> String {
        guard input.contains("&") else { return input }
        var s = input
        for (e, c) in [("&nbsp;", " "), ("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&apos;", "'"),
                       ("&eacute;", "é"), ("&egrave;", "è"), ("&ecirc;", "ê"), ("&agrave;", "à"), ("&acirc;", "â"),
                       ("&ccedil;", "ç"), ("&ocirc;", "ô"), ("&ucirc;", "û"), ("&ugrave;", "ù"), ("&icirc;", "î"),
                       ("&iuml;", "ï"), ("&euml;", "ë"), ("&oelig;", "œ"), ("&euro;", "€"), ("&rsquo;", "’"),
                       ("&lsquo;", "‘"), ("&rdquo;", "”"), ("&ldquo;", "“"), ("&laquo;", "«"), ("&raquo;", "»"),
                       ("&hellip;", "…"), ("&ndash;", "–"), ("&mdash;", "—"), ("&copy;", "©"), ("&reg;", "®"),
                       ("&zwnj;", ""), ("&zwj;", "")] {
            s = s.replacingOccurrences(of: e, with: c, options: .caseInsensitive)
        }
        if let re = try? NSRegularExpression(pattern: "&#(x?)([0-9A-Fa-f]{1,6});") {
            let ns = s as NSString
            var out = ""
            var last = 0
            for m in re.matches(in: s, range: NSRange(location: 0, length: ns.length)) {
                out += ns.substring(with: NSRange(location: last, length: m.range.location - last))
                let hexa = m.range(at: 1).length > 0
                let v = UInt32(ns.substring(with: m.range(at: 2)), radix: hexa ? 16 : 10)
                if let v = v, let u = UnicodeScalar(v) { out.unicodeScalars.append(u) }
                last = m.range.location + m.range.length
            }
            out += ns.substring(from: last)
            s = out
        }
        return s.replacingOccurrences(of: "&amp;", with: "&", options: .caseInsensitive)
    }

    /// Le corps, prêt à lire. Beaucoup de courriels n'ont qu'une version
    /// HTML : affiché tel quel, on lirait des balises. On ne rend pas le
    /// HTML — on en extrait le texte, en gardant les sauts de paragraphe.
    var readableBody: String {
        var s = snippet
        if s.range(of: "<(br|p|div|table|html|body)\\b", options: [.regularExpression, .caseInsensitive]) != nil {
            // Les balises de bloc deviennent des sauts de ligne avant que
            // tout le reste ne disparaisse, sinon le texte se recollerait
            // en un seul paragraphe illisible.
            s = s.replacingOccurrences(of: "<(br|/p|/div|/tr|/h[1-6])\\s*/?>", with: "\n",
                                       options: [.regularExpression, .caseInsensitive])
            s = s.replacingOccurrences(of: "<(script|style)\\b[^>]*>[\\s\\S]*?</\\1>", with: "",
                                       options: [.regularExpression, .caseInsensitive])
            s = s.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
        }
        s = MailMessage.entities(s)
            .replacingOccurrences(of: "[\u{200B}-\u{200F}\u{034F}\u{FEFF}\u{00AD}\u{2060}]", with: "",
                                  options: .regularExpression)
        // Les espaces en fin de ligne et les lignes vides en rafale : un
        // courriel HTML converti en produit des dizaines.
        s = s.replacingOccurrences(of: "[ \\t\u{00A0}]+\n", with: "\n", options: .regularExpression)
        s = s.replacingOccurrences(of: "\n{3,}", with: "\n\n", options: .regularExpression)
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

// ═══════════════════════════════════════════════════════════
//  Le classement par type
//
//  Quatre casiers, comme dans Mail : ce qu'on vous écrit, ce
//  qui concerne un achat, ce qui vous informe, ce qui vous
//  vend quelque chose.
//
//  Le signal décisif n'est pas dans l'objet mais dans les
//  en-têtes : un message portant un lien de désabonnement est
//  un envoi en masse, point. C'est une information que
//  l'expéditeur fournit lui-même, et qu'il n'a aucun intérêt à
//  falsifier — contrairement à un objet, qu'on écrit pour
//  attirer l'œil. Les mots-clés ne servent qu'à départager les
//  envois en masse entre eux, et à rattraper le cas d'une
//  facture envoyée sans en-tête de liste.
//
//  Le classement ne cache rien et ne supprime rien : il range.
//  Un message mal rangé reste visible dans « Tous ».
// ═══════════════════════════════════════════════════════════

enum MailCategory: Int, CaseIterable, Codable {
    case principal, transactions, updates, promotions

    var label: String {
        switch self {
        case .principal:    return "Principal"
        case .transactions: return "Transactions"
        case .updates:      return "Mises à jour"
        case .promotions:   return "Promotions"
        }
    }
    var icon: String {
        switch self {
        case .principal:    return "person.crop.circle"
        case .transactions: return "creditcard"
        case .updates:      return "bell"
        case .promotions:   return "tag"
        }
    }
    var color: NSColor {
        switch self {
        case .principal:    return NSColor(calibratedRed: 0.42, green: 0.66, blue: 1.00, alpha: 1)
        case .transactions: return NSColor(calibratedRed: 0.40, green: 0.82, blue: 0.56, alpha: 1)
        case .updates:      return NSColor(calibratedRed: 0.74, green: 0.47, blue: 1.00, alpha: 1)
        case .promotions:   return NSColor(calibratedRed: 0.96, green: 0.69, blue: 0.27, alpha: 1)
        }
    }
}

enum MailSorter {

    private static func norm(_ s: String) -> String {
        s.lowercased().folding(options: [.diacriticInsensitive],
                               locale: Locale(identifier: "fr_FR"))
    }

    private static func any(_ t: String, _ words: [String]) -> Bool {
        words.contains { t.contains($0) }
    }

    /// Un achat, une facture, un virement, une livraison : ce qu'on garde
    /// parce qu'on en aura besoin. Reconnu même sans en-tête de liste,
    /// car beaucoup de confirmations partent d'un vrai serveur de gestion.
    private static let moneyWords = [
        "facture", "recu de", "votre recu", "votre commande", "commande n",
        "paiement", "virement", "prelevement", "remboursement", "devis",
        "renouvellement", "echeance", "votre abonnement",
        "votre colis", "livraison", "expedie", "suivi de commande",
        "reservation", "billet", "confirmation de", "numero de commande",
        "order", "invoice", "receipt", "payment", "shipped", "delivery"
    ]

    /// Ce qui pousse à acheter. Le point d'exclamation et les pourcentages
    /// sont caractéristiques, mais ne suffisent jamais seuls.
    private static let saleWords = [
        "promo", "promotion", "solde", "reduction", "-50%", "-30%", "-20%",
        "offre", "exclusif", "vente privee", "code promo", "bon plan",
        "derniere chance", "jusqu a -", "gratuit", "cadeau", "deal",
        "black friday", "sale", "discount", "offer"
    ]

    /// Ce qui informe sans rien vendre.
    private static let newsWords = [
        "newsletter", "actualite", "infolettre", "recapitulatif", "resume de",
        "nouveautes", "votre semaine", "digest", "notification", "alerte",
        "mise a jour", "rapport", "a la une"
    ]

    static func categorize(_ m: MailMessage) -> MailCategory {
        let subject = norm(m.subject)
        let from = norm(m.sender + " " + m.address)
        let bulk = !m.bulkHeaders.isEmpty

        // Une transaction prime sur tout le reste, en masse ou non : une
        // confirmation de commande part souvent d'une plateforme qui
        // ajoute un lien de désabonnement, et la ranger en promotions
        // ferait perdre la seule trace d'un achat.
        if any(subject, moneyWords) { return .transactions }
        if any(from, ["facture", "billing", "invoice", "commande", "order",
                      "payment", "paiement", "no-reply@paypal", "service-client"]) {
            return .transactions
        }

        // Sans en-tête d'envoi en masse, c'est quelqu'un qui écrit.
        guard bulk else { return .principal }

        if any(subject, saleWords) { return .promotions }
        if any(subject, newsWords) { return .updates }

        // Reste les envois en masse indécidables. Une adresse d'expédition
        // commerciale penche vers la promotion ; sinon on informe.
        if any(from, ["promo", "offres", "marketing", "deals", "shop",
                      "boutique", "news@", "newsletter"]) {
            return any(from, ["news@", "newsletter"]) ? .updates : .promotions
        }
        return .updates
    }
}

// ═══════════════════════════════════════════════════════════
//  Les dates d'en-tête
//
//  « Sun, 22 Nov 2026 09:41:00 +0100 » tronqué à 17 caractères
//  donnait « Sun, 22 Nov 2026 », coupé au milieu d'un mot dès
//  que le fuseau s'écrivait autrement. On analyse donc la date
//  pour de bon, puis on l'écrit comme une liste de courrier :
//  l'heure aujourd'hui, le jour et le mois cette année.
//
//  L'analyse se fait en locale POSIX, jamais celle du système :
//  un Mac en français ne reconnaîtrait ni « Sun » ni « Nov ».
//  L'affichage, lui, suit la langue de l'utilisateur.
// ═══════════════════════════════════════════════════════════

enum MailDate {
    private static let parsers: [DateFormatter] = {
        [
            "EEE, d MMM yyyy HH:mm:ss Z",
            "EEE, d MMM yyyy HH:mm Z",
            "d MMM yyyy HH:mm:ss Z",
            "d MMM yyyy HH:mm Z",
            "EEE, d MMM yyyy HH:mm:ss",
            "d MMM yyyy HH:mm:ss",
            "yyyy-MM-dd HH:mm:ss Z",
            "yyyy-MM-dd'T'HH:mm:ssZ",
            "yyyy-MM-dd HH:mm:ss"
        ].map { f -> DateFormatter in
            let d = DateFormatter()
            d.locale = Locale(identifier: "en_US_POSIX")
            d.dateFormat = f
            return d
        }
    }()

    private static func display(_ format: String) -> DateFormatter {
        let d = DateFormatter()
        d.setLocalizedDateFormatFromTemplate(format)
        return d
    }
    private static let hhmm = display("Hm")
    private static let dayMonth = display("dMMM")
    private static let full = display("dMMMyy")

    static func parse(_ s: String) -> Date? {
        var t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        // La RFC 5322 autorise un commentaire en queue : « +0100 (CET) ».
        if let i = t.firstIndex(of: "(") {
            t = String(t[t.startIndex..<i]).trimmingCharacters(in: .whitespaces)
        }
        for p in parsers {
            if let d = p.date(from: t) { return d }
        }
        return nil
    }

    static func short(header s: String) -> String {
        guard let d = parse(s) else {
            // Analyse impossible : on garde les mots entiers du jour et du
            // mois plutôt que de couper la chaîne au hasard.
            let w = s.split(separator: " ")
            return w.count >= 3 ? w[1...2].joined(separator: " ") : String(s.prefix(12))
        }
        let cal = Calendar.current
        if cal.isDateInToday(d) { return hhmm.string(from: d) }
        if cal.isDateInYesterday(d) { return "hier" }
        if cal.component(.year, from: d) == cal.component(.year, from: Date()) {
            return dayMonth.string(from: d)
        }
        return full.string(from: d)
    }
}

enum MailBridge {

    @discardableResult
    static func osa(_ script: String) -> String {
        runShell("/usr/bin/osascript", ["-e", script])
    }

    static func mailAppInstalled() -> Bool {
        FileManager.default.fileExists(atPath: "/System/Applications/Mail.app")
            || FileManager.default.fileExists(atPath: "/Applications/Mail.app")
    }

    static func mailRunning() -> Bool {
        NSWorkspace.shared.runningApplications.contains {
            $0.bundleIdentifier == "com.apple.mail"
        }
    }

    /// Nombre de messages non lus, toutes boîtes de réception confondues.
    /// Renvoie -1 si Mail n'est pas joignable (fermé, ou autorisation refusée).
    static func unreadCount() -> Int {
        guard mailRunning() else { return -1 }
        let out = osa("""
        tell application "Mail"
            try
                set n to 0
                repeat with acc in every account
                    try
                        set n to n + (count of (messages of mailbox "INBOX" of acc whose read status is false))
                    end try
                end repeat
                if n = 0 then set n to (count of (messages of inbox whose read status is false))
                return n
            on error
                return -1
            end try
        end tell
        """)
        return Int(out.trimmingCharacters(in: .whitespacesAndNewlines)) ?? -1
    }

    /// Les derniers messages non lus de la boîte de réception.
    static func latestUnread(_ limit: Int = 5) -> [MailMessage] {
        guard mailRunning() else { return [] }
        let out = osa("""
        tell application "Mail"
            try
                set res to ""
                set msgs to (messages of inbox whose read status is false)
                set n to count of msgs
                if n > \(limit) then set n to \(limit)
                repeat with i from 1 to n
                    set m to item i of msgs
                    -- Le corps est coupé à 200 caractères du côté
                    -- d'AppleScript : un message de plusieurs mégaoctets
                    -- ne doit pas traverser la sortie d'osascript pour
                    -- qu'on n'en garde qu'une ligne d'aperçu.
                    set c to ""
                    try
                        set c to (content of m)
                        if (count of c) > 200 then set c to (text 1 thru 200 of c)
                    end try
                    set res to res & (subject of m) & "|~|" & (sender of m) & "|~|" & ((date received of m) as string) & "|~|" & c & "|#|"
                end repeat
                return res
            on error
                return ""
            end try
        end tell
        """)
        return out.components(separatedBy: "|#|").compactMap { block in
            let p = block.components(separatedBy: "|~|")
            guard p.count >= 3 else { return nil }
            var m = MailMessage(subject: p[0].trimmingCharacters(in: .whitespacesAndNewlines),
                                sender: p[1].trimmingCharacters(in: .whitespacesAndNewlines),
                                date: p[2].trimmingCharacters(in: .whitespacesAndNewlines))
            if p.count >= 4 { m.snippet = p[3] }
            // Sans en-tête de liste — AppleScript ne les donne pas — le
            // classement ne repose que sur l'objet et l'expéditeur : il
            // reconnaîtra une facture, et rangera le reste en principal.
            m.category = MailSorter.categorize(m)
            return m
        }
    }

    private static func esc(_ s: String) -> String {
        s.replacingOccurrences(of: "\\", with: "\\\\")
         .replacingOccurrences(of: "\"", with: "\\\"")
    }

    /// Envoie par Mail.app. `from` vide : le compte par défaut est utilisé.
    static func send(to: String, subject: String, body: String, from: String) -> String {
        guard mailAppInstalled() else { return "Mail.app est introuvable sur ce Mac." }
        var props = "{subject:\"\(esc(subject))\", content:\"\(esc(body))\", visible:false"
        if !from.isEmpty { props += ", sender:\"\(esc(from))\"" }
        props += "}"
        let out = osa("""
        tell application "Mail"
            try
                set m to make new outgoing message with properties \(props)
                tell m
                    make new to recipient at end of to recipients with properties {address:"\(esc(to))"}
                    send
                end tell
                return "ok"
            on error errMsg
                return errMsg
            end try
        end tell
        """)
        if out.hasPrefix("ok") { return "Message envoyé à \(to)." }
        if out.isEmpty { return "Mail n'a pas répondu. Autorisez BUD dans Confidentialité → Automatisation." }
        return "Envoi refusé : \(out)"
    }

    /// Ouvre une fenêtre de rédaction pré-remplie, sans rien envoyer.
    static func compose(to: String, subject: String, body: String) {
        var c = URLComponents()
        c.scheme = "mailto"
        c.path = to
        c.queryItems = [URLQueryItem(name: "subject", value: subject),
                        URLQueryItem(name: "body", value: body)]
        if let u = c.url { NSWorkspace.shared.open(u) }
    }

    static func openInbox() {
        if mailAppInstalled() { runShell("/usr/bin/open", ["-a", "Mail"]) }
        else if let u = URL(string: "https://mail.google.com/") { NSWorkspace.shared.open(u) }
    }

    static func openGmailWeb() {
        if let u = URL(string: "https://mail.google.com/mail/u/0/#inbox") { NSWorkspace.shared.open(u) }
    }
}

/// Choisit la bonne voie : Gmail en direct quand un compte est enregistré,
/// Mail.app sinon.
enum MailRouter {
    /// Adresse du compte « mot de passe d'application », vide si aucun.
    static var account: String = ""
    static var appPassword: String? { account.isEmpty ? nil : BudKeychain.get(account) }

    static var oauthReady: Bool { GmailAuth.shared.isConnected }
    static var gmailReady: Bool { oauthReady || appPassword != nil }

    static var activeAddress: String {
        oauthReady ? GmailAuth.shared.email : account
    }
    static var sourceLabel: String {
        if oauthReady { return "Google" }
        if appPassword != nil { return "Gmail" }
        return "Mail.app"
    }

    static func mode() -> (String, GmailAuthMode)? {
        if oauthReady, let x = GmailAuth.shared.xoauth2() {
            return (GmailAuth.shared.email, .oauth(x))
        }
        if let p = appPassword { return (account, .appPassword(p)) }
        return nil
    }

    static func snapshot(_ limit: Int = 5, aboveUID: Int? = nil)
        -> (unread: Int, msgs: [MailMessage], source: String, error: String?, uidNext: String) {
        if let (user, auth) = mode() {
            let s = GmailClient.fetchInbox(user: user, auth: auth, limit: limit, aboveUID: aboveUID)
            return (s.unread, s.messages, sourceLabel, s.error, s.uidNext)
        }
        guard MailBridge.mailRunning() else { return (-1, [], "Mail.app", "Mail est fermé.", "") }
        // La passerelle AppleScript n'a pas de chargement différé : chaque
        // message coûte son corps dans la même réponse. Au-delà d'une
        // vingtaine, l'attente devient sensible, donc on plafonne ici
        // plutôt que de laisser la boîte se figer.
        // La passerelle n'a pas d'identifiants : pas de sondage possible,
        // donc pas de uidNext. Le relevé complet aura toujours lieu.
        return (MailBridge.unreadCount(), MailBridge.latestUnread(min(limit, 20)), "Mail.app", nil, "")
    }

    /// Vos derniers messages envoyés, pour l'apprentissage du style.
    /// Possible en IMAP seulement : la passerelle Mail.app n'expose pas
    /// le dossier des envois.
    static func sentBodies(limit: Int = 40) -> [String] {
        guard let (user, auth) = mode() else { return [] }
        return GmailClient.sentBodies(user: user, auth: auth, limit: limit)
    }

    static func send(to: String, subject: String, body: String, mailFrom: String,
                     inReplyTo: String = "") -> String {
        if let (user, auth) = mode() {
            return GmailClient.send(user: user, auth: auth, to: to,
                                    subject: subject, body: body, inReplyTo: inReplyTo)
        }
        return MailBridge.send(to: to, subject: subject, body: body, from: mailFrom)
    }

    /// Déplace des messages vers le dossier indésirable. Possible
    /// uniquement en IMAP : la passerelle Mail.app ne l'expose pas.
    static func quarantine(_ uids: [String]) -> String? {
        guard let (user, auth) = mode() else {
            return "Reliez un compte Gmail pour isoler des messages."
        }
        return GmailClient.quarantine(user: user, auth: auth, uids: uids)
    }

    /// L'état de la boîte en un aller-retour, pour le sondage de fond.
    /// `nil` quand le compte n'est pas relié ou que le serveur n'a pas
    /// répondu : l'appelant fait alors le relevé complet.
    static func status() -> (uidNext: String, unseen: Int)? {
        guard let (user, auth) = mode() else { return nil }
        return GmailClient.status(user: user, auth: auth)
    }

    /// Rapatrie une pièce jointe et la rend décodée.
    static func attachment(uid: String, part: MailPart) -> Data? {
        guard let (user, auth) = mode() else { return nil }
        return GmailClient.fetchPart(user: user, auth: auth, uid: uid, part: part)
    }

    /// Le corps d'un message que le relevé n'a pas chargé.
    static func body(uid: String) -> String? {
        guard let (user, auth) = mode() else { return nil }
        return GmailClient.body(user: user, auth: auth, uid: uid)
    }

    /// Met des messages à la corbeille du compte. Rien n'est effacé :
    /// le serveur les garde, et ils se reprennent depuis la corbeille.
    static func trash(_ uids: [String]) -> String? {
        guard let (user, auth) = mode() else {
            return "Reliez un compte Gmail pour supprimer des messages."
        }
        return GmailClient.trash(user: user, auth: auth, uids: uids)
    }
}

/// La pastille d'initiales de l'expéditeur, en grand pour le lecteur.
final class InitialsDisc: NSView {
    var message: MailMessage? { didSet { needsDisplay = true } }

    override init(frame: NSRect) { super.init(frame: frame) }
    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirty: NSRect) {
        let b = bounds
        guard let m = message else { return }
        let t = m.tint
        t.withAlphaComponent(0.24).setFill()
        NSBezierPath(ovalIn: b).fill()
        t.withAlphaComponent(0.55).setStroke()
        let ring = NSBezierPath(ovalIn: b.insetBy(dx: 0.5, dy: 0.5))
        ring.lineWidth = 1
        ring.stroke()
        drawString(m.initials, in: NSRect(x: b.minX, y: b.midY - 9, width: b.width, height: 19),
                   size: 15.5, weight: .bold, color: t, align: .center)
    }
}

/// Une ligne de la boîte de réception : expéditeur, objet, date et
/// verdict d'analyse. Dessinée à la main pour tenir en 46 pt sans
/// rien tronquer et pour réagir au survol.
final class MailRow: NSView {
    let message: MailMessage
    var selected = false { didSet { needsDisplay = true } }
    var onSelect: ((MailMessage) -> Void)?
    var onSwipeDelete: ((MailMessage) -> Void)?
    var onSwipeReply: ((MailMessage) -> Void)?
    /// Mode sélection : la pastille d'initiales cède la place à une case.
    var picking = false { didSet { needsDisplay = true } }
    var checked = false { didSet { needsDisplay = true } }
    private var hover = false
    private var track: NSTrackingArea?

    /// Décalage horizontal de la carte pendant un balayage, en points.
    /// Négatif vers la gauche, ce qui découvre « Supprimer » à droite.
    private var dragX: CGFloat = 0
    private var swiping = false
    private var springT: Timer?
    /// Au-delà de ce décalage, le geste déclenche son action au relâchement.
    private let trigger: CGFloat = 78

    // Calculés une fois : l'aperçu passe trois expressions régulières sur
    // huit kilo-octets, la date essaie plusieurs formats. Les refaire à
    // chaque survol, pour soixante lignes, faisait saccader la liste.
    private let previewText: String
    private let whenText: String
    private let senderText: String
    private let initialsText: String
    private let tintColor: NSColor

    init(frame: NSRect, message: MailMessage) {
        self.message = message
        previewText = message.preview
        whenText = message.shortDate
        senderText = message.shortSender.isEmpty ? "(inconnu)" : message.shortSender
        initialsText = message.initials
        tintColor = message.tint
        super.init(frame: frame)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
    }
    required init?(coder: NSCoder) { fatalError() }

    deinit { springT?.invalidate() }

    // ═══════════ Balayage ═══════════
    //
    //  Un trackpad n'envoie pas de « geste de balayage » : il envoie des
    //  événements de défilement avec une phase. On lit donc scrollWheel,
    //  et toute la difficulté est de ne pas voler le défilement vertical
    //  de la liste qui nous contient.
    //
    //  La direction est décidée une fois, au début du geste, et tenue
    //  jusqu'au relâchement : arbitrer à chaque événement ferait sauter
    //  la carte entre défilement et balayage au moindre tremblement.

    override func scrollWheel(with e: NSEvent) {
        // Une molette de souris n'a pas de phase et ne doit pas balayer.
        guard e.hasPreciseScrollingDeltas else { super.scrollWheel(with: e); return }

        switch e.phase {
        case .began:
            swiping = abs(e.scrollingDeltaX) > abs(e.scrollingDeltaY) * 1.4
            if !swiping { super.scrollWheel(with: e) }
        case .changed:
            guard swiping else { super.scrollWheel(with: e); return }
            springT?.invalidate()
            dragX += e.scrollingDeltaX * swipeSign
            // Au-delà du seuil, le geste résiste : on sent qu'on est allé
            // au bout, sans pouvoir tirer la carte hors du panneau.
            let limit: CGFloat = 132
            if abs(dragX) > limit { dragX = dragX < 0 ? -limit : limit }
            needsDisplay = true
        case .ended, .cancelled:
            guard swiping else { super.scrollWheel(with: e); return }
            swiping = false
            let d = dragX
            if d <= -trigger { onSwipeDelete?(message) }
            else if d >= trigger { onSwipeReply?(message) }
            springBack()
        default:
            if !swiping { super.scrollWheel(with: e) }
        }
    }

    /// Retour élastique à zéro. La carte revient toujours en place, même
    /// quand l'action part : la liste se recharge derrière, et une carte
    /// restée ouverte sur une rangée qui n'existe plus serait un fantôme.
    private func springBack() {
        springT?.invalidate()
        guard dragX != 0 else { return }
        springT = Timer.scheduledTimer(withTimeInterval: 1.0 / 60, repeats: true) { [weak self] t in
            guard let s = self else { t.invalidate(); return }
            s.dragX *= 0.76
            if abs(s.dragX) < 0.6 { s.dragX = 0; t.invalidate(); s.springT = nil }
            s.needsDisplay = true
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let t = track { removeTrackingArea(t) }
        let t = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow],
                               owner: self, userInfo: nil)
        addTrackingArea(t)
        track = t
    }
    override func mouseEntered(with e: NSEvent) { hover = true; needsDisplay = true }
    override func mouseExited(with e: NSEvent) { hover = false; needsDisplay = true }
    override func mouseDown(with e: NSEvent) { onSelect?(message) }

    override func draw(_ dirty: NSRect) {
        let r = bounds
        if dragX != 0 { drawSwipeBackdrop(r) }

        let ctx = NSGraphicsContext.current
        ctx?.saveGraphicsState()
        // La carte glisse, le fond d'action reste : c'est ce décalage du
        // repère qui donne l'impression de tirer la carte de côté.
        if dragX != 0 { ctx?.cgContext.translateBy(x: dragX, y: 0) }
        drawCard(r)
        ctx?.restoreGraphicsState()
    }

    /// Ce qu'on découvre sous la carte pendant le balayage : rouge et
    /// « Supprimer » à droite quand on tire vers la gauche, bleu et
    /// « Répondre » à gauche quand on tire vers la droite. La couleur
    /// s'affirme au passage du seuil, pour qu'on sache que ça va partir.
    private func drawSwipeBackdrop(_ r: NSRect) {
        let left = dragX > 0
        let armed = abs(dragX) >= trigger
        let col = left ? TH.accent : dangerColor
        let strip = left ? NSRect(x: r.minX, y: r.minY, width: dragX, height: r.height)
                         : NSRect(x: r.maxX + dragX, y: r.minY, width: -dragX, height: r.height)

        let p = NSBezierPath(roundedRect: r, xRadius: 11, yRadius: 11)
        NSGraphicsContext.current?.saveGraphicsState()
        p.addClip()
        col.withAlphaComponent(armed ? 0.92 : 0.45).setFill()
        strip.fill()

        // L'étiquette reste au milieu de la bande découverte, mais jamais
        // collée au bord : sans cette marge elle serait coupée au départ
        // du geste, quand la bande ne fait que quelques points.
        let cx = left ? min(strip.midX, r.minX + 54) : max(strip.midX, r.maxX - 54)
        if abs(dragX) > 26 {
            drawSymbol(left ? "arrowshape.turn.up.left.fill" : "trash.fill",
                       center: NSPoint(x: cx, y: r.midY + 7), size: 15, weight: .semibold,
                       color: .white)
            drawString(left ? "Répondre" : "Supprimer",
                       in: NSRect(x: cx - 48, y: r.midY - 20, width: 96, height: 13),
                       size: 9.5, weight: .bold, color: .white, align: .center)
        }
        NSGraphicsContext.current?.restoreGraphicsState()
    }

    private func drawCard(_ r: NSRect) {
        let card = NSBezierPath(roundedRect: r, xRadius: 11, yRadius: 11)
        TH.fill(selected ? 0.16 : (hover ? 0.10 : 0.055)).setFill()
        card.fill()
        if selected {
            TH.accent.withAlphaComponent(0.55).setStroke()
            card.lineWidth = 1.5
            card.stroke()
        }

        let lvl = message.threat.level
        // Liseré de verdict à gauche : vert, ambre ou rouge.
        let bar = NSBezierPath(roundedRect: NSRect(x: 5, y: 10, width: 3, height: r.height - 20),
                               xRadius: 1.5, yRadius: 1.5)
        lvl.color.withAlphaComponent(lvl == .clean ? 0.45 : 0.95).setFill()
        bar.fill()

        // Pastille d'initiales, teinte tirée de l'adresse : le même
        // correspondant garde sa couleur, et on le reconnaît avant
        // d'avoir lu son nom.
        let av = NSRect(x: 14, y: r.midY - 17, width: 34, height: 34)
        let tint = tintColor
        if picking {
            // La case prend exactement la place de la pastille : la colonne
            // de texte ne bouge pas quand on entre en sélection.
            let box = av.insetBy(dx: 5, dy: 5)
            let p = NSBezierPath(roundedRect: box, xRadius: 7, yRadius: 7)
            if checked {
                TH.accent.setFill(); p.fill()
                drawSymbol("checkmark", center: NSPoint(x: box.midX, y: box.midY),
                           size: 12, weight: .bold, color: TH.onAccent)
            } else {
                TH.fill(0.10).setFill(); p.fill()
                TH.fill(0.22).setStroke(); p.lineWidth = 1.4; p.stroke()
            }
        } else {
            tint.withAlphaComponent(0.26).setFill()
            NSBezierPath(ovalIn: av).fill()
            tint.withAlphaComponent(0.55).setStroke()
            let ring = NSBezierPath(ovalIn: av.insetBy(dx: 0.5, dy: 0.5))
            ring.lineWidth = 1
            ring.stroke()
            drawString(initialsText,
                       in: NSRect(x: av.minX, y: av.midY - 7.5, width: av.width, height: 15),
                       size: 12.5, weight: .bold, color: tint, align: .center)
        }

        // Trois lignes : expéditeur, objet, aperçu. Les ordonnées descendent
        // d'un pas régulier depuis le haut, ce qui garde le même interligne
        // quelle que soit la hauteur de la ligne.
        let top = r.height
        let line1 = NSRect(x: 0, y: top - 23, width: 0, height: 17)   // expéditeur
        let line2 = NSRect(x: 0, y: top - 41, width: 0, height: 16)   // objet
        let line3 = NSRect(x: 0, y: top - 58, width: 0, height: 14)   // aperçu

        // Le texte commence après la pastille, toujours à la même abscisse :
        // le non-lu se marque sur la pastille, pas en décalant la colonne,
        // qui ondulait d'une ligne à l'autre quand la puce prenait sa place.
        let x: CGFloat = av.maxX + 10
        if message.unread {
            let d = NSRect(x: av.minX - 1, y: av.maxY - 9, width: 10, height: 10)
            // Un liseré sombre détache la puce du disque coloré, sinon les
            // deux teintes se touchent et la puce disparaît.
            TH.base.setFill()
            NSBezierPath(ovalIn: d.insetBy(dx: -1.5, dy: -1.5)).fill()
            TH.accent.setFill()
            NSBezierPath(ovalIn: d).fill()
        }

        // Date et verdict à droite de la première ligne.
        var rightEdge = r.width - 14
        if lvl != .clean {
            let txt = lvl.label
            let w = textWidth(txt, size: 9.5, weight: .bold) + 18
            let box = NSRect(x: rightEdge - w, y: line1.midY - 9, width: w, height: 18)
            lvl.color.withAlphaComponent(0.20).setFill()
            capsule(box).fill()
            lvl.color.withAlphaComponent(0.75).setStroke()
            let c = capsule(box); c.lineWidth = 1; c.stroke()
            drawString(txt, in: NSRect(x: box.minX, y: box.midY - 6.5, width: box.width, height: 13),
                       size: 9.5, weight: .bold, color: lvl.color, align: .center)
            rightEdge -= w + 8
        }
        let when = whenText
        if !when.isEmpty {
            // Même rectangle que l'expéditeur : le texte étant dessiné
            // depuis le haut, les deux lignes partent du même bord.
            let dw = min(textWidth(when, size: 10, weight: .medium) + 4, 96)
            drawString(when,
                       in: NSRect(x: rightEdge - dw, y: line1.minY, width: dw, height: line1.height),
                       size: 10, weight: .medium, color: TH.dim(0.40), align: .right)
            rightEdge -= dw + 10
        }

        drawString(senderText,
                   in: NSRect(x: x, y: line1.minY, width: max(60, rightEdge - x), height: line1.height),
                   size: 12.5, weight: message.unread ? .bold : .semibold, color: TH.text)

        // L'objet et l'aperçu courent sur toute la largeur : la réserve de
        // la date ne vaut que pour la première ligne, et l'objet héritait
        // d'une largeur amputée pour rien.
        var wide = r.width - 14 - x
        if !message.attachments.isEmpty {
            drawSymbol("paperclip", center: NSPoint(x: r.width - 20, y: line2.midY),
                       size: 10.5, weight: .semibold, color: TH.dim(0.45))
            wide -= 20
        }
        drawString(message.subject.isEmpty ? "(sans objet)" : message.subject,
                   in: NSRect(x: x, y: line2.minY, width: max(60, wide), height: line2.height),
                   size: 11.5, weight: message.unread ? .semibold : .regular,
                   color: TH.dim(message.unread ? 0.78 : 0.62))

        // Le type, en petit à droite de l'aperçu : discret, mais il dit
        // pourquoi un message se trouve dans tel onglet.
        let catW = textWidth(message.category.label, size: 9, weight: .semibold) + 16
        let catBox = NSRect(x: r.width - 14 - catW, y: line3.minY, width: catW, height: 14)
        message.category.color.withAlphaComponent(0.16).setFill()
        capsule(catBox).fill()
        drawString(message.category.label,
                   in: NSRect(x: catBox.minX, y: catBox.minY + 1, width: catBox.width, height: 12),
                   size: 9, weight: .semibold,
                   color: message.category.color.withAlphaComponent(0.85), align: .center)

        let preview = previewText
        if !preview.isEmpty {
            drawString(preview,
                       in: NSRect(x: x, y: line3.minY, width: max(60, catBox.minX - 10 - x),
                                  height: line3.height),
                       size: 10.5, weight: .regular, color: TH.dim(0.34))
        }
    }
}

final class MailPanelView: NSView {
    private let hero: HeroHeader
    private var unreadTile: StatTile!
    private var riskTile: StatTile!
    private var stateTile: StatTile!
    private var threatCard: NSView!
    private var threatTitle: NSTextField!
    private var threatBody: NSTextField!
    private var isolateBtn: GlassButton!
    private var replyBtn: GlassButton!
    private var modeSeg: SegmentedBar!
    private var bodyScrollView: NSScrollView!
    private var mode = 0                  // 0 boîte · 1 lecture · 2 rédaction
    /// Le lecteur, dans son propre panneau. Créé à la première ouverture.
    private var reader: MailReaderWindow?
    private var deleteBtn: GlassButton!
    // ── Tri et sélection ──
    private var catSeg: SegmentedBar!
    private var selectBtn: GlassButton!
    /// « Tout sélectionner » : visible en mode sélection.
    private var selectAllBtn: GlassButton!
    /// 0 = tous, sinon `MailCategory(rawValue: filter - 1)`.
    private var filter = 0
    private var selecting = false
    /// Posé par le bouton « Actualiser » : saute le sondage et impose le
    /// relevé complet, car il doit aussi voir ce que le sondage ne détecte
    /// pas — une suppression faite depuis un autre appareil, par exemple.
    private var forceFullSync = false
    /// Les UID cochés. Un ensemble, parce que la liste se reconstruit à
    /// chaque filtre et que les coches doivent survivre au tri.
    private var checked: Set<String> = []
    private var selected: MailMessage?
    private var lastMessages: [MailMessage] = []
    /// Tout ce que le serveur a rendu, y compris ce qui est masqué.
    private var lastMessagesAll: [MailMessage] = []
    /// Le relevé en cours a été demandé par « Actualiser » : BUDs travaille.
    private var userSync = false
    /// Les derniers messages lus, pour l'agent de cybersécurité.
    var recentMessages: [MailMessage] { lastMessages }
    private var replyRef: String = ""
    private var listHost = NSView(frame: .zero)
    private let scroll = NSScrollView(frame: .zero)
    private var rows: [NSView] = []
    private var toField: NSTextField!
    private var subjectField: NSTextField!
    private var bodyView: NSTextView!
    private var statusLabel: NSTextField!
    private var accountLabel: NSTextField!

    var onStatus: ((String) -> Void)?
    /// L'humeur de BUDs pendant et après une opération réseau réelle.
    var onMood: ((BudExpression, TimeInterval) -> Void)?
    /// Le message ouvert, dans le panneau même.
    private var inline: MailInlineReader!
    /// La fiche de décision sur les messages signalés.
    private var review: MailReviewSheet?
    private var toBox: PillField!
    private var subjectBox: PillField!
    /// Les boutons du bas, rangés par contexte.
    private var actionButtons: [String: GlassButton] = [:]
    /// Retirés de l'affichage : mis à la corbeille (ou en cours), le temps
    /// que le serveur ne les rende plus.
    private var masked: Set<String> = []
    /// Ceux dont la suppression est encore en route.
    private var deleting: Set<String> = []
    /// Le dernier compte de non-lus donné par le serveur.
    private var serverUnread = 0
    /// Un message dangereux qui n'était pas là au relevé précédent.
    var onDanger: ((Int) -> Void)?
    var fromAddress: () -> String = { "" }
    var onAccountChange: ((String) -> Void)?
    /// « Plein écran » : le BUD Workspace.
    var onFullScreen: (() -> Void)?

    /// Branche le panneau sur la synchronisation de fond : quand du
    /// courrier arrive pendant qu'on fait autre chose, la liste se met à
    /// jour toute seule au lieu d'attendre un clic sur « Actualiser ».
    func followBackgroundSync() {
        MailSync.shared.onUpdate = { [weak self] c in
            guard let s = self, !s.selecting else { return }   // pas pendant un tri
            s.apply(c, pending: false)
        }
    }

    override init(frame: NSRect) {
        hero = HeroHeader(frame: NSRect(x: 0, y: frame.height - 92, width: frame.width, height: 92),
                          title: "Courrier", subtitle: "Vos messages non lus et un envoi rapide.")
        super.init(frame: frame)
        build()
    }
    required init?(coder: NSCoder) { fatalError() }

    private func build() {
        let W = bounds.width, H = bounds.height

        // Trois compteurs : à lire, à surveiller, et la voie utilisée.
        unreadTile = StatTile(frame: NSRect(x: W - 384, y: H - 86, width: 118, height: 78),
                              caption: "Non lus", hint: "réception")
        riskTile = StatTile(frame: NSRect(x: W - 256, y: H - 86, width: 118, height: 78),
                            caption: "Suspects", hint: "analyse locale")
        stateTile = StatTile(frame: NSRect(x: W - 128, y: H - 86, width: 118, height: 78),
                             caption: "Voie", hint: "—")
        [unreadTile, riskTile, stateTile].forEach { addSubview($0) }
        let full = GlassButton(frame: NSRect(x: W - 384 - 44, y: H - 63, width: 34, height: 32),
                               title: "", icon: "arrow.up.left.and.arrow.down.right", compact: true)
        full.toolTip = "Plein écran : le BUD Workspace (⌘⌃F)"
        full.onClick = { [weak self] _ in self?.onFullScreen?() }
        addSubview(full)

        // Deux modes plutôt qu'un empilement : la liste et le formulaire
        // se disputaient 570 pt et se retrouvaient tous deux à l'étroit.
        // Chacun occupe maintenant toute la hauteur disponible.
        modeSeg = SegmentedBar(frame: NSRect(x: 0, y: 436, width: W, height: 36),
                               items: [SegmentedBar.Item(title: "Boîte", icon: "tray.full.fill"),
                                       SegmentedBar.Item(title: "Rédiger", icon: "square.and.pencil")],
                               selected: 0)
        modeSeg.onSelect = { [weak self] i in self?.setMode(i) }
        addSubview(modeSeg)

        // ── Barre de types, façon Mail ──
        //
        //  « Tous » en premier et sélectionné par défaut : un classement
        //  qui cache du courrier dès l'ouverture serait un piège. On range,
        //  on ne masque pas.
        catSeg = SegmentedBar(frame: NSRect(x: 0, y: 396, width: W - 112, height: 32),
                              items: [SegmentedBar.Item(title: "Tous", icon: nil),
                                      SegmentedBar.Item(title: "Principal", icon: nil),
                                      SegmentedBar.Item(title: "Transactions", icon: nil),
                                      SegmentedBar.Item(title: "Mises à jour", icon: nil),
                                      SegmentedBar.Item(title: "Promotions", icon: nil)],
                              selected: 0)
        catSeg.onSelect = { [weak self] i in
            self?.filter = i
            self?.rebuildList()
            self?.updateSelectionStatus()
        }
        addSubview(catSeg)

        selectBtn = GlassButton(frame: NSRect(x: W - 104, y: 396, width: 104, height: 32),
                                title: "Sélection", icon: "checklist", compact: true)
        selectBtn.onClick = { [weak self] _ in self?.toggleSelecting() }
        addSubview(selectBtn)

        selectAllBtn = GlassButton(frame: NSRect(x: W - 104 - 8 - 150, y: 396, width: 150, height: 32),
                                   title: "Tout sélectionner", icon: "checkmark.circle", compact: true)
        selectAllBtn.toolTip = "Coche tous les messages de l'onglet affiché (⌘A)"
        selectAllBtn.onClick = { [weak self] _ in self?.toggleSelectAll() }
        selectAllBtn.isHidden = true
        addSubview(selectAllBtn)

        // Les trois modes partagent le même cadre bas, à 66, pour que la
        // bascule ne décale rien à l'écran.
        scroll.frame = NSRect(x: 0, y: 134, width: W, height: 252)
        scroll.hasVerticalScroller = true
        scroll.scrollerStyle = .overlay
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.autohidesScrollers = true
        scroll.documentView = listHost
        addSubview(scroll)

        // Carte de verdict du message sélectionné.
        threatCard = mkCard(self, NSRect(x: 0, y: 66, width: W, height: 60), radius: 13, alpha: 0.07)
        threatTitle = mkLabel("Sélectionnez un message pour voir son analyse.",
                              NSRect(x: 14, y: 36, width: W - 130, height: 16), 11.5, .semibold, alpha: 0.72)
        threatCard.addSubview(threatTitle)
        threatBody = NSTextField(frame: NSRect(x: 14, y: 8, width: W - 130, height: 28))
        threatBody.isBezeled = false
        threatBody.drawsBackground = false
        threatBody.isEditable = false
        threatBody.isSelectable = true
        threatBody.font = NSFont.systemFont(ofSize: 10.5)
        threatBody.textColor = TH.dim(0.50)
        threatBody.lineBreakMode = .byWordWrapping
        threatBody.cell?.usesSingleLineMode = false
        threatBody.cell?.wraps = true
        threatBody.maximumNumberOfLines = 2
        ThemeRegistry.shared.register(threatBody, alpha: 0.50)
        threatCard.addSubview(threatBody)

        isolateBtn = GlassButton(frame: NSRect(x: W - 110, y: 12, width: 96, height: 34),
                                 title: "Isoler", icon: "tray.and.arrow.down.fill")
        isolateBtn.destructive = true
        isolateBtn.enabledFlag = false
        isolateBtn.onClick = { [weak self] _ in self?.quarantineSelected() }
        threatCard.addSubview(isolateBtn)

        // Destinataire et objet en pilules : même hauteur et même rayon que
        // les boutons, sans le cadre gris d'AppKit.
        toBox = PillField(frame: NSRect(x: 0, y: 392, width: W * 0.44, height: 34),
                          placeholder: "Destinataire", symbol: "person.fill")
        subjectBox = PillField(frame: NSRect(x: W * 0.44 + 10, y: 392, width: W * 0.56 - 10, height: 34),
                               placeholder: "Objet", symbol: "text.alignleft")
        toField = toBox.field
        subjectField = subjectBox.field
        [toBox, subjectBox].forEach { addSubview($0!) }

        accountLabel = mkLabel("", NSRect(x: 2, y: 374, width: W - 4, height: 14), 10, .regular, alpha: 0.38)
        addSubview(accountLabel)

        let bodyScroll = NSScrollView(frame: NSRect(x: 0, y: 66, width: W, height: 300))
        bodyScrollView = bodyScroll
        bodyScroll.hasVerticalScroller = true
        bodyScroll.scrollerStyle = .overlay
        bodyScroll.drawsBackground = false
        bodyScroll.borderType = .noBorder
        bodyScroll.wantsLayer = true
        bodyScroll.layer?.cornerRadius = Radius.l
        bodyScroll.layer?.masksToBounds = true
        let big: CGFloat = 1_000_000
        let tv = NSTextView(frame: NSRect(x: 0, y: 0, width: W, height: 300))
        tv.allowsUndo = true   // ⌘Z / ⇧⌘Z
        tv.minSize = NSSize(width: 0, height: 300)
        tv.maxSize = NSSize(width: big, height: big)
        tv.isVerticallyResizable = true
        tv.autoresizingMask = [.width]
        tv.textContainer?.containerSize = NSSize(width: W, height: big)
        tv.textContainer?.widthTracksTextView = true
        tv.drawsBackground = true
        tv.backgroundColor = TH.fill(0.06)
        tv.textColor = TH.text
        tv.insertionPointColor = TH.text
        tv.font = NSFont.systemFont(ofSize: 12.5)
        tv.isRichText = false
        tv.textContainerInset = NSSize(width: 10, height: 10)
        bodyScroll.documentView = tv
        bodyView = tv
        addSubview(bodyScroll)


        statusLabel = mkLabel("", NSRect(x: 0, y: 46, width: W, height: 16), 10.5, .regular, alpha: 0.45, .center)
        addSubview(statusLabel)

        // Les boutons d'action, chacun à la largeur de son libellé : à
        // largeur égale, « Supprimer » ne tenait pas et devenait « Supprim… ».
        // Ils se rangent ensuite selon le mode (voir `layoutActions`).
        let specs: [(String, String, String, () -> Void)] = [
            ("send", "Envoyer", "paperplane.fill", { [weak self] in self?.send() }),
            ("mail", "Ouvrir dans Mail", "envelope", { [weak self] in self?.composeExternally() }),
            ("reply", "Répondre", "arrowshape.turn.up.left.fill", { [weak self] in self?.reply() }),
            ("delete", "Supprimer", "trash.fill", { [weak self] in self?.deleteSelected() }),
            ("analyze", "Analyser", "shield.lefthalf.filled", { [weak self] in self?.analyzeAll() }),
            ("account", "Compte", "person.crop.circle", { [weak self] in self?.accountDialog() }),
            ("refresh", "Actualiser", "arrow.clockwise", { [weak self] in
                guard let s = self else { return }
                s.forceFullSync = true
                s.statusLabel.stringValue = "Relevé complet…"
                s.onMood?(.working, 30)
                s.userSync = true
                s.refresh()
            })
        ]
        for sp in specs {
            let b = GlassButton(frame: NSRect(x: 0, y: 4, width: 100, height: 34), title: sp.1, icon: sp.2)
            b.frame.size.width = b.idealWidth()
            b.onClick = { _ in sp.3() }
            addSubview(b)
            actionButtons[sp.0] = b
        }
        actionButtons["send"]?.prominent = true
        replyBtn = actionButtons["reply"]
        replyBtn.enabledFlag = false
        deleteBtn = actionButtons["delete"]
        deleteBtn.enabledFlag = false
        deleteBtn.destructive = true

        // Le lecteur intégré, au-dessus de la liste.
        inline = MailInlineReader(frame: NSRect(x: 0, y: 66, width: W, height: 320))
        inline.isHidden = true
        inline.onClose = { [weak self] in self?.closeInline() }
        inline.onCollapse = { [weak self] _ in self?.layoutInline(animated: true) }
        inline.onIsolate = { [weak self] m in
            self?.select(m)
            self?.quarantineSelected()
        }
        inline.onStatus = { [weak self] msg in self?.statusLabel.stringValue = msg }
        addSubview(inline)
        setMode(0)
    }

    /// Bascule entre consulter et rédiger. Les deux jeux de vues occupent
    /// la même bande d'écran, on les montre à tour de rôle.
    /// Deux modes : la boîte, ou la rédaction. La lecture a quitté les
    /// onglets pour son propre panneau.
    ///
    /// Les vues de chaque mode sont **listées**, et l'on montre les unes en
    /// cachant les autres à partir de ces listes. L'ancienne version
    /// masquait vue par vue, à la main — et en avait oublié deux, la barre
    /// des types et le bouton de sélection, qui restaient affichés
    /// par-dessus l'en-tête du lecteur. Un mode qui cache des vues une à
    /// une est un mode qui en oubliera une.
    private func setMode(_ i: Int) {
        mode = i
        modeSeg.selected = i
        let box = (i == 0)

        let boxViews: [NSView?] = [scroll, threatCard, catSeg, selectBtn]
        let writeViews: [NSView?] = [toBox, subjectBox, bodyScrollView, accountLabel]
        boxViews.forEach { $0?.isHidden = !box }
        if selectAllBtn != nil && catSeg != nil { layoutSelectionBar() }
        writeViews.forEach { $0?.isHidden = box }
        inline?.isHidden = true
        if box, inline?.message != nil { layoutInline(animated: false) }
        layoutActions()

        if !box { window?.makeFirstResponder(toField.stringValue.isEmpty ? toField : bodyView) }
    }

    /// Ouvre un message en lecture. Appelé au clic sur une ligne : lire
    /// est ce qu'on veut faire d'un courriel, et il serait étrange de
    /// devoir viser un onglet pour y arriver.
    /// Ouvre un message dans son panneau. La liste reste derrière, et
    /// l'on peut lire sans perdre sa place.
    /// Ouvre un message dans le lecteur (depuis le tiroir du Workspace).
    func openMessage(_ m: MailMessage) { open(m) }

    private func open(_ m: MailMessage) {
        select(m)
        inline.show(m)
        inline.setCollapsed(false)
        layoutInline(animated: true)
        window?.makeFirstResponder(inline)
        guard !m.uid.isEmpty, MailRouter.gmailReady, MailContentCache.shared.get(m.uid) == nil else { return }

        // La version complète — HTML, jeu de caractères, images —, depuis le
        // serveur. BUDs travaille pendant ; le texte déjà connu s'affiche en
        // attendant.
        let uid = m.uid
        onMood?(.working, 20)
        statusLabel.stringValue = "Mise en page du message…"
        MailContentCache.shared.load(uid) { [weak self] c in
            guard let s = self else { return }
            guard s.inline.message?.uid == uid else { return }
            if let c = c {
                s.inline.setContent(c)
                s.statusLabel.stringValue = ""
                s.onMood?(.neutral, 0.5)
            } else if m.readableBody.isEmpty {
                // Rien en cache ni en texte : le corps seul, par l'ancien chemin.
                DispatchQueue.global(qos: .userInitiated).async {
                    let fetched = MailRouter.body(uid: uid)
                    DispatchQueue.main.async {
                        guard s.inline.message?.uid == uid else { return }
                        if let f = fetched, !f.isEmpty {
                            var filled = m
                            filled.snippet = f
                            s.inline.setText(filled.readableBody)
                            s.statusLabel.stringValue = ""
                            s.onMood?(.neutral, 0.5)
                        } else {
                            s.inline.setText("✕ Échec : le corps de ce message n'a pas pu être rapatrié.")
                            s.statusLabel.stringValue = "✕ Échec du rapatriement du message."
                            s.onMood?(.sad, 3)
                        }
                    }
                }
            } else {
                s.statusLabel.stringValue = "Version complète indisponible : texte seul affiché."
                s.onMood?(.neutral, 0.5)
            }
        }
    }

    /// Place le lecteur selon son état : déplié, il prend la place de la
    /// liste et de la carte d'analyse ; replié, celle de la carte seule.
    private func layoutInline(animated: Bool) {
        guard mode == 0, inline.message != nil else { return }
        let W = bounds.width
        let folded = inline.collapsed
        let target = folded ? NSRect(x: 0, y: 66, width: W, height: MailInlineReader.headerHeight + 4)
                            : NSRect(x: 0, y: 66, width: W, height: 320)
        threatCard.isHidden = true
        scroll.isHidden = !folded
        if inline.isHidden {
            inline.frame = target
            inline.alphaValue = 0
            inline.isHidden = false
        }
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = animated ? Motion.base : 0
            ctx.timingFunction = Motion.enter
            inline.animator().frame = target
            inline.animator().alphaValue = 1
        }
    }

    private func closeInline() {
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = Motion.base
            inline.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            guard let s = self else { return }
            s.inline.isHidden = true
            s.inline.alphaValue = 1
            s.inline.forgetMessage()
            guard s.mode == 0 else { return }
            s.scroll.isHidden = false
            s.threatCard.isHidden = false
        })
        window?.makeFirstResponder(nil)
    }

    /// Les boutons du bas selon le contexte : on rédige, on envoie ; on lit
    /// la boîte, on répond, supprime, analyse. Ce qui ne sert pas au mode
    /// en cours n'est pas affiché — un « Envoyer » vert au-dessus de la
    /// liste ne disait pas ce qu'il enverrait.
    private func layoutActions() {
        let W = bounds.width
        let left = mode == 0 ? ["reply", "delete"] : ["send", "mail"]
        let right = mode == 0 ? ["analyze", "refresh", "account"] : ["account"]
        actionButtons.values.forEach { $0.isHidden = true }
        var x: CGFloat = 0
        for k in left {
            guard let b = actionButtons[k] else { continue }
            b.frame.origin = NSPoint(x: x, y: 4)
            b.isHidden = false
            x += b.frame.width + 8
        }
        x = W
        for k in right.reversed() {
            guard let b = actionButtons[k] else { continue }
            x -= b.frame.width
            b.frame.origin = NSPoint(x: x, y: 4)
            b.isHidden = false
            x -= 8
        }
    }

    /// Le panneau de lecture, créé à la première ouverture et réutilisé
    /// ensuite : en ouvrir un par message laisserait l'écran couvert.
    private func readerWindow() -> MailReaderWindow {
        if let r = reader { return r }
        let r = MailReaderWindow()
        r.onReply = { [weak self] m in
            self?.select(m)
            self?.reply()
        }
        r.onDelete = { [weak self] m in
            self?.select(m)
            self?.confirmSwipeDelete(m)
        }
        r.onQuarantine = { [weak self] m in
            self?.select(m)
            self?.quarantineSelected()
        }
        r.onSend = { [weak self] m, subject, body in
            self?.sendReply(to: m, subject: subject, body: body)
        }
        reader = r
        return r
    }

    // ═══════════════════════════════════════════════════════════
    //  Répondre à la voix
    //
    //  « Hey Bud, réponds au mail de Free. » Trois choses
    //  séparées : retrouver le message, en rapatrier le corps,
    //  et proposer une réponse. Rien ne part tout seul — le
    //  tiroir s'ouvre, et il faut valider puis envoyer.
    // ═══════════════════════════════════════════════════════════

    /// Le message auquel « le mail de X » fait référence.
    ///
    /// Le plus récent dont l'expéditeur, le domaine ou l'objet contient le
    /// nom dit. Trois rangs de priorité, parce que « Free » peut être un
    /// nom affiché, un domaine, ou un mot de l'objet — et dans cet ordre
    /// de certitude décroissante.
    func findBySpokenName(_ spoken: String) -> MailMessage? {
        let want = MailReader.fold(spoken)
        guard want.count >= 2 else { return nil }
        let pool = lastMessages

        if let m = pool.first(where: { MailReader.fold($0.shortSender).contains(want) }) {
            return m
        }
        if let m = pool.first(where: { MailReader.fold($0.address).contains(want) }) {
            return m
        }
        return pool.first { MailReader.fold($0.subject).contains(want) }
    }

    /// Ouvre le tiroir de réponse pré-rempli pour ce message.
    func composeReply(to m: MailMessage, status: ((String) -> Void)? = nil) {
        // Les mêmes gardes qu'au clic. Une phrase dite à voix haute ne doit
        // pas ouvrir une porte que la souris n'ouvre pas : répondre confirme
        // à l'expéditeur que l'adresse est active, et c'est précisément ce
        // qu'un message de hameçonnage cherche.
        if m.threat.level == .dangerous {
            let a = NSAlert()
            a.messageText = "Répondre à un message dangereux ?"
            a.informativeText = "BUD a relevé : \(m.threat.summary)\n\n"
                + "Répondre confirme à l'expéditeur que votre adresse est active."
            a.addButton(withTitle: "Annuler")
            a.addButton(withTitle: "Répondre quand même")
            NSApp.activate(ignoringOtherApps: true)
            guard a.runModal() == .alertSecondButtonReturn else {
                status?("Réponse annulée.")
                return
            }
        }
        select(m)
        let r = readerWindow()
        r.show(m)
        let style = StyleLearner.load()

        if !m.readableBody.isEmpty {
            r.compose(m, body: m.readableBody, style: style)
            status?("Réponse proposée. Validez, puis envoyez.")
            return
        }
        // Sans le corps, la proposition serait aveugle : on le rapatrie
        // d'abord, hors du fil principal.
        guard !m.uid.isEmpty, MailRouter.gmailReady else {
            r.compose(m, body: m.subject, style: style)
            status?("Réponse proposée depuis l'objet seul : le corps n'est pas disponible.")
            return
        }
        r.setBody("Chargement du message…")
        let uid = m.uid
        DispatchQueue.global(qos: .userInitiated).async {
            let fetched = MailRouter.body(uid: uid) ?? ""
            DispatchQueue.main.async { [weak self] in
                guard let s = self, let win = s.reader, win.message?.uid == uid else { return }
                var filled = m
                if !fetched.isEmpty {
                    filled.snippet = fetched
                    if let i = s.lastMessages.firstIndex(where: { $0.uid == uid }) {
                        s.lastMessages[i].snippet = fetched
                    }
                    s.selected = filled
                    win.show(filled)
                }
                win.compose(filled, body: filled.readableBody.isEmpty ? filled.subject
                                                                      : filled.readableBody,
                            style: style)
                status?("Réponse proposée. Validez, puis envoyez.")
            }
        }
    }

    private func sendReply(to m: MailMessage, subject: String, body: String) {
        let from = MailRouter.account
        onStatus?("Envoi en cours…")
        var dest = m.address
        if !m.replyTo.isEmpty && m.threat.level == .clean {
            let r = MailGuard.address(in: m.replyTo)
            if r.contains("@") { dest = r }
        }
        DispatchQueue.global(qos: .userInitiated).async {
            let result = MailRouter.send(to: dest, subject: subject, body: body,
                                         mailFrom: from, inReplyTo: m.messageID)
            DispatchQueue.main.async { [weak self] in
                self?.onStatus?(result)
                // Une réponse envoyée est un exemple de plus de votre
                // façon d'écrire : on la verse au profil sans attendre le
                // prochain relevé du dossier des envois.
                if result.lowercased().contains("envoyé") {
                    StyleLearner.absorbOne(body)
                }
            }
        }
    }

    /// Met le message sélectionné à la corbeille du compte. Rien n'est
    /// effacé : le serveur le garde, et il se reprend depuis la corbeille.
    private func deleteSelected() {
        // En mode sélection, le bouton agit sur tout ce qui est coché.
        if selecting && !checked.isEmpty { trash(Array(checked)); return }
        guard let m = selected else {
            statusLabel.stringValue = "Choisissez d'abord un message."
            return
        }
        trash([m.uid])
    }

    // ═══════════ Suppression sans attente ═══════════
    //
    //  Les messages quittent la liste au clic, et la commande IMAP part
    //  en fond. Le serveur a le dernier mot : s'il refuse, ou si la
    //  connexion tombe, ils reviennent à leur place et l'erreur réelle
    //  s'affiche. Rien n'est annoncé comme supprimé avant sa réponse.

    private func trash(_ uids: [String]) {
        let ids = uids.filter { !$0.isEmpty }
        guard !ids.isEmpty, MailRouter.gmailReady else {
            statusLabel.stringValue = "La suppression demande un compte relié — par Mail.app, BUD ne fait que lire."
            return
        }
        let set = Set(ids)
        // Ce qu'on retire, avec sa place, pour pouvoir le rendre.
        let removed = lastMessages.enumerated().filter { set.contains($0.element.uid) }
        masked.formUnion(set)
        deleting.formUnion(set)
        checked.subtract(set)
        if let m = inline.message, set.contains(m.uid) { closeInline() }
        if let m = selected, set.contains(m.uid) { clearSelection() }
        rebuildList(lastMessages.filter { !set.contains($0.uid) })
        updateUnreadTile()
        updateSelectionStatus()

        let n = ids.count
        statusLabel.stringValue = n == 1 ? "Mise à la corbeille…" : "Mise à la corbeille de \(n) messages…"
        onMood?(.working, 30)
        DispatchQueue.global(qos: .userInitiated).async {
            let err = MailRouter.trash(ids)
            DispatchQueue.main.async { [weak self] in
                guard let s = self else { return }
                s.deleting.subtract(set)
                if let e = err {
                    // Le serveur n'a rien fait : tout revient, à sa place.
                    s.masked.subtract(set)
                    var list = s.lastMessages
                    for (i, m) in removed.sorted(by: { $0.offset < $1.offset })
                        where !list.contains(where: { $0.uid == m.uid }) {
                        list.insert(m, at: min(i, list.count))
                    }
                    s.rebuildList(list)
                    s.updateUnreadTile()
                    s.statusLabel.stringValue = "✕ Échec : \(e)"
                    s.onStatus?("✕ Échec de la suppression")
                    s.onMood?(.sad, 4)
                } else {
                    s.statusLabel.stringValue = n == 1 ? "Message mis à la corbeille."
                                                       : "\(n) messages mis à la corbeille."
                    s.onStatus?(n == 1 ? "1 message à la corbeille" : "\(n) messages à la corbeille")
                    s.onMood?(.happy, 2.5)
                    if s.selecting && s.checked.isEmpty { s.toggleSelecting() }
                }
            }
        }
    }

    private func clearSelection() {
        selected = nil
        replyBtn?.enabledFlag = false
        deleteBtn?.enabledFlag = selecting && !checked.isEmpty
        isolateBtn?.enabledFlag = false
        threatTitle?.stringValue = "Sélectionnez un message pour voir son analyse."
        threatTitle?.textColor = TH.dim(0.72)
        threatBody?.stringValue = ""
    }

    /// Les non-lus du serveur, moins ceux qu'on vient de retirer.
    private func updateUnreadTile() {
        let gone = lastMessagesAll.filter { masked.contains($0.uid) && $0.unread }.count
        let n = max(0, serverUnread - gone)
        unreadTile.set("\(n)", hint: n == 0 ? "boîte à jour" : "à lire")
    }

    // ── Sélection d'un message ──

    // ═══════════ Sélection multiple ═══════════

    private func toggleSelecting() {
        selecting.toggle()
        if !selecting { checked.removeAll() }
        selectBtn.selected = selecting
        selectBtn.title = selecting ? "Terminer" : "Sélection"
        layoutSelectionBar()
        updateSelectionStatus()
        rebuildList()
    }

    /// Les messages de l'onglet affiché qu'on peut cocher.
    private var shownSelectable: [MailMessage] {
        let shown = filter == 0 ? lastMessages : lastMessages.filter { $0.category.rawValue == filter - 1 }
        return shown.filter { !$0.uid.isEmpty }
    }

    /// Tout cocher, ou tout décocher si tout l'est déjà — dans l'onglet
    /// affiché seulement : « Promotions » puis « Tout sélectionner » ne
    /// coche pas le courrier principal.
    private func toggleSelectAll() {
        if !selecting { toggleSelecting() }
        let ids = Set(shownSelectable.map { $0.uid })
        guard !ids.isEmpty else {
            statusLabel.stringValue = MailRouter.gmailReady ? "Aucun message dans cet onglet."
                                                            : "La sélection demande un compte relié."
            return
        }
        if ids.isSubset(of: checked) { checked.subtract(ids) } else { checked.formUnion(ids) }
        for r in rows {
            guard let row = r as? MailRow else { continue }
            row.checked = checked.contains(row.message.uid)
        }
        updateSelectionStatus()
    }

    /// La barre des catégories laisse la place au bouton « Tout
    /// sélectionner » en mode sélection.
    private func layoutSelectionBar() {
        guard selectAllBtn != nil, catSeg != nil else { return }
        let W = bounds.width
        selectAllBtn.isHidden = !selecting || mode != 0
        catSeg.frame.size.width = selecting ? W - 112 - 158 : W - 112
        catSeg.needsDisplay = true
    }

    /// ⌘A dans la boîte : tout sélectionner (hors champ de texte).
    override func performKeyEquivalent(with e: NSEvent) -> Bool {
        if mode == 0, !isHidden, e.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
           e.charactersIgnoringModifiers == "a", !(window?.firstResponder is NSText),
           review == nil, inline.isHidden {
            if !selecting { toggleSelecting() }
            let ids = Set(shownSelectable.map { $0.uid })
            if !ids.isSubset(of: checked) { toggleSelectAll() }
            return true
        }
        return super.performKeyEquivalent(with: e)
    }

    private func toggleCheck(_ m: MailMessage) {
        guard !m.uid.isEmpty else {
            statusLabel.stringValue = "Ce message n'a pas d'identifiant — "
                + "la sélection demande un compte relié."
            return
        }
        if checked.contains(m.uid) { checked.remove(m.uid) } else { checked.insert(m.uid) }
        for r in rows {
            guard let row = r as? MailRow, row.message.uid == m.uid else { continue }
            row.checked = checked.contains(m.uid)
        }
        updateSelectionStatus()
    }

    private func updateSelectionStatus() {
        guard selecting else {
            deleteBtn?.enabledFlag = selected != nil
            statusLabel?.stringValue = ""
            return
        }
        let n = checked.count
        deleteBtn?.enabledFlag = n > 0
        let all = !shownSelectable.isEmpty && Set(shownSelectable.map { $0.uid }).isSubset(of: checked)
        selectAllBtn?.title = all ? "Tout désélectionner" : "Tout sélectionner"
        selectAllBtn?.iconName = all ? "circle" : "checkmark.circle"
        statusLabel?.stringValue = n == 0
            ? "Cochez les messages à supprimer, ou « Tout sélectionner »."
            : (n == 1 ? "1 message sélectionné." : "\(n) messages sélectionnés\(all ? " (tous ceux de l'onglet)" : "").")
    }

    /// Un balayage est vite fait, et parfois fait sans le vouloir : la
    /// suppression demande donc confirmation, alors que « Répondre » part
    /// directement — répondre ne détruit rien.
    private func confirmSwipeDelete(_ m: MailMessage) {
        let a = NSAlert()
        a.messageText = "Mettre ce message à la corbeille ?"
        a.informativeText = "\(m.shortSender) — \(m.subject.isEmpty ? "(sans objet)" : m.subject)\n\n"
            + "Il part dans la corbeille du compte, d'où vous pouvez le reprendre."
        a.addButton(withTitle: "Mettre à la corbeille")
        a.addButton(withTitle: "Annuler")
        a.alertStyle = .warning
        if a.runModal() == .alertFirstButtonReturn { deleteSelected() }
    }

    private func select(_ m: MailMessage) {
        selected = m
        replyBtn.enabledFlag = true
        deleteBtn.enabledFlag = !m.uid.isEmpty && MailRouter.gmailReady
        isolateBtn.enabledFlag = !m.uid.isEmpty && MailRouter.gmailReady
        for r in rows { (r as? MailRow)?.selected = (r as? MailRow)?.message.uid == m.uid }

        if mode == 0 && (inline?.isHidden ?? true) { threatCard.isHidden = false }
        let lvl = m.threat.level
        threatTitle.stringValue = "\(lvl.label) · \(m.shortSender) · \(m.address)"
        threatTitle.textColor = lvl == .clean ? TH.dim(0.72) : lvl.color
        var detail = m.threat.summary
        if !m.attachments.isEmpty {
            detail += "  —  pièces jointes : " + m.attachments.joined(separator: ", ")
        }
        threatBody.stringValue = detail
    }

    /// Prépare une réponse : objet préfixé, corps cité, et le Message-ID
    /// d'origine conservé pour que le fil reste groupé chez le destinataire.
    private func reply() {
        guard let m = selected else {
            statusLabel.stringValue = "Choisissez d'abord un message dans la liste."
            return
        }
        if m.threat.level == .dangerous {
            let a = NSAlert()
            a.messageText = "Répondre à un message dangereux ?"
            a.informativeText = "BUD a relevé : \(m.threat.summary)\n\n"
                + "Répondre confirme à l'expéditeur que votre adresse est active."
            a.addButton(withTitle: "Annuler")
            a.addButton(withTitle: "Répondre quand même")
            NSApp.activate(ignoringOtherApps: true)
            guard a.runModal() == .alertSecondButtonReturn else { return }
        }

        // Le Reply-To prime sur le From quand il est légitime ; s'il
        // pointe ailleurs, l'analyse l'a déjà signalé et on garde le From.
        var dest = m.address
        if !m.replyTo.isEmpty && m.threat.level == .clean {
            let r = MailGuard.address(in: m.replyTo)
            if r.contains("@") { dest = r }
        }
        toField.stringValue = dest
        let subj = m.subject.trimmingCharacters(in: .whitespaces)
        subjectField.stringValue = subj.lowercased().hasPrefix("re:") ? subj : "Re: \(subj)"

        let quoted = m.readableBody
            .split(separator: "\n", omittingEmptySubsequences: false)
            .prefix(18)
            .map { "> " + $0.trimmingCharacters(in: .whitespaces) }
            .joined(separator: "\n")
        bodyView.string = "\n\nLe \(m.date), \(m.shortSender) a écrit :\n" + quoted
        bodyView.setSelectedRange(NSRange(location: 0, length: 0))
        replyRef = m.messageID
        setMode(1)
        window?.makeFirstResponder(bodyView)
        statusLabel.stringValue = "Réponse préparée pour \(dest)."
    }

    private func quarantineSelected() {
        guard let m = selected, !m.uid.isEmpty else { return }
        let a = NSAlert()
        a.messageText = "Isoler ce message ?"
        a.informativeText = "« \(m.subject) » de \(m.address) sera déplacé vers le dossier "
            + "des indésirables de votre compte. Rien n'est supprimé : vous pourrez l'y retrouver.\n\n"
            + m.threat.summary
        a.addButton(withTitle: "Isoler")
        a.addButton(withTitle: "Annuler")
        NSApp.activate(ignoringOtherApps: true)
        guard a.runModal() == .alertFirstButtonReturn else { return }

        statusLabel.stringValue = "Déplacement en cours…"
        let uid = m.uid
        onMood?(.working, 30)
        DispatchQueue.global(qos: .userInitiated).async {
            let err = MailRouter.quarantine([uid])
            DispatchQueue.main.async { [weak self] in
                guard let s = self else { return }
                if let e = err {
                    s.statusLabel.stringValue = "✕ Échec : \(e)"
                    s.onMood?(.sad, 4)
                } else {
                    s.statusLabel.stringValue = "Message isolé dans les indésirables."
                    s.onStatus?("Message isolé")
                    s.onMood?(.happy, 2.5)
                    if s.inline.message?.uid == uid { s.closeInline() }
                    s.masked.insert(uid)
                    s.clearSelection()
                    s.rebuildList(s.lastMessages.filter { $0.uid != uid })
                    s.refresh()
                }
            }
        }
    }

    /// Analyse complète : la boîte de réception, puis les fichiers déjà
    /// téléchargés. Le second volet interroge Gatekeeper, qui connaît les
    /// signatures qu'une heuristique ignore.
    private func analyzeAll() { openReview() }

    /// La fiche de décision : les messages signalés, ce qu'on sait de leurs
    /// expéditeurs, et vos choix. Rien n'est fait sans votre clic.
    func openReview() {
        review?.removeFromSuperview()
        // Réanalyse d'abord : vos décisions de confiance ont pu changer.
        reanalyze()
        let flagged = lastMessages.filter { $0.threat.level != .clean }
            .sorted { $0.threat.score > $1.threat.score }
        guard !flagged.isEmpty else {
            statusLabel.stringValue = "Aucun message signalé parmi les \(lastMessages.count) de la boîte."
            onMood?(.happy, 2)
            return
        }
        if mode != 0 { setMode(0) }
        let sheet = MailReviewSheet(frame: bounds, items: flagged, inbox: lastMessagesAll.isEmpty ? lastMessages : lastMessagesAll)
        sheet.autoresizingMask = [.width, .height]
        sheet.onClose = { [weak self] in
            self?.review?.removeFromSuperview()
            self?.review = nil
        }
        sheet.onStatus = { [weak self] t in self?.statusLabel.stringValue = t }
        sheet.onRemoved = { [weak self] uids in
            self?.applyRemoved(uids)
            SecurityAgent.current?.update(removing: uids)
        }
        sheet.onTrustChanged = { [weak self] in
            self?.trustChanged()
            SecurityAgent.current?.update()
        }
        addSubview(sheet, positioned: .above, relativeTo: nil)
        review = sheet
    }

    /// Des messages ont quitté la boîte (bloqués, supprimés ailleurs : fiche
    /// de décision, popover du Flux).
    func applyRemoved(_ uids: Set<String>) {
        masked.formUnion(uids)
        checked.subtract(uids)
        if let m = inline?.message, uids.contains(m.uid) { closeInline() }
        rebuildList(lastMessages.filter { !uids.contains($0.uid) })
        updateUnreadTile()
    }

    /// La confiance ou le blocage a changé : verdicts relus.
    func trustChanged() {
        reanalyze()
        rebuildList(lastMessages)
    }

    /// Ouvre un message dans la lecture intégrée (« Voir dans Courrier »).
    func reveal(uid: String) {
        review?.removeFromSuperview()
        review = nil
        if mode != 0 { setMode(0) }
        guard let m = (lastMessagesAll.isEmpty ? lastMessages : lastMessagesAll).first(where: { $0.uid == uid }) else {
            statusLabel.stringValue = "Ce message n'est plus dans la boîte."
            return
        }
        open(m)
    }

    /// Recalcule le verdict de chaque message (après un changement de
    /// confiance ou de blocage).
    private func reanalyze() {
        lastMessages = lastMessages.map { var m = $0; m.threat = MailGuard.analyze(m); return m }
        lastMessagesAll = lastMessagesAll.map { var m = $0; m.threat = MailGuard.analyze(m); return m }
    }

    private func isolate(_ uids: [String]) {
        let clean = uids.filter { !$0.isEmpty }
        guard !clean.isEmpty else { return }
        statusLabel.stringValue = "Isolement de \(clean.count) message(s)…"
        DispatchQueue.global(qos: .userInitiated).async {
            let err = MailRouter.quarantine(clean)
            DispatchQueue.main.async { [weak self] in
                guard let s = self else { return }
                s.statusLabel.stringValue = err ?? "\(clean.count) message(s) isolés."
                if err == nil { s.onStatus?("\(clean.count) message(s) isolés"); s.refresh() }
            }
        }
    }

    /// Fenêtre unique pour relier un compte : Google en un clic, ou
    /// mot de passe d'application si vous préférez.
    private func accountDialog() {
        let auth = GmailAuth.shared
        let a = NSAlert()
        a.messageText = "Compte de messagerie"
        a.informativeText = auth.isConnected
            ? "Connecté à \(auth.email) par Google OAuth."
            : (MailRouter.appPassword != nil
               ? "Connecté à \(MailRouter.account) par mot de passe d'application."
               : "Reliez votre compte Google, ou utilisez un mot de passe d'application. "
                 + "Pour tout faire depuis votre téléphone, passez par l'onglet Téléphone (⌘⌥P).")

        let v = NSView(frame: NSRect(x: 0, y: 0, width: 420, height: 176))
        func label(_ t: String, _ y: CGFloat) {
            let l = NSTextField(labelWithString: t)
            l.frame = NSRect(x: 0, y: y, width: 420, height: 14)
            l.font = NSFont.systemFont(ofSize: 10.5, weight: .semibold)
            l.textColor = .secondaryLabelColor
            v.addSubview(l)
        }
        label("IDENTIFIANT CLIENT GOOGLE (application de bureau)", 162)
        let idField = NSTextField(frame: NSRect(x: 0, y: 132, width: 420, height: 24))
        idField.placeholderString = "xxxxx.apps.googleusercontent.com"
        idField.stringValue = auth.clientID
        v.addSubview(idField)

        label("CODE SECRET CLIENT — facultatif avec PKCE", 110)
        let secretField = NSSecureTextField(frame: NSRect(x: 0, y: 80, width: 420, height: 24))
        secretField.placeholderString = "GOCSPX-… (laissez vide si non requis)"
        secretField.stringValue = auth.clientSecret
        v.addSubview(secretField)

        label("OU MOT DE PASSE D'APPLICATION", 58)
        let mailField = NSTextField(frame: NSRect(x: 0, y: 28, width: 210, height: 24))
        mailField.placeholderString = "adresse@gmail.com"
        mailField.stringValue = MailRouter.account
        let passField = NSSecureTextField(frame: NSRect(x: 218, y: 28, width: 202, height: 24))
        passField.placeholderString = "16 caractères"
        [mailField, passField].forEach { v.addSubview($0) }

        let note = NSTextField(labelWithString: "Les identifiants sont rangés dans le trousseau macOS, jamais sur disque.")
        note.frame = NSRect(x: 0, y: 4, width: 420, height: 16)
        note.font = NSFont.systemFont(ofSize: 10)
        note.textColor = .tertiaryLabelColor
        v.addSubview(note)
        a.accessoryView = v

        a.addButton(withTitle: "Connexion Google")
        a.addButton(withTitle: "Mot de passe d'app")
        a.addButton(withTitle: auth.isConnected || MailRouter.appPassword != nil ? "Déconnecter" : "Fermer")
        a.addButton(withTitle: "Annuler")

        NSApp.activate(ignoringOtherApps: true)
        let choice = a.runModal()

        switch choice {
        case .alertFirstButtonReturn:
            let id = idField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            guard id.contains("apps.googleusercontent.com") else {
                statusLabel.stringValue = "Collez l'identifiant client Google (…apps.googleusercontent.com)."
                return
            }
            auth.clientID = id
            auth.clientSecret = secretField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            startGoogleFlow()
        case .alertSecondButtonReturn:
            connectAppPassword(mail: mailField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines),
                               pass: passField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines))
        case .alertThirdButtonReturn:
            if auth.isConnected || MailRouter.appPassword != nil { disconnectAll() }
        default:
            break
        }
    }

    private func startGoogleFlow() {
        statusLabel.stringValue = "Votre navigateur s'ouvre pour le consentement Google…"
        onStatus?("Autorisation Google en cours")
        GoogleOAuth.authorize(clientID: GmailAuth.shared.clientID,
                              clientSecret: GmailAuth.shared.clientSecret) { [weak self] tokens, err in
            guard let s = self else { return }
            guard let t = tokens, !t.email.isEmpty else {
                s.statusLabel.stringValue = "Connexion Google échouée : \(err ?? "inconnu")"
                s.onStatus?("Google refusé")
                return
            }
            GmailAuth.shared.store(t)
            s.onAccountChange?(t.email)
            s.statusLabel.stringValue = "Connecté à \(t.email) — lecture et envoi directs."
            s.onStatus?("Gmail connecté")
            s.refresh()
        }
    }

    private func connectAppPassword(mail: String, pass: String) {
        guard mail.contains("@") else {
            statusLabel.stringValue = "Indiquez votre adresse Gmail complète."
            return
        }
        guard pass.count >= 12 else {
            statusLabel.stringValue = "Le mot de passe d'application fait 16 caractères."
            return
        }
        statusLabel.stringValue = "Vérification auprès de Gmail…"
        DispatchQueue.global(qos: .userInitiated).async {
            let err = GmailClient.testLogin(user: mail, password: pass)
            DispatchQueue.main.async { [weak self] in
                guard let s = self else { return }
                if let e = err {
                    s.statusLabel.stringValue = e
                    s.onStatus?(e)
                    return
                }
                BudKeychain.set(GmailClient.normalizedPassword(pass), account: mail)
                MailRouter.account = mail
                s.onAccountChange?(mail)
                s.statusLabel.stringValue = "Compte connecté, mot de passe dans le trousseau."
                s.onStatus?("Gmail connecté")
                s.refresh()
            }
        }
    }

    private func disconnectAll() {
        GmailAuth.shared.disconnect()
        if !MailRouter.account.isEmpty {
            BudKeychain.delete(MailRouter.account)
            MailRouter.account = ""
        }
        onAccountChange?("")
        statusLabel.stringValue = "Compte déconnecté. BUD repasse par Mail.app."
        refresh()
    }

    func refresh() {
        toBox?.applyTheme()
        subjectBox?.applyTheme()
        inline?.applyTheme()
        let installed = MailBridge.mailAppInstalled()
        let running = MailBridge.mailRunning()
        let gmail = MailRouter.gmailReady

        accountLabel.stringValue = MailRouter.oauthReady
            ? "Google OAuth · \(GmailAuth.shared.email) · jetons dans le trousseau"
            : (gmail ? "Mot de passe d'application · \(MailRouter.account)"
                     : "Aucun compte relié — bouton Compte pour connecter Google.")

        stateTile.set(MailRouter.sourceLabel == "Mail.app"
                        ? (running ? "Mail.app" : (installed ? "Fermé" : "Absent"))
                        : MailRouter.sourceLabel,
                      hint: MailRouter.oauthReady ? "OAuth 2.0"
                          : (gmail ? "IMAP/SMTP" : (running ? "via Mail" : "ouvrez Mail")))

        guard gmail || running else {
            unreadTile.set("—", hint: "aucune source")
            riskTile.set("—", hint: "analyse locale")
            hero.set(subtitle: "Connectez votre compte Gmail, ou ouvrez Mail.", trailing: "")
            rebuildList([])
            return
        }

        // D'abord ce qu'on sait déjà. La boîte s'affiche instantanément
        // avec le dernier état connu, au lieu d'une liste vide pendant que
        // le serveur répond. C'est le changement qui se remarque le plus.
        let known = MailSync.shared.warmUp()
        if !known.messages.isEmpty {
            apply(known, pending: true)
        } else {
            unreadTile.set("…", hint: "lecture en cours")
            riskTile.set("…", hint: "analyse")
        }

        // Puis la mise à jour, hors du fil principal. Le sondage décide
        // s'il faut un relevé complet ; si rien n'a bougé, rien n'est
        // redessiné et l'affichage ne scintille pas.
        MailSync.shared.sync(force: forceFullSync) { [weak self] c, err in
            guard let s = self else { return }
            s.forceFullSync = false
            if let e = err {
                s.statusLabel.stringValue = s.userSync ? "✕ Échec : \(e)" : e
                if s.userSync { s.userSync = false; s.onMood?(.sad, 3) }
            }
            s.apply(c, pending: false)
        }
    }

    /// Peint la boîte à partir d'un état connu.
    ///
    /// `pending` dit que cet état vient du cache et qu'une vérification est
    /// en cours : les tuiles le signalent, sans faire disparaître la liste.
    private func apply(_ c: MailSync.Cached, pending: Bool) {
        lastMessagesAll = c.messages
        serverUnread = c.unread
        // Un message retiré ne revient pas avec un relevé : on l'oublie
        // seulement quand le serveur ne le rend plus, et que sa suppression
        // n'est plus en route.
        if !pending {
            let present = Set(c.messages.map { $0.uid })
            masked = masked.filter { deleting.contains($0) || present.contains($0) }
        }
        let gone = c.messages.filter { masked.contains($0.uid) && $0.unread }.count
        let n = max(0, c.unread - gone)
        var c = c
        c.messages = c.messages.filter { !masked.contains($0.uid) }
        if !pending && userSync {
            userSync = false
            onMood?(.happy, 2)
        }
        unreadTile.set("\(n)", hint: pending ? "vérification…"
                                            : (n == 0 ? "boîte à jour" : "à lire"))
        hero.set(subtitle: n <= 0 ? "Rien à lire pour l'instant · \(c.source)"
                                  : "\(n) message(s) non lus · \(c.source)",
                 trailing: n > 0 ? "\(n) non lus" : "")
        let danger = c.messages.filter { $0.threat.level == .dangerous }.count
        let suspect = c.messages.filter { $0.threat.level == .suspect }.count
        riskTile.set(danger > 0 ? "\(danger)" : "\(suspect)",
                     hint: danger > 0 ? "dangereux" : (suspect > 0 ? "suspects" : "rien à signaler"))
        // On ne reconstruit la liste que si elle a changé : redessiner
        // soixante cartes identiques ferait sauter le défilement et
        // perdrait la sélection pour rien.
        let sameSet = c.messages.count == lastMessages.count
            && zip(c.messages, lastMessages).allSatisfy { $0.uid == $1.uid && $0.unread == $1.unread }
        if !sameSet || lastMessages.isEmpty { rebuildList(c.messages) }
    }

    /// Reconstruit avec les messages déjà en mémoire — pour un changement
    /// de filtre ou l'entrée en mode sélection, qui ne demandent pas de
    /// retourner interroger le serveur.
    private func rebuildList() { rebuildList(lastMessages) }

    private func rebuildList(_ msgs: [MailMessage]) {
        rows.forEach { $0.removeFromSuperview() }
        rows.removeAll()
        ThemeRegistry.shared.prune()

        // Un message dangereux qui n'était pas là au relevé précédent :
        // c'est un fait nouveau, et c'est ce qui fâche BUD. On compare aux
        // UID connus plutôt qu'au nombre, sinon supprimer un message
        // dangereux et en recevoir un autre passerait inaperçu.
        let hadDanger = Set(lastMessages.filter { $0.threat.level == .dangerous }.map { $0.uid })
        let newDanger = msgs.filter { $0.threat.level == .dangerous && !hadDanger.contains($0.uid) }
        lastMessages = msgs
        if !newDanger.isEmpty { onDanger?(newDanger.count) }
        // Les premiers messages sont préparés en fond, sur une connexion :
        // les ouvrir est ensuite instantané.
        if MailRouter.gmailReady {
            MailContentCache.shared.prefetch(msgs.prefix(8).map { $0.uid })
        }

        // Le filtre ne change que ce qu'on voit : `lastMessages` garde tout,
        // sans quoi passer sur « Promotions » puis « Tous » aurait perdu le
        // reste de la boîte jusqu'au prochain relevé.
        let shown: [MailMessage] = filter == 0
            ? msgs
            : msgs.filter { $0.category.rawValue == filter - 1 }

        let W = scroll.bounds.width - 6
        // 68 pt, dont 6 d'écart entre les cartes : il faut trois lignes —
        // expéditeur, objet, aperçu — là où 52 n'en tenaient que deux, et
        // encore collées l'une à l'autre.
        let rowH: CGFloat = 68
        let totalH = max(scroll.bounds.height, CGFloat(shown.count) * rowH)
        listHost.frame = NSRect(x: 0, y: 0, width: W, height: totalH)

        if shown.isEmpty {
            let why: String
            if !(MailRouter.gmailReady || MailBridge.mailRunning()) {
                why = "Aucune source de courrier."
            } else if filter != 0 && !msgs.isEmpty {
                why = "Rien dans « \(MailCategory(rawValue: filter - 1)?.label ?? "") »."
            } else {
                why = "Boîte vide."
            }
            let l = mkLabel(why, NSRect(x: 0, y: totalH / 2 - 10, width: W, height: 20),
                            12, .medium, alpha: 0.35, .center)
            listHost.addSubview(l)
            rows.append(l)
            return
        }
        for (i, m) in shown.enumerated() {
            let y = totalH - CGFloat(i + 1) * rowH + 6
            let row = MailRow(frame: NSRect(x: 0, y: y, width: W, height: rowH - 6), message: m)
            row.picking = selecting
            row.checked = checked.contains(m.uid) && !m.uid.isEmpty
            row.onSelect = { [weak self] msg in
                guard let s = self else { return }
                // En mode sélection, un clic coche au lieu d'ouvrir : on
                // est venu trier, pas lire.
                if s.selecting { s.toggleCheck(msg) } else { s.open(msg) }
            }
            row.onSwipeDelete = { [weak self] msg in
                self?.select(msg)
                self?.confirmSwipeDelete(msg)
            }
            row.onSwipeReply = { [weak self] msg in
                self?.select(msg)
                self?.reply()
            }
            listHost.addSubview(row)
            rows.append(row)
        }
        // On garde la sélection après un rafraîchissement.
        if let sel = selected, let again = msgs.first(where: { $0.uid == sel.uid && !sel.uid.isEmpty }) {
            select(again)
        } else {
            selected = nil
            replyBtn?.enabledFlag = false
            isolateBtn?.enabledFlag = false
            threatTitle?.stringValue = "Sélectionnez un message pour voir son analyse."
            threatTitle?.textColor = TH.dim(0.72)
            threatBody?.stringValue = ""
            threatCard?.isHidden = (mode != 0) || !(inline?.isHidden ?? true)
        }
    }

    private func send() {
        let to = toField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard to.contains("@") else {
            statusLabel.stringValue = "Indiquez une adresse de destinataire valide."
            return
        }
        let subject = subjectField.stringValue
        let body = bodyView.string
        let a = NSAlert()
        a.messageText = "Envoyer ce message ?"
        a.informativeText = "À : \(to)\nObjet : \(subject.isEmpty ? "(aucun)" : subject)"
            + "\nVoie : " + (MailRouter.gmailReady
                               ? "\(MailRouter.sourceLabel) (\(MailRouter.activeAddress))"
                               : "Mail.app")
        a.addButton(withTitle: "Envoyer")
        a.addButton(withTitle: "Annuler")
        NSApp.activate(ignoringOtherApps: true)
        guard a.runModal() == .alertFirstButtonReturn else { return }

        statusLabel.stringValue = "Envoi en cours…"
        onMood?(.working, 60)
        let from = fromAddress()
        let ref = replyRef
        DispatchQueue.global(qos: .userInitiated).async {
            let res = MailRouter.send(to: to, subject: subject, body: body,
                                      mailFrom: from, inReplyTo: ref)
            DispatchQueue.main.async { [weak self] in
                let ok = res.hasPrefix("Message envoyé")
                self?.statusLabel.stringValue = ok ? res : "✕ Échec : \(res)"
                self?.onStatus?(ok ? res : "✕ Échec de l'envoi")
                self?.onMood?(ok ? .happy : .sad, ok ? 2.5 : 4)
                if ok {
                    self?.toField.stringValue = ""
                    self?.subjectField.stringValue = ""
                    self?.bodyView.string = ""
                    self?.replyRef = ""
                    self?.setMode(0)
                }
            }
        }
    }

    private func composeExternally() {
        MailBridge.compose(to: toField.stringValue, subject: subjectField.stringValue, body: bodyView.string)
        statusLabel.stringValue = "Brouillon ouvert dans votre client de messagerie."
    }

    /// Pré-remplit la fenêtre depuis le chat.
    func prefill(to: String, subject: String, body: String) {
        toField.stringValue = to
        subjectField.stringValue = subject
        bodyView.string = body
    }
}
