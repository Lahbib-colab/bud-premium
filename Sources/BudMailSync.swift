import Cocoa

// ═══════════════════════════════════════════════════════════
//  Synchronisation du courrier
//
//  Le défaut auquel ce fichier répond : ouvrir l'onglet Courrier
//  lançait un relevé complet et affichait une liste vide en
//  attendant. Session TLS, authentification, recherche, soixante
//  en-têtes, douze corps — plusieurs secondes de page blanche, à
//  chaque ouverture, pour des messages qui n'avaient pas changé
//  depuis la précédente.
//
//  Trois mesures, dans cet ordre d'importance :
//
//  1. Un cache sur disque. La boîte s'affiche instantanément avec
//     ce qu'on savait d'elle, puis se met à jour si besoin. On ne
//     regarde plus jamais une liste vide.
//
//  2. Un sondage qui coûte un aller-retour. `STATUS INBOX
//     (UIDNEXT UNSEEN)` dit si quelque chose a bougé sans
//     rapatrier un seul message. Le relevé complet n'a lieu que
//     si la réponse a changé.
//
//  3. Un relevé de fond, à intervalle régulier et hors du fil
//     principal. L'utilisateur n'a plus à cliquer « Actualiser »
//     pour voir arriver son courrier.
//
//  Ce que ce fichier ne prétend pas être : du push. IMAP IDLE
//  demanderait de tenir une connexion ouverte en permanence, de
//  la rouvrir à chaque réveil de veille et de gérer son
//  expiration toutes les vingt-neuf minutes. C'est faisable, ce
//  n'est pas fait ici, et le sondage intelligent en donne
//  l'essentiel pour une fraction du risque.
// ═══════════════════════════════════════════════════════════

final class MailSync {

    static let shared = MailSync()

    /// Ce qu'on garde d'un relevé, sur disque entre deux lancements.
    struct Cached: Codable {
        var savedAt: TimeInterval = 0
        /// L'adresse du compte au moment de l'enregistrement. Changer de
        /// compte doit vider la boîte affichée : montrer le courrier du
        /// compte précédent serait une fuite, pas un cache.
        var account: String = ""
        var unread: Int = 0
        var source: String = ""
        var uidNext: String = ""
        var messages: [MailMessage] = []
    }

    private(set) var cached = Cached()
    private var loaded = false
    private(set) var syncing = false
    private var timer: Timer?
    /// La dernière synchronisation réussie, et la dernière erreur : le
    /// témoin « Synchronisé à HH:mm » du Workspace.
    private(set) var lastSync: Date?
    private(set) var lastError: String?

    /// Appelé sur le fil principal quand la boîte a changé.
    var onUpdate: ((Cached) -> Void)?

    private var url: URL { budSupportDir.appendingPathComponent("inbox-cache.json") }

    private init() {}

    // ─────────────────────────────────────────────────────────
    //  Le cache
    // ─────────────────────────────────────────────────────────

    /// Rend ce qu'on sait de la boîte, tout de suite. Le fichier n'est lu
    /// qu'une fois par session : les ouvertures suivantes sont servies
    /// depuis la mémoire.
    @discardableResult
    func warmUp() -> Cached {
        guard !loaded else { return cached }
        loaded = true
        if let d = try? Data(contentsOf: url),
           let c = try? JSONDecoder().decode(Cached.self, from: d) {
            // Un cache qui n'est pas celui du compte relié ne vaut rien.
            if c.account == MailRouter.activeAddress { cached = c }
        }
        return cached
    }

    private func persist() {
        let e = JSONEncoder()
        guard let d = try? e.encode(cached) else { return }
        try? d.write(to: url, options: .atomic)
    }

    /// Efface le cache. À appeler quand on change de compte.
    func forget() {
        cached = Cached()
        loaded = true
        try? FileManager.default.removeItem(at: url)
    }

    // ─────────────────────────────────────────────────────────
    //  La synchronisation
    // ─────────────────────────────────────────────────────────

    /// Met la boîte à jour hors du fil principal.
    ///
    /// `force` saute le sondage et fait le relevé complet : c'est ce que
    /// demande le bouton « Actualiser », qui doit aussi voir ce que le
    /// sondage ne détecte pas — une suppression faite ailleurs, par exemple.
    func sync(force: Bool = false, done: ((Cached, String?) -> Void)? = nil) {
        guard !syncing else { done?(cached, nil); return }
        syncing = true
        let account = MailRouter.activeAddress

        DispatchQueue.global(qos: .utility).async { [weak self] in
            guard let s = self else { return }

            // Étape 1 : sonder, sauf si l'on nous demande de ne pas le faire.
            if !force, !s.cached.messages.isEmpty, s.cached.account == account,
               let (next, unseen) = MailRouter.status(),
               next == s.cached.uidNext, unseen == s.cached.unread {
                DispatchQueue.main.async {
                    s.syncing = false
                    done?(s.cached, nil)          // rien de neuf, rien à redessiner
                }
                return
            }

            // Étape 2 : le relevé complet, puisqu'il a lieu d'être.
            let snap = MailRouter.snapshot(60)
            DispatchQueue.main.async {
                s.syncing = false
                guard snap.error == nil, snap.unread >= 0 || !snap.msgs.isEmpty else {
                    s.lastError = snap.error ?? "Relevé impossible."
                    s.announce(fresh: [])
                    done?(s.cached, snap.error)
                    return
                }
                let known = Set(s.cached.messages.map { $0.uid })
                var c = Cached()
                c.savedAt = Date().timeIntervalSince1970
                c.account = account
                c.unread = max(0, snap.unread)
                c.source = snap.source
                c.uidNext = snap.uidNext
                c.messages = snap.msgs
                s.cached = c
                s.loaded = true
                s.persist()
                s.lastSync = Date()
                s.lastError = nil
                let fresh = known.isEmpty ? [] : c.messages.filter { !$0.uid.isEmpty && !known.contains($0.uid) }
                s.announce(fresh: fresh)
                done?(c, nil)
                s.onUpdate?(c)
            }
        }
    }

    /// Le relevé incrémental, déclenché par IMAP IDLE : seuls les messages
    /// d'UID plus grand que le dernier connu sont rapatriés, puis ajoutés
    /// en tête de la boîte gardée. Sans boîte connue (premier relevé,
    /// autre compte, passerelle Mail.app), c'est le relevé habituel.
    func syncNew(done: (([MailMessage]) -> Void)? = nil) {
        let account = MailRouter.activeAddress
        guard !syncing, cached.account == account,
              let known = cached.messages.compactMap({ Int($0.uid) }).max() else {
            sync(force: true) { [weak self] _, _ in done?(self?.lastFresh ?? []) }
            return
        }
        syncing = true
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let snap = MailRouter.snapshot(60, aboveUID: known)
            DispatchQueue.main.async {
                guard let s = self else { return }
                s.syncing = false
                guard snap.error == nil else {
                    s.lastError = snap.error
                    s.announce(fresh: [])
                    done?([])
                    return
                }
                var c = s.cached
                let have = Set(c.messages.map { $0.uid })
                let fresh = snap.msgs.filter { !have.contains($0.uid) }
                c.messages = Array((fresh + c.messages).prefix(60))
                if snap.unread >= 0 { c.unread = snap.unread }
                if !snap.uidNext.isEmpty { c.uidNext = snap.uidNext }
                c.savedAt = Date().timeIntervalSince1970
                s.cached = c
                s.persist()
                s.lastSync = Date()
                s.lastError = nil
                s.announce(fresh: fresh)
                if !fresh.isEmpty { s.onUpdate?(c) }
                done?(fresh)
            }
        }
    }

    /// Les derniers arrivés, pour le Workspace et Cybersécurité.
    private(set) var lastFresh: [MailMessage] = []

    private func announce(fresh incoming: [MailMessage]) {
        // Un expéditeur que vous avez bloqué : ses nouveaux messages
        // partent dans les indésirables du compte dès leur arrivée, comme
        // le ferait le blocage de Gmail. C'est votre décision, prise une
        // fois ; elle s'applique ici, et chaque déplacement est noté.
        let blocked = incoming.filter { m in
            !m.uid.isEmpty && MailTrust.shared.isBlocked(address: m.address, domain: MailGuard.domain(of: m.address.lowercased()))
        }
        let fresh = incoming.filter { m in !blocked.contains { $0.uid == m.uid } }
        if !blocked.isEmpty { moveBlocked(blocked) }
        lastFresh = fresh
        NotificationCenter.default.post(name: .budMailSynced, object: nil,
                                        userInfo: ["fresh": fresh.count])
    }

    private func moveBlocked(_ list: [MailMessage]) {
        let uids = list.map { $0.uid }
        let who = Array(Set(list.map { $0.address.lowercased() })).sorted().joined(separator: ", ")
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let err = MailRouter.quarantine(uids)
            DispatchQueue.main.async {
                guard let s = self else { return }
                let n = uids.count
                if let e = err {
                    BudWorkspace.shared.record("security", .alert, "Expéditeur bloqué : déplacement refusé", e)
                    return
                }
                var c = s.cached
                c.messages.removeAll { uids.contains($0.uid) }
                s.cached = c
                s.persist()
                s.onUpdate?(c)
                BudWorkspace.shared.record("security", .info,
                                           "\(n) message\(n > 1 ? "s" : "") bloqué\(n > 1 ? "s" : "") mis en indésirables",
                                           who)
            }
        }
    }

    /// Démarre le sondage de fond.
    ///
    /// Quatre-vingt-dix secondes : assez rapproché pour qu'un message
    /// arrive de lui-même pendant qu'on travaille, assez espacé pour que
    /// le coût reste un aller-retour par minute et demie. Le minuteur
    /// tolère un décalage, pour se grouper avec les autres réveils du
    /// système plutôt que d'en provoquer un pour lui seul.
    func startPolling() {
        timer?.invalidate()
        let t = Timer(timeInterval: 90, repeats: true) { [weak self] _ in
            guard MailRouter.gmailReady else { return }
            // IDLE écoute déjà : le serveur préviendra lui-même. Le sondage
            // ne reprend que si la session tombe.
            if MailIdle.shared.isListening { return }
            self?.sync()
        }
        t.tolerance = 20
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    func stopPolling() {
        timer?.invalidate()
        timer = nil
    }
}
