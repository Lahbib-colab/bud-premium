import Foundation

// Test de bout en bout du cœur Matter de BUD contre un vrai appareil
// Matter (matter.js) : appairage par code, lecture, commande, reprise
// du réseau après redémarrage, retrait.
//   mattertest <code>

setvbuf(stdout, nil, _IONBF, 0)
guard #available(macOS 13.3, *) else { print("macOS 13.3 requis"); exit(2) }
let code = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "34970112332"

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
func value(_ r: Result<[MatterReading], MatterError>, ep: Int) -> Any? {
    (try? r.get())?.first { $0.endpoint == ep }?.value
}

check(MatterSetupCode.normalize("3497-011-2332") == "34970112332", "code Matter normalisé")
check(MatterSetupCode.format("34970112332") == "3497-011-2332", "code Matter mis en forme")

let store = MatterMemoryPersistence()
var core = MatterCore(persistence: store)
let paired: Result<(node: UInt64, attested: Bool), MatterError> = wait("appairage", 150) { done in
    core.commission(code: code, progress: { print("  … \($0)") }, done)
}
if case .failure(let e) = paired { print("  raison : \(e.message)") }
guard case .success(let res) = paired else { check(false, "appairage Matter"); exit(1) }
check(true, "appairage Matter : nœud \(String(res.node, radix: 16)), attestation \(res.attested ? "vérifiée" : "non vérifiée (appareil de test)")")
let node = res.node

let types: Result<[MatterReading], MatterError> = wait("descripteur") { core.read(node: node, paths: [(0x1D, 0x0, nil)], $0) }
let ep1 = (value(types, ep: 1) as? [Any])?.compactMap { (($0 as? [Int: Any])?[0] as? NSNumber)?.intValue } ?? []
check(ep1.contains(0x100), "types d'appareil lus : point 1 = \(ep1.map { String(format: "0x%04X", $0) })")

let name: Result<[MatterReading], MatterError> = wait("nom") { core.read(node: node, paths: [(0x28, 0x3, 0)], $0) }
check(value(name, ep: 0) is String, "nom du produit : \(value(name, ep: 0) ?? "—")")

let on: Result<[MatterReading], MatterError> = wait("allumer") { core.invoke(node: node, endpoint: 1, cluster: 0x6, command: 0x01, $0) }
if case .failure(let e) = on { print("  raison : \(e.message)") }
check((try? on.get()) != nil, "commande On")
let st1: Result<[MatterReading], MatterError> = wait("état") { core.read(node: node, paths: [(0x6, 0x0, nil)], $0) }
check((value(st1, ep: 1) as? NSNumber)?.boolValue == true, "OnOff relu : allumé")

// Redémarrage : le réseau de BUD est repris depuis le stockage.
core.stop()
core = MatterCore(persistence: store)
let off: Result<[MatterReading], MatterError> = wait("éteindre après reprise") { core.invoke(node: node, endpoint: 1, cluster: 0x6, command: 0x00, $0) }
if case .failure(let e) = off { print("  raison : \(e.message)") }
check((try? off.get()) != nil, "réseau repris après redémarrage, commande Off")
let st2: Result<[MatterReading], MatterError> = wait("état 2") { core.read(node: node, paths: [(0x6, 0x0, nil)], $0) }
check((value(st2, ep: 1) as? NSNumber)?.boolValue == false, "OnOff relu : éteint")

// Retrait : l'appareil oublie le réseau de BUD.
let removed: Result<Void, MatterError> = wait("retrait") { core.remove(node: node, $0) }
if case .failure(let e) = removed { print("  raison : \(e.message)") }
check((try? removed.get()) != nil, "réseau de BUD retiré de l'appareil (RemoveFabric)")

print("TOUS LES TESTS MATTER SONT PASSÉS")
core.stop()
exit(0)
