import Cocoa
import Network

// ═══════════════════════════════════════════════════════════
//  Courrier en direct : IMAP IDLE
//
//  Le sondage (STATUS toutes les 90 s) voyait un message avec
//  jusqu'à une minute et demie de retard. Avec IDLE (RFC 2177),
//  BUD garde une connexion ouverte et le serveur lui dit
//  lui-même « * 43 EXISTS » à l'instant où un message arrive.
//
//  · Session sur son propre fil : connexion TLS, authentification
//    (mot de passe d'application ou OAuth, comme le reste du
//    Courrier), EXAMINE INBOX — lecture seule, rien n'est marqué
//    lu —, puis IDLE.
//  · Renouvelée toutes les 24 minutes (DONE, puis IDLE) : le
//    serveur peut couper une session muette au bout de 29.
//  · Un message arrive → relevé incrémental : seuls les UID plus
//    grands que le dernier connu sont rapatriés. Une suppression
//    ou un changement de drapeau → relevé complet.
//  · Réseau perdu, Mac en veille, serveur qui ferme : la session
//    tombe, et repart seule — au retour du réseau (NWPathMonitor),
//    au réveil, ou après une attente croissante (2 s à 2 min).
//
//  Arrêtée (`stop`), elle ne laisse rien derrière elle : fil
//  terminé, connexion fermée, surveillance du réseau annulée.
// ═══════════════════════════════════════════════════════════

/// Une connexion TLS qui lit en continu dans un tampon. Contrairement au
/// socket ligne à ligne du relevé, une lecture qui expire ne perd rien :
/// ce qui arrive ensuite attend dans le tampon. Indispensable pour IDLE,
/// où l'on attend jusqu'à 24 minutes puis où l'on interrompt.
final class IMAPStream {
    private let conn: NWConnection
    private let queue = DispatchQueue(label: "fr.lahbib.bud.idle.net")
    private let cond = NSCondition()
    private var buffer = Data()
    private var closed = false

    init?(host: String, port: UInt16, timeout: TimeInterval = 15) {
        guard let p = NWEndpoint.Port(rawValue: port) else { return nil }
        conn = NWConnection(host: NWEndpoint.Host(host), port: p, using: NWParameters(tls: NWProtocolTLS.Options()))
        let sem = DispatchSemaphore(value: 0)
        var ready = false
        conn.stateUpdateHandler = { [weak self] st in
            switch st {
            case .ready:
                ready = true
                sem.signal()
            case .failed, .cancelled:
                self?.markClosed()
                sem.signal()
            default: break
            }
        }
        conn.start(queue: queue)
        _ = sem.wait(timeout: .now() + timeout)
        guard ready else { conn.cancel(); return nil }
        receive()
    }

    private func receive() {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, complete, error in
            guard let s = self else { return }
            s.cond.lock()
            if let d = data, !d.isEmpty { s.buffer.append(d) }
            if complete || error != nil { s.closed = true }
            s.cond.broadcast()
            let done = s.closed
            s.cond.unlock()
            if !done { s.receive() }
        }
    }

    private func markClosed() {
        cond.lock()
        closed = true
        cond.broadcast()
        cond.unlock()
    }

    var isClosed: Bool {
        cond.lock(); defer { cond.unlock() }
        return closed && buffer.range(of: Data([13, 10])) == nil
    }

    /// Une ligne, ou nil : délai écoulé (la connexion reste ouverte) ou
    /// connexion fermée (voir `isClosed`).
    func readLine(timeout: TimeInterval) -> String? {
        let deadline = Date().addingTimeInterval(max(0.05, timeout))
        cond.lock(); defer { cond.unlock() }
        while true {
            if let r = buffer.range(of: Data([13, 10])) {
                let raw = buffer.subdata(in: buffer.startIndex..<r.lowerBound)
                buffer.removeSubrange(buffer.startIndex..<r.upperBound)
                return String(data: raw, encoding: .utf8) ?? String(decoding: raw, as: UTF8.self)
            }
            if closed { return nil }
            if !cond.wait(until: deadline) { return nil }
        }
    }

    @discardableResult
    func write(_ s: String) -> Bool {
        let sem = DispatchSemaphore(value: 0)
        var ok = true
        conn.send(content: Data((s + "\r\n").utf8), completion: .contentProcessed { e in
            ok = (e == nil)
            sem.signal()
        })
        return sem.wait(timeout: .now() + 15) == .success && ok
    }

    func close() {
        conn.cancel()
        markClosed()
    }
}

final class MailIdle {
    static let shared = MailIdle()

    enum State: Equatable {
        case off
        case connecting
        /// À l'écoute depuis cette date.
        case listening(Date)
        case waitingNetwork
        case failed(String)
    }

    private(set) var state: State = .off {
        didSet { NotificationCenter.default.post(name: .budMailIdleChanged, object: nil) }
    }
    var isListening: Bool { if case .listening = state { return true }; return false }

    /// Un message est arrivé (EXISTS) : relevé incrémental.
    var onNewMail: (() -> Void)?
    /// Suppression ou drapeaux changés ailleurs : relevé complet.
    var onChange: (() -> Void)?

    private let lock = NSLock()
    private var running = false
    private var stream: IMAPStream?
    private var monitor: NWPathMonitor?
    private var networkUp = true
    private let wake = DispatchSemaphore(value: 0)
    private var wakeObserver: NSObjectProtocol?

    private init() {}

    /// Chaque démarrage a son numéro : un fil d'une session précédente,
    /// arrêtée puis relancée aussitôt, voit qu'il n'est plus le bon et
    /// s'éteint au lieu de tourner en double.
    private var generation = 0

    private var stopped: Bool { lock.lock(); defer { lock.unlock() }; return !running }

    private func alive(_ g: Int) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return running && generation == g
    }

    func start() {
        lock.lock()
        guard !running else { lock.unlock(); return }
        running = true
        generation += 1
        let g = generation
        lock.unlock()

        let m = NWPathMonitor()
        m.pathUpdateHandler = { [weak self] path in
            guard let s = self else { return }
            let up = path.status == .satisfied
            let was = s.networkUp
            s.networkUp = up
            if !up { s.currentStream()?.close() }          // la session est morte de toute façon
            if up && !was { s.wake.signal() }                // on repart tout de suite
        }
        m.start(queue: DispatchQueue(label: "fr.lahbib.bud.idle.path"))
        monitor = m
        // Au réveil, la connexion d'avant la veille ne vaut plus rien.
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            self?.currentStream()?.close()
            self?.wake.signal()
        }
        let t = Thread { [weak self] in self?.loop(g) }
        t.name = "BUD IMAP IDLE"
        t.qualityOfService = .utility
        t.start()
    }

    /// Arrête tout : fil, connexion, surveillance du réseau.
    func stop() {
        lock.lock()
        let was = running
        running = false
        let s = stream
        lock.unlock()
        guard was else { return }
        s?.close()
        wake.signal()
        monitor?.cancel()
        monitor = nil
        if let o = wakeObserver { NSWorkspace.shared.notificationCenter.removeObserver(o) }
        wakeObserver = nil
        setState(.off)
    }

    /// Relance la session (après un changement de compte).
    func restart() {
        stop()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in self?.start() }
    }

    private func currentStream() -> IMAPStream? {
        lock.lock(); defer { lock.unlock() }
        return stream
    }

    private func setState(_ s: State) {
        DispatchQueue.main.async { [weak self] in
            guard let me = self else { return }
            if me.stopped && s != .off { return }
            me.state = s
        }
    }

    /// Attend, réveillable par le retour du réseau, le réveil ou `stop`.
    private func pause(_ seconds: TimeInterval) {
        _ = wake.wait(timeout: .now() + seconds)
    }

    // ═════════ La session ═════════

    private func loop(_ g: Int) {
        var attempt = 0
        while alive(g) {
            guard networkUp else {
                setState(.waitingNetwork)
                pause(60)
                continue
            }
            guard let (user, auth) = MailRouter.mode() else {
                setState(.failed("Aucun compte Gmail relié : le direct n'est possible qu'en IMAP."))
                pause(300)
                continue
            }
            setState(.connecting)
            let error = session(user: user, auth: auth, g)
            if !alive(g) { break }
            if let e = error { setState(.failed(e)) }
            pause(IMAPIdle.backoff(attempt: attempt))
            attempt += 1
            // Une session qui a tenu plus d'une minute remet le compteur à zéro.
            if error == nil { attempt = 0 }
        }
    }

    /// Une session complète. Rend nil si elle s'est terminée normalement
    /// (réseau, réveil, serveur qui ferme poliment), sinon la raison.
    private func session(user: String, auth: GmailAuthMode, _ g: Int) -> String? {
        guard let s = IMAPStream(host: GmailClient.imapHost, port: 993) else {
            return "Serveur IMAP injoignable."
        }
        lock.lock(); stream = s; lock.unlock()
        defer {
            s.close()
            lock.lock(); if stream === s { stream = nil }; lock.unlock()
        }
        _ = s.readLine(timeout: 15)                       // salutation
        switch auth {
        case .appPassword(let p): s.write("i1 LOGIN \"\(user)\" \"\(GmailClient.normalizedPassword(p))\"")
        case .oauth(let token):   s.write("i1 AUTHENTICATE XOAUTH2 \(token)")
        }
        var logged = false
        while let l = s.readLine(timeout: 20) {
            if case .tagged("i1", let ok) = IMAPIdle.parse(l) { logged = ok; break }
            if l.hasPrefix("+ ") { s.write("") }
        }
        guard logged else { return "Identifiants refusés par le serveur IMAP." }

        // Lecture seule : écouter la boîte ne marque rien comme lu.
        s.write("i2 EXAMINE INBOX")
        var count = -1
        while let l = s.readLine(timeout: 20) {
            switch IMAPIdle.parse(l) {
            case .exists(let n): count = n
            case .tagged("i2", let ok): if !ok { return "La boîte de réception n'a pas pu être ouverte." }
            default: break
            }
            if l.hasPrefix("i2 ") { break }
        }

        var n = 3
        while alive(g) {
            let tag = "i\(n)"
            n += 1
            guard s.write("\(tag) IDLE") else { return nil }
            // « + idling »
            var accepted = false
            while let l = s.readLine(timeout: 20) {
                switch IMAPIdle.parse(l) {
                case .continuation: accepted = true
                case .tagged(tag, ok: false): return "Ce serveur refuse IDLE."
                case .exists(let c): count = c
                default: break
                }
                if accepted { break }
            }
            guard accepted else { return s.isClosed ? nil : "Le serveur n'a pas accepté IDLE." }
            setState(.listening(Date()))

            var arrived = false, changed = false
            let deadline = Date().addingTimeInterval(IMAPIdle.renewAfter)
            listen: while alive(g) {
                let left = deadline.timeIntervalSinceNow
                if left <= 0 { break }                       // renouvellement
                guard let line = s.readLine(timeout: left) else {
                    if s.isClosed { return nil }             // réseau, veille : on repart
                    break                                    // délai : renouvellement
                }
                switch IMAPIdle.parse(line) {
                case .exists(let c):
                    if c > count { arrived = true }
                    count = c
                    // On laisse une demi-seconde aux autres annonces d'un
                    // même envoi groupé avant d'aller les chercher.
                    while let more = s.readLine(timeout: 0.5) {
                        if case .exists(let c2) = IMAPIdle.parse(more) { count = c2 }
                    }
                    break listen
                case .expunge:
                    count = max(0, count - 1)
                    changed = true
                    break listen
                case .fetch:
                    changed = true
                    break listen
                case .bye:
                    return nil
                default:
                    continue
                }
            }
            s.write("DONE")
            while let l = s.readLine(timeout: 20) {
                if case .tagged(tag, _) = IMAPIdle.parse(l) { break }
                if case .exists(let c) = IMAPIdle.parse(l) { if c > count { arrived = true }; count = c }
            }
            if arrived { DispatchQueue.main.async { [weak self] in self?.onNewMail?() } }
            if changed { DispatchQueue.main.async { [weak self] in self?.onChange?() } }
        }
        s.write("i99 LOGOUT")
        return nil
    }
}

extension Notification.Name {
    static let budMailIdleChanged = Notification.Name("fr.lahbib.bud.mailIdleChanged")
    static let budMailSynced = Notification.Name("fr.lahbib.bud.mailSynced")
}
