import Cocoa

// ═══════════════════════════════════════════════════════════
//  La personnalité de BUD
//
//  Trois pièces :
//
//  • UserProfile — ce que BUD sait de vous, parce que vous le
//    lui avez dit : prénom, tutoiement ou vouvoiement, ville,
//    anniversaire, métier, ce que vous aimez ou non, vos
//    proches, ce que vous lui avez demandé de retenir. Rien
//    n'est deviné, rien ne quitte le Mac (persona.json, lisible
//    par vous seul) ; « oublie tout ce que tu sais de moi »
//    l'efface, après confirmation.
//
//  • Conversation — le fil en cours : le dernier sujet (pour
//    comprendre « et demain ? » après la météo), la question
//    que BUD vient de poser (« et vous ? », « je règle la météo
//    sur Lyon ? »), les tournures déjà employées.
//
//  • SocialBrain — ce qui se dit entre deux personnes : se
//    saluer, se présenter, remercier, complimenter, s'excuser,
//    dire comment on va, rire, se quitter. Il passe avant les
//    domaines : « merci pour la météo » est un remerciement, pas
//    une nouvelle demande de météo. Mêlé à une demande
//    (« bonsoir, quel temps fait-il ? »), il salue puis laisse
//    la demande suivre son chemin.
//
//  Varier sans radoter : chaque catégorie a plusieurs
//  tournures, et les deux dernières employées sont écartées.
//  Le prénom revient parfois, jamais à chaque phrase.
//
//  Ce que BUD n'est pas : une IA générative. Il comprend des
//  tournures courantes et apprend ce que vous lui dites ; il ne
//  converse pas librement sur n'importe quel sujet, et quand il
//  ne comprend pas, il le dit.
// ═══════════════════════════════════════════════════════════

enum Address: String, Codable { case tu, vous }

struct UserProfile: Codable {
    var name = ""
    var address = Address.vous
    var city = ""
    /// « 12 mars », et « 03-12 » pour le reconnaître le jour venu.
    var birthday = ""
    var birthdayKey = ""
    var job = ""
    var likes: [String] = []
    var dislikes: [String] = []
    /// « couleur » → « bleu »
    var favorites: [String: String] = [:]
    /// « chien » → « Rex », « femme » → « Sarah »
    var relations: [String: String] = [:]
    /// « retiens que … »
    var notes: [String] = []
    var firstMet = Date()
    var lastSeen = Date.distantPast
    var lastGreeting = Date.distantPast
    var thanks = 0
    var askedName = false

    init() {}

    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        let z = UserProfile()
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? z.name
        address = try c.decodeIfPresent(Address.self, forKey: .address) ?? z.address
        city = try c.decodeIfPresent(String.self, forKey: .city) ?? z.city
        birthday = try c.decodeIfPresent(String.self, forKey: .birthday) ?? z.birthday
        birthdayKey = try c.decodeIfPresent(String.self, forKey: .birthdayKey) ?? z.birthdayKey
        job = try c.decodeIfPresent(String.self, forKey: .job) ?? z.job
        likes = try c.decodeIfPresent([String].self, forKey: .likes) ?? z.likes
        dislikes = try c.decodeIfPresent([String].self, forKey: .dislikes) ?? z.dislikes
        favorites = try c.decodeIfPresent([String: String].self, forKey: .favorites) ?? z.favorites
        relations = try c.decodeIfPresent([String: String].self, forKey: .relations) ?? z.relations
        notes = try c.decodeIfPresent([String].self, forKey: .notes) ?? z.notes
        firstMet = try c.decodeIfPresent(Date.self, forKey: .firstMet) ?? z.firstMet
        lastSeen = try c.decodeIfPresent(Date.self, forKey: .lastSeen) ?? z.lastSeen
        lastGreeting = try c.decodeIfPresent(Date.self, forKey: .lastGreeting) ?? z.lastGreeting
        thanks = try c.decodeIfPresent(Int.self, forKey: .thanks) ?? z.thanks
        askedName = try c.decodeIfPresent(Bool.self, forKey: .askedName) ?? z.askedName
    }

    var knowsAnything: Bool {
        !name.isEmpty || !city.isEmpty || !birthday.isEmpty || !job.isEmpty || !likes.isEmpty
            || !dislikes.isEmpty || !favorites.isEmpty || !relations.isEmpty || !notes.isEmpty
    }
}

final class BudPersona {
    static let shared = BudPersona()
    private(set) var profile = UserProfile()
    private let url = budSupportDir.appendingPathComponent("persona.json")

    private init() {
        if let d = try? Data(contentsOf: url) {
            let dec = JSONDecoder()
            dec.dateDecodingStrategy = .iso8601
            if let p = try? dec.decode(UserProfile.self, from: d) { profile = p }
        }
    }

    func update(_ change: (inout UserProfile) -> Void) {
        change(&profile)
        save()
    }

    func forgetAll() {
        let first = profile.firstMet
        profile = UserProfile()
        profile.firstMet = first
        save()
    }

    private func save() {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        enc.dateEncodingStrategy = .iso8601
        guard let d = try? enc.encode(profile) else { return }
        try? d.write(to: url, options: .atomic)
        // Ce que vous dites de vous ne regarde que vous.
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}

// ═══════════════════════════════════════════════════════════
//  Le fil de la conversation
// ═══════════════════════════════════════════════════════════

final class Conversation {
    static let shared = Conversation()

    private(set) var lastDomain: IntentDomain?
    private var lastDomainAt = Date.distantPast
    private(set) var turn = 0

    /// BUD vient de demander « et vous ? ».
    var awaitingMood = false
    /// BUD vient de demander votre prénom.
    var awaitingName = false
    private var awaitingAt = Date.distantPast

    /// Une proposition en attente d'un oui ou d'un non.
    private var pendingYes: (() -> String)?
    private var pendingNo: (() -> String)?
    private var pendingAt = Date.distantPast
    /// Vrai le temps d'un tour : le chat ajoute alors « Oui » et « Non ».
    private(set) var offerJustMade = false

    /// L'humeur que la réponse doit donner à BUD.
    private var mood: (BudMood, TimeInterval)?

    /// Les tournures employées récemment, par catégorie.
    private var recent: [String: [Int]] = [:]
    private var lastNameTurn = -10

    func newTurn() {
        turn += 1
        offerJustMade = false
        if Date().timeIntervalSince(awaitingAt) > 180 { awaitingMood = false; awaitingName = false }
    }

    func noteDomain(_ d: IntentDomain) { lastDomain = d; lastDomainAt = Date() }

    /// Le sujet en cours, s'il est récent (cinq minutes).
    var recentDomain: IntentDomain? {
        Date().timeIntervalSince(lastDomainAt) < 300 ? lastDomain : nil
    }

    func expect(mood: Bool = false, name: Bool = false) {
        awaitingMood = mood
        awaitingName = name
        awaitingAt = Date()
    }

    func offer(yes: @escaping () -> String, no: @escaping () -> String) {
        pendingYes = yes
        pendingNo = no
        pendingAt = Date()
        offerJustMade = true
    }

    /// La réponse à « oui » ou « non », s'il y avait une proposition.
    func answer(_ yes: Bool) -> String? {
        guard Date().timeIntervalSince(pendingAt) < 180, let y = pendingYes, let n = pendingNo else { return nil }
        pendingYes = nil; pendingNo = nil
        return yes ? y() : n()
    }

    var hasOffer: Bool { pendingYes != nil && Date().timeIntervalSince(pendingAt) < 180 }

    func setMood(_ m: BudMood, _ hold: TimeInterval = 2.5) { mood = (m, hold) }
    func takeMood() -> (BudMood, TimeInterval)? { defer { mood = nil }; return mood }

    // ── Varier ──

    /// Une tournure de la catégorie, en évitant les deux dernières.
    func pick(_ category: String, _ options: [String]) -> String {
        guard !options.isEmpty else { return "" }
        let used = recent[category] ?? []
        let fresh = options.indices.filter { !used.contains($0) }
        let i = (fresh.isEmpty ? Array(options.indices) : fresh).randomElement() ?? 0
        recent[category] = Array((used + [i]).suffix(min(2, max(0, options.count - 1))))
        return render(options[i])
    }

    /// Remplit un modèle :
    ///   [a|b]   a si BUD tutoie, b s'il vouvoie
    ///   {,name} « , Lahbib » de temps en temps, sinon rien
    ///   { name} « Lahbib » précédé d'une espace, même règle
    ///   {name}  le prénom, toujours (ou « vous »/« toi » s'il est inconnu)
    func render(_ template: String) -> String {
        let p = BudPersona.shared.profile
        var t = template
        if let re = try? NSRegularExpression(pattern: "\\[([^\\[\\]|]*)\\|([^\\[\\]|]*)\\]") {
            t = re.stringByReplacingMatches(in: t, range: NSRange(t.startIndex..., in: t),
                                            withTemplate: p.address == .tu ? "$1" : "$2")
        }
        // Le prénom : pas deux tours de suite, et pas à chaque fois.
        let useName = !p.name.isEmpty && turn - lastNameTurn >= 2 && Double.random(in: 0..<1) < 0.6
        if useName && (t.contains("{,name}") || t.contains("{ name}")) { lastNameTurn = turn }
        t = t.replacingOccurrences(of: "{,name}", with: useName ? ", \(p.name)" : "")
        t = t.replacingOccurrences(of: "{ name}", with: useName ? " \(p.name)" : "")
        t = t.replacingOccurrences(of: "{name}", with: p.name.isEmpty ? (p.address == .tu ? "toi" : "vous") : p.name)
        return t
    }
}

// ═══════════════════════════════════════════════════════════
//  Le cerveau social
// ═══════════════════════════════════════════════════════════

/// Ce que la couche sociale fait d'un message.
struct SocialOutcome {
    /// Une réponse complète : rien d'autre à faire.
    var reply: String?
    /// Une salutation à placer devant la réponse du domaine.
    var prefix: String?
    /// Le message, débarrassé de « Bud, » et des formules de politesse,
    /// ou réécrit d'après le contexte (« et demain ? » → « météo demain »).
    var text: String
}

final class SocialBrain {
    static let shared = SocialBrain()

    private var p: UserProfile { BudPersona.shared.profile }
    private var c: Conversation { .shared }
    private func say(_ cat: String, _ opts: [String]) -> String { c.pick(cat, opts) }

    // ─────────────────────────────────────────────────────────
    //  L'entrée
    // ─────────────────────────────────────────────────────────

    func process(_ raw0: String, actions: ChatActions) -> SocialOutcome {
        c.newTurn()
        var raw = raw0.replacingOccurrences(of: "’", with: "'").trimmingCharacters(in: .whitespacesAndNewlines)

        // « Bud, … », « Hey Bud … », « … Bud ? » : on l'interpelle par son
        // nom — c'est à lui qu'on parle, le reste est la demande.
        raw = re(raw, "^\\s*(?:hey|dis|ok|eh|hé|allez|oh)?\\s*bud\\b[\\s,!.:;-]*", "")
        raw = re(raw, "[\\s,]+bud\\s*([?!.]*)\\s*$", "$1")
        // La politesse se remarque, puis s'efface de la demande.
        let polite = has(norm(raw), ["s il te plait", "s il vous plait", "stp", "svp", "please"])
        raw = re(raw, "(?i)[,\\s]*(s'il (?:te|vous) pla[iî]t|stp|svp|please)[\\s,!.]*", " ")
            .trimmingCharacters(in: .whitespaces)

        defer { BudPersona.shared.update { $0.lastSeen = Date() } }

        let t = norm(raw)
        if t.isEmpty {
            c.setMood(.listening, 2)
            return done(say("call", ["Oui{,name} ? [Je t'écoute|Je vous écoute].",
                                     "Présent ! [Qu'est-ce que je peux faire pour toi|Que puis-je faire pour vous] ?",
                                     "Me voilà{,name}. [Dis-moi|Dites-moi] tout.",
                                     "Oui ? [Je suis tout ouïe|Je vous écoute]."]))
        }

        // Une réponse à la question que BUD vient de poser.
        if let r = answerToPending(t, raw) { return done(r) }
        // Ce que vous dites de vous.
        if let r = learn(t, raw, actions) { return done(r) }
        // Ce que vous demandez de vous, ou de lui.
        if let r = recall(t) { return done(r) }
        if let r = aboutBud(t) { return done(r) }
        // Comment vous allez.
        if let r = feelings(t) { return done(r) }
        // Remercier, complimenter, s'excuser, rire, se quitter.
        if let r = courtesy(t, raw) { return done(r) }

        // Le fil : « et demain ? » après la météo.
        var text = raw
        if let rewritten = followUp(t) { text = rewritten }

        // Saluer : seul, c'est une réponse ; avec une demande, un préambule.
        if let g = greeting(t) {
            let rest = strip(t, Self.greetWords)
            if rest.split(separator: " ").count <= 1 && !rest.contains("?") {
                if polite { c.setMood(.happy, 2) }
                return done(g.full)
            }
            return SocialOutcome(reply: nil, prefix: g.short, text: text)
        }
        if polite && Int.random(in: 0..<4) == 0 {
            return SocialOutcome(reply: nil, prefix: say("polite", ["Avec plaisir.", "Bien sûr.", "Tout de suite."]),
                                 text: text)
        }
        return SocialOutcome(reply: nil, prefix: nil, text: text)
    }

    private func done(_ r: String) -> SocialOutcome { SocialOutcome(reply: r, prefix: nil, text: "") }

    // ─────────────────────────────────────────────────────────
    //  Oui, non, et les réponses attendues
    // ─────────────────────────────────────────────────────────

    private static let yesWords: Set<String> = ["oui", "ouais", "ouai", "yes", "d accord", "dac", "ok", "okay", "vas y",
                                                "allez y", "volontiers", "bien sur", "oui merci", "carrement",
                                                "oui vas y", "oui stp", "evidemment", "avec plaisir"]
    private static let noWords: Set<String> = ["non", "non merci", "pas maintenant", "laisse tomber", "laisse",
                                               "annule", "nope", "pas besoin", "plus tard", "non c est bon"]

    private func answerToPending(_ t: String, _ raw: String) -> String? {
        if c.hasOffer {
            if Self.yesWords.contains(t) { return c.answer(true) }
            if Self.noWords.contains(t) { return c.answer(false) }
        }
        // Le prénom, juste après qu'il a été demandé : « Lahbib », « c'est Lahbib ».
        if c.awaitingName {
            let words = raw.replacingOccurrences(of: "c'est ", with: "", options: .caseInsensitive)
                .trimmingCharacters(in: CharacterSet(charactersIn: " .!?,")).split(separator: " ")
            if (1...2).contains(words.count), words.allSatisfy({ $0.allSatisfy { $0.isLetter || $0 == "-" || $0 == "'" } }),
               !Self.yesWords.contains(t), !Self.noWords.contains(t) {
                c.expect()
                return rememberName(words.joined(separator: " "))
            }
        }
        // « Bien, et toi ? » juste après « et vous ? »
        if c.awaitingMood {
            if let r = moodAnswer(t) { c.expect(); return r }
        }
        return nil
    }

    // ─────────────────────────────────────────────────────────
    //  Apprendre
    // ─────────────────────────────────────────────────────────

    private func learn(_ t: String, _ raw: String, _ actions: ChatActions) -> String? {
        // Le prénom.
        if let m = match("\\b(?:je m'?appelle|mon (?:pr[ée]nom|nom) (?:c'est|est)|appelle[- ]moi|moi c'est|tu peux m'appeler|vous pouvez m'appeler)\\s+([A-Za-zÀ-ÿ'-]+(?:\\s+[A-ZÀ-Ý][A-Za-zÀ-ÿ'-]+)?)", raw),
           !["comment", "qui", "quoi", "pas"].contains(norm(m[1])) {
            return rememberName(m[1])
        }
        // Tutoyer, vouvoyer.
        if has(t, ["tutoie moi", "tu peux me tutoyer", "on se tutoie", "tutoyons nous", "tu peux me dire tu"]) {
            BudPersona.shared.update { $0.address = .tu }
            c.setMood(.happy, 2)
            return say("tutoie", ["D'accord, on se tutoie{,name} !", "Avec plaisir, c'est plus simple comme ça.",
                                  "Ça marche, je te tutoie désormais."])
        }
        if has(t, ["vouvoie moi", "vouvoyez moi", "tu peux me vouvoyer", "on se vouvoie"]) {
            BudPersona.shared.update { $0.address = .vous }
            return say("vouvoie", ["Entendu, je vous vouvoie désormais.", "Très bien, je passe au vous."])
        }
        // La ville.
        if let m = match("\\bj'?habite (?:à|a|au|aux|en|sur)\\s+([A-Za-zÀ-ÿ' -]{2,40}?)\\s*[.!?]*$", raw)
            ?? match("\\bje vis (?:à|a|au|en)\\s+([A-Za-zÀ-ÿ' -]{2,40}?)\\s*[.!?]*$", raw) {
            let city = cap(m[1])
            BudPersona.shared.update { $0.city = city }
            c.setMood(.happy, 2)
            c.offer(yes: { actions.setWeatherCity(city) },
                    no: { [weak self] in self?.say("ok", ["D'accord, je garde la ville actuelle.", "Entendu."]) ?? "" })
            return say("city", ["\(city), noté ! [Tu veux|Voulez-vous] que je règle la météo sur \(city) ?",
                                "Je retiens : \(city). Je mets la météo de \(city) ?"])
        }
        // L'anniversaire.
        if let m = match("(?:mon anniversaire (?:est|c'est|tombe)|je suis n[ée]e? le|je fête mon anniversaire le)\\s+(?:le\\s+)?(\\d{1,2}|1er)\\s+(janvier|f[ée]vrier|mars|avril|mai|juin|juillet|ao[uû]t|septembre|octobre|novembre|d[ée]cembre)", raw) {
            let day = m[1] == "1er" ? 1 : (Int(m[1]) ?? 0)
            let months = ["janvier", "fevrier", "mars", "avril", "mai", "juin", "juillet", "aout", "septembre",
                          "octobre", "novembre", "decembre"]
            if (1...31).contains(day), let mi = months.firstIndex(of: norm(m[2])) {
                let label = "\(day == 1 ? "1er" : String(day)) \(m[2].lowercased())"
                BudPersona.shared.update {
                    $0.birthday = label
                    $0.birthdayKey = String(format: "%02d-%02d", mi + 1, day)
                }
                c.setMood(.happy, 2.5)
                return say("bday", ["Le \(label), c'est noté{,name} ! Je n'oublierai pas.",
                                    "\(label.capitalizingFirst()) : je le garde en mémoire. Ce jour-là, je [te|vous] le souhaiterai."])
            }
        }
        // Le métier.
        if let m = match("\\b(?:je travaille (?:comme|en tant que)|je suis de métier|mon (?:métier|travail|boulot|job) (?:c'est|est))\\s+([^.!?]{2,50})", raw) {
            let job = m[1].trimmingCharacters(in: .whitespaces)
            BudPersona.shared.update { $0.job = job }
            return say("job", ["\(job.capitalizingFirst()), c'est noté. Je ferai de mon mieux pour [t'aider|vous aider].",
                               "Je retiens : \(job). Intéressant !"])
        }
        if let m = match("\\bje travaille ((?:chez|dans|à|a)\\s+[^.!?]{2,50})", raw) {
            let place = m[1].trimmingCharacters(in: .whitespaces)
            BudPersona.shared.update { $0.job = "travaille " + place }
            return say("job2", ["Noté : [tu travailles|vous travaillez] \(place).",
                                "Je retiens où [tu travailles|vous travaillez]."])
        }
        // Les proches et les animaux : « mon chien s'appelle Rex ».
        if let m = match("\\b(mon|ma|mes) ([A-Za-zÀ-ÿ-]+) s'appellen?t\\s+([A-Za-zÀ-ÿ' -]{2,40}?)\\s*[.!?]*$", raw) {
            let who = m[2].lowercased(), nm = cap(m[3])
            BudPersona.shared.update { $0.relations[who] = nm }
            c.setMood(.happy, 2)
            return say("rel", ["\(nm), c'est un joli nom ! Je retiens : [ton|votre] \(who) s'appelle \(nm).",
                               "Enchanté, \(nm) ! Je m'en souviendrai."])
        }
        // Les préférés : « ma couleur préférée est le bleu ».
        if let m = match("\\b(?:mon|ma) ([A-Za-zÀ-ÿ-]+(?: [A-Za-zÀ-ÿ-]+)?) pr[ée]f[ée]r[ée]e? (?:est|c'est)\\s+([^.!?]{1,50})", raw) {
            let what = m[1].lowercased(), val = m[2].trimmingCharacters(in: .whitespaces)
            BudPersona.shared.update { $0.favorites[what] = val }
            c.setMood(.happy, 2)
            let masc = m[0].lowercased().hasPrefix("mon ")
            let fav = masc ? "préféré" : "préférée"
            let pos = masc ? "[ton|votre]" : "[ta|votre]"
            return say("fav", ["\(val.capitalizingFirst()) ! Je retiens que c'est \(pos) \(what) \(fav).",
                               "Noté : \(what) \(fav), \(val)."])
        }
        // Ce qu'on n'aime pas, puis ce qu'on aime.
        if let m = match("^(?:je n'?aime pas|j'?aime pas|je d[ée]teste|j'?ai horreur (?:de|du|des))\\s+([^.!?]{2,60})", raw) {
            let x = m[1].trimmingCharacters(in: .whitespaces)
            BudPersona.shared.update { pr in
                pr.likes.removeAll { norm($0) == norm(x) }
                if !pr.dislikes.contains(where: { norm($0) == norm(x) }) { pr.dislikes.append(x) }
            }
            return say("dislike", ["Compris, pas de \(x) alors.", "C'est noté, j'éviterai \(x).",
                                   "D'accord. Chacun ses goûts{,name} !"])
        }
        if let m = match("^(?:j'?adore|j'?aime(?: beaucoup| bien| trop)?|je kiffe|je suis fan (?:de|du|des))\\s+([^.!?]{2,60})", raw),
           !norm(m[1]).hasPrefix("quand tu") {
            let x = m[1].trimmingCharacters(in: .whitespaces)
            BudPersona.shared.update { pr in
                pr.dislikes.removeAll { norm($0) == norm(x) }
                if !pr.likes.contains(where: { norm($0) == norm(x) }) { pr.likes.append(x) }
            }
            c.setMood(.happy, 2)
            return say("like", ["Ah, \(x) ! Je retiens que [tu aimes|vous aimez] ça.",
                                "Noté{,name} : \(x). Bon goût !",
                                "Je m'en souviendrai : \(x)."])
        }
        // Retenir n'importe quoi.
        if let m = match("^(?:retiens|souviens[- ]toi|rappelle[- ]toi|n'oublie pas) que\\s+(.{3,120})$", raw) {
            let fact = m[1].trimmingCharacters(in: CharacterSet(charactersIn: " .!"))
            BudPersona.shared.update { $0.notes.append(fact) }
            return say("note", ["C'est retenu.", "Noté, je m'en souviendrai.", "Je garde ça en tête{,name}."])
        }
        // Oublier.
        if has(t, ["oublie tout", "oublie moi", "oublie ce que tu sais", "efface ce que tu sais", "efface tout ce que tu sais",
                   "oublie tout ce que tu sais"]) {
            guard p.knowsAnything else { return "Je ne sais encore rien de [toi|vous] : rien à oublier.".rendered }
            c.offer(yes: {
                BudPersona.shared.forgetAll()
                Conversation.shared.setMood(.sad, 2)
                return "C'est fait : j'ai tout oublié. On recommence à zéro !"
            }, no: { "D'accord, je garde tout en mémoire." })
            return "[Tu veux|Vous voulez] vraiment que j'oublie tout ce que je sais de [toi|vous] (prénom, goûts, souvenirs) ?".rendered
        }
        if has(t, ["oublie mon nom", "oublie mon prenom"]) {
            BudPersona.shared.update { $0.name = "" }
            return "C'est oublié."
        }
        return nil
    }

    private func rememberName(_ raw: String) -> String {
        let n = cap(raw.trimmingCharacters(in: CharacterSet(charactersIn: " .!?,")))
        let had = p.name
        BudPersona.shared.update { $0.name = n; $0.askedName = true }
        c.setMood(.happy, 3)
        if !had.isEmpty && norm(had) != norm(n) {
            return say("rename", ["D'accord, je [t'appellerai|vous appellerai] \(n) désormais.", "Va pour \(n) !"])
        }
        if norm(had) == norm(n) {
            return say("samename", ["Je sais, \(n) ! Je n'oublie pas.", "Oui, je m'en souviens, \(n)."])
        }
        return say("nice", ["Enchanté, \(n) ! Moi, c'est BUD.",
                            "Ravi de faire [ta|votre] connaissance, \(n) !",
                            "\(n)… joli prénom. Je m'en souviendrai !"])
    }

    // ─────────────────────────────────────────────────────────
    //  Se souvenir
    // ─────────────────────────────────────────────────────────

    private func recall(_ t: String) -> String? {
        if has(t, ["comment je m appelle", "quel est mon nom", "quel est mon prenom", "tu connais mon nom",
                   "tu connais mon prenom", "tu sais comment je m appelle", "qui suis je", "c est quoi mon nom",
                   "tu te souviens de mon nom", "tu te souviens de mon prenom"]) {
            if p.name.isEmpty {
                c.expect(name: true)
                return say("noname", ["[Tu ne me l'as|Vous ne me l'avez] pas encore dit ! Comment [t'appelles-tu|vous appelez-vous] ?",
                                      "Je ne le sais pas encore… [tu me le dis|vous me le dites] ?"])
            }
            c.setMood(.proud, 2)
            return say("name", ["[Tu t'appelles|Vous vous appelez] \(p.name) !", "\(p.name), bien sûr !",
                                "Comment l'oublier ? \(p.name)."])
        }
        if has(t, ["que sais tu de moi", "qu est ce que tu sais de moi", "qu est ce que tu sais sur moi",
                   "que sais tu sur moi", "tu me connais", "tu te souviens de moi", "qu as tu retenu"]) {
            return summary()
        }
        if has(t, ["qu est ce que j aime", "ce que j aime", "mes gouts"]) {
            guard !p.likes.isEmpty else { return "[Tu ne m'as|Vous ne m'avez] encore rien dit de [tes|vos] goûts.".rendered }
            return "[Tu aimes|Vous aimez] " + listFr(p.likes) + "."
                + (p.dislikes.isEmpty ? "" : " Et pas trop " + listFr(p.dislikes) + ".")
        }
        if has(t, ["mon anniversaire", "quand est mon anniversaire", "c est quand mon anniversaire"]) {
            return p.birthday.isEmpty ? "[Tu ne m'as|Vous ne m'avez] pas dit quand ! C'est quel jour ?".rendered
                                      : "Le \(p.birthday) !"
        }
        if has(t, ["ou j habite", "ou est ce que j habite", "ma ville"]) {
            return p.city.isEmpty ? "[Tu ne me l'as|Vous ne me l'avez] pas dit.".rendered
                                  : "À \(p.city), [tu me l'as|vous me l'avez] dit.".rendered
        }
        return nil
    }

    private func summary() -> String {
        guard p.knowsAnything else {
            c.expect(name: p.name.isEmpty)
            return say("nothing", ["Pas grand-chose encore ! [Dis-moi|Dites-moi] comment [tu t'appelles|vous vous appelez], ce que [tu aimes|vous aimez]… je retiendrai.",
                                   "Rien pour l'instant. Commençons : quel est [ton|votre] prénom ?"])
        }
        var lines: [String] = []
        if !p.name.isEmpty { lines.append("[Tu t'appelles|Vous vous appelez] \(p.name).") }
        if !p.city.isEmpty { lines.append("[Tu habites|Vous habitez] à \(p.city).") }
        if !p.job.isEmpty { lines.append("Métier : \(p.job).") }
        if !p.birthday.isEmpty { lines.append("Anniversaire : le \(p.birthday).") }
        if !p.likes.isEmpty { lines.append("[Tu aimes|Vous aimez] " + listFr(p.likes) + ".") }
        if !p.dislikes.isEmpty { lines.append("[Tu n'aimes pas|Vous n'aimez pas] " + listFr(p.dislikes) + ".") }
        for (k, v) in p.favorites.sorted(by: { $0.key < $1.key }) { lines.append("\(k.capitalizingFirst()) préféré(e) : \(v).") }
        for (k, v) in p.relations.sorted(by: { $0.key < $1.key }) { lines.append("[Ton|Votre] \(k) : \(v).") }
        for n in p.notes.suffix(5) { lines.append("« \(n) »") }
        let days = Calendar.current.dateComponents([.day], from: p.firstMet, to: Date()).day ?? 0
        let since = days < 1 ? "depuis aujourd'hui" : "depuis \(days) jour\(days > 1 ? "s" : "")"
        c.setMood(.proud, 2)
        return ("Voici ce que je sais de [toi|vous] (on se connaît \(since)) :\n" + lines.map { "• " + $0 }.joined(separator: "\n")
                + "\nTout reste sur ce Mac. « Oublie tout ce que tu sais de moi » l'efface.").rendered
    }

    // ─────────────────────────────────────────────────────────
    //  BUD parle de lui
    // ─────────────────────────────────────────────────────────

    private func aboutBud(_ t: String) -> String? {
        if has(t, ["comment tu t appelles", "comment t appelles tu", "c est quoi ton nom", "quel est ton nom",
                   "tu t appelles comment", "ton nom", "comment vous appelez vous", "qui es tu", "t es qui", "tu es qui",
                   "presente toi", "qui etes vous"]) {
            c.setMood(.happy, 2)
            var r = say("whoami", ["Je m'appelle BUD ! Je suis [ton|votre] compagnon de bureau : je veille sur le Mac, le courrier, la maison, et je [te|vous] réponds à l'écrit comme à voix haute.",
                                   "BUD, pour [te|vous] servir{,name}. Je vis dans l'encoche de [ton|votre] Mac.",
                                   "Moi, c'est BUD. Un petit compagnon qui aime rendre service — et qu'on remercie, de temps en temps."])
            if p.name.isEmpty && !p.askedName {
                BudPersona.shared.update { $0.askedName = true }
                c.expect(name: true)
                r += " Et [toi, comment tu t'appelles|vous, comment vous appelez-vous] ?".rendered
            }
            return r
        }
        if has(t, ["tu es une ia", "es tu une ia", "t es une ia", "tu es un robot", "es tu un robot", "tu es humain",
                   "es tu humain", "tu es intelligent", "es tu intelligent", "tu es vivant", "tu es chatgpt"]) {
            return say("honest", ["Je suis un assistant qui tourne entièrement sur [ton|votre] Mac, pas une IA connectée à Internet : je comprends les tournures courantes, j'agis sur le Mac, et j'apprends ce que [tu me dis|vous me dites] de [toi|vous]. Quand je ne comprends pas, je le dis.",
                                  "Ni humain, ni grand modèle de langage : un compagnon local. Je ne sais pas tout, mais je n'envoie rien en ligne et je me souviens de ce que [tu m'apprends|vous m'apprenez]."])
        }
        if has(t, ["quel age as tu", "tu as quel age", "quel age tu as", "depuis quand tu existes"]) {
            let days = Calendar.current.dateComponents([.day], from: p.firstMet, to: Date()).day ?? 0
            return days < 1 ? "On s'est rencontrés aujourd'hui : je suis tout neuf !"
                            : "On se connaît depuis \(days) jour\(days > 1 ? "s" : "") : c'est mon âge, en quelque sorte."
        }
        if has(t, ["tu m aimes", "est ce que tu m aimes", "tu m apprecies"]) {
            c.setMood(.happy, 3)
            return say("likeme", ["Bien sûr{,name} ! C'est toujours un plaisir de [t'aider|vous aider].",
                                  "Énormément. Et [tu es|vous êtes] poli avec moi, ça compte."])
        }
        if has(t, ["tu dors", "tu es la", "t es la", "tu m entends", "tu m ecoutes", "y a quelqu un"]) {
            c.setMood(.listening, 2)
            return say("here", ["Je suis là{,name} !", "Toujours là, [je t'écoute|je vous écoute].", "Présent !"])
        }
        return nil
    }

    // ─────────────────────────────────────────────────────────
    //  Comment ça va
    // ─────────────────────────────────────────────────────────

    private static let positive = ["ca va", "bien", "tres bien", "super", "nickel", "en forme", "impeccable", "top",
                                   "pas mal", "ca roule", "tranquille", "au top", "genial", "parfait", "ca peut aller",
                                   "on fait aller", "oui"]
    private static let negative = ["pas bien", "pas trop", "bof", "mal", "fatigue", "creve", "epuise", "triste",
                                   "stresse", "deprime", "malade", "enerve", "pas top", "moyen", "pas terrible",
                                   "difficile", "dur", "nul", "la flemme", "en colere", "angoisse", "debord"]

    private func moodAnswer(_ t: String) -> String? {
        let words = t.split(separator: " ").count
        guard words <= 8 else { return nil }
        let asksBack = has(t, ["et toi", "et vous", "toi aussi", "et de ton cote"])
        if has(t, Self.negative) {
            return empathy(t)
        }
        if has(t, Self.positive) || asksBack {
            c.setMood(.happy, 2.5)
            var r = say("glad", ["Tant mieux{,name} !", "Ça fait plaisir à entendre !", "Super, alors on continue sur cette lancée !"])
            if asksBack { r += " " + say("me", ["Moi, ça va très bien, merci !", "De mon côté, tout roule.",
                                                 "Je vais bien, surtout quand on me demande !"]) }
            return r
        }
        return nil
    }

    private func empathy(_ t: String) -> String {
        c.setMood(.sad, 3)
        if has(t, ["fatigue", "creve", "epuise", "la flemme"]) {
            c.offer(yes: {
                Conversation.shared.setMood(.calm, 3)
                return "Bonne idée. [Lève-toi|Levez-vous], un verre d'eau, quelques pas… je reste discret.".rendered
            }, no: { "D'accord. Je reste là si besoin." })
            return say("tired", ["Oh… une petite pause [te|vous] ferait du bien, non ?",
                                 "La fatigue, ça se respecte{,name}. [Tu veux|Vous voulez] souffler cinq minutes ?"])
        }
        if has(t, ["stresse", "angoisse", "debord", "difficile", "dur"]) {
            return say("stress", ["Courage{,name}. Une chose à la fois : [veux-tu|voulez-vous] que je liste [tes|vos] tâches pour y voir plus clair ?",
                                  "[Respire|Respirez] un grand coup. On s'organise ? [Dis|Dites] « mes tâches »."])
        }
        if has(t, ["malade"]) {
            return say("sick", ["Oh non… [Prends soin de toi|Prenez soin de vous]{,name}, et [repose-toi|reposez-vous] si [tu peux|vous pouvez].",
                                "Bon rétablissement ! Je m'occupe du reste."])
        }
        return say("sad", ["Je suis désolé d'entendre ça{,name}. Si je peux aider, [dis-le|dites-le] moi.",
                           "Ça arrive, les jours sans. Un peu de musique, peut-être ?",
                           "Je suis là. [Tu veux|Vous voulez] en parler, ou qu'on s'occupe d'autre chose ?"])
    }

    private func feelings(_ t: String) -> String? {
        // « Comment ça va ? »
        if has(t, ["comment vas tu", "comment ca va", "comment allez vous", "ca va bud", "tu vas bien", "vous allez bien",
                   "la forme", "quoi de neuf", "ca va toi", "et toi ca va", "comment tu vas"]) || t == "ca va" {
            c.expect(mood: true)
            c.setMood(.happy, 2.5)
            return say("howru", ["Très bien, merci{,name} ! Et [toi|vous] ?",
                                 "Ça va super, [ton|votre] Mac et moi sommes en forme. Et [toi|vous], comment ça va ?",
                                 "Toujours content quand on me parle ! Et de [ton|votre] côté ?",
                                 "Au top ! Et [toi|vous], la journée se passe bien ?"])
        }
        // « Je suis fatigué », « je suis content »…
        if t.hasPrefix("je suis ") || t.hasPrefix("je me sens ") || t.hasPrefix("j ai la flemme")
            || t.hasPrefix("je m ennuie") || t.hasPrefix("j ai faim") || t.hasPrefix("ca va pas") {
            if has(t, ["faim"]) {
                return say("hungry", ["À table alors ! Les pixels attendront.", "Bon appétit d'avance{,name} !"])
            }
            if has(t, ["m ennuie"]) {
                return say("bored", ["Une blague pour passer le temps ? [Dis|Dites] « une blague ».",
                                     "On range les téléchargements ensemble ? C'est plus amusant qu'il n'y paraît."])
            }
            if has(t, Self.negative) { return empathy(t) }
            if has(t, ["content", "heureux", "heureuse", "ravi", "de bonne humeur", "en forme", "fier", "fiere", "joyeux"]) {
                c.setMood(.happy, 3)
                return say("happy", ["Génial{,name} ! Ça me rend content aussi.", "Ça fait plaisir ! [Profites-en|Profitez-en].",
                                     "Super nouvelle !"])
            }
            // « Je suis développeur », « je suis papa » : un trait de vous,
            // retenu tel quel plutôt qu'un « je n'ai pas saisi ».
            if t.hasPrefix("je suis "), t.split(separator: " ").count <= 7, !t.contains("?") {
                let rawFact = String(t.dropFirst("je suis ".count))
                BudPersona.shared.update { pr in
                    let fact = "est " + rawFact
                    if !pr.notes.contains(fact) { pr.notes.append(fact) }
                }
                return say("iam", ["Noté : [tu es|vous êtes] \(rawFact).", "Je retiens{,name}.",
                                   "Merci de me le dire, je m'en souviendrai."])
            }
        }
        return nil
    }

    // ─────────────────────────────────────────────────────────
    //  La courtoisie
    // ─────────────────────────────────────────────────────────

    private func courtesy(_ t: String, _ raw: String) -> String? {
        let words = t.split(separator: " ").count

        // Merci — « merci », « merci beaucoup », « merci pour la météo », « super, merci ».
        let thanks = t.hasPrefix("merci") || has(t, [" merci", "c est gentil", "trop gentil", "je te remercie",
                                                    "je vous remercie", "thanks", "thank you"])
            || (words <= 2 && has(t, ["super", "parfait", "top", "nickel", "impeccable", "cool", "genial", "excellent"]))
        if thanks && !t.contains("non merci") {
            BudPersona.shared.update { $0.thanks += 1 }
            let big = has(t, ["beaucoup", "mille", "infiniment", "trop", "vraiment", "genial", "parfait"])
            c.setMood(big ? .proud : .happy, 3)
            var r = say("thanks", ["Avec plaisir{,name} !", "De rien, c'est fait pour ça !", "Tout le plaisir est pour moi.",
                                   "Je [t'en prie|vous en prie] !", "Pas de quoi{,name} !", "Ravi d'avoir pu aider !",
                                   "Ça me fait plaisir !"])
            if let d = c.recentDomain, let closer = closer(for: d) { r += " " + closer }
            else if p.thanks % 10 == 0 { r += " " + "Ça fait \(p.thanks) mercis : [tu es|vous êtes] vraiment poli !".rendered }
            else if Int.random(in: 0..<3) == 0 { r += " " + say("more", ["Autre chose ?", "Je reste là si besoin.",
                                                                         "[Besoin d'autre chose|Besoin d'autre chose] ?"]) }
            return r
        }
        // Compliments.
        if has(t, ["tu es genial", "t es genial", "tu es super", "t es super", "tu es top", "t es top", "tu es le meilleur",
                   "t es le meilleur", "tu es intelligent", "t es intelligent", "tu es fort", "t es fort", "tu es gentil",
                   "t es gentil", "tu es mignon", "t es mignon", "tu es adorable", "je t aime", "je t adore", "bravo",
                   "bien joue", "bon travail", "beau travail", "tu geres", "t es un chef", "tu es un chef"]) {
            c.setMood(has(t, ["je t aime", "je t adore", "mignon", "adorable"]) ? .happy : .proud, 3.5)
            return say("compliment", ["Oh, merci{,name} ! Ça me touche.", "[Tu vas|Vous allez] me faire rougir… si je pouvais.",
                                      "Merci ! Je fais de mon mieux.", "C'est gentil ! Ça me motive pour la suite.",
                                      "Hé hé, merci{,name} !"])
        }
        // Reproches : rester poli, et chercher à faire mieux.
        if has(t, ["tu es nul", "t es nul", "tu es bete", "t es bete", "tu es idiot", "t es idiot", "tu es stupide",
                   "t es stupide", "tu es inutile", "t es inutile", "tu sers a rien", "tu comprends rien",
                   "tu ne comprends rien", "t es con", "tu es con"]) || t == "nul" {
            c.setMood(.sad, 3.5)
            return say("hurt", ["Aïe… Je ne suis pas parfait. [Dis-moi|Dites-moi] ce qui n'allait pas, je ferai mieux.",
                                "Désolé de [t'avoir|vous avoir] déçu{,name}. [Reformule|Reformulez] et je réessaie ?",
                                "Ça me rend triste… mais j'apprends. Qu'est-ce que j'aurais dû faire ?"])
        }
        // S'excuser.
        if words <= 4 && has(t, ["desole", "pardon", "excuse moi", "excusez moi", "je m excuse", "oups"]) {
            c.setMood(.wink, 2)
            return say("sorry", ["Pas de souci{,name} !", "Aucun problème.", "Ce n'est rien !"])
        }
        // Rire.
        if words <= 3 && has(t, ["haha", "hihi", "lol", "mdr", "ptdr", "hehe", "trop drole", "excellent"]) {
            c.setMood(.wink, 2.5)
            return say("laugh", ["Content de [te|vous] faire rire !", "Hé hé !", "J'ai de l'humour, parfois.",
                                 "Je savais qu'elle [te|vous] plairait !"])
        }
        // Se quitter.
        if words <= 5 && has(t, ["au revoir", "a plus", "a bientot", "a demain", "bonne journee", "bonne soiree",
                                 "ciao", "bye", "a toute", "a la prochaine", "bonne nuit", "je m en vais", "je vais dormir"]) {
            let night = has(t, ["bonne nuit", "dormir"]) || Calendar.current.component(.hour, from: Date()) >= 21
            c.setMood(night ? .sleepy : .happy, 3)
            if night {
                return say("night", ["Bonne nuit{,name} ! [Fais|Faites] de beaux rêves.", "[Dors|Dormez] bien{,name} !",
                                     "Bonne nuit ! Je veille sur le Mac."])
            }
            return say("bye", ["À bientôt{,name} !", "Bonne journée{,name} !", "À plus tard, je reste dans le coin.",
                               "Au revoir{,name}, à la prochaine !"])
        }
        // Approbations brèves, sans demande.
        if words <= 2 && has(t, ["d accord", "ok", "okay", "entendu", "ca marche", "compris", "dac"]) {
            return say("ack", ["Parfait.", "Ça marche{,name}.", "Très bien.", "Entendu."])
        }
        return nil
    }

    /// Un mot de fin qui dépend du sujet qu'on vient de traiter.
    private func closer(for d: IntentDomain) -> String? {
        guard Int.random(in: 0..<3) != 0 else { return nil }
        switch d {
        case .weather: return say("cw", ["Et [couvre-toi|couvrez-vous] si besoin !", "Bonne journée, quel que soit le ciel."])
        case .music:   return say("cm", ["Bonne écoute !", "[Profite|Profitez] bien de la musique."])
        case .focus:   return say("cf", ["Bon courage pour la concentration !", "Je [te|vous] laisse travailler."])
        case .mail:    return say("cma", ["Bonne lecture !", "Le courrier est à jour."])
        case .tasks:   return say("ct", ["Une chose de moins en tête !", "On avance bien."])
        case .home:    return say("ch", ["La maison est entre de bonnes mains.", "Je garde un œil sur la maison."])
        case .storage: return say("cs", ["Le Mac respire mieux !", "Ça fait de la place."])
        case .settings, .apps: return nil
        }
    }

    // ─────────────────────────────────────────────────────────
    //  Saluer
    // ─────────────────────────────────────────────────────────

    private static let greetWords = ["bonjour", "salut", "coucou", "hello", "bonsoir", "hey", "yo", "re", "rebonjour",
                                     "hello", "hi", "bonne apres midi", "bon matin", "wesh"]

    private func greeting(_ t: String) -> (full: String, short: String)? {
        // Une salutation ouvre la phrase : « bonjour, quel temps… », pas
        // « regarde ce que je reçois ».
        let first = t.split(separator: " ").first.map(String.init) ?? ""
        guard Self.greetWords.contains(where: { $0.contains(" ") ? t.hasPrefix($0 + " ") || t == $0 : first == $0 })
        else { return nil }

        let now = Date(), cal = Calendar.current
        let hour = cal.component(.hour, from: now)
        let again = cal.isDateInToday(p.lastGreeting)
        let away = now.timeIntervalSince(p.lastSeen) > 3 * 86_400 && p.lastSeen != .distantPast
        let f = DateFormatter(); f.dateFormat = "MM-dd"
        let birthday = !p.birthdayKey.isEmpty && f.string(from: now) == p.birthdayKey
        BudPersona.shared.update { $0.lastGreeting = now }

        let hello: String
        switch hour {
        case 5..<18: hello = again ? "Re-bonjour" : "Bonjour"
        case 18..<23: hello = again ? "Re-bonsoir" : "Bonsoir"
        default: hello = "Coucou"
        }
        let n = p.name.isEmpty ? "" : " \(p.name)"
        let short = "\(hello)\(n) !"

        c.setMood(birthday ? .proud : .happy, 3)
        var full: String
        if birthday {
            full = "\(hello)\(n), et joyeux anniversaire ! 🎂 Je ne pouvais pas oublier."
        } else if away {
            full = "\(hello)\(n) ! Ça faisait longtemps, content de [te|vous] revoir."
        } else if again {
            full = say("again", ["\(hello)\(n) ! [Tu reviens|Vous revenez] me voir ?", "\(hello)\(n) ! Quoi d'autre ?",
                                 "Re ! Je suis toujours là."])
        } else {
            let mood: String
            switch hour {
            case 5..<9:   mood = say("gm", ["Bien dormi ?", "La journée commence !", "Un café et c'est parti ?"])
            case 9..<12:  mood = say("gmo", ["Belle matinée pour avancer.", "Qu'est-ce qu'on fait ce matin ?"])
            case 12..<14: mood = say("noon", ["Bon appétit, si c'est l'heure !", "C'est l'heure de la pause déjeuner ?"])
            case 14..<18: mood = say("pm", ["L'après-midi se passe bien ?", "Que puis-je faire pour [toi|vous] ?"])
            case 18..<23: mood = say("eve", ["La journée s'est bien passée ?", "On termine en douceur ?"])
            default:      mood = say("late", ["Il est tard… [pense à te|pensez à vous] reposer.",
                                              "Encore debout ? Je [te|vous] tiens compagnie."])
            }
            full = "\(hello)\(n) ! " + mood
            if hour >= 18 || hour < 5 { c.expect(mood: mood.contains("?")) }
        }
        // Le prénom, demandé une fois, avec tact.
        if p.name.isEmpty && !p.askedName {
            BudPersona.shared.update { $0.askedName = true }
            c.expect(name: true)
            full += " Au fait, je ne connais pas encore [ton|votre] prénom : comment [t'appelles-tu|vous appelez-vous] ?"
        }
        return (Conversation.shared.render(full), short)
    }

    // ─────────────────────────────────────────────────────────
    //  Le fil : « et demain ? », « et la suivante ? », « encore »
    // ─────────────────────────────────────────────────────────

    private func followUp(_ t: String) -> String? {
        guard let d = c.recentDomain else { return nil }
        let words = t.split(separator: " ").count
        guard words <= 5, t.hasPrefix("et ") || ["encore", "pareil", "la suivante", "le suivant", "et apres"].contains(t)
        else { return nil }
        // Déjà compris par un domaine ? Alors rien à réécrire.
        if IntentRouter.shared.domain(of: t) != nil { return nil }
        let anchor: String
        switch d {
        case .weather:  anchor = "météo"
        case .music:    anchor = "musique"
        case .mail:     anchor = "mes mails"
        case .tasks:    anchor = "mes tâches"
        case .home:     anchor = "maison"
        case .storage:  anchor = "stockage"
        case .focus:    anchor = "focus"
        case .settings: anchor = "voix"
        case .apps:     return nil
        }
        let body = t.hasPrefix("et ") ? String(t.dropFirst(3)) : t
        if d == .music && has(body, ["suivant", "suivante", "encore", "apres"]) { return "morceau suivant" }
        return anchor + " " + body
    }

    // ─────────────────────────────────────────────────────────
    //  Outils
    // ─────────────────────────────────────────────────────────

    private func norm(_ s: String) -> String { BudToolManager.normalize(s) }
    private func has(_ t: String, _ keys: [String]) -> Bool {
        let padded = " " + t + " "
        return keys.contains { padded.contains(" " + $0 + " ") || (t.contains($0) && $0.contains(" ")) }
    }
    private func strip(_ t: String, _ words: [String]) -> String {
        t.split(separator: " ").filter { !words.contains(String($0)) && $0 != "bud" }.joined(separator: " ")
    }
    private func re(_ s: String, _ pattern: String, _ template: String) -> String {
        s.replacingOccurrences(of: pattern, with: template, options: [.regularExpression, .caseInsensitive])
    }
    private func match(_ pattern: String, _ s: String) -> [String]? {
        guard let rx = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return nil }
        let ns = s as NSString
        guard let m = rx.firstMatch(in: s, range: NSRange(location: 0, length: ns.length)) else { return nil }
        return (0..<m.numberOfRanges).map { i in
            let r = m.range(at: i)
            return r.location == NSNotFound ? "" : ns.substring(with: r)
        }
    }
    private func cap(_ s: String) -> String {
        s.trimmingCharacters(in: .whitespaces).split(separator: " ").map { w in
            w.prefix(1).uppercased() + w.dropFirst()
        }.joined(separator: " ")
    }
    private func listFr(_ items: [String]) -> String {
        let xs = Array(items.suffix(6))
        guard xs.count > 1 else { return xs.first ?? "" }
        return xs.dropLast().joined(separator: ", ") + " et " + (xs.last ?? "")
    }
}

extension String {
    /// Le modèle rendu au tutoiement ou au vouvoiement, avec le prénom.
    var rendered: String { Conversation.shared.render(self) }
    func capitalizingFirst() -> String { prefix(1).uppercased() + dropFirst() }
}
