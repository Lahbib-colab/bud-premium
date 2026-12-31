import Foundation
import CryptoKit
import Security
#if BUD_MATTER
import Matter
#endif

// ═══════════════════════════════════════════════════════════
//  Matter : le cœur
//
//  BUD a son propre réseau Matter (sa « fabric ») et s'appuie sur
//  le framework Matter d'Apple pour le protocole : appairage par
//  code (PASE), certificats, sessions CASE, commandes.
//
//  Le cas qui compte : un appareil déjà dans Apple Maison. Matter
//  accepte plusieurs contrôleurs : dans l'app Maison, « Activer le
//  mode d'appairage » donne un code temporaire, et BUD s'ajoute en
//  second contrôleur. L'appareil reste dans Apple Maison.
//
//  Ce que BUD garde, au trousseau seulement : la clé de sa
//  racine de confiance, l'IPK, et le stockage du contrôleur (qui
//  contient sa clé opérationnelle).
//
//  Compilé seulement si le SDK fournit Matter (macOS 14 ou plus
//  récent : drapeau BUD_MATTER posé par build.sh) ; utilisé à
//  partir de macOS 13.3. Sans cela, BUD dit pourquoi Matter manque.
//
//  Foundation, Security, CryptoKit et Matter seulement : la CI
//  compile ce fichier avec un programme de test qui appaire un
//  vrai appareil Matter (matter.js) et le pilote.
// ═══════════════════════════════════════════════════════════

struct MatterError: Error {
    let message: String
    init(_ m: String) { message = m }
}

/// Ce qui fait le réseau Matter de BUD.
struct MatterFabricSecrets: Codable {
    var rootKey: Data          // clé privée P-256 de la racine (x963)
    var ipk: Data              // Identity Protection Key, 16 octets
    var fabricID: UInt64
    var nextNode: UInt64
    var created: Bool
}

/// Où ranger ce qui doit survivre (le trousseau dans l'app, la mémoire en test).
protocol MatterPersistence: AnyObject {
    func loadSecrets() -> MatterFabricSecrets?
    func saveSecrets(_ s: MatterFabricSecrets)
    func loadStore() -> [String: Data]
    func saveStore(_ s: [String: Data])
}

final class MatterMemoryPersistence: MatterPersistence {
    var secrets: MatterFabricSecrets?
    var store: [String: Data] = [:]
    func loadSecrets() -> MatterFabricSecrets? { secrets }
    func saveSecrets(_ s: MatterFabricSecrets) { secrets = s }
    func loadStore() -> [String: Data] { store }
    func saveStore(_ s: [String: Data]) { store = s }
}

/// Le code d'appairage Matter : 11 ou 21 chiffres, ou « MT:… » (QR code).
enum MatterSetupCode {
    static func normalize(_ raw: String) -> String? {
        let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.uppercased().hasPrefix("MT:") { return "MT:" + t.dropFirst(3) }
        let d = t.filter { $0.isNumber && $0.isASCII }
        return d.count == 11 || d.count == 21 ? d : nil
    }
    /// « 34970112332 » → « 3497-011-2332 ».
    static func format(_ raw: String) -> String {
        if raw.uppercased().hasPrefix("MT") { return raw }
        let d = Array(raw.filter { $0.isNumber && $0.isASCII }.prefix(21))
        var out = ""
        for (i, c) in d.enumerated() {
            if i == 4 || i == 7 || i == 11 { out += "-" }
            out.append(c)
        }
        return out
    }
}

/// Une valeur lue : point de terminaison, grappe, attribut.
struct MatterReading {
    let endpoint: Int
    let cluster: Int
    let attribute: Int
    let value: Any?
    let error: String?
}

#if BUD_MATTER

// ─────────────────────────────────────────────────────────
//  Le stockage et la clé de la racine
// ─────────────────────────────────────────────────────────

@available(macOS 13.3, *)
private final class MatterStore: NSObject, MTRStorage {
    private var data: [String: Data]
    private let persistence: MatterPersistence
    private let lock = NSLock()
    private var pending: DispatchWorkItem?

    init(_ p: MatterPersistence) {
        persistence = p
        data = p.loadStore()
    }
    func storageData(forKey key: String) -> Data? {
        lock.lock(); defer { lock.unlock() }
        return data[key]
    }
    func setStorageData(_ value: Data, forKey key: String) -> Bool {
        lock.lock(); data[key] = value; lock.unlock()
        flushSoon()
        return true
    }
    func removeStorageData(forKey key: String) -> Bool {
        lock.lock(); data[key] = nil; lock.unlock()
        flushSoon()
        return true
    }
    /// Les écritures sont regroupées : le trousseau n'est pas sollicité à chaque compteur.
    private func flushSoon() {
        lock.lock()
        pending?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.flush() }
        pending = w
        lock.unlock()
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 0.4, execute: w)
    }
    func flush() {
        lock.lock(); let copy = data; lock.unlock()
        persistence.saveStore(copy)
    }
}

@available(macOS 13.3, *)
private final class MatterRootKey: NSObject, MTRKeypair {
    let key: P256.Signing.PrivateKey
    let pub: SecKey

    init?(_ raw: Data) {
        guard let k = try? P256.Signing.PrivateKey(x963Representation: raw) else { return nil }
        key = k
        let attrs: [CFString: Any] = [kSecAttrKeyType: kSecAttrKeyTypeECSECPrimeRandom,
                                      kSecAttrKeyClass: kSecAttrKeyClassPublic,
                                      kSecAttrKeySizeInBits: 256]
        guard let p = SecKeyCreateWithData(k.publicKey.x963Representation as CFData, attrs as CFDictionary, nil) else { return nil }
        pub = p
    }
    func publicKey() -> Unmanaged<SecKey> { Unmanaged.passUnretained(pub) }
    func signMessageECDSA_DER(_ message: Data) -> Data {
        (try? key.signature(for: message).derRepresentation) ?? Data()
    }
    func signMessageECDSA_RAW(_ message: Data) -> Data {
        (try? key.signature(for: message).rawRepresentation) ?? Data()
    }
}

// ─────────────────────────────────────────────────────────
//  Le contrôleur
// ─────────────────────────────────────────────────────────

@available(macOS 13.3, *)
final class MatterCore: NSObject, MTRDeviceControllerDelegate, MTRDeviceAttestationDelegate {
    private let persistence: MatterPersistence
    private let q = DispatchQueue(label: "bud.matter")
    private var store: MatterStore?
    private var rootKey: MatterRootKey?
    private(set) var controller: MTRDeviceController?

    // L'appairage en cours.
    private var pairingNode: UInt64?
    private var pairingProgress: ((String) -> Void)?
    private var pairingDone: ((Result<(node: UInt64, attested: Bool), MatterError>) -> Void)?
    private var attestationWarning = false
    private var pairingTimeout: DispatchWorkItem?

    init(persistence: MatterPersistence) {
        self.persistence = persistence
        super.init()
    }

    /// Démarre (ou reprend) le réseau Matter de BUD.
    func start() throws -> MTRDeviceController {
        if let c = controller, c.isRunning { return c }
        var secrets = persistence.loadSecrets() ?? MatterFabricSecrets(
            rootKey: P256.Signing.PrivateKey().x963Representation,
            ipk: Data(secureMatterRandom(16)),
            fabricID: UInt64.random(in: 1...0xFFFF_FFF0),
            nextNode: UInt64.random(in: 0x10...0xFFFF) << 8,
            created: false)
        persistence.saveSecrets(secrets)
        guard let root = MatterRootKey(secrets.rootKey) else { throw MatterError("clé de la racine Matter illisible") }
        rootKey = root
        let factory = MTRDeviceControllerFactory.sharedInstance()
        if !factory.isRunning {
            let st = MatterStore(persistence)
            store = st
            let fp = MTRDeviceControllerFactoryParams(storage: st)
            do { try factory.start(fp) } catch {
                throw MatterError("Matter n'a pas pu démarrer : \(error.localizedDescription)")
            }
        }
        let params = MTRDeviceControllerStartupParams(ipk: secrets.ipk, fabricID: NSNumber(value: secrets.fabricID), nocSigner: root)
        params.vendorID = 0xFFF1   // identifiant de test : BUD n'est pas un fabricant certifié
        let c: MTRDeviceController
        do {
            c = secrets.created ? try factory.createController(onExistingFabric: params)
                                : try factory.createController(onNewFabric: params)
        } catch {
            throw MatterError("réseau Matter de BUD indisponible : \(error.localizedDescription)")
        }
        if !secrets.created {
            secrets.created = true
            persistence.saveSecrets(secrets)
        }
        c.setDeviceControllerDelegate(self, queue: q)
        controller = c
        return c
    }

    /// Arrête le contrôleur et écrit son stockage.
    func stop() {
        controller?.shutdown()
        controller = nil
        store?.flush()
    }

    // ── L'appairage ──

    /// Appaire un appareil avec son code (11 chiffres, ou QR « MT:… »).
    func commission(code raw: String, progress: @escaping (String) -> Void,
                    _ done: @escaping (Result<(node: UInt64, attested: Bool), MatterError>) -> Void) {
        q.async {
            guard self.pairingDone == nil else { return done(.failure(MatterError("un appairage est déjà en cours"))) }
            guard let code = MatterSetupCode.normalize(raw) else {
                return done(.failure(MatterError("code Matter invalide : 11 chiffres (ex. 3497-011-2332) ou le texte du QR code « MT:… »")))
            }
            let c: MTRDeviceController
            do { c = try self.start() } catch { return done(.failure(error as? MatterError ?? MatterError("\(error)"))) }
            let payload: MTRSetupPayload
            do {
                if #available(macOS 14.6, *) {
                    guard let p = MTRSetupPayload(payload: code) else { throw MatterError("code Matter illisible") }
                    payload = p
                } else {
                    payload = try MTRSetupPayload(onboardingPayload: code)
                }
            } catch { return done(.failure(MatterError("code Matter illisible : vérifiez les chiffres"))) }
            var secrets = self.persistence.loadSecrets()!
            let node = secrets.nextNode
            secrets.nextNode += 1
            self.persistence.saveSecrets(secrets)

            self.pairingNode = node
            self.pairingProgress = progress
            self.pairingDone = done
            self.attestationWarning = false
            progress("Recherche de l'appareil en mode d'appairage…")
            do {
                try c.setupCommissioningSession(with: payload, newNodeID: NSNumber(value: node))
            } catch {
                return self.finish(.failure(MatterError(MatterCore.explain(error, during: "ouverture de la session"))))
            }
            let t = DispatchWorkItem { [weak self] in
                self?.finish(.failure(MatterError("l'appareil n'a pas répondu en 2 minutes : le mode d'appairage est-il encore ouvert ?")))
            }
            self.pairingTimeout = t
            self.q.asyncAfter(deadline: .now() + 120, execute: t)
        }
    }

    private func finish(_ r: Result<(node: UInt64, attested: Bool), MatterError>) {
        pairingTimeout?.cancel()
        pairingTimeout = nil
        let d = pairingDone
        pairingDone = nil
        pairingProgress = nil
        if case .failure = r, let n = pairingNode { try? controller?.cancelCommissioning(forNodeID: NSNumber(value: n)) }
        pairingNode = nil
        d?(r)
    }

    static func explain(_ e: Error, during: String) -> String {
        let ns = e as NSError
        if ns.domain == MTRErrorDomain {
            switch ns.code {
            case 9: return "délai dépassé pendant \(during) : appareil injoignable, ou mode d'appairage fermé"
            case 1: return "code refusé par l'appareil (\(during)) : code expiré ou incorrect"
            default: break
            }
        }
        return "\(during) : \(ns.localizedDescription)"
    }

    func controller(_ controller: MTRDeviceController, statusUpdate status: MTRCommissioningStatus) {
        if status == .success { pairingProgress?("Appareil trouvé, session sécurisée…") }
    }

    func controller(_ controller: MTRDeviceController, commissioningSessionEstablishmentDone error: Error?) {
        guard let node = pairingNode else { return }
        if let e = error { return finish(.failure(MatterError(MatterCore.explain(e, during: "l'échange du code")))) }
        pairingProgress?("Code accepté. Certificats et réseau de BUD…")
        let p = MTRCommissioningParameters()
        p.deviceAttestationDelegate = self
        do { try controller.commissionNode(withID: NSNumber(value: node), commissioningParams: p) } catch {
            finish(.failure(MatterError(MatterCore.explain(error, during: "l'appairage"))))
        }
    }

    func controller(_ controller: MTRDeviceController, commissioningComplete error: Error?) {
        guard let node = pairingNode else { return }
        if let e = error { return finish(.failure(MatterError(MatterCore.explain(e, during: "la fin de l'appairage")))) }
        finish(.success((node, !attestationWarning)))
    }

    /// L'attestation du fabricant : vérifiée par le framework. BUD ne
    /// fournit pas la liste officielle des autorités (elle change) : un
    /// échec est signalé à l'utilisateur, et l'appairage continue.
    func deviceAttestationCompleted(for controller: MTRDeviceController, opaqueDeviceHandle: UnsafeMutableRawPointer,
                                    attestationDeviceInfo: MTRDeviceAttestationDeviceInfo, error: Error?) {
        if error != nil { attestationWarning = true }
        pairingProgress?(error == nil ? "Authenticité de l'appareil vérifiée." : "Authenticité non vérifiée par BUD ; poursuite…")
        do { try controller.continueCommissioningDevice(opaqueDeviceHandle, ignoreAttestationFailure: true) } catch {
            finish(.failure(MatterError(MatterCore.explain(error, during: "l'attestation"))))
        }
    }

    // ── Lire, commander ──

    private func device(_ node: UInt64) throws -> MTRBaseDevice {
        let c = try start()
        return MTRBaseDevice(nodeID: NSNumber(value: node), controller: c)
    }

    /// Lit un attribut sur tous les points de terminaison (endpoint nil = tous).
    func read(node: UInt64, paths: [(cluster: Int, attribute: Int, endpoint: Int?)],
              _ done: @escaping (Result<[MatterReading], MatterError>) -> Void) {
        q.async {
            let dev: MTRBaseDevice
            do { dev = try self.device(node) } catch { return done(.failure(error as? MatterError ?? MatterError("\(error)"))) }
            let group = DispatchGroup()
            let lock = NSLock()
            var out: [MatterReading] = []
            var failures: [String] = []
            for p in paths {
                group.enter()
                dev.readAttributes(withEndpointID: p.endpoint.map { NSNumber(value: $0) }, clusterID: NSNumber(value: p.cluster),
                                   attributeID: NSNumber(value: p.attribute), params: nil, queue: self.q) { values, error in
                    lock.lock()
                    if let e = error { failures.append(MatterCore.explain(e, during: "la lecture")) }
                    for v in values ?? [] { if let r = MatterCore.reading(v) { out.append(r) } }
                    lock.unlock()
                    group.leave()
                }
            }
            group.notify(queue: self.q) {
                if out.isEmpty, let f = failures.first { done(.failure(MatterError(f))) } else { done(.success(out)) }
            }
        }
    }

    static func reading(_ v: [String: Any]) -> MatterReading? {
        guard let path = v[MTRAttributePathKey] as? MTRAttributePath else { return nil }
        let err = (v[MTRErrorKey] as? NSError)?.localizedDescription
        return MatterReading(endpoint: path.endpoint.intValue, cluster: path.cluster.intValue,
                             attribute: path.attribute.intValue,
                             value: (v[MTRDataKey] as? [String: Any]).flatMap(decode), error: err)
    }

    /// Une valeur au format « données-valeur » de Matter → Swift.
    static func decode(_ dv: [String: Any]) -> Any? {
        guard let type = dv[MTRTypeKey] as? String else { return nil }
        let value = dv[MTRValueKey]
        switch type {
        case MTRArrayValueType:
            return (value as? [[String: Any]] ?? []).compactMap { ($0[MTRDataKey] as? [String: Any]).flatMap(decode) }
        case MTRStructureValueType:
            var s: [Int: Any] = [:]
            for f in value as? [[String: Any]] ?? [] {
                if let tag = (f[MTRContextTagKey] as? NSNumber)?.intValue, let d = f[MTRDataKey] as? [String: Any], let x = decode(d) { s[tag] = x }
            }
            return s
        case MTRNullValueType: return nil
        default: return value
        }
    }

    static func uint(_ v: UInt64) -> [String: Any] { [MTRTypeKey: MTRUnsignedIntegerValueType, MTRValueKey: NSNumber(value: v)] }
    static func int(_ v: Int64) -> [String: Any] { [MTRTypeKey: MTRSignedIntegerValueType, MTRValueKey: NSNumber(value: v)] }
    static func structure(_ fields: [(Int, [String: Any])]) -> [String: Any] {
        [MTRTypeKey: MTRStructureValueType,
         MTRValueKey: fields.map { [MTRContextTagKey: NSNumber(value: $0.0), MTRDataKey: $0.1] as [String: Any] }]
    }

    func invoke(node: UInt64, endpoint: Int, cluster: Int, command: Int, fields: [(Int, [String: Any])] = [],
                _ done: @escaping (Result<[MatterReading], MatterError>) -> Void) {
        q.async {
            let dev: MTRBaseDevice
            do { dev = try self.device(node) } catch { return done(.failure(error as? MatterError ?? MatterError("\(error)"))) }
            dev.invokeCommand(withEndpointID: NSNumber(value: endpoint), clusterID: NSNumber(value: cluster),
                              commandID: NSNumber(value: command), commandFields: MatterCore.structure(fields),
                              timedInvokeTimeout: nil, queue: self.q) { values, error in
                if let e = error { return done(.failure(MatterError(MatterCore.explain(e, during: "la commande")))) }
                done(.success((values ?? []).compactMap { MatterCore.reading($0) }))
            }
        }
    }

    func write(node: UInt64, endpoint: Int, cluster: Int, attribute: Int, value: [String: Any],
               _ done: @escaping (Result<Void, MatterError>) -> Void) {
        q.async {
            let dev: MTRBaseDevice
            do { dev = try self.device(node) } catch { return done(.failure(error as? MatterError ?? MatterError("\(error)"))) }
            dev.writeAttribute(withEndpointID: NSNumber(value: endpoint), clusterID: NSNumber(value: cluster),
                               attributeID: NSNumber(value: attribute), value: value, timedWriteTimeout: nil,
                               queue: self.q) { _, error in
                if let e = error { return done(.failure(MatterError(MatterCore.explain(e, during: "l'écriture")))) }
                done(.success(()))
            }
        }
    }

    /// Quitte l'appareil : il retire le réseau de BUD (RemoveFabric) et
    /// reste dans Apple Maison ou ses autres contrôleurs.
    func remove(node: UInt64, _ done: @escaping (Result<Void, MatterError>) -> Void) {
        read(node: node, paths: [(0x3E, 0x5, 0)]) { r in
            guard case .success(let list) = r, let idx = (list.first?.value as? NSNumber)?.uint64Value else {
                if case .failure(let e) = r { return done(.failure(e)) }
                return done(.failure(MatterError("index du réseau de BUD introuvable sur l'appareil")))
            }
            self.invoke(node: node, endpoint: 0, cluster: 0x3E, command: 0x0A, fields: [(0, MatterCore.uint(idx))]) { r in
                done(r.map { _ in () })
            }
        }
    }
}

#endif

func secureMatterRandom(_ n: Int) -> [UInt8] {
    // Même règle que secureRandom (BudHAPCrypto) : un échec du générateur
    // système ne doit jamais laisser des zéros passer pour de l'aléa.
    // Copie volontaire : BudMatterCore se compile seul pour ses tests.
    var b = [UInt8](repeating: 0, count: n)
    if SecRandomCopyBytes(kSecRandomDefault, n, &b) != errSecSuccess {
        var g = SystemRandomNumberGenerator()
        for i in 0..<n { b[i] = UInt8.random(in: 0...255, using: &g) }
    }
    return b
}
