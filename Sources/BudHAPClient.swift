import Foundation
import Network
import CryptoKit

// ═══════════════════════════════════════════════════════════
//  HomeKit Accessory Protocol : le client local
//
//  BUD parle directement à l'accessoire, sur le réseau local,
//  sans cloud ni compte développeur :
//
//    1. Pair-Setup (une fois) : le code à 8 chiffres imprimé sur
//       l'appareil, SRP-6a, puis échange des clés longues Ed25519.
//       BUD garde sa clé privée et la clé publique de l'accessoire
//       (au trousseau, côté application).
//    2. Pair-Verify (à chaque connexion) : X25519 éphémère, preuve
//       mutuelle par les clés longues, puis clés de session.
//    3. HTTP chiffré : GET /accessories, GET et PUT
//       /characteristics, POST /resource (image d'une caméra),
//       et les notifications EVENT/1.0.
//
//  Foundation, Network et CryptoKit seulement : la CI compile ce
//  fichier avec un petit programme qui appaire BUD à un vrai
//  accessoire HAP-python et le pilote.
// ═══════════════════════════════════════════════════════════

struct HAPError: Error {
    let message: String
    /// Code d'erreur TLV de l'accessoire, s'il en a rendu un.
    var tlv: UInt8? = nil
    init(_ m: String, tlv: UInt8? = nil) { message = m; self.tlv = tlv }
}

/// Ce qui permet de se reconnecter sans code : à garder au trousseau.
struct HAPPairingKeys: Codable, Equatable {
    var controllerID: String
    var controllerLTSK: Data      // clé privée Ed25519 de BUD (32 octets)
    var accessoryID: String
    var accessoryLTPK: Data       // clé publique Ed25519 de l'accessoire
}

struct HAPResponse {
    let status: Int
    let headers: [String: String]
    let body: [UInt8]
    var json: [String: Any]? { try? JSONSerialization.jsonObject(with: Data(body)) as? [String: Any] }
}

/// Les codes d'installation que la spécification HAP interdit.
enum HAPSetupCode {
    static let forbidden: Set<String> = ["00000000", "11111111", "22222222", "33333333", "44444444", "55555555",
                                         "66666666", "77777777", "88888888", "99999999", "12345678", "87654321"]
    /// « 12345678 », « 123 45 678 » ou « 123-45-678 » → « 123-45-678 ».
    static func normalize(_ raw: String) -> String? {
        let d = raw.filter { $0.isNumber && $0.isASCII }
        guard d.count == 8, !forbidden.contains(d) else { return nil }
        let a = Array(d)
        return String(a[0..<3]) + "-" + String(a[3..<5]) + "-" + String(a[5..<8])
    }
}

// ─────────────────────────────────────────────────────────
//  La connexion : HTTP/1.1 en clair puis en trames chiffrées
// ─────────────────────────────────────────────────────────

final class HAPConnection {
    private let conn: NWConnection
    private let q: DispatchQueue
    private var raw: [UInt8] = []
    private var plain: [UInt8] = []
    private var cipher: HAPFrameCipher?
    private var pending: [(request: [UInt8], timeout: TimeInterval, done: (Result<HAPResponse, HAPError>) -> Void)] = []
    private var inFlight: ((Result<HAPResponse, HAPError>) -> Void)?
    private var timer: DispatchWorkItem?
    private(set) var closed = false
    private let host: String

    /// Une notification EVENT/1.0 (corps JSON).
    var onEvent: (([String: Any]) -> Void)?
    /// La connexion est tombée, avec la raison.
    var onClose: ((String) -> Void)?

    init(endpoint: NWEndpoint, queue: DispatchQueue) {
        q = queue
        switch endpoint {
        case .hostPort(let h, let p): host = "\(h):\(p)"
        case .service(let name, _, _, _): host = name.replacingOccurrences(of: " ", with: "-") + ".local"
        default: host = "accessory.local"
        }
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        tcp.enableKeepalive = true
        tcp.keepaliveIdle = 30
        conn = NWConnection(to: endpoint, using: NWParameters(tls: nil, tcp: tcp))
    }

    func open(timeout: TimeInterval = 8, _ done: @escaping (Result<Void, HAPError>) -> Void) {
        var answered = false
        let finish: (Result<Void, HAPError>) -> Void = { r in
            guard !answered else { return }
            answered = true
            done(r)
        }
        conn.stateUpdateHandler = { [weak self] st in
            guard let s = self else { return }
            switch st {
            case .ready:
                finish(.success(()))
                s.receive()
            case .waiting(let e):
                finish(.failure(HAPError(HAPConnection.explain(e))))
                s.shutdown(HAPConnection.explain(e))
            case .failed(let e):
                finish(.failure(HAPError(HAPConnection.explain(e))))
                s.shutdown(HAPConnection.explain(e))
            case .cancelled:
                finish(.failure(HAPError("connexion annulée")))
            default: break
            }
        }
        conn.start(queue: q)
        q.asyncAfter(deadline: .now() + timeout) { [weak self] in
            guard !answered else { return }
            finish(.failure(HAPError("l'accessoire ne répond pas sur le réseau local (délai dépassé)")))
            self?.shutdown("délai de connexion dépassé")
        }
    }

    static func explain(_ e: NWError) -> String {
        switch e {
        case .posix(let c) where c == .ECONNREFUSED: return "connexion refusée par l'accessoire"
        case .posix(let c) where c == .EHOSTUNREACH || c == .ENETUNREACH: return "accessoire injoignable sur ce réseau"
        case .posix(let c) where c == .ETIMEDOUT: return "l'accessoire ne répond pas (délai dépassé)"
        case .dns(let c) where c == -65570 || c == -65555:
            return "accès au réseau local refusé : Réglages Système → Confidentialité et sécurité → Réseau local → BUD"
        case .dns: return "accessoire introuvable par Bonjour (éteint, ou sur un autre réseau ?)"
        default: return "réseau : \(e.localizedDescription)"
        }
    }

    /// À partir d'ici, tout est chiffré (après Pair-Verify).
    func encrypt(with c: HAPFrameCipher) { q.async { self.cipher = c } }

    func close() { q.async { self.shutdown("fermée") } }

    private func shutdown(_ why: String) {
        guard !closed else { return }
        closed = true
        timer?.cancel()
        conn.cancel()
        let waiting = (inFlight.map { [$0] } ?? []) + pending.map { $0.done }
        inFlight = nil
        pending = []
        waiting.forEach { $0(.failure(HAPError("connexion perdue : \(why)"))) }
        onClose?(why)
    }

    /// Une requête ; elles partent une à une, dans l'ordre.
    func request(_ method: String, _ path: String, body: [UInt8] = [], type: String? = nil,
                 timeout: TimeInterval = 10, _ done: @escaping (Result<HAPResponse, HAPError>) -> Void) {
        var head = "\(method) \(path) HTTP/1.1\r\nHost: \(host)\r\n"
        if let t = type { head += "Content-Type: \(t)\r\n" }
        if method != "GET" || !body.isEmpty { head += "Content-Length: \(body.count)\r\n" }
        head += "\r\n"
        let bytes = Array(head.utf8) + body
        q.async {
            guard !self.closed else { return done(.failure(HAPError("connexion fermée"))) }
            self.pending.append((request: bytes, timeout: timeout, done: done))
            self.pump()
        }
    }

    private func pump() {
        guard inFlight == nil, !pending.isEmpty, !closed else { return }
        let next = pending.removeFirst()
        inFlight = next.done
        let out: [UInt8]
        do { out = try cipher.map { try $0.seal(next.request) } ?? next.request } catch {
            inFlight = nil
            next.done(.failure(HAPError("chiffrement impossible")))
            return pump()
        }
        let t = DispatchWorkItem { [weak self] in self?.shutdown("l'accessoire n'a pas répondu à temps") }
        timer = t
        q.asyncAfter(deadline: .now() + next.timeout, execute: t)
        conn.send(content: Data(out), completion: .contentProcessed { [weak self] e in
            if let e = e { self?.q.async { self?.shutdown(HAPConnection.explain(e)) } }
        })
    }

    private func receive() {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, complete, error in
            guard let s = self, !s.closed else { return }
            if let d = data, !d.isEmpty {
                s.raw += d
                if let c = s.cipher {
                    do { let out = try c.open(&s.raw); s.plain += out } catch {
                        return s.shutdown("trame chiffrée invalide")
                    }
                } else {
                    s.plain += s.raw
                    s.raw = []
                }
                s.parse()
            }
            if let e = error { return s.shutdown(HAPConnection.explain(e)) }
            if complete { return s.shutdown("fermée par l'accessoire") }
            s.receive()
        }
    }

    /// Découpe les messages complets : HTTP/1.1 (réponse) ou EVENT/1.0.
    private func parse() {
        while let msg = HAPConnection.nextMessage(&plain) {
            if msg.event {
                if let j = try? JSONSerialization.jsonObject(with: Data(msg.response.body)) as? [String: Any] {
                    onEvent?(j)
                }
                continue
            }
            timer?.cancel()
            timer = nil
            let done = inFlight
            inFlight = nil
            done?(.success(msg.response))
            pump()
        }
    }

    static func find(_ needle: [UInt8], in hay: [UInt8], from: Int = 0) -> Int? {
        guard hay.count >= needle.count + from else { return nil }
        var i = from
        while i <= hay.count - needle.count {
            if hay[i] == needle[0] && Array(hay[i..<(i + needle.count)]) == needle { return i }
            i += 1
        }
        return nil
    }

    /// Un message complet en tête du tampon, retiré du tampon ; nil s'il manque des octets.
    static func nextMessage(_ buf: inout [UInt8]) -> (response: HAPResponse, event: Bool)? {
        let crlf: [UInt8] = [13, 10]
        guard let end = find(crlf + crlf, in: buf) else { return nil }
        let headText = String(decoding: buf[0..<end], as: UTF8.self)
        var lines = headText.components(separatedBy: "\r\n")
        let statusLine = lines.removeFirst()
        let parts = statusLine.split(separator: " ")
        let event = statusLine.hasPrefix("EVENT/")
        let status = parts.count > 1 ? Int(parts[1]) ?? 0 : 0
        var headers: [String: String] = [:]
        for l in lines {
            guard let c = l.firstIndex(of: ":") else { continue }
            headers[l[..<c].trimmingCharacters(in: .whitespaces).lowercased()] =
                l[l.index(after: c)...].trimmingCharacters(in: .whitespaces)
        }
        let start = end + 4
        var body: [UInt8] = []
        var consumed = start
        if headers["transfer-encoding"]?.lowercased().contains("chunked") == true {
            var i = start
            while true {
                guard let le = find(crlf, in: buf, from: i) else { return nil }
                let sizeText = String(decoding: buf[i..<le], as: UTF8.self).split(separator: ";").first ?? ""
                guard let size = Int(sizeText.trimmingCharacters(in: .whitespaces), radix: 16) else { return nil }
                i = le + 2
                if size == 0 {
                    // Fin : éventuels en-têtes de fin, puis une ligne vide.
                    guard let fin = find(crlf, in: buf, from: i) else { return nil }
                    i = fin + 2
                    break
                }
                guard buf.count >= i + size + 2 else { return nil }
                body += buf[i..<(i + size)]
                i += size + 2
            }
            consumed = i
        } else if let len = headers["content-length"].flatMap({ Int($0) }) {
            guard buf.count >= start + len else { return nil }
            body = Array(buf[start..<(start + len)])
            consumed = start + len
        }
        buf.removeFirst(consumed)
        return (HAPResponse(status: status, headers: headers, body: body), event)
    }
}

// ─────────────────────────────────────────────────────────
//  L'appairage
// ─────────────────────────────────────────────────────────

enum HAPPairing {
    static let tlvType = "application/pairing+tlv8"

    static func tlvError(_ code: UInt8, verify: Bool, retry: [UInt8]? = nil) -> HAPError {
        let m: String
        switch code {
        case 2: m = verify ? "l'accessoire ne reconnaît plus BUD (appairage retiré) : appairez-le de nouveau"
                           : "code HomeKit incorrect : vérifiez les 8 chiffres imprimés sur l'appareil"
        case 3:
            let s = retry.map { r in r.reversed().reduce(0) { $0 << 8 | Int($1) } } ?? 0
            m = "trop de tentatives : l'accessoire demande d'attendre" + (s > 0 ? " \(s) s" : " un moment")
        case 4: m = "l'accessoire n'accepte plus de nouveau contrôleur"
        case 5: m = "trop d'essais de code : redémarrez l'accessoire avant de réessayer"
        case 6: m = "déjà appairé à un autre contrôleur (Apple Maison ?) : pilotez-le via Apple Maison, ou réinitialisez-le pour l'appairer à BUD"
        case 7: m = "l'accessoire est occupé par un autre appairage : réessayez dans une minute"
        default: m = "l'accessoire a refusé (erreur \(code))"
        }
        return HAPError(m, tlv: code)
    }

    private static func post(_ c: HAPConnection, _ path: String, _ items: [(UInt8, [UInt8])], expect state: UInt8,
                             verify: Bool, _ done: @escaping (Result<[UInt8: [UInt8]], HAPError>) -> Void) {
        c.request("POST", path, body: TLV8.encode(items), type: tlvType, timeout: 20) { r in
            switch r {
            case .failure(let e): done(.failure(e))
            case .success(let resp):
                guard resp.status == 200 else {
                    return done(.failure(HAPError("l'accessoire a répondu HTTP \(resp.status) à \(path)")))
                }
                let t = TLV8.decode(resp.body)
                if let e = t[TLV8.error]?.first {
                    return done(.failure(tlvError(e, verify: verify, retry: t[TLV8.retryDelay])))
                }
                guard t[TLV8.state]?.first == state else {
                    return done(.failure(HAPError("réponse d'appairage inattendue (étape \(state))")))
                }
                done(.success(t))
            }
        }
    }

    /// Pair-Setup complet (M1 → M6). `progress` décrit l'étape en cours.
    static func setup(endpoint: NWEndpoint, code rawCode: String, queue: DispatchQueue,
                      progress: @escaping (String) -> Void,
                      _ done: @escaping (Result<HAPPairingKeys, HAPError>) -> Void) {
        guard let code = HAPSetupCode.normalize(rawCode) else {
            return done(.failure(HAPError("code invalide : 8 chiffres, au format 123-45-678")))
        }
        attempt(endpoint: endpoint, code: code, queue: queue, padS: true, progress: progress) { r in
            // Un S commençant par 0 : certains accessoires le hachent sans le
            // compléter. Une seconde tentative, dans l'autre forme.
            if case .failure(let e) = r, e.tlv == 2, e.message.hasSuffix("#S0") {
                attempt(endpoint: endpoint, code: code, queue: queue, padS: false, progress: progress) { r2 in
                    done(r2.mapError { HAPError($0.message.replacingOccurrences(of: "#S0", with: ""), tlv: $0.tlv) })
                }
                return
            }
            done(r.mapError { HAPError($0.message.replacingOccurrences(of: "#S0", with: ""), tlv: $0.tlv) })
        }
    }

    private static func attempt(endpoint: NWEndpoint, code: String, queue: DispatchQueue, padS: Bool,
                                progress: @escaping (String) -> Void,
                                _ finish: @escaping (Result<HAPPairingKeys, HAPError>) -> Void) {
        let c = HAPConnection(endpoint: endpoint, queue: queue)
        let done: (Result<HAPPairingKeys, HAPError>) -> Void = { r in c.close(); finish(r) }
        progress("Connexion à l'accessoire…")
        c.open { r in
            if case .failure(let e) = r { return done(.failure(e)) }
            progress("Demande d'appairage…")
            post(c, "/pair-setup", [(TLV8.state, [1]), (TLV8.method, [0])], expect: 2, verify: false) { r in
                guard case .success(let m2) = r else { if case .failure(let e) = r { done(.failure(e)) }; return }
                guard let salt = m2[TLV8.salt], let B = m2[TLV8.publicKey] else {
                    return done(.failure(HAPError("réponse M2 incomplète (sel ou clé absente)")))
                }
                progress("Calcul SRP du code (≈ 1 s)…")
                let srp = SRPClient()
                guard let pf = srp.proof(salt: salt, B: B, password: code, padS: padS) else {
                    return done(.failure(HAPError("clé SRP de l'accessoire invalide")))
                }
                post(c, "/pair-setup", [(TLV8.state, [3]), (TLV8.publicKey, srp.A), (TLV8.proof, pf.M1)],
                     expect: 4, verify: false) { r in
                    switch r {
                    case .failure(let e):
                        // Code refusé alors que S commence par 0 : marqué pour l'autre forme.
                        if e.tlv == 2 && padS && pf.sHasLeadingZero { return done(.failure(HAPError(e.message + "#S0", tlv: 2))) }
                        return done(.failure(e))
                    case .success(let m4):
                        guard m4[TLV8.proof] == pf.M2 else {
                            return done(.failure(HAPError("preuve SRP de l'accessoire invalide : ce n'est peut-être pas l'appareil attendu")))
                        }
                        exchange(c, K: pf.K, progress: progress, done)
                    }
                }
            }
        }
    }

    /// M5 → M6 : échange chiffré des clés longues.
    private static func exchange(_ c: HAPConnection, K: [UInt8], progress: @escaping (String) -> Void,
                                 _ done: @escaping (Result<HAPPairingKeys, HAPError>) -> Void) {
        progress("Échange des clés…")
        let ltsk = Curve25519.Signing.PrivateKey()
        let ltpk = Array(ltsk.publicKey.rawRepresentation)
        let myID = UUID().uuidString.uppercased()
        let encKey = HAPCrypto.hkdf(K, salt: "Pair-Setup-Encrypt-Salt", info: "Pair-Setup-Encrypt-Info")
        let ctrlX = HAPCrypto.bytes(HAPCrypto.hkdf(K, salt: "Pair-Setup-Controller-Sign-Salt",
                                                   info: "Pair-Setup-Controller-Sign-Info"))
        let sealed: [UInt8]
        do {
            let sig = Array(try ltsk.signature(for: ctrlX + Array(myID.utf8) + ltpk))
            let sub = TLV8.encode([(TLV8.identifier, Array(myID.utf8)), (TLV8.publicKey, ltpk), (TLV8.signature, sig)])
            sealed = try HAPCrypto.seal(sub, key: encKey, nonce: HAPCrypto.nonce("PS-Msg05"))
        } catch { return done(.failure(HAPError("signature impossible : \(error.localizedDescription)"))) }

        post(c, "/pair-setup", [(TLV8.state, [5]), (TLV8.encrypted, sealed)], expect: 6, verify: false) { r in
            switch r {
            case .failure(let e): done(.failure(e))
            case .success(let m6):
                guard let enc = m6[TLV8.encrypted],
                      let plain = try? HAPCrypto.open(enc, key: encKey, nonce: HAPCrypto.nonce("PS-Msg06")) else {
                    return done(.failure(HAPError("réponse M6 illisible")))
                }
                let sub = TLV8.decode(plain)
                guard let idB = sub[TLV8.identifier], let pk = sub[TLV8.publicKey], let sig = sub[TLV8.signature],
                      let key = try? Curve25519.Signing.PublicKey(rawRepresentation: pk) else {
                    return done(.failure(HAPError("réponse M6 incomplète")))
                }
                let accX = HAPCrypto.bytes(HAPCrypto.hkdf(K, salt: "Pair-Setup-Accessory-Sign-Salt",
                                                          info: "Pair-Setup-Accessory-Sign-Info"))
                guard key.isValidSignature(sig, for: accX + idB + pk) else {
                    return done(.failure(HAPError("signature de l'accessoire invalide")))
                }
                done(.success(HAPPairingKeys(controllerID: myID, controllerLTSK: ltsk.rawRepresentation,
                                             accessoryID: String(decoding: idB, as: UTF8.self),
                                             accessoryLTPK: Data(pk))))
            }
        }
    }

    /// Pair-Verify sur une connexion ouverte ; la chiffre en cas de succès.
    static func verify(_ c: HAPConnection, keys: HAPPairingKeys,
                       _ done: @escaping (Result<Void, HAPError>) -> Void) {
        let eph = Curve25519.KeyAgreement.PrivateKey()
        let ephPub = Array(eph.publicKey.rawRepresentation)
        post(c, "/pair-verify", [(TLV8.state, [1]), (TLV8.publicKey, ephPub)], expect: 2, verify: true) { r in
            guard case .success(let m2) = r else { if case .failure(let e) = r { done(.failure(e)) }; return }
            guard let accEph = m2[TLV8.publicKey], let enc = m2[TLV8.encrypted],
                  let accKey = try? Curve25519.KeyAgreement.PublicKey(rawRepresentation: accEph),
                  let shared = try? eph.sharedSecretFromKeyAgreement(with: accKey) else {
                return done(.failure(HAPError("réponse de vérification incomplète")))
            }
            let secret: [UInt8] = shared.withUnsafeBytes { Array($0) }
            let sk = HAPCrypto.hkdf(secret, salt: "Pair-Verify-Encrypt-Salt", info: "Pair-Verify-Encrypt-Info")
            guard let plain = try? HAPCrypto.open(enc, key: sk, nonce: HAPCrypto.nonce("PV-Msg02")) else {
                return done(.failure(HAPError("vérification illisible : clés incohérentes")))
            }
            let sub = TLV8.decode(plain)
            guard let idB = sub[TLV8.identifier], let sig = sub[TLV8.signature],
                  let ltpk = try? Curve25519.Signing.PublicKey(rawRepresentation: keys.accessoryLTPK) else {
                return done(.failure(HAPError("vérification incomplète")))
            }
            guard String(decoding: idB, as: UTF8.self) == keys.accessoryID else {
                return done(.failure(HAPError("un autre accessoire répond à cette adresse (identifiant différent)")))
            }
            guard ltpk.isValidSignature(sig, for: accEph + idB + ephPub) else {
                return done(.failure(HAPError("signature de l'accessoire invalide : ce n'est pas l'appareil appairé")))
            }
            let sealed: [UInt8]
            do {
                let ltsk = try Curve25519.Signing.PrivateKey(rawRepresentation: keys.controllerLTSK)
                let mySig = Array(try ltsk.signature(for: ephPub + Array(keys.controllerID.utf8) + accEph))
                let sub3 = TLV8.encode([(TLV8.identifier, Array(keys.controllerID.utf8)), (TLV8.signature, mySig)])
                sealed = try HAPCrypto.seal(sub3, key: sk, nonce: HAPCrypto.nonce("PV-Msg03"))
            } catch { return done(.failure(HAPError("clé de BUD illisible : appairez de nouveau"))) }
            post(c, "/pair-verify", [(TLV8.state, [3]), (TLV8.encrypted, sealed)], expect: 4, verify: true) { r in
                switch r {
                case .failure(let e): done(.failure(e))
                case .success:
                    c.encrypt(with: HAPFrameCipher(
                        writeKey: HAPCrypto.hkdf(secret, salt: "Control-Salt", info: "Control-Write-Encryption-Key"),
                        readKey: HAPCrypto.hkdf(secret, salt: "Control-Salt", info: "Control-Read-Encryption-Key")))
                    done(.success(()))
                }
            }
        }
    }
}

// ─────────────────────────────────────────────────────────
//  La base d'accessoires
// ─────────────────────────────────────────────────────────

struct HAPCharacteristic {
    let aid: Int
    let iid: Int
    let type: String          // forme courte : « 25 », « 7C »…
    let perms: [String]
    let format: String
    var value: Any?
    let minValue: Double?
    let maxValue: Double?
    var readable: Bool { perms.contains("pr") }
    var notifies: Bool { perms.contains("ev") }
}

struct HAPService {
    let iid: Int
    let type: String
    let characteristics: [HAPCharacteristic]
    func char(_ type: String) -> HAPCharacteristic? { characteristics.first { $0.type == type } }
}

struct HAPAccessory {
    let aid: Int
    let services: [HAPService]
    func service(_ type: String) -> HAPService? { services.first { $0.type == type } }
    var info: HAPService? { service("3E") }
    var name: String { info?.char("23")?.value as? String ?? "Accessoire \(aid)" }
    var manufacturer: String { info?.char("20")?.value as? String ?? "" }
    var model: String { info?.char("21")?.value as? String ?? "" }
}

enum HAPTypes {
    /// « 00000025-0000-1000-8000-0026BB765291 » → « 25 ».
    static func short(_ t: String) -> String {
        let u = t.uppercased()
        if u.hasSuffix("-0000-1000-8000-0026BB765291"), let head = u.split(separator: "-").first {
            let s = head.drop { $0 == "0" }
            return s.isEmpty ? "0" : String(s)
        }
        return u
    }

    static func parse(_ j: [String: Any]) -> [HAPAccessory] {
        guard let accs = j["accessories"] as? [[String: Any]] else { return [] }
        return accs.compactMap { a in
            guard let aid = (a["aid"] as? NSNumber)?.intValue else { return nil }
            let services: [HAPService] = (a["services"] as? [[String: Any]] ?? []).compactMap { s in
                guard let iid = (s["iid"] as? NSNumber)?.intValue, let type = s["type"] as? String else { return nil }
                let chars: [HAPCharacteristic] = (s["characteristics"] as? [[String: Any]] ?? []).compactMap { c in
                    guard let ciid = (c["iid"] as? NSNumber)?.intValue, let ct = c["type"] as? String else { return nil }
                    return HAPCharacteristic(aid: aid, iid: ciid, type: short(ct), perms: c["perms"] as? [String] ?? [],
                                             format: c["format"] as? String ?? "", value: c["value"],
                                             minValue: (c["minValue"] as? NSNumber)?.doubleValue,
                                             maxValue: (c["maxValue"] as? NSNumber)?.doubleValue)
                }
                return HAPService(iid: iid, type: short(type), characteristics: chars)
            }
            return HAPAccessory(aid: aid, services: services)
        }
    }

    /// Le sens d'un statut HAP négatif.
    static func status(_ s: Int) -> String {
        switch s {
        case -70401: return "droits insuffisants"
        case -70402: return "l'appareil ne répond pas (hors de portée de son pont ?)"
        case -70403: return "l'appareil est occupé"
        case -70404: return "valeur en lecture seule"
        case -70405: return "valeur en écriture seule"
        case -70406: return "notifications non prises en charge"
        case -70407: return "l'appareil manque de ressources"
        case -70408: return "délai dépassé côté appareil"
        case -70409: return "caractéristique inexistante"
        case -70410: return "valeur refusée par l'appareil"
        case -70411: return "autorisation insuffisante"
        default: return "erreur \(s)"
        }
    }
}

// ─────────────────────────────────────────────────────────
//  La session : une connexion vérifiée, rouverte à la demande
// ─────────────────────────────────────────────────────────

final class HAPSession {
    let endpoint: NWEndpoint
    let keys: HAPPairingKeys
    private let q = DispatchQueue(label: "bud.hap.session")
    private let callbackQueue: DispatchQueue
    private var conn: HAPConnection?
    private var opening: [(Result<HAPConnection, HAPError>) -> Void] = []
    /// Abonnements à rejouer après une reconnexion.
    private var subscribed: [(Int, Int)] = []

    /// Des valeurs changées : (aid, iid, valeur).
    var onEvent: (([(Int, Int, Any)]) -> Void)?
    var onDisconnect: ((String) -> Void)?

    init(endpoint: NWEndpoint, keys: HAPPairingKeys, callbackQueue: DispatchQueue = .main) {
        self.endpoint = endpoint
        self.keys = keys
        self.callbackQueue = callbackQueue
    }

    var connected: Bool { q.sync { conn != nil && conn?.closed == false } }

    private func deliver<T>(_ r: Result<T, HAPError>, _ done: @escaping (Result<T, HAPError>) -> Void) {
        callbackQueue.async { done(r) }
    }

    /// Une connexion vérifiée, ouverte si besoin (une seule à la fois).
    private func ensure(_ done: @escaping (Result<HAPConnection, HAPError>) -> Void) {
        q.async {
            if let c = self.conn, !c.closed { return done(.success(c)) }
            self.opening.append(done)
            guard self.opening.count == 1 else { return }
            let c = HAPConnection(endpoint: self.endpoint, queue: self.q)
            let finish: (Result<HAPConnection, HAPError>) -> Void = { r in
                let waiting = self.opening
                self.opening = []
                waiting.forEach { $0(r) }
            }
            c.open { r in
                if case .failure(let e) = r { return finish(.failure(e)) }
                HAPPairing.verify(c, keys: self.keys) { r in
                    self.q.async {
                        switch r {
                        case .failure(let e): c.close(); finish(.failure(e))
                        case .success:
                            c.onEvent = { [weak self] j in self?.event(j) }
                            c.onClose = { [weak self, weak c] why in
                                guard let s = self else { return }
                                if let c = c, s.conn === c { s.conn = nil }
                                s.callbackQueue.async { s.onDisconnect?(why) }
                            }
                            self.conn = c
                            if !self.subscribed.isEmpty { self.sendSubscribe(c, self.subscribed, true) { _ in } }
                            finish(.success(c))
                        }
                    }
                }
            }
        }
    }

    private func event(_ j: [String: Any]) {
        let list = (j["characteristics"] as? [[String: Any]] ?? []).compactMap { c -> (Int, Int, Any)? in
            guard let a = (c["aid"] as? NSNumber)?.intValue, let i = (c["iid"] as? NSNumber)?.intValue,
                  let v = c["value"] else { return nil }
            return (a, i, v)
        }
        guard !list.isEmpty else { return }
        callbackQueue.async { self.onEvent?(list) }
    }

    /// Vérifie la connexion (Pair-Verify) sans rien lire.
    func connect(_ done: @escaping (Result<Void, HAPError>) -> Void) {
        ensure { r in self.deliver(r.map { _ in () }, done) }
    }

    func accessories(_ done: @escaping (Result<[HAPAccessory], HAPError>) -> Void) {
        ensure { r in
            guard case .success(let c) = r else { if case .failure(let e) = r { self.deliver(Result<[HAPAccessory], HAPError>.failure(e), done) }; return }
            c.request("GET", "/accessories", timeout: 20) { r in
                switch r {
                case .failure(let e): self.deliver(.failure(e), done)
                case .success(let resp):
                    guard resp.status == 200, let j = resp.json else {
                        return self.deliver(.failure(HAPError("liste d'accessoires illisible (HTTP \(resp.status))")), done)
                    }
                    self.deliver(.success(HAPTypes.parse(j)), done)
                }
            }
        }
    }

    /// Lit des valeurs ; une valeur en échec rend son statut à la place.
    func read(_ ids: [(Int, Int)], _ done: @escaping (Result<[(Int, Int, Any?, Int)], HAPError>) -> Void) {
        guard !ids.isEmpty else { return deliver(.success([]), done) }
        ensure { r in
            guard case .success(let c) = r else { if case .failure(let e) = r { self.deliver(Result<[(Int, Int, Any?, Int)], HAPError>.failure(e), done) }; return }
            let query = ids.map { "\($0.0).\($0.1)" }.joined(separator: ",")
            c.request("GET", "/characteristics?id=\(query)") { r in
                switch r {
                case .failure(let e): self.deliver(.failure(e), done)
                case .success(let resp):
                    guard resp.status == 200 || resp.status == 207, let j = resp.json,
                          let list = j["characteristics"] as? [[String: Any]] else {
                        return self.deliver(.failure(HAPError("lecture refusée (HTTP \(resp.status))")), done)
                    }
                    self.deliver(.success(list.compactMap { c in
                        guard let a = (c["aid"] as? NSNumber)?.intValue, let i = (c["iid"] as? NSNumber)?.intValue else { return nil }
                        return (a, i, c["value"], (c["status"] as? NSNumber)?.intValue ?? 0)
                    }), done)
                }
            }
        }
    }

    /// Écrit des valeurs ; rend l'erreur réelle de la première refusée.
    func write(_ values: [(Int, Int, Any)], _ done: @escaping (Result<Void, HAPError>) -> Void) {
        ensure { r in
            guard case .success(let c) = r else { if case .failure(let e) = r { self.deliver(Result<Void, HAPError>.failure(e), done) }; return }
            let body: [String: Any] = ["characteristics": values.map { ["aid": $0.0, "iid": $0.1, "value": $0.2] }]
            guard let d = try? JSONSerialization.data(withJSONObject: body) else {
                return self.deliver(.failure(HAPError("valeur impossible à encoder")), done)
            }
            c.request("PUT", "/characteristics", body: Array(d), type: "application/hap+json") { r in
                switch r {
                case .failure(let e): self.deliver(.failure(e), done)
                case .success(let resp): self.deliver(HAPSession.writeResult(resp), done)
                }
            }
        }
    }

    static func writeResult(_ resp: HAPResponse) -> Result<Void, HAPError> {
        if resp.status == 204 || resp.status == 200 { return .success(()) }
        if resp.status == 207, let list = resp.json?["characteristics"] as? [[String: Any]] {
            if let bad = list.compactMap({ ($0["status"] as? NSNumber)?.intValue }).first(where: { $0 != 0 }) {
                return .failure(HAPError(HAPTypes.status(bad)))
            }
            return .success(())
        }
        return .failure(HAPError("commande refusée (HTTP \(resp.status))"))
    }

    /// Demande les notifications de ces valeurs (rejouées à la reconnexion).
    func subscribe(_ ids: [(Int, Int)], _ done: @escaping (Result<Void, HAPError>) -> Void) {
        guard !ids.isEmpty else { return deliver(.success(()), done) }
        ensure { r in
            guard case .success(let c) = r else { if case .failure(let e) = r { self.deliver(Result<Void, HAPError>.failure(e), done) }; return }
            self.q.async {
                for id in ids where !self.subscribed.contains(where: { $0 == id }) { self.subscribed.append(id) }
            }
            self.sendSubscribe(c, ids, true) { r in self.deliver(r, done) }
        }
    }

    private func sendSubscribe(_ c: HAPConnection, _ ids: [(Int, Int)], _ on: Bool, _ done: @escaping (Result<Void, HAPError>) -> Void) {
        let body: [String: Any] = ["characteristics": ids.map { ["aid": $0.0, "iid": $0.1, "ev": on] }]
        guard let d = try? JSONSerialization.data(withJSONObject: body) else { return done(.failure(HAPError("encodage"))) }
        c.request("PUT", "/characteristics", body: Array(d), type: "application/hap+json") { r in
            switch r {
            case .failure(let e): done(.failure(e))
            case .success(let resp): done(HAPSession.writeResult(resp))
            }
        }
    }

    /// Une image d'une caméra HomeKit (POST /resource), en JPEG.
    func snapshot(aid: Int?, width: Int = 640, height: Int = 360, _ done: @escaping (Result<Data, HAPError>) -> Void) {
        ensure { r in
            guard case .success(let c) = r else { if case .failure(let e) = r { self.deliver(Result<Data, HAPError>.failure(e), done) }; return }
            var body: [String: Any] = ["resource-type": "image", "image-width": width, "image-height": height]
            if let a = aid { body["aid"] = a }
            guard let d = try? JSONSerialization.data(withJSONObject: body) else {
                return self.deliver(.failure(HAPError("requête d'image impossible")), done)
            }
            c.request("POST", "/resource", body: Array(d), type: "application/hap+json", timeout: 20) { r in
                switch r {
                case .failure(let e): self.deliver(.failure(e), done)
                case .success(let resp):
                    guard resp.status == 200, !resp.body.isEmpty else {
                        return self.deliver(.failure(HAPError("la caméra n'a pas rendu d'image (HTTP \(resp.status))")), done)
                    }
                    self.deliver(.success(Data(resp.body)), done)
                }
            }
        }
    }

    /// Retire l'appairage de BUD sur l'accessoire (POST /pairings,
    /// RemovePairing) : il redevient libre pour Apple Maison ou un autre.
    func removePairing(_ done: @escaping (Result<Void, HAPError>) -> Void) {
        ensure { r in
            guard case .success(let c) = r else { if case .failure(let e) = r { self.deliver(Result<Void, HAPError>.failure(e), done) }; return }
            let body = TLV8.encode([(TLV8.state, [1]), (TLV8.method, [4]),
                                    (TLV8.identifier, Array(self.keys.controllerID.utf8))])
            c.request("POST", "/pairings", body: body, type: HAPPairing.tlvType) { r in
                switch r {
                case .failure(let e): self.deliver(.failure(e), done)
                case .success(let resp):
                    let t = TLV8.decode(resp.body)
                    if let e = t[TLV8.error]?.first {
                        self.deliver(.failure(HAPPairing.tlvError(e, verify: true)), done)
                    } else if resp.status != 200 {
                        self.deliver(.failure(HAPError("retrait refusé (HTTP \(resp.status))")), done)
                    } else {
                        self.deliver(.success(()), done)
                    }
                }
            }
        }
    }

    func close() { q.async { self.conn?.close(); self.conn = nil } }
}
