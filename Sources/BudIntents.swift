import Cocoa

// ═══════════════════════════════════════════════════════════
//  Le routeur d'intentions
//
//  Une phrase — tapée ou dite — est d'abord classée dans un
//  domaine (météo, tâches, courrier, musique, maison, stockage,
//  réglages, focus), puis confiée au gestionnaire de ce domaine,
//  qui choisit l'action précise et rend la réponse en français.
//
//  Pourquoi un score et non une chaîne de « si » : dans une
//  chaîne, c'est l'ordre qui décide, et « rappelle-moi de
//  répondre au message de Paul » partait au courrier parce que
//  le bloc courrier venait avant celui des rappels. Ici chaque
//  domaine dit à quel point la phrase le concerne :
//
//      1,0   une tournure propre au domaine (« quel temps »)
//      0,8   un mot du domaine (« pluie », « volet »)
//      0,5   un indice faible (« place », « libre »)
//
//  Le meilleur score l'emporte, à égalité le premier inscrit.
//  En dessous de 0,5, personne ne réclame la phrase : elle suit
//  son chemin dans BudBrain (salutations, calcul, outils,
//  sous-agents) et finit, au besoin, sur une réponse de repli
//  qui propose des actions utiles.
//
//  Ajouter un domaine : écrire un type conforme à IntentHandler
//  et l'inscrire avec `IntentRouter.shared.register(_:)`. Rien
//  d'autre à toucher.
//
//  Tout est local : aucune phrase ne quitte la machine.
// ═══════════════════════════════════════════════════════════

enum IntentDomain: String, CaseIterable {
    case weather, focus, tasks, mail, settings, music, home, storage, apps
}

/// Une phrase, prête à être reconnue.
struct Utterance {
    let raw: String
    /// Minuscules, sans accents, ponctuation et apostrophes remplacées par
    /// des espaces : « Rappelle-moi d'appeler » → « rappelle moi d appeler ».
    let norm: String
    private let padded: String

    init(_ raw: String) {
        self.raw = raw
        norm = BudToolManager.normalize(raw)
        padded = " " + norm + " "
    }

    /// Un radical apparaît n'importe où : « telechargement » attrape aussi
    /// le pluriel. Réservé aux radicaux assez longs pour ne rien attraper
    /// d'autre.
    func has(_ stems: [String]) -> Bool { stems.contains { norm.contains($0) } }

    /// Un mot ou une expression apparaît entier : « prise » sans attraper
    /// « surprise », « jour » sans attraper « bonjour ».
    func hasWord(_ words: [String]) -> Bool { words.contains { padded.contains(" " + $0 + " ") } }

    /// Le premier nombre entier de la phrase.
    var number: Int? { norm.split(separator: " ").compactMap { Int($0) }.first }
}

struct IntentContext {
    let actions: ChatActions
    /// Pour une réponse qui arrive plus tard (relevé météo, sous-agent…).
    let late: (String) -> Void
}

protocol IntentHandler {
    var domain: IntentDomain { get }
    /// 0 : pas concerné ; 1 : c'est clairement pour moi.
    func score(_ u: Utterance) -> Double
    /// La réponse, ou nil pour laisser la phrase poursuivre son chemin.
    func handle(_ u: Utterance, _ ctx: IntentContext) -> String?
}

/// Le barème commun : tournures propres, mots du domaine, indices faibles.
private func grade(_ u: Utterance, strong: [String] = [], normal: [String] = [], weak: [String] = [],
                   strongWords: [String] = [], normalWords: [String] = [], weakWords: [String] = []) -> Double {
    if u.has(strong) || u.hasWord(strongWords) { return 1.0 }
    if u.has(normal) || u.hasWord(normalWords) { return 0.8 }
    if u.has(weak) || u.hasWord(weakWords) { return 0.5 }
    return 0
}

final class IntentRouter {

    static let shared = IntentRouter()

    /// L'ordre d'inscription départage les égalités.
    private(set) var handlers: [IntentHandler] = [
        LinkedAppsIntent(), WeatherIntent(), FocusIntent(), TasksIntent(), MailIntent(),
        SettingsIntent(), MusicIntent(), HomeIntent(), StorageIntent()
    ]

    static let threshold = 0.5

    func register(_ h: IntentHandler) { handlers.append(h) }

    /// Le gestionnaire qui réclame la phrase, avec son score.
    func classify(_ u: Utterance) -> (handler: IntentHandler, score: Double)? {
        var best: (handler: IntentHandler, score: Double)?
        for h in handlers {
            let s = h.score(u)
            if s >= Self.threshold && s > (best?.score ?? 0) { best = (h, s) }
        }
        return best
    }

    /// Le domaine reconnu, sans rien exécuter.
    func domain(of raw: String) -> IntentDomain? { classify(Utterance(raw))?.handler.domain }

    /// Classe et traite. nil : aucun domaine ne réclame la phrase.
    func route(_ raw: String, actions: ChatActions, late: @escaping (String) -> Void) -> String? {
        let u = Utterance(raw)
        guard !u.norm.isEmpty, let best = classify(u) else { return nil }
        // Le sujet en cours, pour comprendre « et demain ? » ensuite.
        Conversation.shared.noteDomain(best.handler.domain)
        return best.handler.handle(u, IntentContext(actions: actions, late: late))
    }

    /// Le repli : bref, et tourné vers ce que BUD sait vraiment faire.
    static func fallback() -> String {
        BudBrain.lostReply + " Je peux vous donner la météo, vos mails non lus ou vos tâches, "
            + "piloter la musique ou la maison, regarder l'espace disque ou lancer un focus. "
            + "Choisissez ci-dessous, ou demandez « que sais-tu faire ? »."
    }

    /// Les boutons qui accompagnent le repli : la phrase à envoyer, son icône.
    static let fallbackActions: [(String, String)] = [
        ("Météo", "cloud.sun.fill"),
        ("Mes mails", "envelope.fill"),
        ("Mes tâches", "checklist"),
        ("Que sais-tu faire ?", "questionmark.circle")
    ]
}

// ═══════════════════════════════════════════════════════════
//  Météo — temps actuel et prévisions
// ═══════════════════════════════════════════════════════════

struct WeatherIntent: IntentHandler {
    let domain = IntentDomain.weather

    func score(_ u: Utterance) -> Double {
        grade(u, strong: ["meteo", "quel temps", "temps fait", "temps fera", "temps qu il fait",
                          "temps va t il faire", "previsions", "prevision meteo", "temperature dehors",
                          "temperature exterieure"],
              normal: ["pleut", "pleuvoir", "parapluie", "va neiger", "il neige", "fait chaud", "fait froid",
                       "fait il chaud", "fait il froid", "orage"],
              weak: ["temperature"],
              normalWords: ["pluie", "neige", "soleil", "vent"])
    }

    func handle(_ u: Utterance, _ ctx: IntentContext) -> String? {
        let ahead = u.has(["demain", "prevision", "semaine", "week end", "weekend", "jours", "ce soir"])
        return ahead ? ctx.actions.weatherForecast(ctx.late) : ctx.actions.weather(ctx.late)
    }
}

// ═══════════════════════════════════════════════════════════
//  Focus — lancer, arrêter, où en est-on
// ═══════════════════════════════════════════════════════════

struct FocusIntent: IntentHandler {
    let domain = IntentDomain.focus

    func score(_ u: Utterance) -> Double {
        grade(u, strong: ["focus", "pomodoro", "concentration"], normal: ["minuteur"])
    }

    func handle(_ u: Utterance, _ ctx: IntentContext) -> String? {
        let a = ctx.actions
        if u.has(["arrete", "stop", "annule", "fini", "termine", "desactive", "coupe"]) { return a.stopFocus() }
        if u.has(["lance", "demarre", "commence", "start", "mets", "active"]) || u.hasWord(["go"]) {
            return a.startFocus(u.number ?? 0)
        }
        return a.focusReport()
    }
}

// ═══════════════════════════════════════════════════════════
//  Tâches et rappels — liste, ajout, statut
// ═══════════════════════════════════════════════════════════

struct TasksIntent: IntentHandler {
    let domain = IntentDomain.tasks

    private static let taskWords = ["tache", "taches", "todo"]

    func score(_ u: Utterance) -> Double {
        // « note : rappeler le dentiste » est une note, pas un rappel daté.
        if u.norm.hasPrefix("note") || u.has(["ajoute une note", "retiens", "souviens toi"]) { return 0 }
        return grade(u, strong: ["mes rappels", "mes taches", "liste des taches", "ajoute une tache", "nouvelle tache",
                                 "rappelle moi", "n oublie pas", "ou en sont mes taches", "quels rappels"],
                     normal: ["alarme", "pense a ", "reveille moi", "to do"],
                     strongWords: Self.taskWords,
                     normalWords: ["rappel", "rappels", "rappelle"])
    }

    func handle(_ u: Utterance, _ ctx: IntentContext) -> String? {
        let a = ctx.actions
        if u.hasWord(Self.taskWords) || u.has(["to do"]) {
            // « marque la tâche courses comme terminée », « je commence la tâche rapport »
            if (u.hasWord(["marque", "passe", "mets"]) && u.has(["termine", "fini", "faite", "fait", "accompli"]))
                || u.has(["j ai fini", "j ai termine"]) {
                return a.setTaskStatus(u.raw, Reminder.Status.done.rawValue)
            }
            if (u.hasWord(["passe", "mets", "marque"]) && u.has(["en cours"])) || u.hasWord(["commence", "demarre"]) {
                return a.setTaskStatus(u.raw, Reminder.Status.doing.rawValue)
            }
            if u.has(["ajoute", "nouvelle", "cree", "note", "mets"]) {
                return a.addTask(Self.title(after: ["tâche", "tache", "todo", "to do"], in: u.raw))
            }
            return a.tasksReport()
        }
        if u.has(["mes rappels", "liste", "quels rappels", "prevu", "combien"]) { return a.remindersReport() }
        if u.has(["rappelle", "rappel", "alarme", "n oublie pas", "pense a ", "reveille"]) {
            return a.addReminder(u.raw)
        }
        return a.tasksReport()
    }

    /// L'intitulé : ce qui suit le mot « tâche », sans la ponctuation.
    static func title(after markers: [String], in raw: String) -> String {
        for m in markers {
            if let r = raw.range(of: m, options: [.caseInsensitive, .diacriticInsensitive]) {
                return String(raw[r.upperBound...])
                    .trimmingCharacters(in: CharacterSet(charactersIn: " :,;-–—«»\"'.!?").union(.whitespacesAndNewlines))
            }
        }
        return ""
    }
}

// ═══════════════════════════════════════════════════════════
//  Courrier — non lus, résumé, écrire
// ═══════════════════════════════════════════════════════════

struct MailIntent: IntentHandler {
    let domain = IntentDomain.mail

    static let mailWords = ["mail", "mails", "email", "emails", "e mail", "courrier", "courriers",
                            "courriel", "courriels", "gmail", "inbox", "boite"]

    func score(_ u: Utterance) -> Double {
        grade(u, strong: ["mes mails", "mes messages", "mes courriels", "boite de reception", "non lus", "non lu",
                          "nouveaux mails", "envoie un mail", "ecris un mail", "resume mes mails"],
              normalWords: Self.mailWords,
              weakWords: ["message", "messages"])
    }

    func handle(_ u: Utterance, _ ctx: IntentContext) -> String? {
        let raw = u.raw
        if u.has(["envoie", "envoyer", "ecris", "ecrire", "redige", "rediger"]) {
            // « envoie un mail à paul@x.fr pour dire que je serai en retard »
            var to = ""
            for w in raw.split(whereSeparator: { " \n\t,;:".contains($0) }) where w.contains("@") {
                to = String(w).trimmingCharacters(in: CharacterSet(charactersIn: "<>«»\""))
                break
            }
            var body = ""
            for marker in [" pour dire ", " pour lui dire ", " disant ", " avec ", " : "] {
                if let r = raw.range(of: marker) { body = String(raw[r.upperBound...]); break }
            }
            return ctx.actions.composeMail(to, body.isEmpty ? "" : String(body.prefix(60)), body)
        }
        return ctx.actions.mailReport()
    }
}

// ═══════════════════════════════════════════════════════════
//  Réglages — voix, débit, apparence
// ═══════════════════════════════════════════════════════════

struct SettingsIntent: IntentHandler {
    let domain = IntentDomain.settings

    private static let voiceOff = ["coupe la voix", "desactive la voix", "mode texte", "texte seul", "sans la voix",
                                   "arrete de parler", "tais toi", "ne parle plus", "mets la voix en sourdine"]
    private static let voiceAuto = ["voix automatique", "voix auto", "seulement quand je parle",
                                    "uniquement quand je parle"]
    private static let voiceOn = ["active la voix", "reponds a voix haute", "reponds moi a voix haute", "parle moi",
                                  "mode vocal", "lis tes reponses", "voix pour tout", "remets la voix"]
    private static let faster = ["parle plus vite", "plus vite", "accelere", "moins lentement"]
    private static let slower = ["parle plus lentement", "plus lentement", "moins vite", "ralentis", "parle moins vite"]
    private static let dark = ["mode sombre", "passe en sombre", "theme sombre", "mode nuit"]
    private static let light = ["mode clair", "passe en clair", "theme clair", "mode jour"]
    private static let toggle = ["apparence", "bascule le theme", "change le theme", "clair sombre"]

    func score(_ u: Utterance) -> Double {
        let speed = (u.has(Self.faster) || u.has(Self.slower)) && u.hasWord(["parle", "voix", "lis", "debit"])
        if speed { return 1.0 }
        return grade(u, strong: Self.voiceOff + Self.voiceAuto + Self.voiceOn + Self.dark + Self.light + Self.toggle
                        + ["quelle voix", "reglages", "preferences", "parle plus", "parle moins"],
                     normalWords: ["voix"])
    }

    func handle(_ u: Utterance, _ ctx: IntentContext) -> String? {
        let a = ctx.actions
        if u.has(Self.voiceOff) { return a.voiceMode(VoiceReplyMode.off.rawValue) }
        if u.has(Self.voiceAuto) { return a.voiceMode(VoiceReplyMode.auto.rawValue) }
        if u.has(Self.voiceOn) { return a.voiceMode(VoiceReplyMode.always.rawValue) }
        if u.has(Self.slower) { return a.voiceRate(-1) }
        if u.has(Self.faster) { return a.voiceRate(1) }
        if u.has(Self.dark) { return a.setAppearance("dark") }
        if u.has(Self.light) { return a.setAppearance("light") }
        if u.has(Self.toggle) { return a.setAppearance("toggle") }
        if u.has(["reglages", "preferences"]) { return a.openSettings() }
        return a.voiceMode(nil)
    }
}

// ═══════════════════════════════════════════════════════════
//  Musique — lecture, pause, suivante, ce qui joue
// ═══════════════════════════════════════════════════════════

struct MusicIntent: IntentHandler {
    let domain = IntentDomain.music

    private static let nowPlaying = ["qu est ce qui joue", "quel morceau", "quelle chanson", "titre en cours",
                                     "ce morceau", "cette chanson", "on ecoute quoi", "c est quoi ce titre"]

    func score(_ u: Utterance) -> Double {
        grade(u, strong: Self.nowPlaying + Self.identify + Self.identifyMaybe + ["musique", "morceau suivant", "chanson suivante", "morceau precedent",
                                            "lecture aleatoire", "playlist"],
              normal: ["chanson", "morceau", "volume", "aleatoire", "shuffle"],
              normalWords: ["suivant", "precedent"],
              weakWords: ["joue", "pause", "reprends", "reprend", "lecture"])
    }

    /// Identifier ce qui joue autour de soi (le micro), pas ce que joue
    /// Musique : « identifie ce morceau », « shazam », « c'est quoi cette
    /// musique qui passe ».
    private static let identify = ["identifie ce morceau", "identifie cette musique", "identifie la musique",
                                   "identifie cette chanson", "identifie le morceau", "identifier un morceau",
                                   "identifier ce morceau", "identifier la musique", "identifier cette chanson",
                                   "reconnais ce morceau", "reconnais cette musique", "reconnais la musique",
                                   "reconnais cette chanson", "shazam", "qui passe a la radio"]
    /// Ambigu : si Musique joue, c'est sans doute son morceau ; sinon, BUD
    /// écoute ce qui passe autour.
    private static let identifyMaybe = ["c est quoi cette musique", "quelle est cette musique",
                                        "quelle est cette chanson", "musique qui passe", "chanson qui passe"]

    func handle(_ u: Utterance, _ ctx: IntentContext) -> String? {
        let m = ctx.actions.music
        if u.has(Self.identify) { return m("identify") }
        if u.has(Self.identifyMaybe) { return m("identify-auto") }
        if u.has(Self.nowPlaying) { return m("status") }
        if u.has(["aleatoire", "shuffle"]) { return m("shuffle") }
        if u.hasWord(["suivant", "suivante", "next", "passe"]) { return m("next") }
        if u.hasWord(["precedent", "precedente", "retour", "avant"]) { return m("prev") }
        if u.has(["monte", "plus fort", "augmente"]) { return m("up") }
        if u.has(["baisse", "moins fort", "diminue"]) { return m("down") }
        if u.has(["pause", "arrete", "stop", "coupe"]) { return m("pauseonly") }
        if u.has(["joue", "lance", "reprend", "mets", "play", "lecture"]) { return m("playonly") }
        return m("status")
    }
}

// ═══════════════════════════════════════════════════════════
//  Maison — état, équipements, scènes
//
//  Les commandes elles-mêmes (« ferme les volets du salon »,
//  « chauffage à 20 », « départ ») passent avant le routeur,
//  par SmartHomeHub.handle : seul ce qui correspond nettement à
//  un équipement réel est exécuté. Ce qui arrive ici est une
//  question sur la maison, ou une commande qui ne vise rien
//  d'installé — dans les deux cas, l'état réel répond.
// ═══════════════════════════════════════════════════════════

struct HomeIntent: IntentHandler {
    let domain = IntentDomain.home

    func score(_ u: Utterance) -> Double {
        grade(u, strong: ["maison", "domotique", "mes equipements", "mes appareils", "temperature interieure",
                          "temperature du salon", "temperature de la chambre", "etat des volets", "quelles scenes"],
              normal: ["volet", "chauffage", "thermostat", "lumiere", "camera", "capteur"],
              normalWords: ["prise", "prises", "store", "stores", "scene", "scenes"])
    }

    func handle(_ u: Utterance, _ ctx: IntentContext) -> String? {
        ctx.actions.homeReport()
    }
}

// ═══════════════════════════════════════════════════════════
//  Stockage et nettoyage — espace, corbeille, résidus, rangement
// ═══════════════════════════════════════════════════════════

struct StorageIntent: IntentHandler {
    let domain = IntentDomain.storage

    func score(_ u: Utterance) -> Double {
        // « nettoie ma boîte mail » est une affaire de courrier.
        if u.hasWord(MailIntent.mailWords) { return 0 }
        return grade(u, strong: ["espace disque", "espace libre", "stockage", "combien d espace", "vide la corbeille",
                                 "videz la corbeille", "nettoie", "nettoyage", "residus", "fais du menage",
                                 "desinstalle", "range les telechargements", "range mes telechargements",
                                 "trie les telechargements", "trie mes telechargements"],
                     normal: ["disque", "corbeille", "menage", "ejecte", "demonte", "debranche", "ssd"],
                     weak: ["espace"],
                     weakWords: ["place", "plein", "libre", "go", "cache"])
    }

    func handle(_ u: Utterance, _ ctx: IntentContext) -> String? {
        let a = ctx.actions
        if u.has(["ejecte", "demonte", "debranche"]) { return a.ejectAll() }
        if u.has(["corbeille"]) && u.has(["vide", "purge", "efface"]) {
            let late = ctx.late
            a.emptyTrash { msg in late("Corbeille vidée : \(msg)") }
            return "Je vide la corbeille, un instant…"
        }
        if u.has(["desinstall"]) { return a.uninstallApp() }
        if u.has(["range", "trie"]) && u.has(["telechargement", "download"]) {
            let apply = u.has(["applique", "vraiment", "fais le", "confirme"])
            a.runAgent("tidy-downloads", apply ? ["apply": "yes"] : [:]) { ctx.late($0) }
            return apply ? "Je range…" : "Je regarde ce qu'il y aurait à ranger…"
        }
        if u.has(["nettoie", "nettoyage", "residus", "menage"]) || u.hasWord(["cache", "caches"]) {
            return a.runCleanup()
        }
        return a.storageReport()
    }
}
