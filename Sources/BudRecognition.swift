import Cocoa
import AVFoundation

// ═══════════════════════════════════════════════════════════
//  Identifier un morceau — l'écoute
//
//  BUD écoute le micro quelques secondes et demande à AudD ce
//  qui joue. Seulement quand on le lui demande (bouton, chat) ;
//  jamais en arrière-plan.
//
//  Déroulé :
//    1. vérifications : une clé AudD dans le Trousseau, un micro
//       branché, l'autorisation micro (demandée si besoin) ;
//    2. capture avec AVAudioEngine, convertie en mono 16 kHz ;
//    3. première recherche à 6 s ; si rien, l'écoute continue
//       et une seconde recherche part à 11 s, avec tout l'extrait ;
//    4. arrêt immédiat du micro dès qu'un morceau est trouvé, en
//       cas d'erreur, ou d'annulation (bouton, fermeture du volet).
//
//  L'extrait ne touche jamais le disque : il part en mémoire,
//  dans le corps d'une requête HTTPS, avec la clé — jamais dans
//  l'URL. Au plus deux requêtes par écoute.
// ═══════════════════════════════════════════════════════════

/// La clé AudD : dans le Trousseau, lisible seulement Mac déverrouillé,
/// jamais synchronisée ailleurs, jamais écrite dans un fichier.
enum RecognitionKeychain {
    private static let service = "fr.lahbib.bud.music"
    private static let account = "audd.token"

    static var token: String? {
        let q: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess,
              let d = out as? Data, let s = String(data: d, encoding: .utf8), !s.isEmpty else { return nil }
        return s
    }

    @discardableResult
    static func save(_ token: String) -> Bool {
        let t = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, let d = t.data(using: .utf8) else { return false }
        remove()
        let q: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
            kSecValueData as String: d,
        ]
        return SecItemAdd(q as CFDictionary, nil) == errSecSuccess
    }

    static func remove() {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                kSecAttrService as String: service,
                                kSecAttrAccount as String: account]
        SecItemDelete(q as CFDictionary)
    }
}

final class MusicRecognitionService {
    static let shared = MusicRecognitionService()

    /// Ce qui permet de lever une erreur.
    enum Fix: Equatable { case none, microphoneSettings, key }

    enum Phase: Equatable {
        case idle
        /// Pas de clé AudD : il faut la saisir.
        case needsKey
        /// On attend la réponse à la demande d'autorisation du micro.
        case preparing
        /// Le micro écoute ; `searching` : une première recherche est en
        /// cours pendant que l'écoute continue.
        case listening(elapsed: Double, total: Double, level: Float, searching: Bool)
        /// L'écoute est finie, la dernière recherche est en cours.
        case identifying
        case matched(RecognizedTrack)
        case noMatch
        case failed(String, Fix)
    }

    static let firstTry: Double = 6
    static let maxDuration: Double = 11
    private static let rate: Double = 16_000

    private(set) var phase: Phase = .idle {
        didSet { observers.values.forEach { $0(phase) } }
    }
    private var observers: [UUID: (Phase) -> Void] = [:]

    private var engine: AVAudioEngine?
    private var tick: Timer?
    private var task: URLSessionDataTask?
    private var started: Date?
    private var attempts = 0
    private var level: Float = 0
    /// Change à chaque écoute et à chaque annulation : une réponse qui
    /// arrive pour une écoute abandonnée est ignorée.
    private var generation = 0
    /// Les échantillons, sur leur propre file (le micro écrit depuis son fil).
    private let q = DispatchQueue(label: "fr.lahbib.bud.recognition")
    private var samples: [Int16] = []
    private var liveGeneration = 0
    /// Appelé une fois, à la fin (trouvé, rien, erreur, annulé).
    private var completion: ((Phase) -> Void)?

    private init() {
        phase = RecognitionKeychain.token == nil ? .needsKey : .idle
    }

    @discardableResult
    func observe(_ f: @escaping (Phase) -> Void) -> UUID {
        let id = UUID()
        observers[id] = f
        return id
    }

    func remove(_ id: UUID) { observers[id] = nil }

    var hasKey: Bool { RecognitionKeychain.token != nil }

    /// Le micro qu'utilisera l'écoute, pour le dire avant d'écouter.
    var inputName: String? { AVCaptureDevice.default(for: .audio)?.localizedName }

    var isBusy: Bool {
        switch phase {
        case .preparing, .listening, .identifying: return true
        default: return false
        }
    }

    func saveKey(_ token: String) -> Bool {
        let ok = RecognitionKeychain.save(token)
        if ok, !isBusy { phase = .idle }
        return ok
    }

    func forgetKey() {
        cancel()
        RecognitionKeychain.remove()
        phase = .needsKey
    }

    func askForKey() {
        cancel()
        phase = .needsKey
    }

    /// Revient à l'écran de départ (après un résultat).
    func reset() {
        guard !isBusy else { return }
        phase = hasKey ? .idle : .needsKey
    }

    // ═════════ Écouter ═════════

    func start(completion: ((Phase) -> Void)? = nil) {
        guard !isBusy else { return }
        self.completion = completion
        guard hasKey else { finish(.needsKey); return }
        guard AVCaptureDevice.default(for: .audio) != nil else {
            finish(.failed("Aucun micro n'est branché sur ce Mac. Branchez un micro (USB, webcam, casque) puis réessayez.", .none))
            return
        }
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            begin()
        case .notDetermined:
            phase = .preparing
            AVCaptureDevice.requestAccess(for: .audio) { ok in
                DispatchQueue.main.async { [weak self] in
                    guard let s = self, s.phase == .preparing else { return }
                    if ok { s.begin() } else { s.finish(Self.denied) }
                }
            }
        default:
            finish(Self.denied)
        }
    }

    private static let denied = Phase.failed(
        "BUD n'a pas accès au micro. Autorisez-le dans Réglages Système → Confidentialité et sécurité → Micro, puis réessayez.",
        .microphoneSettings)

    private func begin() {
        generation += 1
        let gen = generation
        let engine = AVAudioEngine()
        let input = engine.inputNode
        let fmt = input.outputFormat(forBus: 0)
        // Sans entrée réelle, le format est vide : installer l'écoute
        // planterait. On le dit plutôt.
        guard fmt.sampleRate > 0, fmt.channelCount > 0 else {
            finish(.failed("Le micro ne fournit aucun son. Vérifiez l'entrée choisie dans Réglages Système → Son → Entrée.", .none))
            return
        }
        guard let out = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: Self.rate, channels: 1, interleaved: true),
              let conv = AVAudioConverter(from: fmt, to: out) else {
            finish(.failed("Le format du micro (\(Int(fmt.sampleRate)) Hz, \(fmt.channelCount) canaux) n'a pas pu être converti.", .none))
            return
        }
        q.sync {
            samples.removeAll(keepingCapacity: true)
            samples.reserveCapacity(Int(Self.rate * Self.maxDuration))
            liveGeneration = gen
        }
        input.installTap(onBus: 0, bufferSize: 4096, format: fmt) { [weak self] buf, _ in
            self?.ingest(buf, conv, out, gen)
        }
        do {
            engine.prepare()
            try engine.start()
        } catch {
            input.removeTap(onBus: 0)
            finish(.failed("Le micro n'a pas pu démarrer : \(error.localizedDescription)", .none))
            return
        }
        self.engine = engine
        started = Date()
        attempts = 0
        level = 0
        phase = .listening(elapsed: 0, total: Self.maxDuration, level: 0, searching: false)
        BudAvatarController.shared.hold(.listening, source: "recognition")
        let t = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in self?.progress() }
        RunLoop.main.add(t, forMode: .common)
        tick = t
    }

    /// Sur le fil du micro : niveau, conversion, ajout aux échantillons.
    private func ingest(_ buf: AVAudioPCMBuffer, _ conv: AVAudioConverter, _ out: AVAudioFormat, _ gen: Int) {
        var rms: Float = 0
        if let ch = buf.floatChannelData?[0], buf.frameLength > 0 {
            var sum: Float = 0
            for i in 0..<Int(buf.frameLength) { sum += ch[i] * ch[i] }
            rms = (sum / Float(buf.frameLength)).squareRoot()
        }
        let cap = AVAudioFrameCount(Double(buf.frameLength) * out.sampleRate / buf.format.sampleRate) + 64
        guard let ob = AVAudioPCMBuffer(pcmFormat: out, frameCapacity: cap) else { return }
        var fed = false
        var err: NSError?
        conv.convert(to: ob, error: &err) { _, status in
            if fed { status.pointee = .noDataNow; return nil }
            fed = true
            status.pointee = .haveData
            return buf
        }
        guard err == nil, ob.frameLength > 0, let p = ob.int16ChannelData?[0] else { return }
        let chunk = Array(UnsafeBufferPointer(start: p, count: Int(ob.frameLength)))
        q.async { [weak self] in
            guard let s = self, s.liveGeneration == gen else { return }
            s.samples.append(contentsOf: chunk)
        }
        DispatchQueue.main.async { [weak self] in
            // Un niveau lissé, pour l'indicateur : monte vite, descend doucement.
            guard let s = self else { return }
            s.level = max(rms, s.level * 0.85)
        }
    }

    private func progress() {
        guard case let .listening(_, total, _, searching) = phase, let t0 = started else { return }
        let el = Date().timeIntervalSince(t0)
        if attempts == 0 && el >= Self.firstTry {
            attempts = 1
            send(final: false)
            phase = .listening(elapsed: el, total: total, level: level, searching: true)
            return
        }
        if el >= Self.maxDuration {
            stopCapture()
            attempts = 2
            phase = .identifying
            BudAvatarController.shared.hold(.thinking, source: "recognition")
            send(final: true)
            return
        }
        phase = .listening(elapsed: el, total: total, level: level, searching: searching)
    }

    // ═════════ Demander à AudD ═════════

    private func send(final: Bool) {
        guard let token = RecognitionKeychain.token else { finish(.needsKey); return }
        let gen = generation
        let pcm = q.sync { samples }
        let wav = WAVEncoder.encode(samples: pcm, sampleRate: Int(Self.rate))
        let boundary = "BUD-\(UUID().uuidString)"
        let market = (Locale.current.regionCode ?? "FR").lowercased()
        var req = URLRequest(url: AudDRequest.endpoint, timeoutInterval: 25)
        req.httpMethod = "POST"
        req.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        req.httpBody = AudDRequest.body(token: token, wav: wav, boundary: boundary, market: market)
        task?.cancel()
        let t = URLSession.shared.dataTask(with: req) { [weak self] data, resp, error in
            DispatchQueue.main.async {
                guard let s = self, s.generation == gen else { return }
                s.handle(data: data, response: resp, error: error, final: final)
            }
        }
        task = t
        t.resume()
    }

    private func handle(data: Data?, response: URLResponse?, error: Error?, final: Bool) {
        if let e = error as? URLError {
            if e.code == .cancelled { return }
            finish(.failed(Self.networkText(e), .none))
            return
        }
        if let e = error {
            finish(.failed("La demande à AudD a échoué : \(e.localizedDescription)", .none))
            return
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard let data = data, !data.isEmpty else {
            finish(.failed("AudD n'a rien répondu (HTTP \(status)).", .none))
            return
        }
        switch AudDResponse.parse(data) {
        case .match(let track):
            finish(.matched(track))
        case .noMatch:
            // Première recherche infructueuse : l'écoute continue, la
            // seconde partira avec un extrait plus long.
            if final || !isListening { finish(.noMatch) }
            else if case let .listening(el, total, lv, _) = phase {
                phase = .listening(elapsed: el, total: total, level: lv, searching: false)
            }
        case .apiError(let code, let message):
            let fix: Fix = (code == 900) ? .key : .none
            finish(.failed(AudDResponse.userText(code: code, message: message), fix))
        }
    }

    private var isListening: Bool {
        if case .listening = phase { return true }
        return false
    }

    private static func networkText(_ e: URLError) -> String {
        switch e.code {
        case .notConnectedToInternet, .networkConnectionLost, .dataNotAllowed, .internationalRoamingOff:
            return "Pas de connexion Internet : AudD ne peut pas être joint. Le micro a été coupé ; réessayez une fois connecté."
        case .timedOut:
            return "AudD n'a pas répondu à temps. Réessayez dans un instant."
        case .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed:
            return "Le service AudD est injoignable pour le moment (\(e.localizedDescription))."
        case .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasBadDate:
            return "La connexion sécurisée à AudD a échoué (\(e.localizedDescription))."
        default:
            return "La demande à AudD a échoué : \(e.localizedDescription)"
        }
    }

    // ═════════ Fin, annulation ═════════

    /// Coupe le micro tout de suite : tap retiré, moteur arrêté.
    private func stopCapture() {
        tick?.invalidate()
        tick = nil
        if let e = engine {
            e.inputNode.removeTap(onBus: 0)
            e.stop()
        }
        engine = nil
        q.sync { liveGeneration = -1 }
    }

    private func finish(_ p: Phase) {
        stopCapture()
        task?.cancel()
        task = nil
        BudAvatarController.shared.hold(nil, source: "recognition")
        if case .matched = p { BudAvatarController.shared.pulse(.success, for: 2.6) }
        phase = p
        let c = completion
        completion = nil
        c?(p)
    }

    /// Annule l'écoute en cours (bouton, volet fermé, application quittée).
    func cancel() {
        guard isBusy else { return }
        generation += 1
        q.sync { samples.removeAll() }
        let c = completion
        completion = nil
        stopCapture()
        task?.cancel()
        task = nil
        BudAvatarController.shared.hold(nil, source: "recognition")
        phase = hasKey ? .idle : .needsKey
        c?(.idle)
    }
}
