import Cocoa
import Network

// ═══════════════════════════════════════════════════════════
//  Maison en local : HomeKit direct, et Apple Maison
//
//  Deux chemins, sans portail développeur ni jeton :
//
//  • HomeKit local (HAP) — BUD est lui-même un contrôleur HomeKit.
//    Appairé une fois avec le code à 8 chiffres de l'appareil, il
//    lit et commande ses caractéristiques sur le réseau local, et
//    reçoit ses changements d'état en direct. Ses clés restent au
//    trousseau (Mac déverrouillé, cet appareil seulement).
//    Limite réelle : un accessoire n'a qu'un seul contrôleur
//    administrateur. S'il est déjà dans Apple Maison, il refuse
//    BUD tant qu'on ne l'en retire pas.
//
//  • Apple Maison — macOS n'ouvre pas HomeKit.framework aux apps
//    AppKit. BUD passe donc par Raccourcis : les raccourcis du
//    dossier « BUD Maison » deviennent des cartes, selon leur nom :
//      « Salon · Allumer » / « Salon · Éteindre »  → interrupteur
//      « Volets · Ouvrir » / « Volets · Fermer »   → volet
//      « Salon · État » (renvoie un texte)          → l'état réel
//      « Soirée »                                   → scène
//    Rien n'est inventé : sans « État », BUD dit qu'il ne sait pas.
// ═══════════════════════════════════════════════════════════

// ─────────────────────────────────────────────────────────
//  HomeKit local
// ─────────────────────────────────────────────────────────

final class HAPLocalProvider: SmartHomeProvider {
    var bridge: BridgeConfig {
        didSet { if oldValue.params != bridge.params { reset() } }
    }
    private var session: HAPSession?
    private var usingHost = false
    private var layout: [HAPAccessory] = []
    private var values: [String: Any] = [:]       // « aid.iid » → valeur
    private var unreachable = Set<Int>()           // aid sans réponse (-70402)
    private var pushWork: DispatchWorkItem?

    init(_ b: BridgeConfig) { bridge = b }

    // ── Les clés ──

    static func encode(_ k: HAPPairingKeys) -> String {
        (try? JSONEncoder().encode(k)).map { $0.base64EncodedString() } ?? ""
    }
    var keys: HAPPairingKeys? {
        guard let s = KeychainHelper.secrets(bridge.id)["hap"], let d = Data(base64Encoded: s) else { return nil }
        return try? JSONDecoder().decode(HAPPairingKeys.self, from: d)
    }

    // ── Où le joindre ──

    /// Le nom Bonjour d'abord (il suit l'appareil si son adresse change),
    /// l'adresse IP ensuite.
    static func endpoint(_ b: BridgeConfig, host: Bool) -> NWEndpoint? {
        if !host, let n = b.params["service"], !n.isEmpty {
            return .service(name: n, type: "_hap._tcp", domain: "local.", interface: nil)
        }
        if let h = b.params["host"], !h.isEmpty, let p = UInt16(b.params["port"] ?? ""), let port = NWEndpoint.Port(rawValue: p) {
            return .hostPort(host: NWEndpoint.Host(h), port: port)
        }
        return nil
    }

    func reset() {
        session?.close()
        session = nil
        layout = []
        values = [:]
    }

    private func makeSession() -> HAPSession? {
        if let s = session { return s }
        guard let k = keys else { return nil }
        guard let ep = HAPLocalProvider.endpoint(bridge, host: usingHost) ?? HAPLocalProvider.endpoint(bridge, host: !usingHost) else { return nil }
        let s = HAPSession(endpoint: ep, keys: k)
        s.onEvent = { [weak self] changes in self?.apply(changes) }
        s.onDisconnect = { [weak self] _ in
            // Les abonnements sont rejoués à la prochaine connexion.
            _ = self
        }
        session = s
        return s
    }

    // ── Le relevé ──

    private static let watched: Set<String> = ["25", "8", "6D", "7C", "72", "11", "35", "F", "33", "10", "6A", "22", "68", "75"]

    private var watchedIDs: [(Int, Int)] {
        layout.flatMap { a in a.services.flatMap { s in
            s.characteristics.filter { HAPLocalProvider.watched.contains($0.type) && $0.readable }.map { ($0.aid, $0.iid) }
        } }
    }

    func refresh(_ done: @escaping (Result<[HomeDevice], HubError>) -> Void) {
        guard keys != nil else { return done(.failure(HubError(message: "pas encore appairé : saisissez le code HomeKit de l'appareil"))) }
        guard let s = makeSession() else { return done(.failure(HubError(message: "adresse de l'accessoire inconnue : détectez-le de nouveau"))) }
        if layout.isEmpty {
            s.accessories { [weak self] r in
                guard let me = self else { return }
                switch r {
                case .failure(let e): me.failed(e, done)
                case .success(let list):
                    me.layout = list
                    me.unreachable = []
                    for a in list { for sv in a.services { for c in sv.characteristics { if let v = c.value { me.values["\(c.aid).\(c.iid)"] = v } } } }
                    // Les changements d'état arrivent ensuite d'eux-mêmes.
                    let ev = list.flatMap { a in a.services.flatMap { sv in
                        sv.characteristics.filter { HAPLocalProvider.watched.contains($0.type) && $0.notifies }.map { ($0.aid, $0.iid) }
                    } }
                    s.subscribe(ev) { _ in }
                    done(.success(me.devices()))
                }
            }
        } else {
            s.read(watchedIDs) { [weak self] r in
                guard let me = self else { return }
                switch r {
                case .failure(let e): me.failed(e, done)
                case .success(let list):
                    me.unreachable = []
                    for (a, i, v, st) in list {
                        if st == -70402 { me.unreachable.insert(a) }
                        if let v = v, st == 0 { me.values["\(a).\(i)"] = v }
                    }
                    done(.success(me.devices()))
                }
            }
        }
    }

    /// Un échec réseau : on retente une fois par l'autre chemin (Bonjour ↔ IP).
    private func failed(_ e: HAPError, _ done: @escaping (Result<[HomeDevice], HubError>) -> Void) {
        session?.close()
        session = nil
        let both = !(bridge.params["service"] ?? "").isEmpty && !(bridge.params["host"] ?? "").isEmpty
        if e.tlv == nil && both && !triedOther {
            triedOther = true
            usingHost.toggle()
            return refresh { [weak self] r in self?.triedOther = false; done(r) }
        }
        done(.failure(HubError(message: e.message)))
    }
    private var triedOther = false

    private func apply(_ changes: [(Int, Int, Any)]) {
        for (a, i, v) in changes { values["\(a).\(i)"] = v; unreachable.remove(a) }
        // Les rafales de notifications sont regroupées.
        pushWork?.cancel()
        let w = DispatchWorkItem { [weak self] in
            guard let me = self else { return }
            SmartHomeHub.shared.ingest(me.devices(), for: me.bridge.id)
        }
        pushWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: w)
    }

    // ── Des services HomeKit aux appareils de BUD ──

    private func value(_ c: HAPCharacteristic?) -> Any? { c.flatMap { values["\($0.aid).\($0.iid)"] } }
    private func num(_ c: HAPCharacteristic?) -> Double? { (value(c) as? NSNumber)?.doubleValue }
    private func bool(_ c: HAPCharacteristic?) -> Bool? {
        guard let v = value(c) else { return nil }
        if let n = v as? NSNumber { return n.boolValue }
        if let s = v as? String { return s == "true" || s == "1" }
        return nil
    }

    func devices() -> [HomeDevice] {
        var out: [HomeDevice] = []
        let room = bridge.name
        for a in layout {
            var mapped = false
            let battery = num(a.service("96")?.char("68")).map { Int($0) }
            let reachable = !unreachable.contains(a.aid)
            func base(_ sv: HAPService, _ kind: DeviceKind, _ card: String) -> HomeDevice {
                var name = sv.char("23").flatMap { value($0) as? String } ?? a.name
                if name.isEmpty { name = a.name }
                var d = HomeDevice(id: "\(bridge.id):\(a.aid).\(sv.iid)", bridgeID: bridge.id, name: name, room: room, kind: kind)
                d.battery = battery
                d.reachable = reachable
                d.native = ["aid": "\(a.aid)", "card": card, "proto": "hap", "model": a.model, "maker": a.manufacturer]
                return d
            }
            var sensor: HomeDevice?
            for sv in a.services {
                switch sv.type {
                case "43", "47", "49":
                    var d = base(sv, .plug, sv.type == "43" ? "light" : (sv.type == "47" ? "outlet" : "switch"))
                    d.isOn = bool(sv.char("25"))
                    if let c = sv.char("25") { d.native["on"] = "\(c.iid)" }
                    if let b = sv.char("8"), let v = num(b) { d.native["bri"] = "\(Int(v))" }
                    out.append(d); mapped = true
                case "8C":
                    var d = base(sv, .shutter, "shutter")
                    d.position = num(sv.char("6D")).map { Int($0) }
                    if let c = sv.char("7C") { d.native["tgt"] = "\(c.iid)" }
                    if let c = sv.char("6F") { d.native["hold"] = "\(c.iid)" }
                    out.append(d); mapped = true
                case "4A":
                    var d = base(sv, .thermostat, "thermostat")
                    d.measured = num(sv.char("11"))
                    d.setpoint = num(sv.char("35"))
                    d.heating = num(sv.char("F")).map { $0 == 1 }
                    if let m = num(sv.char("33")) { d.mode = ["off", "heat", "cool", "auto"][max(0, min(3, Int(m)))] }
                    if let c = sv.char("35") {
                        d.native["tt"] = "\(c.iid)"
                        if let lo = c.minValue { d.native["min"] = "\(lo)" }
                        if let hi = c.maxValue { d.native["max"] = "\(hi)" }
                    }
                    if let c = sv.char("33") { d.native["ts"] = "\(c.iid)"; d.native["hapModes"] = "1" }
                    if let h = num(a.service("82")?.char("10")) { d.humidity = h }
                    out.append(d); mapped = true
                case "8A", "82":
                    if a.service("4A") != nil { continue }
                    if sensor == nil { sensor = base(sv, .sensor, "sensor") }
                    if sv.type == "8A" { sensor?.measured = num(sv.char("11")) } else { sensor?.humidity = num(sv.char("10")) }
                case "80":
                    var d = base(sv, .contact, "contact")
                    d.isOpen = num(sv.char("6A")).map { $0 != 0 }
                    out.append(d); mapped = true
                case "85":
                    var d = base(sv, .sensor, "motion")
                    if let m = bool(sv.char("22")) { d.native["motion"] = m ? "1" : "0" }
                    out.append(d); mapped = true
                case "110":
                    if out.contains(where: { $0.native["aid"] == "\(a.aid)" && $0.kind == .camera }) { continue }
                    out.append(base(sv, .camera, "camera")); mapped = true
                default: break
                }
            }
            if let s = sensor { out.append(s); mapped = true }
            // Le pont lui-même : une carte d'état, avec ses accessoires.
            if !mapped && a.aid == 1 && layout.count > 1, let info = a.info {
                var d = base(info, .other, "bridge")
                d.native["count"] = "\(layout.count - 1)"
                out.append(d)
            }
        }
        return out
    }

    // ── Les commandes ──

    func perform(_ cmd: HomeCommand, on d: HomeDevice, _ done: @escaping (Result<String, HubError>) -> Void) {
        guard let s = makeSession(), let aid = Int(d.native["aid"] ?? "") else {
            return done(.failure(HubError(message: "accessoire non appairé")))
        }
        func iid(_ k: String) -> Int? { Int(d.native[k] ?? "") }
        var w: [(Int, Int, Any)] = []
        switch cmd {
        case .power(let on):
            guard let i = iid("on") else { return done(.failure(HubError(message: "pas d'interrupteur sur cet accessoire"))) }
            w = [(aid, i, on)]
        case .open, .close, .setPosition:
            guard let i = iid("tgt") else { return done(.failure(HubError(message: "pas de position sur cet accessoire"))) }
            var p = 0
            if case .open = cmd { p = 100 }
            if case .setPosition(let v) = cmd { p = max(0, min(100, v)) }
            w = [(aid, i, p)]
        case .stop:
            guard let i = iid("hold") else { return done(.failure(HubError(message: "ce volet ne propose pas d'arrêt en HomeKit"))) }
            w = [(aid, i, true)]
        case .my:
            return done(.failure(HubError(message: "la position favorite n'existe pas en HomeKit")))
        case .setpoint(let t):
            guard let i = iid("tt") else { return done(.failure(HubError(message: "pas de consigne sur cet accessoire"))) }
            let lo = Double(d.native["min"] ?? "") ?? 10, hi = Double(d.native["max"] ?? "") ?? 38
            w = [(aid, i, (max(lo, min(hi, t)) * 2).rounded() / 2)]
        case .setMode(let m):
            guard let i = iid("ts") else { return done(.failure(HubError(message: "pas de mode sur cet accessoire"))) }
            let map = ["off": 0, "hg": 0, "heat": 1, "cool": 2, "auto": 3, "schedule": 3]
            guard let v = map[m] else { return done(.failure(HubError(message: "le mode « \(m) » n'existe pas en HomeKit"))) }
            w = [(aid, i, v)]
        }
        s.write(w) { [weak self] r in
            switch r {
            case .failure(let e): done(.failure(HubError(message: e.message)))
            case .success:
                // La valeur acceptée, en attendant la notification de l'appareil.
                if let me = self { for (a, i, v) in w { me.values["\(a).\(i)"] = v } }
                done(.success("accepté par l'accessoire"))
            }
        }
    }

    /// Une image de la caméra (HomeKit, sur le réseau local).
    func snapshot(aid: Int, _ done: @escaping (Result<NSImage, HubError>) -> Void) {
        guard let s = makeSession() else { return done(.failure(HubError(message: "caméra non appairée"))) }
        s.snapshot(aid: aid) { r in
            switch r {
            case .failure(let e): done(.failure(HubError(message: e.message)))
            case .success(let d):
                if let img = NSImage(data: d) { done(.success(img)) } else { done(.failure(HubError(message: "image illisible"))) }
            }
        }
    }

    /// Retire l'appairage de BUD sur l'accessoire, puis oublie les clés.
    func unpair(_ done: @escaping (Result<Void, HubError>) -> Void) {
        guard let s = makeSession() else { return done(.success(())) }
        s.removePairing { [weak self] r in
            self?.reset()
            done(r.mapError { HubError(message: $0.message) })
        }
    }
}

// ─────────────────────────────────────────────────────────
//  Apple Maison, par Raccourcis
// ─────────────────────────────────────────────────────────

enum ShortcutsHomeBridge {
    static let folder = "BUD Maison"
    static let bridgeID = "applehome"
    private static let queue = DispatchQueue(label: "bud.shortcuts")   // un raccourci à la fois
    private static let tool = "/usr/bin/shortcuts"

    /// Lance l'outil `shortcuts`, avec un délai ; rend code, sortie, erreur.
    private static func exec(_ args: [String], timeout: TimeInterval) -> (Int32, String, String) {
        guard FileManager.default.isExecutableFile(atPath: tool) else { return (-1, "", "l'outil Raccourcis est introuvable sur ce Mac") }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        let out = Pipe(), err = Pipe()
        p.standardOutput = out
        p.standardError = err
        var o = Data(), e = Data()
        let lock = NSLock()
        out.fileHandleForReading.readabilityHandler = { h in let d = h.availableData; lock.lock(); if o.count < 1_000_000 { o += d }; lock.unlock() }
        err.fileHandleForReading.readabilityHandler = { h in let d = h.availableData; lock.lock(); if e.count < 100_000 { e += d }; lock.unlock() }
        let sem = DispatchSemaphore(value: 0)
        p.terminationHandler = { _ in sem.signal() }
        do { try p.run() } catch { return (-1, "", error.localizedDescription) }
        if sem.wait(timeout: .now() + timeout) == .timedOut {
            p.terminate()
            _ = sem.wait(timeout: .now() + 2)
            out.fileHandleForReading.readabilityHandler = nil
            err.fileHandleForReading.readabilityHandler = nil
            return (-2, "", "le raccourci n'a pas fini en \(Int(timeout)) s")
        }
        // Le reste des tuyaux, une fois le processus terminé.
        out.fileHandleForReading.readabilityHandler = nil
        err.fileHandleForReading.readabilityHandler = nil
        lock.lock()
        o += out.fileHandleForReading.readDataToEndOfFile()
        e += err.fileHandleForReading.readDataToEndOfFile()
        let so = String(decoding: o, as: UTF8.self), se = String(decoding: e, as: UTF8.self)
        lock.unlock()
        return (p.terminationStatus, so, se.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// Les raccourcis du dossier « BUD Maison ».
    static func list(_ done: @escaping (Result<[String], HubError>) -> Void) {
        queue.async {
            let (fc, folders, fe) = exec(["list", "--folders"], timeout: 15)
            guard fc == 0 else {
                return DispatchQueue.main.async { done(.failure(HubError(message: "Raccourcis ne répond pas : \(fe.isEmpty ? "code \(fc)" : fe)"))) }
            }
            let names = folders.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }
            guard names.contains(where: { $0.caseInsensitiveCompare(folder) == .orderedSame }) else {
                return DispatchQueue.main.async {
                    done(.failure(HubError(message: "dossier « \(folder) » introuvable dans Raccourcis")))
                }
            }
            let (c, o, e) = exec(["list", "--folder-name", folder], timeout: 15)
            let list = o.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            DispatchQueue.main.async {
                c == 0 ? done(.success(list)) : done(.failure(HubError(message: "lecture des raccourcis impossible : \(e)")))
            }
        }
    }

    /// Exécute un raccourci ; rend son texte de sortie s'il en a un.
    static func run(_ name: String, _ done: @escaping (Result<String, HubError>) -> Void) {
        queue.async {
            let outFile = FileManager.default.temporaryDirectory.appendingPathComponent("bud-sc-\(UUID().uuidString).txt")
            let (c, _, e) = exec(["run", name, "--output-path", outFile.path, "--output-type", "public.plain-text"], timeout: 40)
            let text = (try? String(contentsOf: outFile, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            try? FileManager.default.removeItem(at: outFile)
            DispatchQueue.main.async {
                if c == 0 { done(.success(text)) }
                else { done(.failure(HubError(message: "« \(name) » : \(e.isEmpty ? "échec (code \(c))" : e)"))) }
            }
        }
    }

    /// Synchronise : lit le dossier, crée le pont Apple Maison s'il manque.
    static func sync(_ done: @escaping (Result<Int, HubError>) -> Void) {
        list { r in
            switch r {
            case .failure(let e): done(.failure(e))
            case .success(let names):
                let hub = SmartHomeHub.shared
                if !hub.bridges.contains(where: { $0.kind == .appleHome }) {
                    hub.upsert(BridgeConfig(id: bridgeID, kind: .appleHome, name: "Apple Maison"), secrets: [:])
                } else {
                    hub.refresh(kinds: [.appleHome])
                }
                done(.success(names.count))
            }
        }
    }

    // ── Les noms ──

    struct Group {
        var label: String
        var on: String?, off: String?, open: String?, close: String?, stop: String?, state: String?
        var scene: String?
    }

    static func parse(_ names: [String]) -> [Group] {
        var groups: [String: Group] = [:]
        var order: [String] = []
        for n in names {
            var label = n, verb = ""
            for sep in [" · ", " — ", " - ", " : "] {
                if let r = n.range(of: sep, options: .backwards) {
                    label = String(n[..<r.lowerBound]).trimmingCharacters(in: .whitespaces)
                    verb = BudToolManager.normalize(String(n[r.upperBound...]))
                    break
                }
            }
            let key = BudToolManager.normalize(label)
            func slot(_ f: (inout Group) -> Void) {
                if groups[key] == nil { groups[key] = Group(label: label); order.append(key) }
                f(&groups[key]!)
            }
            switch verb {
            case "allumer", "allume", "on", "marche": slot { $0.on = n }
            case "eteindre", "eteins", "off": slot { $0.off = n }
            case "ouvrir", "ouvre", "monter", "lever": slot { $0.open = n }
            case "fermer", "ferme", "descendre", "baisser": slot { $0.close = n }
            case "stop", "arreter", "arret": slot { $0.stop = n }
            case "etat", "statut", "state": slot { $0.state = n }
            default:
                let k = "scene:" + BudToolManager.normalize(n)
                groups[k] = Group(label: n, scene: n)
                order.append(k)
            }
        }
        return order.compactMap { groups[$0] }
    }

    /// Ce que dit un raccourci « État » : marche/arrêt, position, mesure.
    static func read(_ text: String) -> (on: Bool?, position: Int?, measure: Double?) {
        let t = " " + BudToolManager.normalize(text) + " "
        var on: Bool?
        if [" allume ", " allumee ", " on ", " oui ", " true ", " 1 ", " actif ", " active "].contains(where: { t.contains($0) }) { on = true }
        if [" eteint ", " eteinte ", " off ", " non ", " false ", " 0 ", " inactif "].contains(where: { t.contains($0) }) { on = false }
        var pos: Int?
        if t.contains(" ouvert") { pos = 100 }
        if t.contains(" ferme") { pos = 0 }
        if let r = text.range(of: "(\\d{1,3})\\s?%", options: .regularExpression) {
            pos = Int(text[r].filter { $0.isNumber }).map { min(100, $0) }
        }
        var measure: Double?
        if let r = text.range(of: "-?\\d+([.,]\\d+)?", options: .regularExpression) {
            measure = Double(text[r].replacingOccurrences(of: ",", with: "."))
        }
        return (on, pos, measure)
    }
}

final class AppleHomeProvider: SmartHomeProvider {
    var bridge: BridgeConfig
    private var groups: [ShortcutsHomeBridge.Group] = []
    private var states: [String: (text: String, at: Date)] = [:]
    private var stateErrors: [String: String] = [:]

    init(_ b: BridgeConfig) { bridge = b }

    func refresh(_ done: @escaping (Result<[HomeDevice], HubError>) -> Void) {
        ShortcutsHomeBridge.list { [weak self] r in
            guard let me = self else { return }
            switch r {
            case .failure(let e): done(.failure(e))
            case .success(let names):
                me.groups = ShortcutsHomeBridge.parse(names)
                // Les raccourcis « État », relus au plus une fois par minute.
                let due = me.groups.compactMap { $0.state }.filter { me.states[$0].map { Date().timeIntervalSince($0.at) > 60 } ?? true }
                me.readStates(due) { done(.success(me.devices())) }
            }
        }
    }

    private func readStates(_ names: [String], _ done: @escaping () -> Void) {
        guard let n = names.first else { return done() }
        ShortcutsHomeBridge.run(n) { [weak self] r in
            guard let me = self else { return }
            switch r {
            case .success(let t): me.states[n] = (t, Date()); me.stateErrors[n] = nil
            case .failure(let e): me.stateErrors[n] = e.message
            }
            me.readStates(Array(names.dropFirst()), done)
        }
    }

    func devices() -> [HomeDevice] {
        groups.map { g -> HomeDevice in
            let id = "\(bridge.id):" + BudToolManager.normalize(g.label).replacingOccurrences(of: " ", with: "-")
            var d = HomeDevice(id: id, bridgeID: bridge.id, name: g.label, room: "Apple Maison", kind: .other)
            d.native = ["proto": "apple"]
            if let s = g.scene { d.native["card"] = "scene"; d.native["run"] = s; return d }
            let st = g.state.flatMap { states[$0]?.text }
            let parsed = st.map(ShortcutsHomeBridge.read)
            if let s = g.state {
                d.native["state"] = s
                if let t = st { d.native["text"] = t }
                if let e = stateErrors[s] { d.native["error"] = e; d.stale = true }
            }
            if g.open != nil || g.close != nil {
                d.kind = .shutter
                d.native["card"] = "shutter"
                d.position = parsed?.position
            } else if g.on != nil || g.off != nil {
                d.kind = .plug
                d.native["card"] = "switch"
                d.isOn = parsed?.on
            } else {
                d.kind = .sensor
                d.native["card"] = "sensor"
                d.measured = parsed?.measure
            }
            for (k, v) in [("on", g.on), ("off", g.off), ("open", g.open), ("close", g.close), ("stop", g.stop)] {
                if let v = v { d.native[k] = v }
            }
            return d
        }
    }

    func perform(_ cmd: HomeCommand, on d: HomeDevice, _ done: @escaping (Result<String, HubError>) -> Void) {
        var name: String?
        switch cmd {
        case .power(let on): name = d.native["run"] ?? d.native[on ? "on" : "off"]
        case .open: name = d.native["open"]
        case .close: name = d.native["close"]
        case .stop: name = d.native["stop"]
        case .setPosition(let p):
            name = p >= 100 ? d.native["open"] : (p <= 0 ? d.native["close"] : nil)
            if name == nil { return done(.failure(HubError(message: "position précise impossible via Raccourcis : Ouvrir ou Fermer"))) }
        default: break
        }
        guard let n = name else {
            return done(.failure(HubError(message: "aucun raccourci pour cette action dans « \(ShortcutsHomeBridge.folder) »")))
        }
        ShortcutsHomeBridge.run(n) { [weak self] r in
            switch r {
            case .failure(let e): done(.failure(e))
            case .success(let out):
                if let s = d.native["state"] { self?.states[s] = nil }   // relu au prochain relevé
                done(.success(out.isEmpty ? "raccourci exécuté" : "raccourci exécuté — \(out.prefix(60))"))
            }
        }
    }
}
