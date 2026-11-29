import Cocoa
import Contacts

// ═══════════════════════════════════════════════════════════
//  Qui est l'expéditeur ?
//
//  Un message peut avoir l'air suspect et venir d'un proche :
//  avant de proposer quoi que ce soit, BUD dit ce qu'il sait
//  vraiment de l'expéditeur.
//
//    • Contacts       l'adresse figure dans Contacts (macOS),
//                     si vous en donnez l'accès ;
//    • Écrit à        vous lui avez déjà écrit — les
//                     destinataires de vos derniers envois,
//                     relus dans le dossier « Envoyés » ;
//    • Historique     combien de messages de cette adresse sont
//                     déjà dans la boîte ;
//    • Domaine        le domaine apparaît dans vos contacts ou
//                     vos envois (sauf messageries grand public :
//                     un « gmail.com » ne dit rien de personne) ;
//    • Vos décisions  confiance ou blocage que vous avez choisis.
//
//  Ce sont des indices, affichés à côté des signaux de risque.
//  Ils ne décident rien : vous décidez.
// ═══════════════════════════════════════════════════════════

/// Vos décisions : expéditeurs et domaines de confiance, bloqués.
/// Gardées dans le dossier de BUD ; ce ne sont pas des secrets.
final class MailTrust {
    static let shared = MailTrust()
    private struct Store: Codable {
        var trustedAddresses: [String] = []
        var trustedDomains: [String] = []
        var blockedAddresses: [String] = []
        var blockedDomains: [String] = []
    }
    private var s = Store()
    private let url = budSupportDir.appendingPathComponent("mail-trust.json")
    private let lock = NSLock()

    init() {
        if let d = try? Data(contentsOf: url), let v = try? JSONDecoder().decode(Store.self, from: d) { s = v }
    }
    private func save() {
        let e = JSONEncoder(); e.outputFormatting = .prettyPrinted
        if let d = try? e.encode(s) { try? d.write(to: url, options: .atomic) }
    }

    func isTrusted(address a: String, domain d: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return s.trustedAddresses.contains(a.lowercased()) || (!d.isEmpty && s.trustedDomains.contains(d.lowercased()))
    }
    func isBlocked(address a: String, domain d: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return s.blockedAddresses.contains(a.lowercased()) || (!d.isEmpty && s.blockedDomains.contains(d.lowercased()))
    }

    func trust(address: String?, domain: String?) {
        lock.lock()
        if let a = address?.lowercased(), !a.isEmpty {
            if !s.trustedAddresses.contains(a) { s.trustedAddresses.append(a) }
            s.blockedAddresses.removeAll { $0 == a }
        }
        if let d = domain?.lowercased(), !d.isEmpty {
            if !s.trustedDomains.contains(d) { s.trustedDomains.append(d) }
            s.blockedDomains.removeAll { $0 == d }
        }
        save()
        lock.unlock()
    }

    func block(address: String?, domain: String?) {
        lock.lock()
        if let a = address?.lowercased(), !a.isEmpty {
            if !s.blockedAddresses.contains(a) { s.blockedAddresses.append(a) }
            s.trustedAddresses.removeAll { $0 == a }
        }
        if let d = domain?.lowercased(), !d.isEmpty {
            if !s.blockedDomains.contains(d) { s.blockedDomains.append(d) }
            s.trustedDomains.removeAll { $0 == d }
        }
        save()
        lock.unlock()
    }

    func forget(_ entry: String) {
        lock.lock()
        let e = entry.lowercased()
        s.trustedAddresses.removeAll { $0 == e }
        s.trustedDomains.removeAll { $0 == e }
        s.blockedAddresses.removeAll { $0 == e }
        s.blockedDomains.removeAll { $0 == e }
        save()
        lock.unlock()
    }

    var trustedList: [String] { lock.lock(); defer { lock.unlock() }; return s.trustedAddresses + s.trustedDomains.map { "@" + $0 } }
    var blockedList: [String] { lock.lock(); defer { lock.unlock() }; return s.blockedAddresses + s.blockedDomains.map { "@" + $0 } }

    /// Les messageries grand public : leur domaine ne désigne personne.
    static let publicDomains: Set<String> = [
        "gmail.com", "googlemail.com", "outlook.com", "outlook.fr", "hotmail.com", "hotmail.fr", "live.com", "live.fr",
        "msn.com", "yahoo.com", "yahoo.fr", "icloud.com", "me.com", "mac.com", "aol.com", "orange.fr", "wanadoo.fr",
        "free.fr", "sfr.fr", "neuf.fr", "laposte.net", "bbox.fr", "gmx.fr", "gmx.com", "gmx.de", "protonmail.com",
        "proton.me", "pm.me", "yandex.com", "mail.com", "numericable.fr", "club-internet.fr"
    ]
}

/// Ce que BUD sait d'un expéditeur, vraiment.
struct SenderKnowledge {
    var inContacts = false
    var wroteTo = false
    var domainKnown = false
    var previous = 0
    var trusted = false
    var blocked = false
    /// Pourquoi une source manque : Contacts refusé, Envoyés illisible…
    var gaps: [String] = []

    var isKnown: Bool { inContacts || wroteTo || trusted || previous >= 3 }

    var labels: [String] {
        var l: [String] = []
        if trusted { l.append("de confiance (votre choix)") }
        if blocked { l.append("bloqué (votre choix)") }
        if inContacts { l.append("dans vos Contacts") }
        if wroteTo { l.append("vous lui avez écrit") }
        if previous > 0 { l.append("\(previous) message\(previous > 1 ? "s" : "") reçu\(previous > 1 ? "s" : "") avant") }
        if domainKnown && !inContacts && !wroteTo { l.append("domaine déjà connu") }
        if l.isEmpty { l.append("expéditeur inconnu") }
        return l
    }
}

final class MailKnown {
    static let shared = MailKnown()

    private var contacts: Set<String> = []
    private var contactDomains: Set<String> = []
    private var sent: Set<String> = []
    private var sentDomains: Set<String> = []
    private(set) var contactsGap: String?
    private(set) var sentGap: String?
    private var loadedAt: Date?
    private let lock = NSLock()
    private let file = budSupportDir.appendingPathComponent("mail-known.json")

    private struct Cache: Codable { var sent: [String]; var date: Date }

    init() {
        if let d = try? Data(contentsOf: file), let c = try? JSONDecoder().decode(Cache.self, from: d) {
            sent = Set(c.sent)
            sentDomains = Set(sent.map { MailGuard.domain(of: $0) }.filter { !MailTrust.publicDomains.contains($0) })
        }
    }

    /// Relit Contacts et les Envoyés, au plus une fois toutes les six heures
    /// (ou de force). Bloquant : à appeler hors du fil principal.
    func refresh(force: Bool = false) {
        lock.lock()
        let fresh = loadedAt.map { Date().timeIntervalSince($0) < 6 * 3600 } ?? false
        lock.unlock()
        if fresh && !force { return }
        loadContacts()
        loadSent()
        lock.lock(); loadedAt = Date(); lock.unlock()
    }

    private func loadContacts() {
        let store = CNContactStore()
        var status = CNContactStore.authorizationStatus(for: .contacts)
        if status == .notDetermined {
            let sem = DispatchSemaphore(value: 0)
            store.requestAccess(for: .contacts) { _, _ in sem.signal() }
            _ = sem.wait(timeout: .now() + 60)
            status = CNContactStore.authorizationStatus(for: .contacts)
        }
        guard status == .authorized else {
            lock.lock()
            contactsGap = "Contacts non autorisés (Réglages Système → Confidentialité → Contacts)"
            lock.unlock()
            return
        }
        var found: Set<String> = []
        let req = CNContactFetchRequest(keysToFetch: [CNContactEmailAddressesKey as CNKeyDescriptor])
        do {
            try store.enumerateContacts(with: req) { c, _ in
                for e in c.emailAddresses { found.insert((e.value as String).lowercased()) }
            }
            lock.lock()
            contacts = found
            contactDomains = Set(found.map { MailGuard.domain(of: $0) }.filter { !MailTrust.publicDomains.contains($0) })
            contactsGap = nil
            lock.unlock()
        } catch {
            lock.lock(); contactsGap = "Contacts illisibles : \(error.localizedDescription)"; lock.unlock()
        }
    }

    private func loadSent() {
        guard MailRouter.gmailReady, let (user, auth) = MailRouter.mode() else {
            lock.lock(); sentGap = "Envois non lus : aucun compte relié"; lock.unlock()
            return
        }
        switch GmailClient.sentRecipients(user: user, auth: auth) {
        case .success(let set):
            let me = user.lowercased()
            let clean = set.filter { $0 != me }
            lock.lock()
            sent = clean
            sentDomains = Set(clean.map { MailGuard.domain(of: $0) }.filter { !MailTrust.publicDomains.contains($0) })
            sentGap = nil
            lock.unlock()
            if let d = try? JSONEncoder().encode(Cache(sent: Array(clean), date: Date())) {
                try? d.write(to: file, options: .atomic)
            }
        case .failure(let e):
            lock.lock(); sentGap = "Envois non lus : \(e.message)"; lock.unlock()
        }
    }

    /// Ce qu'on sait de l'expéditeur de `m`, au vu de la boîte `inbox`.
    func knowledge(of m: MailMessage, inbox: [MailMessage]) -> SenderKnowledge {
        let a = m.address.lowercased()
        let d = MailGuard.domain(of: a)
        var k = SenderKnowledge()
        lock.lock()
        k.inContacts = contacts.contains(a)
        k.wroteTo = sent.contains(a)
        k.domainKnown = !MailTrust.publicDomains.contains(d) && (contactDomains.contains(d) || sentDomains.contains(d))
        if let g = contactsGap { k.gaps.append(g) }
        if let g = sentGap { k.gaps.append(g) }
        lock.unlock()
        k.previous = inbox.filter { $0.address.lowercased() == a && $0.uid != m.uid }.count
        k.trusted = MailTrust.shared.isTrusted(address: a, domain: d)
        k.blocked = MailTrust.shared.isBlocked(address: a, domain: d)
        return k
    }
}

// ═══════════════════════════════════════════════════════════
//  Les destinataires de vos derniers envois, sur le serveur
// ═══════════════════════════════════════════════════════════

extension GmailClient {
    /// Les adresses des champs À et Cc de vos `limit` derniers messages
    /// envoyés. Le dossier « Envoyés » est demandé par son rôle (\Sent) :
    /// son nom est localisé.
    static func sentRecipients(user: String, auth: GmailAuthMode, limit: Int = 300) -> Result<Set<String>, HubError> {
        guard let s = TLSLineSocket(host: imapHost, port: 993) else { return .failure(HubError(message: "IMAP injoignable")) }
        defer { s.close() }
        _ = s.readLine()
        switch auth {
        case .appPassword(let p): s.write("k1 LOGIN \"\(user)\" \"\(normalizedPassword(p))\"")
        case .oauth(let token):   s.write("k1 AUTHENTICATE XOAUTH2 \(token)")
        }
        var logged = false
        while let l = s.readLine() {
            if l.hasPrefix("k1 OK") { logged = true; break }
            if l.hasPrefix("k1 NO") || l.hasPrefix("k1 BAD") { break }
            if l.hasPrefix("+ ") { s.write("") }
        }
        guard logged else { return .failure(HubError(message: "identifiants refusés")) }

        var box = ""
        s.write("k2 LIST (SPECIAL-USE) \"\" \"*\"")
        while let l = s.readLine() {
            if l.hasPrefix("k2 ") { break }
            if l.contains("\\Sent"), let last = l.range(of: "\"", options: .backwards) {
                let head = l[l.startIndex..<last.lowerBound]
                if let open = head.range(of: "\"", options: .backwards) { box = String(head[open.upperBound...]) }
            }
        }
        guard !box.isEmpty else { return .failure(HubError(message: "dossier « Envoyés » introuvable")) }
        s.write("k3 EXAMINE \"\(box)\"")
        var opened = false
        while let l = s.readLine() {
            if l.hasPrefix("k3 OK") { opened = true; break }
            if l.hasPrefix("k3 ") { break }
        }
        guard opened else { return .failure(HubError(message: "« Envoyés » refusé par le serveur")) }

        s.write("k4 UID SEARCH ALL")
        var uids: [Int] = []
        while let l = s.readLine() {
            if l.hasPrefix("k4 ") { break }
            if l.hasPrefix("* SEARCH") {
                uids += l.dropFirst(8).split(separator: " ").compactMap { Int($0) }
            }
        }
        let last = uids.suffix(limit)
        guard !last.isEmpty else { return .success([]) }
        s.write("k5 UID FETCH \(last.map(String.init).joined(separator: ",")) (BODY.PEEK[HEADER.FIELDS (TO CC)])")
        var out: Set<String> = []
        let re = try? NSRegularExpression(pattern: "[A-Za-z0-9._%+\\-]+@[A-Za-z0-9.\\-]+\\.[A-Za-z]{2,}")
        while let l = s.readLine(timeout: 30) {
            if l.hasPrefix("k5 ") { break }
            guard let re = re else { continue }
            let ns = l as NSString
            for m in re.matches(in: l, range: NSRange(location: 0, length: ns.length)) {
                out.insert(ns.substring(with: m.range).lowercased())
            }
        }
        s.write("k9 LOGOUT")
        return .success(out)
    }
}
