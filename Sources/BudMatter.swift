import Cocoa
#if BUD_MATTER
import Matter
#endif

// ═══════════════════════════════════════════════════════════
//  Matter dans la Maison de BUD
//
//  Un seul pont « Matter » regroupe les appareils appairés au
//  réseau Matter de BUD. Chaque appareil (nœud) expose des points
//  de terminaison : lampe, prise, volet, thermostat, capteurs…
//  Un pont Matter (hub Aqara, box…) expose tous ses appareils
//  reliés, chacun sur son point.
//
//  Le relevé lit les attributs utiles sur tous les points d'un
//  coup ; les commandes passent par les grappes standard (OnOff,
//  WindowCovering, Thermostat). Les erreurs de l'appareil sont
//  rendues telles quelles.
// ═══════════════════════════════════════════════════════════

/// Le réseau Matter de BUD, au trousseau.
final class KeychainMatterPersistence: MatterPersistence {
    func loadSecrets() -> MatterFabricSecrets? {
        KeychainHelper.get("matter.fabric").flatMap { try? JSONDecoder().decode(MatterFabricSecrets.self, from: $0) }
    }
    func saveSecrets(_ s: MatterFabricSecrets) {
        if let d = try? JSONEncoder().encode(s) { _ = KeychainHelper.set(d, account: "matter.fabric") }
    }
    func loadStore() -> [String: Data] {
        KeychainHelper.get("matter.store").flatMap { try? PropertyListDecoder().decode([String: Data].self, from: $0) } ?? [:]
    }
    func saveStore(_ s: [String: Data]) {
        let e = PropertyListEncoder()
        e.outputFormat = .binary
        if let d = try? e.encode(s) { _ = KeychainHelper.set(d, account: "matter.store") }
    }
}

enum MatterService {
    static let bridgeID = "matter"

    /// Pourquoi Matter manque, s'il manque.
    static var unavailableReason: String? {
        #if BUD_MATTER
        if #available(macOS 13.3, *) { return nil }
        return "Matter demande macOS 13.3 Ventura ou plus récent ; ce Mac a macOS \(ProcessInfo.processInfo.operatingSystemVersionString)."
        #else
        return "cette copie de BUD a été compilée avec un SDK sans Matter : réinstallez la version publiée (compilée avec macOS 14 ou plus récent)."
        #endif
    }

    #if BUD_MATTER
    private static var box: AnyObject?
    @available(macOS 13.3, *)
    static var core: MatterCore {
        if let c = box as? MatterCore { return c }
        let c = MatterCore(persistence: KeychainMatterPersistence())
        box = c
        return c
    }
    #endif

    /// Appaire un appareil ; l'ajoute au pont Matter de BUD.
    static func commission(code: String, name: String, progress: @escaping (String) -> Void,
                           _ done: @escaping (Result<(node: UInt64, attested: Bool), MatterError>) -> Void) {
        if let why = unavailableReason { return done(.failure(MatterError(why))) }
        #if BUD_MATTER
        if #available(macOS 13.3, *) {
            core.commission(code: code, progress: { m in DispatchQueue.main.async { progress(m) } }) { r in
                DispatchQueue.main.async {
                    if case .success(let res) = r { add(node: res.node, name: name) }
                    done(r)
                }
            }
        }
        #endif
    }

    // ── Les nœuds, dans les paramètres du pont (rien de secret) ──

    struct Node: Codable { var id: String; var name: String }

    static func nodes(_ b: BridgeConfig) -> [Node] {
        (b.params["nodes"].flatMap { $0.data(using: .utf8) }).flatMap { try? JSONDecoder().decode([Node].self, from: $0) } ?? []
    }
    static func encode(_ n: [Node]) -> String {
        (try? JSONEncoder().encode(n)).flatMap { String(data: $0, encoding: .utf8) } ?? "[]"
    }

    private static func add(node: UInt64, name: String) {
        let hub = SmartHomeHub.shared
        var b = hub.bridges.first { $0.id == bridgeID } ?? BridgeConfig(id: bridgeID, kind: .matter, name: "Matter")
        var list = nodes(b).filter { $0.id != String(node, radix: 16) }
        list.append(Node(id: String(node, radix: 16), name: name))
        b.params["nodes"] = encode(list)
        hub.upsert(b, secrets: [:])
    }
}

final class MatterProvider: SmartHomeProvider {
    var bridge: BridgeConfig
    private var cache: [String: [MatterReading]] = [:]
    private var lastError: [String: String] = [:]

    init(_ b: BridgeConfig) { bridge = b }

    /// Ce que BUD lit à chaque relevé (sur tous les points de terminaison).
    static let paths: [(cluster: Int, attribute: Int, endpoint: Int?)] = [
        (0x1D, 0x0, nil),                         // types d'appareil
        (0x28, 0x1, 0), (0x28, 0x3, 0), (0x28, 0x5, 0),   // fabricant, produit, nom
        (0x39, 0x3, nil), (0x39, 0x5, nil), (0x39, 0x11, nil),   // appareils reliés : produit, nom, joignable
        (0x6, 0x0, nil), (0x8, 0x0, nil),         // marche/arrêt, niveau
        (0x102, 0xE, nil),                        // volet : position
        (0x201, 0x0, nil), (0x201, 0x12, nil), (0x201, 0x1C, nil),   // thermostat
        (0x402, 0x0, nil), (0x405, 0x0, nil),     // température, humidité
        (0x45, 0x0, nil), (0x406, 0x0, nil),      // contact, présence
        (0x2F, 0xC, nil)                          // batterie
    ]

    func refresh(_ done: @escaping (Result<[HomeDevice], HubError>) -> Void) {
        if let why = MatterService.unavailableReason { return done(.failure(HubError(message: why))) }
        let nodes = MatterService.nodes(bridge)
        guard !nodes.isEmpty else { return done(.success([])) }
        #if BUD_MATTER
        if #available(macOS 13.3, *) {
            let group = DispatchGroup()
            for n in nodes {
                guard let id = UInt64(n.id, radix: 16) else { continue }
                group.enter()
                MatterService.core.read(node: id, paths: MatterProvider.paths) { [weak self] r in
                    DispatchQueue.main.async {
                        switch r {
                        case .success(let list): self?.cache[n.id] = list; self?.lastError[n.id] = nil
                        case .failure(let e): self?.lastError[n.id] = e.message
                        }
                        group.leave()
                    }
                }
            }
            group.notify(queue: .main) { [weak self] in
                guard let s = self else { return }
                let all = nodes.flatMap { s.devices(for: $0) }
                if all.isEmpty, let e = s.lastError.values.first {
                    done(.failure(HubError(message: e)))
                } else {
                    done(.success(all))
                }
            }
        }
        #endif
    }

    /// Les appareils d'un nœud, d'après ce qu'il a rendu.
    private func devices(for n: MatterService.Node) -> [HomeDevice] {
        let readings = cache[n.id] ?? []
        let offline = lastError[n.id]
        var byEP: [Int: [Int: Any]] = [:]       // point → (grappe << 16 | attribut) → valeur
        for r in readings where r.error == nil {
            byEP[r.endpoint, default: [:]][r.cluster << 16 | r.attribute] = r.value as Any
        }
        func v(_ ep: Int, _ c: Int, _ a: Int) -> Any? { byEP[ep]?[c << 16 | a] }
        func num(_ ep: Int, _ c: Int, _ a: Int) -> Double? { (v(ep, c, a) as? NSNumber)?.doubleValue }
        let product = (v(0, 0x28, 0x5) as? String).flatMap { $0.isEmpty ? nil : $0 } ?? (v(0, 0x28, 0x3) as? String) ?? n.name
        let vendor = v(0, 0x28, 0x1) as? String ?? ""
        let functional = byEP.keys.filter { $0 != 0 }.sorted()
        var out: [HomeDevice] = []
        for ep in functional {
            let types = Set((v(ep, 0x1D, 0x0) as? [Any] ?? []).compactMap { (($0 as? [Int: Any])?[0] as? NSNumber)?.intValue })
            let has = { (c: Int) -> Bool in byEP[ep]?.keys.contains { $0 >> 16 == c } ?? false }
            var kind: DeviceKind
            var card: String
            if !types.isDisjoint(with: [0x202]) || has(0x102) { kind = .shutter; card = "shutter" }
            else if types.contains(0x301) || has(0x201) { kind = .thermostat; card = "thermostat" }
            else if !types.isDisjoint(with: [0x100, 0x101, 0x10C, 0x10D]) { kind = .plug; card = "light" }
            else if !types.isDisjoint(with: [0x10A, 0x10B]) { kind = .plug; card = "outlet" }
            else if types.contains(0x15) || has(0x45) { kind = .contact; card = "contact" }
            else if types.contains(0x107) || has(0x406) { kind = .sensor; card = "motion" }
            else if !types.isDisjoint(with: [0x302, 0x307]) || has(0x402) || has(0x405) { kind = .sensor; card = "sensor" }
            else if has(0x6) { kind = .plug; card = "switch" }
            else { continue }

            let bridged = (v(ep, 0x39, 0x5) as? String).flatMap { $0.isEmpty ? nil : $0 } ?? (v(ep, 0x39, 0x3) as? String)
            let name = bridged ?? (functional.count > 1 ? "\(n.name.isEmpty ? product : n.name) · \(ep)" : (n.name.isEmpty ? product : n.name))
            var d = HomeDevice(id: "\(bridge.id):\(n.id).\(ep)", bridgeID: bridge.id, name: name,
                               room: bridged != nil ? (n.name.isEmpty ? product : n.name) : "Matter", kind: kind)
            d.native = ["node": n.id, "ep": "\(ep)", "card": card, "proto": "matter",
                        "model": [vendor, product].filter { !$0.isEmpty }.joined(separator: " ")]
            if let r = v(ep, 0x39, 0x11) as? NSNumber { d.reachable = r.boolValue }
            if offline != nil { d.stale = true; d.native["error"] = offline }
            if let b = num(ep, 0x2F, 0xC) { d.battery = Int(b / 2) }
            switch kind {
            case .plug:
                d.isOn = (v(ep, 0x6, 0x0) as? NSNumber)?.boolValue
                if let l = num(ep, 0x8, 0x0) { d.native["bri"] = "\(Int((l / 254 * 100).rounded()))" }
            case .shutter:
                if let p = num(ep, 0x102, 0xE) { d.position = max(0, min(100, 100 - Int((p / 100).rounded()))) }
                d.native["stop"] = "1"
            case .thermostat:
                d.measured = num(ep, 0x201, 0x0).map { $0 / 100 }
                d.setpoint = num(ep, 0x201, 0x12).map { $0 / 100 }
                if let m = num(ep, 0x201, 0x1C) { d.mode = [0: "off", 1: "auto", 3: "cool", 4: "heat"][Int(m)] }
                d.native["hapModes"] = "1"
                d.humidity = num(ep, 0x405, 0x0).map { $0 / 100 }
            case .contact:
                d.isOpen = (v(ep, 0x45, 0x0) as? NSNumber).map { !$0.boolValue }
            default:
                d.measured = num(ep, 0x402, 0x0).map { $0 / 100 }
                d.humidity = num(ep, 0x405, 0x0).map { $0 / 100 }
                if let o = num(ep, 0x406, 0x0) { d.native["motion"] = Int(o) & 1 == 1 ? "1" : "0" }
            }
            out.append(d)
        }
        return out
    }

    func perform(_ cmd: HomeCommand, on d: HomeDevice, _ done: @escaping (Result<String, HubError>) -> Void) {
        if let why = MatterService.unavailableReason { return done(.failure(HubError(message: why))) }
        #if BUD_MATTER
        guard #available(macOS 13.3, *) else { return }
        guard let node = UInt64(d.native["node"] ?? "", radix: 16), let ep = Int(d.native["ep"] ?? "") else {
            return done(.failure(HubError(message: "appareil Matter inconnu")))
        }
        let core = MatterService.core
        let finish: (Result<Void, MatterError>) -> Void = { r in
            DispatchQueue.main.async {
                switch r {
                case .success: done(.success("accepté par l'appareil"))
                case .failure(let e): done(.failure(HubError(message: e.message)))
                }
            }
        }
        let invoke = { (cluster: Int, command: Int, fields: [(Int, [String: Any])]) in
            core.invoke(node: node, endpoint: ep, cluster: cluster, command: command, fields: fields) { finish($0.map { _ in () }) }
        }
        switch cmd {
        case .power(let on): invoke(0x6, on ? 0x01 : 0x00, [])
        case .open: invoke(0x102, 0x00, [])
        case .close: invoke(0x102, 0x01, [])
        case .stop: invoke(0x102, 0x02, [])
        case .setPosition(let p):
            // Matter compte en centièmes de pour cent, 0 = ouvert.
            invoke(0x102, 0x05, [(0, MatterCore.uint(UInt64((100 - max(0, min(100, p))) * 100)))])
        case .my: done(.failure(HubError(message: "la position favorite n'existe pas en Matter")))
        case .setpoint(let t):
            let v = Int64((max(7, min(30, t)) * 100).rounded())
            core.write(node: node, endpoint: ep, cluster: 0x201, attribute: 0x12, value: MatterCore.int(v), finish)
        case .setMode(let m):
            guard let v = ["off": 0, "hg": 0, "auto": 1, "schedule": 1, "cool": 3, "heat": 4][m] else {
                return done(.failure(HubError(message: "le mode « \(m) » n'existe pas en Matter")))
            }
            core.write(node: node, endpoint: ep, cluster: 0x201, attribute: 0x1C, value: MatterCore.uint(UInt64(v)), finish)
        }
        #endif
    }

    /// Quitte chaque appareil (ils restent dans leurs autres réseaux).
    func unpairAll(_ done: @escaping ([String]) -> Void) {
        var failures: [String] = []
        #if BUD_MATTER
        if MatterService.unavailableReason == nil, #available(macOS 13.3, *) {
            let group = DispatchGroup()
            for n in MatterService.nodes(bridge) {
                guard let id = UInt64(n.id, radix: 16) else { continue }
                group.enter()
                MatterService.core.remove(node: id) { r in
                    DispatchQueue.main.async {
                        if case .failure(let e) = r { failures.append("\(n.name.isEmpty ? n.id : n.name) : \(e.message)") }
                        group.leave()
                    }
                }
            }
            group.notify(queue: .main) { done(failures) }
            return
        }
        #endif
        done(failures)
    }
}
