import Cocoa
import Network
import CryptoKit
import AuthenticationServices

// ═══════════════════════════════════════════════════════════
//  La maison, en direct
//
//  Plus de Raccourcis : BUD parle lui-même à chaque pont.
//
//    • Somfy TaHoma      API locale « Developer Mode », sur le
//                        réseau de la maison, jeton Bearer,
//                        certificat de l'autorité Overkiz.
//    • Aqara (cloud)     Open API v3, région choisie — Chine
//                        (open-cn) ou Europe (open-ger)… —,
//                        requêtes signées MD5.
//    • Caméra Aqara G3   flux RTSP local, activé dans Aqara
//                        Home.
//    • Netatmo Énergie   OAuth2 par ASWebAuthenticationSession,
//                        homesdata / homestatus / consignes.
//
//  Ce qui est secret — jetons, clés, mots de passe, l'adresse
//  RTSP qui contient l'identifiant de la caméra — vit dans le
//  trousseau, jamais sur disque. Le reste — quels ponts, quelles
//  pièces — dans `home-bridges.json`.
//
//  Chaque commande rend la vraie réponse de l'appareil ou du
//  service ; BUDs passe au travail pendant, puis content ou
//  déçu selon ce qui est revenu.
// ═══════════════════════════════════════════════════════════

// ─────────────────────────────────────────────────────────
//  Le trousseau
// ─────────────────────────────────────────────────────────

enum KeychainHelper {
    static let service = "fr.lahbib.bud.home"

    @discardableResult
    static func set(_ data: Data, account: String) -> Bool {
        delete(account)
        let q: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            // Lisible seulement Mac déverrouillé, jamais synchronisé ailleurs.
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
            kSecValueData as String: data
        ]
        return SecItemAdd(q as CFDictionary, nil) == errSecSuccess
    }

    static func get(_ account: String) -> Data? {
        let q: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess else { return nil }
        return out as? Data
    }

    static func delete(_ account: String) {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                kSecAttrService as String: service,
                                kSecAttrAccount as String: account]
        SecItemDelete(q as CFDictionary)
    }

    /// Les secrets d'un pont, en un seul élément JSON.
    static func secrets(_ bridge: String) -> [String: String] {
        guard let d = get("bridge." + bridge),
              let o = try? JSONSerialization.jsonObject(with: d) as? [String: String] else { return [:] }
        return o
    }
    static func setSecrets(_ s: [String: String], for bridge: String) {
        if let d = try? JSONSerialization.data(withJSONObject: s) { set(d, account: "bridge." + bridge) }
    }
}

// ─────────────────────────────────────────────────────────
//  Le modèle
// ─────────────────────────────────────────────────────────

enum BridgeKind: String, Codable, CaseIterable {
    case tahoma, aqara, aqaraG3, netatmo
    /// HomeKit en direct (code à 8 chiffres), et Apple Maison via Raccourcis.
    case hap, appleHome
    /// Matter, réseau propre à BUD (second contrôleur possible).
    case matter

    /// Les ponts « cloud / avancé » : identifiants de développeur ou jetons.
    static let cloudKinds: [BridgeKind] = [.tahoma, .aqara, .aqaraG3, .netatmo]
    var isLocalHomeKit: Bool { self == .hap || self == .appleHome || self == .matter }

    var title: String {
        switch self {
        case .hap:     return "HomeKit local"
        case .matter:  return "Matter"
        case .appleHome: return "Apple Maison"
        case .tahoma:  return "Somfy TaHoma"
        case .aqara:   return "Hub Aqara"
        case .aqaraG3: return "Caméra Aqara G3"
        case .netatmo: return "Chauffage Netatmo"
        }
    }
    var icon: String {
        switch self {
        case .tahoma:  return "blinds.vertical.closed"
        case .aqara:   return "sensor.tag.radiowaves.forward.fill"
        case .aqaraG3: return "video.fill"
        case .netatmo: return "thermometer"
        case .hap:     return "homekit"
        case .matter:  return "circle.hexagongrid.fill"
        case .appleHome: return "house.fill"
        }
    }
    /// Symboles présents dès macOS 12 : un symbole absent ne s'affiche pas.
    var safeIcon: String {
        switch self {
        case .tahoma:  return "rectangle.split.3x1.fill"
        case .aqara:   return "dot.radiowaves.left.and.right"
        case .aqaraG3: return "video.fill"
        case .netatmo: return "thermometer"
        case .hap:     return "house.fill"
        case .appleHome: return "square.stack.3d.up.fill"
        case .matter:  return "circle.hexagongrid.fill"
        }
    }
}

/// Un pont configuré. Rien de secret ici.
struct BridgeConfig: Codable, Equatable {
    var id: String
    var kind: BridgeKind
    var name: String
    /// TaHoma : le code PIN de la box ; Aqara : la région (cn, ger…) ;
    /// G3 : la pièce ; Netatmo : l'identifiant client.
    var params: [String: String] = [:]
}

enum DeviceKind: String { case shutter, thermostat, camera, sensor, plug, contact, other }

struct HomeDevice {
    var id: String              // « pont:identifiant natif »
    var bridgeID: String
    var name: String
    var room: String
    var kind: DeviceKind
    var position: Int? = nil    // volet : 0 fermé … 100 ouvert
    var measured: Double? = nil
    var setpoint: Double? = nil
    var heating: Bool? = nil
    var mode: String? = nil     // Netatmo : schedule, away, hg
    var humidity: Double? = nil
    var isOn: Bool? = nil
    var isOpen: Bool? = nil
    var battery: Int? = nil
    var reachable = true
    /// Le pont n'a pas répondu au dernier relevé : les valeurs sont les
    /// dernières connues, et ne doivent pas être montrées comme actuelles.
    var stale = false
    var outdoor = false
    var native: [String: String] = [:]
}

enum HomeCommand {
    case open, close, stop, my
    case setPosition(Int)
    case setpoint(Double)
    case setMode(String)
    case power(Bool)

    var label: String {
        switch self {
        case .open: return "ouverture"
        case .close: return "fermeture"
        case .stop: return "arrêt"
        case .my: return "position favorite"
        case .setPosition(let p): return "ouverture à \(p) %"
        case .setpoint(let t): return "consigne \(String(format: "%.1f", t))°"
        case .setMode(let m): return "mode \(NetatmoHeatingProvider.modeLabel(m).lowercased())"
        case .power(let on): return on ? "allumage" : "extinction"
        }
    }
}

struct HubError: Error { let message: String }

protocol SmartHomeProvider: AnyObject {
    var bridge: BridgeConfig { get set }
    func refresh(_ done: @escaping (Result<[HomeDevice], HubError>) -> Void)
    func perform(_ cmd: HomeCommand, on d: HomeDevice, _ done: @escaping (Result<String, HubError>) -> Void)
}

/// Une requête HTTP qui rend la vraie raison d'un échec, en français.
func hubRequest(_ req: URLRequest, session: URLSession = .shared,
                _ done: @escaping (Result<Any, HubError>) -> Void) {
    session.dataTask(with: req) { data, resp, err in
        if let e = err as NSError? {
            let m: String
            switch e.code {
            case NSURLErrorNotConnectedToInternet: m = "pas de connexion"
            case NSURLErrorTimedOut: m = "délai dépassé"
            case NSURLErrorCannotFindHost, NSURLErrorDNSLookupFailed: m = "appareil introuvable sur le réseau"
            case NSURLErrorCannotConnectToHost: m = "connexion refusée"
            case NSURLErrorServerCertificateUntrusted, NSURLErrorSecureConnectionFailed,
                 NSURLErrorServerCertificateHasUnknownRoot: m = "certificat refusé"
            case NSURLErrorCancelled: m = "connexion refusée (certificat ou réseau)"
            default: m = e.localizedDescription
            }
            return done(.failure(HubError(message: m)))
        }
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        let obj = data.flatMap { try? JSONSerialization.jsonObject(with: $0) } ?? [:]
        guard (200..<300).contains(code) else {
            let detail = ((obj as? [String: Any])?["error"] as? [String: Any])?["message"] as? String
                ?? (obj as? [String: Any])?["error"] as? String
                ?? (obj as? [String: Any])?["errorCode"] as? String
            let m = code == 401 || code == 403 ? "accès refusé (jeton ou droits)"
                  : code == 429 ? "trop de requêtes, réessayez dans une minute"
                  : "erreur \(code)" + (detail.map { " — \($0)" } ?? "")
            return done(.failure(HubError(message: m)))
        }
        done(.success(obj))
    }.resume()
}

func formBody(_ p: [String: String]) -> Data {
    var allowed = CharacterSet.alphanumerics
    allowed.insert(charactersIn: "-._~")
    return p.map { "\($0.key)=\($0.value.addingPercentEncoding(withAllowedCharacters: allowed) ?? "")" }
        .joined(separator: "&").data(using: .utf8) ?? Data()
}

// ═══════════════════════════════════════════════════════════
//  Somfy TaHoma — API locale
// ═══════════════════════════════════════════════════════════

/// Fait confiance à la box, et à elle seule : le certificat doit descendre
/// de l'autorité Overkiz et porter le nom de cette box, même quand on la
/// joint par son adresse IP.
final class OverkizTrust: NSObject, URLSessionDelegate {
    let expectedHost: String
    init(host: String) { expectedHost = host }

    static let caURL = URL(string: "https://ca.overkiz.com/overkiz-root-ca-2048.crt")!
    static var caFile: URL { budSupportDir.appendingPathComponent("overkiz-root-ca-2048.crt") }

    /// L'autorité, téléchargée une fois depuis Overkiz en HTTPS — donc
    /// vérifiée par le système —, puis gardée.
    static func certificate() -> SecCertificate? {
        var data = try? Data(contentsOf: caFile)
        if data == nil {
            let sem = DispatchSemaphore(value: 0)
            URLSession.shared.dataTask(with: caURL) { d, r, _ in
                if (r as? HTTPURLResponse)?.statusCode == 200, let d = d {
                    data = d
                    try? d.write(to: caFile, options: .atomic)
                }
                sem.signal()
            }.resume()
            _ = sem.wait(timeout: .now() + 10)
        }
        guard var d = data else { return nil }
        // Le fichier peut être en PEM : on en extrait le DER.
        if let s = String(data: d, encoding: .utf8), s.contains("BEGIN CERTIFICATE") {
            let b64 = s.components(separatedBy: "\n").filter { !$0.hasPrefix("-----") }.joined()
            guard let der = Data(base64Encoded: b64) else { return nil }
            d = der
        }
        return SecCertificateCreateWithData(nil, d as CFData)
    }

    func urlSession(_ s: URLSession, didReceive ch: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        guard ch.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              let trust = ch.protectionSpace.serverTrust, let ca = OverkizTrust.certificate() else {
            return completionHandler(.cancelAuthenticationChallenge, nil)
        }
        SecTrustSetPolicies(trust, SecPolicyCreateSSL(true, expectedHost as CFString))
        SecTrustSetAnchorCertificates(trust, [ca] as CFArray)
        SecTrustSetAnchorCertificatesOnly(trust, true)
        var err: CFError?
        if SecTrustEvaluateWithError(trust, &err) {
            completionHandler(.useCredential, URLCredential(trust: trust))
        } else {
            completionHandler(.cancelAuthenticationChallenge, nil)
        }
    }
}

final class TaHomaLocalProvider: SmartHomeProvider {
    var bridge: BridgeConfig
    private var session: URLSession

    init(_ b: BridgeConfig) {
        bridge = b
        session = URLSession(configuration: .ephemeral, delegate: OverkizTrust(host: TaHomaLocalProvider.mdnsName(b)),
                             delegateQueue: nil)
    }

    var pin: String { bridge.params["pin"] ?? "" }
    static func mdnsName(_ b: BridgeConfig) -> String { "gateway-\(b.params["pin"] ?? "").local" }
    /// L'adresse saisie à la main si le nom Bonjour ne se résout pas.
    var host: String {
        let h = (bridge.params["host"] ?? "").trimmingCharacters(in: .whitespaces)
        return h.isEmpty ? TaHomaLocalProvider.mdnsName(bridge) : h
    }

    private func request(_ path: String, method: String = "GET", body: Any? = nil) -> URLRequest? {
        guard let url = URL(string: "https://\(host):8443/enduser-mobile-web/1/enduserAPI/\(path)") else { return nil }
        var r = URLRequest(url: url, timeoutInterval: 10)
        r.httpMethod = method
        r.setValue("Bearer \(KeychainHelper.secrets(bridge.id)["token"] ?? "")", forHTTPHeaderField: "Authorization")
        if let b = body {
            r.setValue("application/json", forHTTPHeaderField: "Content-Type")
            r.httpBody = try? JSONSerialization.data(withJSONObject: b)
        }
        return r
    }

    /// Cherche les box en Developer Mode sur le réseau local. Rend les codes
    /// PIN annoncés dans leur enregistrement TXT.
    static func discover(_ done: @escaping ([String]) -> Void) {
        let browser = NWBrowser(for: .bonjourWithTXTRecord(type: "_kizboxdev._tcp", domain: nil), using: .tcp)
        var pins = Set<String>()
        browser.browseResultsChangedHandler = { results, _ in
            for r in results {
                if case .bonjour(let txt) = r.metadata, let p = txt["gateway_pin"] { pins.insert(p) }
            }
        }
        browser.start(queue: .main)
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) {
            browser.cancel()
            done(Array(pins).sorted())
        }
    }

    func refresh(_ done: @escaping (Result<[HomeDevice], HubError>) -> Void) {
        guard !pin.isEmpty, KeychainHelper.secrets(bridge.id)["token"]?.isEmpty == false else {
            return done(.failure(HubError(message: "PIN ou jeton manquant")))
        }
        guard let req = request("setup") else { return done(.failure(HubError(message: "adresse invalide"))) }
        let bid = bridge.id
        hubRequest(req, session: session) { r in
            switch r {
            case .failure(let e): done(.failure(e))
            case .success(let obj):
                guard let setup = obj as? [String: Any], let devs = setup["devices"] as? [[String: Any]] else {
                    return done(.failure(HubError(message: "réponse inattendue de la box")))
                }
                // Les pièces de l'installation, telles que l'app TaHoma les nomme.
                var places: [String: String] = [:]
                func walk(_ p: [String: Any]) {
                    if let oid = p["oid"] as? String, let label = p["label"] as? String { places[oid] = label }
                    for sp in p["subPlaces"] as? [[String: Any]] ?? [] { walk(sp) }
                }
                if let root = setup["rootPlace"] as? [String: Any] { walk(root) }

                var out: [HomeDevice] = []
                for d in devs {
                    guard let url = d["deviceURL"] as? String else { continue }
                    let cmds = ((d["definition"] as? [String: Any])?["commands"] as? [[String: Any]] ?? [])
                        .compactMap { $0["commandName"] as? String }
                    // Un volet, un store, une porte : ce qui sait s'ouvrir.
                    guard cmds.contains("open") || cmds.contains("setClosure") else { continue }
                    let states = d["states"] as? [[String: Any]] ?? []
                    func state(_ n: String) -> Any? { states.first { $0["name"] as? String == n }?["value"] }
                    var dev = HomeDevice(id: "\(bid):\(url)", bridgeID: bid,
                                         name: d["label"] as? String ?? "Volet",
                                         room: (d["placeOID"] as? String).flatMap { places[$0] } ?? "Sans pièce",
                                         kind: .shutter)
                    if let c = (state("core:ClosureState") as? NSNumber)?.intValue { dev.position = 100 - c }
                    else if let o = (state("core:OpenClosedState") as? String) { dev.position = o == "open" ? 100 : 0 }
                    dev.reachable = (d["available"] as? Bool) ?? true
                    dev.native = ["url": url, "cmds": cmds.joined(separator: ","),
                                  "favorite": cmds.contains("my") ? "1" : "0"]
                    out.append(dev)
                }
                done(.success(out))
            }
        }
    }

    func perform(_ cmd: HomeCommand, on d: HomeDevice, _ done: @escaping (Result<String, HubError>) -> Void) {
        guard let url = d.native["url"] else { return done(.failure(HubError(message: "volet inconnu"))) }
        let command: [String: Any]
        switch cmd {
        case .open:  command = ["name": "open", "parameters": []]
        case .close: command = ["name": "close", "parameters": []]
        case .stop:  command = ["name": "stop", "parameters": []]
        case .my:    command = ["name": "my", "parameters": []]
        // L'API compte en fermeture : 0 ouvert, 100 fermé.
        case .setPosition(let p): command = ["name": "setClosure", "parameters": [100 - max(0, min(100, p))]]
        default: return done(.failure(HubError(message: "commande impossible sur un volet")))
        }
        let body: [String: Any] = ["label": "BUD", "actions": [["deviceURL": url, "commands": [command]]]]
        guard let req = request("exec/apply", method: "POST", body: body) else {
            return done(.failure(HubError(message: "adresse invalide")))
        }
        hubRequest(req, session: session) { r in
            switch r {
            case .failure(let e): done(.failure(e))
            case .success(let o):
                // La box rend l'identifiant de l'exécution : la commande est
                // acceptée et part vers le moteur radio.
                let exec = (o as? [String: Any])?["execId"] as? String
                done(exec != nil ? .success("commande acceptée par la box")
                                 : .failure(HubError(message: "la box n'a pas pris la commande")))
            }
        }
    }
}

// ═══════════════════════════════════════════════════════════
//  Aqara — Open API, région au choix
// ═══════════════════════════════════════════════════════════

final class AqaraProvider: SmartHomeProvider {
    var bridge: BridgeConfig
    init(_ b: BridgeConfig) { bridge = b }

    static let regions: [(code: String, label: String, host: String)] = [
        ("cn", "Chine — open-cn.aqara.com", "open-cn.aqara.com"),
        ("ger", "Europe — open-ger.aqara.com", "open-ger.aqara.com"),
        ("usa", "États-Unis — open-usa.aqara.com", "open-usa.aqara.com"),
        ("kr", "Corée — open-kr.aqara.com", "open-kr.aqara.com"),
        ("ru", "Russie — open-ru.aqara.com", "open-ru.aqara.com"),
        ("sg", "Singapour — open-sg.aqara.com", "open-sg.aqara.com")
    ]
    var host: String {
        let code = bridge.params["region"] ?? "cn"
        return AqaraProvider.regions.first { $0.code == code }?.host ?? "open-cn.aqara.com"
    }

    // Les ressources lues. Les identifiants sont ceux de la documentation
    // Aqara ; les valeurs de température et d'humidité arrivent en
    // centièmes.
    static let rTemp = "0.1.85", rHumidity = "0.2.85", rContact = "3.1.85", rPlug = "4.1.85", rBattery = "8.0.2001"

    /// Une requête signée : MD5 de « Accesstoken=…&Appid=…&Keyid=…&Nonce=…&Time=… »
    /// suivi de la clé d'application, le tout en minuscules.
    func call(_ intent: String, _ data: Any, auth: Bool = true,
              _ done: @escaping (Result<Any, HubError>) -> Void) {
        let sec = KeychainHelper.secrets(bridge.id)
        let appId = bridge.params["appId"] ?? "", keyId = bridge.params["keyId"] ?? "", appKey = sec["appKey"] ?? ""
        guard !appId.isEmpty, !keyId.isEmpty, !appKey.isEmpty else {
            return done(.failure(HubError(message: "Appid, Keyid ou AppKey manquant")))
        }
        let token = auth ? (sec["accessToken"] ?? "") : ""
        let nonce = String((0..<16).map { _ in "ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789".randomElement()! })
        let time = String(Int64(Date().timeIntervalSince1970 * 1000))
        var base = "Appid=\(appId)&Keyid=\(keyId)&Nonce=\(nonce)&Time=\(time)"
        if !token.isEmpty { base = "Accesstoken=\(token)&" + base }
        let sign = Insecure.MD5.hash(data: Data((base + appKey).lowercased().utf8))
            .map { String(format: "%02x", $0) }.joined()

        guard let url = URL(string: "https://\(host)/v3.0/open/api") else { return }
        var req = URLRequest(url: url, timeoutInterval: 12)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(appId, forHTTPHeaderField: "Appid")
        req.setValue(keyId, forHTTPHeaderField: "Keyid")
        req.setValue(nonce, forHTTPHeaderField: "Nonce")
        req.setValue(time, forHTTPHeaderField: "Time")
        req.setValue(sign, forHTTPHeaderField: "Sign")
        req.setValue("en", forHTTPHeaderField: "Lang")
        if !token.isEmpty { req.setValue(token, forHTTPHeaderField: "Accesstoken") }
        req.httpBody = try? JSONSerialization.data(withJSONObject: ["intent": intent, "data": data])

        hubRequest(req) { [weak self] r in
            switch r {
            case .failure(let e): done(.failure(e))
            case .success(let o):
                let j = o as? [String: Any] ?? [:]
                let code = (j["code"] as? NSNumber)?.intValue ?? -1
                if code == 0 { return done(.success(j["result"] ?? [:])) }
                // Jeton expiré : on le renouvelle une fois, puis on rejoue.
                if code == 108, auth, let s = self {
                    return s.refreshToken { ok in
                        if ok { s.call(intent, data, auth: auth, done) }
                        else { done(.failure(HubError(message: "jeton Aqara expiré : reconnectez le pont"))) }
                    }
                }
                let msg = (j["message"] as? String) ?? "code \(code)"
                done(.failure(HubError(message: code == 106 ? "signature refusée (clés ou projet non validé)" : "Aqara : \(msg)")))
            }
        }
    }

    /// Envoie le code de vérification au compte Aqara (e-mail ou téléphone).
    func requestCode(account: String, _ done: @escaping (Result<Void, HubError>) -> Void) {
        call("config.auth.getAuthCode", ["account": account, "accountType": 0, "accessTokenValidity": "7d"], auth: false) {
            done($0.map { _ in () })
        }
    }

    /// Échange le code contre les jetons, rangés au trousseau.
    func confirm(account: String, code: String, _ done: @escaping (Result<Void, HubError>) -> Void) {
        call("config.auth.getToken", ["authCode": code, "account": account, "accountType": 0], auth: false) { [weak self] r in
            guard let s = self else { return }
            switch r {
            case .failure(let e): done(.failure(e))
            case .success(let o):
                guard let j = o as? [String: Any], let at = j["accessToken"] as? String else {
                    return done(.failure(HubError(message: "réponse sans jeton")))
                }
                var sec = KeychainHelper.secrets(s.bridge.id)
                sec["accessToken"] = at
                sec["refreshToken"] = j["refreshToken"] as? String ?? ""
                KeychainHelper.setSecrets(sec, for: s.bridge.id)
                done(.success(()))
            }
        }
    }

    private func refreshToken(_ done: @escaping (Bool) -> Void) {
        let sec = KeychainHelper.secrets(bridge.id)
        guard let rt = sec["refreshToken"], !rt.isEmpty else { return done(false) }
        call("config.auth.refreshToken", ["refreshToken": rt], auth: false) { [weak self] r in
            guard let s = self, case .success(let o) = r, let j = o as? [String: Any],
                  let at = j["accessToken"] as? String else { return done(false) }
            var sec = KeychainHelper.secrets(s.bridge.id)
            sec["accessToken"] = at
            if let n = j["refreshToken"] as? String { sec["refreshToken"] = n }
            KeychainHelper.setSecrets(sec, for: s.bridge.id)
            done(true)
        }
    }

    func refresh(_ done: @escaping (Result<[HomeDevice], HubError>) -> Void) {
        let bid = bridge.id
        // 1. Les pièces, 2. les appareils, 3. leurs valeurs — en trois appels.
        call("query.position.info", ["pageNum": 1, "pageSize": 100]) { [weak self] pr in
            guard let s = self else { return }
            var rooms: [String: String] = [:]
            if case .success(let o) = pr {
                for p in ((o as? [String: Any])?["data"] as? [[String: Any]] ?? []) {
                    if let id = p["positionId"] as? String, let n = p["positionName"] as? String { rooms[id] = n }
                }
            }
            s.call("query.device.info", ["pageNum": 1, "pageSize": 100]) { dr in
                switch dr {
                case .failure(let e): done(.failure(e))
                case .success(let o):
                    let list = (o as? [String: Any])?["data"] as? [[String: Any]] ?? []
                    var devs: [HomeDevice] = list.compactMap { d in
                        guard let did = d["did"] as? String else { return nil }
                        let model = (d["model"] as? String ?? "").lowercased()
                        var h = HomeDevice(id: "\(bid):\(did)", bridgeID: bid,
                                           name: d["deviceName"] as? String ?? model,
                                           room: (d["positionId"] as? String).flatMap { rooms[$0] } ?? "Sans pièce",
                                           kind: model.contains("camera") ? .camera : .other)
                        h.reachable = ((d["state"] as? NSNumber)?.intValue ?? 1) == 1
                        h.native = ["did": did, "model": model]
                        return h
                    }
                    guard !devs.isEmpty else { return done(.success([])) }
                    let res = devs.map { ["subjectId": $0.native["did"]!] }
                    s.call("query.resource.value", ["resources": res]) { vr in
                        if case .success(let vo) = vr {
                            for v in vo as? [[String: Any]] ?? [] {
                                guard let sid = v["subjectId"] as? String, let rid = v["resourceId"] as? String,
                                      let raw = v["value"] as? String, let i = devs.firstIndex(where: { $0.native["did"] == sid })
                                else { continue }
                                let n = Double(raw)
                                switch rid {
                                case AqaraProvider.rTemp:     devs[i].measured = n.map { $0 / 100 }
                                case AqaraProvider.rHumidity: devs[i].humidity = n.map { $0 / 100 }
                                case AqaraProvider.rContact:  devs[i].isOpen = raw == "1"
                                case AqaraProvider.rPlug:     devs[i].isOn = raw == "1"
                                case AqaraProvider.rBattery:  devs[i].battery = n.map { Int($0) }
                                default: break
                                }
                            }
                        }
                        for i in devs.indices where devs[i].kind == .other {
                            if devs[i].isOn != nil { devs[i].kind = .plug }
                            else if devs[i].isOpen != nil { devs[i].kind = .contact }
                            else if devs[i].measured != nil || devs[i].humidity != nil { devs[i].kind = .sensor }
                        }
                        // Ce qui n'expose aucune ressource connue n'a pas de
                        // tuile : mieux vaut rien qu'une tuile muette.
                        done(.success(devs.filter { $0.kind != .other }))
                    }
                }
            }
        }
    }

    func perform(_ cmd: HomeCommand, on d: HomeDevice, _ done: @escaping (Result<String, HubError>) -> Void) {
        guard case .power(let on) = cmd, let did = d.native["did"] else {
            return done(.failure(HubError(message: "commande impossible sur cet appareil")))
        }
        call("write.resource.device", [["subjectId": did, "resources": [["resourceId": AqaraProvider.rPlug, "value": on ? "1" : "0"]]]]) {
            done($0.map { _ in on ? "allumé" : "éteint" })
        }
    }
}

// ═══════════════════════════════════════════════════════════
//  Caméra Aqara G3 — flux RTSP local
//
//  macOS ne sait pas lire le RTSP : ni AVFoundation ni WebKit.
//  BUD ne livre pas de décodeur tiers. Il vérifie donc que la
//  caméra répond sur le réseau, prend une image avec ffmpeg
//  s'il est installé, et ouvre le flux dans VLC ou IINA s'ils
//  le sont. Sinon, il le dit.
// ═══════════════════════════════════════════════════════════

final class AqaraG3Provider: SmartHomeProvider {
    var bridge: BridgeConfig
    init(_ b: BridgeConfig) { bridge = b }

    var rtsp: String { KeychainHelper.secrets(bridge.id)["rtsp"] ?? "" }

    static var ffmpeg: String? {
        ["/opt/homebrew/bin/ffmpeg", "/usr/local/bin/ffmpeg"].first { FileManager.default.isExecutableFile(atPath: $0) }
    }
    static var player: URL? {
        ["org.videolan.vlc", "com.colliderli.iina"].lazy
            .compactMap { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) }.first
    }

    /// La caméra répond-elle sur son port RTSP ?
    static func probe(_ rtsp: String, _ done: @escaping (Bool) -> Void) {
        guard let u = URL(string: rtsp), let h = u.host else { return done(false) }
        let c = NWConnection(host: NWEndpoint.Host(h), port: NWEndpoint.Port(rawValue: UInt16(u.port ?? 554)) ?? 554, using: .tcp)
        var answered = false
        c.stateUpdateHandler = { st in
            switch st {
            case .ready: if !answered { answered = true; c.cancel(); done(true) }
            case .failed, .waiting: if !answered { answered = true; c.cancel(); done(false) }
            default: break
            }
        }
        c.start(queue: .global())
        DispatchQueue.global().asyncAfter(deadline: .now() + 4) {
            if !answered { answered = true; c.cancel(); done(false) }
        }
    }

    func refresh(_ done: @escaping (Result<[HomeDevice], HubError>) -> Void) {
        guard !rtsp.isEmpty else { return done(.failure(HubError(message: "adresse RTSP manquante"))) }
        let b = bridge
        AqaraG3Provider.probe(rtsp) { ok in
            var d = HomeDevice(id: "\(b.id):cam", bridgeID: b.id, name: b.name,
                               room: b.params["room"] ?? "Sans pièce", kind: .camera)
            d.reachable = ok
            done(.success([d]))
        }
    }

    /// Une image du flux, par ffmpeg. Le flux est lu en TCP, une seule image.
    func snapshot(_ done: @escaping (Result<NSImage, HubError>) -> Void) {
        guard let ff = AqaraG3Provider.ffmpeg else {
            return done(.failure(HubError(message: "aperçu indisponible : installez ffmpeg (brew install ffmpeg)")))
        }
        let url = rtsp
        DispatchQueue.global(qos: .userInitiated).async {
            let out = FileManager.default.temporaryDirectory.appendingPathComponent("bud-g3-\(UUID().uuidString).jpg")
            let p = Process()
            p.executableURL = URL(fileURLWithPath: ff)
            p.arguments = ["-loglevel", "error", "-rtsp_transport", "tcp", "-y", "-i", url,
                           "-frames:v", "1", "-q:v", "4", out.path]
            p.standardOutput = FileHandle.nullDevice
            let err = Pipe()
            p.standardError = err
            do { try p.run() } catch { return done(.failure(HubError(message: "ffmpeg ne démarre pas"))) }
            let killer = DispatchWorkItem { if p.isRunning { p.terminate() } }
            DispatchQueue.global().asyncAfter(deadline: .now() + 10, execute: killer)
            p.waitUntilExit()
            killer.cancel()
            defer { try? FileManager.default.removeItem(at: out) }
            if let img = NSImage(contentsOf: out) { return done(.success(img)) }
            let e = String(data: err.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            done(.failure(HubError(message: e.lowercased().contains("401") ? "identifiants RTSP refusés"
                                            : (p.terminationReason == .uncaughtSignal ? "la caméra ne répond pas" : "flux illisible"))))
        }
    }

    func openStream() -> String? {
        guard let app = AqaraG3Provider.player, let u = URL(string: rtsp) else {
            return "Ni VLC ni IINA ne sont installés : macOS ne lit pas le RTSP seul."
        }
        NSWorkspace.shared.open([u], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration(), completionHandler: nil)
        return nil
    }

    func perform(_ cmd: HomeCommand, on d: HomeDevice, _ done: @escaping (Result<String, HubError>) -> Void) {
        done(.failure(HubError(message: "la caméra se commande depuis Aqara Home")))
    }
}

// ═══════════════════════════════════════════════════════════
//  Netatmo Énergie — OAuth2
// ═══════════════════════════════════════════════════════════

final class NetatmoHeatingProvider: NSObject, SmartHomeProvider, ASWebAuthenticationPresentationContextProviding {
    var bridge: BridgeConfig
    init(_ b: BridgeConfig) { bridge = b }

    static let api = "https://api.netatmo.com"
    static let defaultRedirect = "budpremium://netatmo"
    private var auth: ASWebAuthenticationSession?

    static func modeLabel(_ m: String) -> String {
        switch m {
        case "schedule": return "Planning"
        case "away": return "Absent"
        case "hg": return "Hors-gel"
        case "manual": return "Manuel"
        case "off": return "Arrêt"
        case "heat": return "Chauffage"
        case "auto": return "Auto"
        case "cool": return "Froid"
        case "max": return "Max"
        default: return m
        }
    }

    var clientId: String { bridge.params["clientId"] ?? "" }
    var redirect: String { bridge.params["redirect"].flatMap { $0.isEmpty ? nil : $0 } ?? NetatmoHeatingProvider.defaultRedirect }

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        NSApp.keyWindow ?? NSApp.windows.first ?? NSWindow()
    }

    /// La page de connexion Netatmo s'ouvre dans une fenêtre du système ;
    /// BUD ne voit jamais le mot de passe, seulement le code de retour.
    func connect(_ done: @escaping (Result<Void, HubError>) -> Void) {
        let secret = KeychainHelper.secrets(bridge.id)["clientSecret"] ?? ""
        guard !clientId.isEmpty, !secret.isEmpty else {
            return done(.failure(HubError(message: "identifiant ou secret client manquant")))
        }
        let state = UUID().uuidString
        var c = URLComponents(string: "\(NetatmoHeatingProvider.api)/oauth2/authorize")!
        c.queryItems = [URLQueryItem(name: "client_id", value: clientId),
                        URLQueryItem(name: "redirect_uri", value: redirect),
                        URLQueryItem(name: "scope", value: "read_thermostat write_thermostat"),
                        URLQueryItem(name: "state", value: state)]
        guard let url = c.url, let scheme = URL(string: redirect)?.scheme else {
            return done(.failure(HubError(message: "adresse de retour invalide")))
        }
        let s = ASWebAuthenticationSession(url: url, callbackURLScheme: scheme) { [weak self] cb, err in
            guard let me = self else { return }
            if let e = err as? ASWebAuthenticationSessionError, e.code == .canceledLogin {
                return done(.failure(HubError(message: "connexion annulée")))
            }
            guard let cb = cb, let q = URLComponents(url: cb, resolvingAgainstBaseURL: false)?.queryItems,
                  q.first(where: { $0.name == "state" })?.value == state,
                  let code = q.first(where: { $0.name == "code" })?.value else {
                let why = URLComponents(url: cb ?? url, resolvingAgainstBaseURL: false)?
                    .queryItems?.first { $0.name == "error" }?.value
                return done(.failure(HubError(message: why.map { "Netatmo : \($0)" } ?? "pas de code de retour")))
            }
            me.token(["grant_type": "authorization_code", "client_id": me.clientId, "client_secret": secret,
                      "code": code, "redirect_uri": me.redirect, "scope": "read_thermostat write_thermostat"], done)
        }
        s.presentationContextProvider = self
        auth = s
        if !s.start() { done(.failure(HubError(message: "fenêtre de connexion impossible"))) }
    }

    private func token(_ p: [String: String], _ done: @escaping (Result<Void, HubError>) -> Void) {
        var req = URLRequest(url: URL(string: "\(NetatmoHeatingProvider.api)/oauth2/token")!, timeoutInterval: 12)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded;charset=UTF-8", forHTTPHeaderField: "Content-Type")
        req.httpBody = formBody(p)
        let bid = bridge.id
        hubRequest(req) { r in
            switch r {
            case .failure(let e): done(.failure(e))
            case .success(let o):
                guard let j = o as? [String: Any], let at = j["access_token"] as? String else {
                    return done(.failure(HubError(message: "réponse sans jeton")))
                }
                var sec = KeychainHelper.secrets(bid)
                sec["accessToken"] = at
                if let rt = j["refresh_token"] as? String { sec["refreshToken"] = rt }
                let exp = (j["expires_in"] as? NSNumber)?.doubleValue ?? 10_800
                sec["expiry"] = String(Date().timeIntervalSince1970 + exp - 60)
                KeychainHelper.setSecrets(sec, for: bid)
                done(.success(()))
            }
        }
    }

    /// Un jeton valide : celui qu'on a, ou un renouvelé.
    private func withToken(_ go: @escaping (Result<String, HubError>) -> Void) {
        let sec = KeychainHelper.secrets(bridge.id)
        if let at = sec["accessToken"], let e = Double(sec["expiry"] ?? ""), Date().timeIntervalSince1970 < e {
            return go(.success(at))
        }
        guard let rt = sec["refreshToken"], let cs = sec["clientSecret"] else {
            return go(.failure(HubError(message: "connexion Netatmo à refaire")))
        }
        token(["grant_type": "refresh_token", "refresh_token": rt, "client_id": clientId, "client_secret": cs]) { [weak self] r in
            guard let s = self else { return }
            switch r {
            case .failure: go(.failure(HubError(message: "jeton Netatmo refusé : reconnectez le pont")))
            case .success: go(.success(KeychainHelper.secrets(s.bridge.id)["accessToken"] ?? ""))
            }
        }
    }

    private func api(_ path: String, query: [String: String] = [:], form: [String: String]? = nil,
                     _ done: @escaping (Result<[String: Any], HubError>) -> Void) {
        withToken { t in
            switch t {
            case .failure(let e): done(.failure(e))
            case .success(let token):
                var c = URLComponents(string: "\(NetatmoHeatingProvider.api)/api/\(path)")!
                if !query.isEmpty { c.queryItems = query.map { URLQueryItem(name: $0.key, value: $0.value) } }
                var req = URLRequest(url: c.url!, timeoutInterval: 12)
                req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
                if let f = form {
                    req.httpMethod = "POST"
                    req.setValue("application/x-www-form-urlencoded;charset=UTF-8", forHTTPHeaderField: "Content-Type")
                    req.httpBody = formBody(f)
                }
                hubRequest(req) { r in
                    switch r {
                    case .failure(let e): done(.failure(e))
                    case .success(let o):
                        let j = o as? [String: Any] ?? [:]
                        if (j["status"] as? String) == "ok" || j["body"] != nil { done(.success(j)) }
                        else { done(.failure(HubError(message: "Netatmo n'a pas confirmé"))) }
                    }
                }
            }
        }
    }

    func refresh(_ done: @escaping (Result<[HomeDevice], HubError>) -> Void) {
        let bid = bridge.id
        api("homesdata") { [weak self] r in
            guard let s = self else { return }
            switch r {
            case .failure(let e): done(.failure(e))
            case .success(let j):
                let homes = (j["body"] as? [String: Any])?["homes"] as? [[String: Any]] ?? []
                guard !homes.isEmpty else { return done(.success([])) }
                var all: [HomeDevice] = []
                let group = DispatchGroup()
                var failure: HubError?
                let lock = NSLock()
                for h in homes {
                    guard let hid = h["id"] as? String else { continue }
                    let names = Dictionary((h["rooms"] as? [[String: Any]] ?? []).compactMap { r -> (String, String)? in
                        guard let id = r["id"] as? String else { return nil }
                        return (id, r["name"] as? String ?? "Pièce")
                    }, uniquingKeysWith: { a, _ in a })
                    let mode = h["therm_mode"] as? String ?? "schedule"
                    group.enter()
                    s.api("homestatus", query: ["home_id": hid]) { sr in
                        defer { group.leave() }
                        switch sr {
                        case .failure(let e): lock.lock(); failure = e; lock.unlock()
                        case .success(let sj):
                            let rooms = ((sj["body"] as? [String: Any])?["home"] as? [String: Any])?["rooms"] as? [[String: Any]] ?? []
                            var out: [HomeDevice] = []
                            for room in rooms {
                                // Une pièce sans mesure n'a pas de thermostat.
                                guard let rid = room["id"] as? String,
                                      let t = (room["therm_measured_temperature"] as? NSNumber)?.doubleValue else { continue }
                                let name = names[rid] ?? "Pièce"
                                var d = HomeDevice(id: "\(bid):\(hid):\(rid)", bridgeID: bid, name: "Chauffage \(name)",
                                                   room: name, kind: .thermostat)
                                d.measured = t
                                d.setpoint = (room["therm_setpoint_temperature"] as? NSNumber)?.doubleValue
                                d.heating = ((room["heating_power_request"] as? NSNumber)?.intValue ?? 0) > 0
                                d.mode = mode
                                d.reachable = (room["reachable"] as? Bool) ?? true
                                d.native = ["home": hid, "room": rid, "roomMode": room["therm_setpoint_mode"] as? String ?? ""]
                                out.append(d)
                            }
                            lock.lock(); all += out; lock.unlock()
                        }
                    }
                }
                group.notify(queue: .global()) {
                    if all.isEmpty, let f = failure { done(.failure(f)) } else { done(.success(all)) }
                }
            }
        }
    }

    func perform(_ cmd: HomeCommand, on d: HomeDevice, _ done: @escaping (Result<String, HubError>) -> Void) {
        guard let hid = d.native["home"], let rid = d.native["room"] else {
            return done(.failure(HubError(message: "pièce inconnue")))
        }
        switch cmd {
        case .setpoint(let t):
            let v = (max(7, min(30, t)) * 2).rounded() / 2
            api("setroomthermpoint", form: ["home_id": hid, "room_id": rid, "mode": "manual",
                                             "temp": String(format: "%.1f", v)]) {
                done($0.map { _ in "consigne \(String(format: "%.1f", v))° acceptée" })
            }
        case .setMode(let m):
            api("setthermmode", form: ["home_id": hid, "mode": m]) {
                done($0.map { _ in "mode \(NetatmoHeatingProvider.modeLabel(m)) accepté" })
            }
        default:
            done(.failure(HubError(message: "commande impossible sur un chauffage")))
        }
    }
}

// ═══════════════════════════════════════════════════════════
//  Le hub
// ═══════════════════════════════════════════════════════════

struct HomeScene {
    let id: String
    let title: String
    let icon: String
    let steps: [(String, HomeCommand)]   // identifiant d'appareil, commande
}

final class SmartHomeHub {
    static let shared = SmartHomeHub()

    private(set) var bridges: [BridgeConfig] = []
    private(set) var providers: [String: SmartHomeProvider] = [:]
    private(set) var devices: [HomeDevice] = []
    private(set) var errors: [String: String] = [:]
    private(set) var lastRefresh: Date?
    private(set) var refreshing = false
    /// Pièces et capteurs extérieurs choisis à la main, par appareil.
    private var roomOverride: [String: String] = [:]
    private var outdoorIDs = Set<String>()

    var onChange: (() -> Void)?
    var onMood: ((BudExpression, TimeInterval) -> Void)?
    var onStatus: ((String) -> Void)?

    private let file = budSupportDir.appendingPathComponent("home-bridges.json")
    private struct Saved: Codable {
        var bridges: [BridgeConfig]
        var rooms: [String: String]
        var outdoor: [String]
    }

    private init() {
        if let d = try? Data(contentsOf: file), let s = try? JSONDecoder().decode(Saved.self, from: d) {
            bridges = s.bridges
            roomOverride = s.rooms
            outdoorIDs = Set(s.outdoor)
        }
        bridges.forEach { providers[$0.id] = SmartHomeHub.make($0) }
    }

    private func save() {
        let s = Saved(bridges: bridges, rooms: roomOverride, outdoor: Array(outdoorIDs))
        if let d = try? JSONEncoder().encode(s) { try? d.write(to: file, options: .atomic) }
    }

    static func make(_ b: BridgeConfig) -> SmartHomeProvider {
        switch b.kind {
        case .tahoma:  return TaHomaLocalProvider(b)
        case .aqara:   return AqaraProvider(b)
        case .aqaraG3: return AqaraG3Provider(b)
        case .netatmo: return NetatmoHeatingProvider(b)
        case .hap:     return HAPLocalProvider(b)
        case .appleHome: return AppleHomeProvider(b)
        case .matter:  return MatterProvider(b)
        }
    }

    /// Des appareils poussés par un pont (notification HomeKit), sans relevé.
    func ingest(_ list: [HomeDevice], for bridgeID: String) {
        guard bridges.contains(where: { $0.id == bridgeID }) else { return }
        raw[bridgeID] = list
        errors[bridgeID] = nil
        apply()
    }

    /// Relit seulement les ponts de ces types (l'onglet Homekits, plus souvent).
    func refresh(kinds: Set<BridgeKind>, _ done: (() -> Void)? = nil) {
        let group = DispatchGroup()
        for b in bridges where kinds.contains(b.kind) {
            guard let p = providers[b.id] else { continue }
            group.enter()
            p.refresh { [weak self] r in
                DispatchQueue.main.async {
                    switch r {
                    case .success(let list): self?.raw[b.id] = list; self?.errors[b.id] = nil
                    case .failure(let e):
                        self?.errors[b.id] = e.message
                        self?.raw[b.id] = self?.raw[b.id]?.map { d in var d = d; d.stale = true; return d }
                    }
                    group.leave()
                }
            }
        }
        group.notify(queue: .main) { [weak self] in self?.apply(); done?() }
    }

    func provider(_ id: String) -> SmartHomeProvider? { providers[id] }

    /// Ajoute ou remplace un pont, et range ses secrets au trousseau.
    func upsert(_ b: BridgeConfig, secrets: [String: String]) {
        var merged = KeychainHelper.secrets(b.id)
        for (k, v) in secrets where !v.isEmpty { merged[k] = v }
        KeychainHelper.setSecrets(merged, for: b.id)
        if let i = bridges.firstIndex(where: { $0.id == b.id }) { bridges[i] = b } else { bridges.append(b) }
        if let p = providers[b.id] { p.bridge = b } else { providers[b.id] = SmartHomeHub.make(b) }
        save()
        refresh()
    }

    func remove(_ id: String) {
        bridges.removeAll { $0.id == id }
        providers[id] = nil
        devices.removeAll { $0.bridgeID == id }
        errors[id] = nil
        KeychainHelper.delete("bridge." + id)
        save()
        onChange?()
    }

    func setRoom(_ room: String, for id: String) {
        roomOverride[id] = room.isEmpty ? nil : room
        save()
        apply()
    }

    func toggleOutdoor(_ id: String) {
        if outdoorIDs.contains(id) { outdoorIDs.remove(id) } else { outdoorIDs.insert(id) }
        save()
        apply()
    }

    private var raw: [String: [HomeDevice]] = [:]

    private func apply() {
        devices = bridges.flatMap { raw[$0.id] ?? [] }.map { d in
            var d = d
            if let r = roomOverride[d.id] { d.room = r }
            d.outdoor = outdoorIDs.contains(d.id)
                || ["exterieur", "extérieur", "jardin", "balcon", "terrasse", "dehors"].contains { d.room.lowercased().contains($0) }
            return d
        }
        onChange?()
    }

    var rooms: [String] {
        var seen = Set<String>()
        return devices.map { $0.room }.filter { seen.insert($0).inserted }.sorted()
    }

    /// Relève tous les ponts, en parallèle. Chaque pont garde sa propre
    /// erreur : un Netatmo injoignable n'efface pas les volets.
    func refresh(_ done: (() -> Void)? = nil) {
        guard !refreshing else { done?(); return }
        refreshing = true
        onChange?()
        let group = DispatchGroup()
        for b in bridges {
            guard let p = providers[b.id] else { continue }
            group.enter()
            p.refresh { [weak self] r in
                DispatchQueue.main.async {
                    switch r {
                    case .success(let list): self?.raw[b.id] = list; self?.errors[b.id] = nil
                    case .failure(let e):
                        self?.errors[b.id] = e.message
                        // On garde les appareils pour la mise en page, marqués
                        // périmés : aucune vue ne les présente comme frais.
                        self?.raw[b.id] = self?.raw[b.id]?.map { d in var d = d; d.stale = true; return d }
                    }
                    group.leave()
                }
            }
        }
        group.notify(queue: .main) { [weak self] in
            self?.refreshing = false
            self?.lastRefresh = Date()
            self?.apply()
            done?()
        }
    }

    /// Une commande, avec BUDs au travail pendant, puis la vraie réponse.
    func run(_ cmd: HomeCommand, on id: String, quiet: Bool = false,
             _ done: ((Result<String, HubError>) -> Void)? = nil) {
        guard let d = devices.first(where: { $0.id == id }), let p = providers[d.bridgeID] else {
            done?(.failure(HubError(message: "appareil introuvable")))
            return
        }
        if !quiet { onMood?(.working, 30) }
        p.perform(cmd, on: d) { [weak self] r in
            DispatchQueue.main.async {
                guard let s = self else { return }
                switch r {
                case .success(let m):
                    if !quiet { s.onMood?(.happy, 2.5); s.onStatus?("\(d.name) : \(m)") }
                case .failure(let e):
                    if !quiet { s.onMood?(.sad, 4); s.onStatus?("\(d.name) : \(e.message)") }
                }
                done?(r)
                // L'état réel, relu après que l'appareil a bougé.
                DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { s.refresh() }
            }
        }
    }

    // ── Les scènes ──
    //  Composées à partir de ce qui est réellement installé : une scène qui
    //  n'aurait rien à faire n'est pas proposée.

    var scenes: [HomeScene] {
        let shutters = devices.filter { $0.kind == .shutter }
        let heat = devices.filter { $0.kind == .thermostat }
        var homes: [String: String] = [:]   // une commande de mode par maison Netatmo
        for h in heat { if let home = h.native["home"], homes[home] == nil { homes[home] = h.id } }
        var out: [HomeScene] = []
        let away = shutters.map { ($0.id, HomeCommand.close) } + homes.values.map { ($0, HomeCommand.setMode("away")) }
        if !away.isEmpty { out.append(HomeScene(id: "away", title: "Départ", icon: "figure.walk", steps: away)) }
        let back = shutters.map { ($0.id, HomeCommand.open) } + homes.values.map { ($0, HomeCommand.setMode("schedule")) }
        if !back.isEmpty { out.append(HomeScene(id: "back", title: "Retour", icon: "house.fill", steps: back)) }
        if !shutters.isEmpty {
            out.append(HomeScene(id: "night", title: "Nuit", icon: "moon.fill", steps: shutters.map { ($0.id, HomeCommand.close) }))
        }
        // Les scènes Apple Maison (raccourcis du dossier « BUD Maison »).
        for d in devices where d.native["card"] == "scene" {
            out.append(HomeScene(id: "sc:" + d.id, title: d.name, icon: "sparkles", steps: [(d.id, .power(true))]))
        }
        if !homes.isEmpty {
            out.append(HomeScene(id: "frost", title: "Hors-gel", icon: "snowflake", steps: homes.values.map { ($0, HomeCommand.setMode("hg")) }))
        }
        return out
    }

    /// Joue une scène, étape par étape, et rend le compte réel.
    func play(_ scene: HomeScene, _ done: @escaping (String, Bool) -> Void) {
        onMood?(.working, 60)
        let group = DispatchGroup()
        var ok = 0, failed: [String] = []
        for (id, cmd) in scene.steps {
            group.enter()
            run(cmd, on: id, quiet: true) { r in
                if case .failure(let e) = r {
                    failed.append("\(self.devices.first { $0.id == id }?.name ?? id) : \(e.message)")
                } else { ok += 1 }
                group.leave()
            }
        }
        group.notify(queue: .main) { [weak self] in
            let line = failed.isEmpty ? "« \(scene.title) » : \(ok) commande\(ok > 1 ? "s" : "") acceptée\(ok > 1 ? "s" : "")."
                : "« \(scene.title) » : \(ok) réussie\(ok > 1 ? "s" : ""), \(failed.count) échec\(failed.count > 1 ? "s" : "") — \(failed[0])"
            self?.onMood?(failed.isEmpty ? .happy : (ok == 0 ? .sad : .dizzy), 3.5)
            self?.onStatus?(line)
            done(line, failed.isEmpty)
        }
    }

    /// La mesure d'un capteur dehors, pour la carte météo.
    var outdoorTemperature: (temp: Double, source: String)? {
        guard let d = devices.first(where: { $0.outdoor && $0.measured != nil && $0.kind != .thermostat }) else { return nil }
        return (d.measured!, d.name)
    }

    // ── Le chat ──
    //  Des tournures simples et précises : « ferme les volets du salon »,
    //  « volets à 40 », « chauffage à 20 », « mode absent », « départ »,
    //  « allume la prise ». Ce qui ne correspond à rien rend nil, et la
    //  phrase continue son chemin dans le chat.

    func handle(_ phrase: String, late: @escaping (String) -> Void) -> String? {
        guard !devices.isEmpty else { return nil }
        let t = BudToolManager.normalize(phrase)
        let words = Set(t.split(separator: " ").map(String.init))
        func has(_ any: [String]) -> Bool { any.contains { t.contains($0) } }
        let number = t.split(separator: " ").compactMap { Double($0.replacingOccurrences(of: ",", with: ".")) }.first
        let room = rooms.first { r in
            let n = BudToolManager.normalize(r)
            return !n.isEmpty && t.contains(n)
        }
        func inRoom(_ d: HomeDevice) -> Bool { room == nil || d.room == room }

        for sc in scenes where words.contains(BudToolManager.normalize(sc.title)) || (sc.id == "away" && has(["je pars"])) || (sc.id == "back" && has(["je rentre"])) {
            play(sc) { line, _ in late(line) }
            return "Je lance « \(sc.title) »…"
        }

        if has(["volet", "store"]) {
            let targets = devices.filter { $0.kind == .shutter && inRoom($0) }
            guard !targets.isEmpty else { return "Aucun volet\(room.map { " dans « \($0) »" } ?? "")." }
            let cmd: HomeCommand
            if let n = number { cmd = .setPosition(Int(n)) }
            else if has(["ferme", "baisse", "descend"]) { cmd = .close }
            else if has(["ouvre", "monte", "leve"]) { cmd = .open }
            else if has(["stop", "arrete"]) { cmd = .stop }
            else { return nil }
            return fanOut(cmd, targets, late)
        }

        if has(["chauffage", "thermostat", "degre", "consigne"]) || has(["mode absent", "hors gel", "planning"]) {
            let targets = devices.filter { $0.kind == .thermostat && inRoom($0) }
            guard !targets.isEmpty else { return "Aucun chauffage Netatmo connecté." }
            if has(["absent"]) { return fanOut(.setMode("away"), homesOf(targets), late) }
            if has(["hors gel"]) { return fanOut(.setMode("hg"), homesOf(targets), late) }
            if has(["planning", "programme"]) { return fanOut(.setMode("schedule"), homesOf(targets), late) }
            if let n = number { return fanOut(.setpoint(n), targets, late) }
            let m = targets.map { "\($0.room) \(String(format: "%.1f", $0.measured ?? 0))° (consigne \(String(format: "%.1f", $0.setpoint ?? 0))°)" }
            return "Chauffage : " + m.joined(separator: ", ") + "."
        }

        if has(["allume", "eteins", "eteint", "coupe"]) {
            let on = has(["allume"])
            let targets = devices.filter { d in
                d.kind == .plug && (BudToolManager.normalize(d.name).split(separator: " ").contains { w in w.count > 2 && words.contains(String(w)) } || (room != nil && d.room == room))
            }
            guard !targets.isEmpty else { return nil }
            return fanOut(.power(on), targets, late)
        }
        return nil
    }

    private func homesOf(_ list: [HomeDevice]) -> [HomeDevice] {
        var seen = Set<String>()
        return list.filter { seen.insert($0.native["home"] ?? $0.id).inserted }
    }

    private func fanOut(_ cmd: HomeCommand, _ targets: [HomeDevice], _ late: @escaping (String) -> Void) -> String {
        onMood?(.working, 30)
        let group = DispatchGroup()
        var ok = 0, errs: [String] = []
        for d in targets {
            group.enter()
            run(cmd, on: d.id, quiet: true) { r in
                if case .failure(let e) = r { errs.append("\(d.name) : \(e.message)") } else { ok += 1 }
                group.leave()
            }
        }
        group.notify(queue: .main) { [weak self] in
            self?.onMood?(errs.isEmpty ? .happy : (ok == 0 ? .sad : .dizzy), 3)
            late(errs.isEmpty ? "C'est fait : \(cmd.label) sur \(ok) appareil\(ok > 1 ? "s" : "")."
                              : "\(ok) réussi\(ok > 1 ? "s" : ""), \(errs.count) échec\(errs.count > 1 ? "s" : "") — \(errs[0])")
        }
        return "Je lance la \(cmd.label) sur \(targets.count) appareil\(targets.count > 1 ? "s" : "")…"
    }
}
