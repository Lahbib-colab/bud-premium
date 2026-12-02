import Foundation
import Network

// Test de bout en bout du client HAP de BUD contre un vrai accessoire
// HAP-python : Pair-Setup par code, Pair-Verify, lecture, écriture,
// notifications, refus d'un second appairage.
//   hapselftest <adresse> <port> <code>

setvbuf(stdout, nil, _IONBF, 0)
let args = CommandLine.arguments
guard args.count >= 4, let portNum = UInt16(args[2]), let port = NWEndpoint.Port(rawValue: portNum) else {
    print("usage : hapselftest <adresse> <port> <code>"); exit(2)
}
let endpoint = NWEndpoint.hostPort(host: NWEndpoint.Host(args[1]), port: port)
let code = args[3]
let work = DispatchQueue(label: "test.hap")
let callbacks = DispatchQueue(label: "test.callbacks")

func check(_ ok: Bool, _ what: String) {
    print(ok ? "✓ \(what)" : "✕ ÉCHEC : \(what)")
    if !ok { exit(1) }
}
func wait<T>(_ what: String, _ seconds: Double = 60, _ start: (@escaping (T) -> Void) -> Void) -> T {
    var out: T?
    let s = DispatchSemaphore(value: 0)
    start { v in out = v; s.signal() }
    if s.wait(timeout: .now() + seconds) == .timedOut { print("✕ ÉCHEC : délai dépassé — \(what)"); exit(1) }
    return out!
}

// ── Briques ──
check(HAPSetupCode.normalize("03145154") == "031-45-154", "code normalisé")
check(HAPSetupCode.normalize("123-45-678") == nil, "code interdit refusé")
let tlv = TLV8.encode([(6, [1]), (3, [UInt8](repeating: 7, count: 600)), (1, Array("abc".utf8))])
let back = TLV8.decode(tlv)
check(back[6] == [1] && back[3]?.count == 600 && back[1] == Array("abc".utf8), "TLV8 fragmenté aller-retour")
let m = SRPClient.mont
check(m.pow(BigNum(5), BigNum(2)) == BigNum(25), "Montgomery : 5² = 25")
let e1 = BigNum(bytes: secureRandom(40)), e2 = BigNum(bytes: secureRandom(40))
let lhs = m.pow(SRPClient.g, e1 + e2)
let rhs = (m.pow(SRPClient.g, e1) * m.pow(SRPClient.g, e2)).mod(SRPClient.N)
check(lhs == rhs, "Montgomery : g^(a+b) = g^a·g^b mod N")
let k1 = HAPCrypto.hkdf([1, 2, 3], salt: "s", info: "i")
let fc1 = HAPFrameCipher(writeKey: k1, readKey: k1), fc2 = HAPFrameCipher(writeKey: k1, readKey: k1)
var wire = try! fc1.seal([UInt8](repeating: 42, count: 2500))
check((try? fc2.open(&wire)) == [UInt8](repeating: 42, count: 2500) && wire.isEmpty, "trames chiffrées aller-retour")

// ── Appairage ──
let t0 = Date()
let paired: Result<HAPPairingKeys, HAPError> = wait("Pair-Setup", 90) { done in
    HAPPairing.setup(endpoint: endpoint, code: code, queue: work, progress: { print("  … \($0)") }, done)
}
if case .failure(let e) = paired { print("  raison : \(e.message)") }
guard case .success(let keys) = paired else { check(false, "Pair-Setup"); exit(1) }
check(true, String(format: "Pair-Setup en %.1f s (accessoire %@)", Date().timeIntervalSince(t0), keys.accessoryID))

let session = HAPSession(endpoint: endpoint, keys: keys, callbackQueue: callbacks)
let accs: Result<[HAPAccessory], HAPError> = wait("accessoires") { session.accessories($0) }
if case .failure(let e) = accs { print("  raison : \(e.message)") }
guard case .success(let list) = accs else { check(false, "Pair-Verify + GET /accessories"); exit(1) }
check(list.count >= 3, "Pair-Verify + GET /accessories : \(list.map { $0.name })")

guard let lamp = list.first(where: { $0.service("43") != nil }), let on = lamp.service("43")?.char("25"),
      let shade = list.first(where: { $0.service("8C") != nil }), let cur = shade.service("8C")?.char("6D"),
      let tgt = shade.service("8C")?.char("7C") else { check(false, "services lampe et volet trouvés"); exit(1) }
check(true, "services lampe (43) et volet (8C) trouvés")

let evSem = DispatchSemaphore(value: 0)
var evValue: Int?
session.onEvent = { changes in
    for (a, i, v) in changes where a == shade.aid && i == cur.iid {
        evValue = (v as? NSNumber)?.intValue
        evSem.signal()
    }
}
let sub: Result<Void, HAPError> = wait("abonnement") { session.subscribe([(shade.aid, cur.iid)], $0) }
check((try? sub.get()) != nil, "abonnement aux notifications")

let w1: Result<Void, HAPError> = wait("écriture") { session.write([(lamp.aid, on.iid, true)], $0) }
if case .failure(let e) = w1 { print("  raison : \(e.message)") }
check((try? w1.get()) != nil, "PUT /characteristics : lampe allumée")
let r1: Result<[(Int, Int, Any?, Int)], HAPError> = wait("lecture") { session.read([(lamp.aid, on.iid)], $0) }
let onNow = (try? r1.get())?.first.flatMap { ($0.2 as? NSNumber)?.boolValue }
check(onNow == true, "GET /characteristics : la lampe est bien allumée")

let w2: Result<Void, HAPError> = wait("volet") { session.write([(shade.aid, tgt.iid, 40)], $0) }
check((try? w2.get()) != nil, "volet à 40 %")
check(evSem.wait(timeout: .now() + 15) == .success && evValue == 40, "notification EVENT reçue : position \(evValue.map(String.init) ?? "—")")

// HAP-python accepte l'écriture d'une valeur « pr/ev » (il ne contrôle pas les
// permissions) : le résultat est affiché, sans conclure.
let w3: Result<Void, HAPError> = wait("lecture seule") { session.write([(shade.aid, cur.iid, 40)], $0) }
switch w3 {
case .failure(let e): print("· écriture en lecture seule : refusée — \(e.message)")
case .success: print("· écriture en lecture seule : acceptée par HAP-python (il ne vérifie pas les permissions)")
}

// Une seconde session : nouvelle connexion, nouveau Pair-Verify.
let s2 = HAPSession(endpoint: endpoint, keys: keys, callbackQueue: callbacks)
let r2: Result<[(Int, Int, Any?, Int)], HAPError> = wait("seconde session") { s2.read([(shade.aid, cur.iid)], $0) }
check((try? r2.get())?.first.flatMap { ($0.2 as? NSNumber)?.intValue } == 40, "seconde session vérifiée, position relue")

// Un accessoire déjà appairé refuse un second Pair-Setup, avec la bonne raison.
let again: Result<HAPPairingKeys, HAPError> = wait("second appairage", 90) { done in
    HAPPairing.setup(endpoint: endpoint, code: code, queue: work, progress: { _ in }, done)
}
if case .failure(let e) = again { print("  refus attendu : \(e.message)") }
if case .failure(let e) = again { check(e.tlv == 6, "second appairage refusé : déjà appairé") } else { check(false, "second appairage refusé") }

// De mauvaises clés sont refusées à la vérification.
var forged = keys
forged.controllerLTSK = Data(secureRandom(32))
let s3 = HAPSession(endpoint: endpoint, keys: forged, callbackQueue: callbacks)
let bad: Result<Void, HAPError> = wait("clés forgées") { s3.connect($0) }
if case .failure(let e) = bad { print("  refus attendu : \(e.message)") }
check((try? bad.get()) == nil, "clés falsifiées refusées par l'accessoire")

// Retrait de l'appairage : l'accessoire redevient libre et accepte un nouvel appairage.
let removed: Result<Void, HAPError> = wait("retrait") { session.removePairing($0) }
if case .failure(let e) = removed { print("  raison : \(e.message)") }
check((try? removed.get()) != nil, "appairage retiré sur l'accessoire (RemovePairing)")
Thread.sleep(forTimeInterval: 2)
let fresh: Result<HAPPairingKeys, HAPError> = wait("nouvel appairage", 90) { done in
    HAPPairing.setup(endpoint: endpoint, code: code, queue: work, progress: { _ in }, done)
}
if case .failure(let e) = fresh { print("  raison : \(e.message)") }
check((try? fresh.get()) != nil, "nouvel appairage accepté après retrait")

print("TOUS LES TESTS HAP SONT PASSÉS")
session.close(); s2.close(); s3.close()
exit(0)
