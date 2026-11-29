import Cocoa
import SceneKit
import UniformTypeIdentifiers

// ═══════════════════════════════════════════════════════════
//  La maison en volume
//
//  Deux vues de plus pour l'onglet Maison, à côté de la grille
//  « Natif » :
//
//    • Homekits   le plan vu de dessus, comme le « Plan 2D » de
//                 l'application Ma maison ;
//    • 3D         la même maison en volume, SceneKit, murs de
//                 verre sombre, orbite et zoom.
//
//  La géométrie vient de votre plan « Ma maison », importé une
//  fois depuis son export JSON. BUD n'en garde que les pièces,
//  les niveaux et les ouvertures : les appareils et les états de
//  cet export sont simulés, ils sont ignorés. Sans plan, BUD
//  range les pièces des ponts sur une grille, et le dit.
//
//  Tout ce qui bouge vient de SmartHomeHub, et de lui seul : un
//  volet descend jusqu'à sa vraie position, un halo s'allume si
//  la prise est vraiment allumée, le sol chauffe quand Netatmo
//  dit qu'il chauffe. Un pont en échec ou un appareil non
//  connecté se lit sur la pastille, sans valeur inventée.
// ═══════════════════════════════════════════════════════════

// ─────────────────────────────────────────────────────────
//  Le plan
// ─────────────────────────────────────────────────────────

struct PlanRoom: Codable {
    var id: String
    var name: String
    var rect: [Double]          // x1, z1, x2, z2 en mètres (x est, z sud)
    var level: Int = 0
    var outdoor: Bool = false

    var x1: Double { min(rect[0], rect[2]) }
    var z1: Double { min(rect[1], rect[3]) }
    var x2: Double { max(rect[0], rect[2]) }
    var z2: Double { max(rect[1], rect[3]) }
    var cx: Double { (x1 + x2) / 2 }
    var cz: Double { (z1 + z2) / 2 }
}

struct PlanOpening: Codable {
    var kind: String            // window, glass, door, frontdoor, garage
    var x: Double
    var z: Double
    var w: Double
    var h: Double
    var sill: Double = 0
    var level: Int = 0
    var shutter: Bool = false
}

struct HousePlan: Codable {
    var name: String
    var rooms: [PlanRoom]
    var openings: [PlanOpening]
    var wallHeight: Double = 2.5
    var levels: Int = 1
    /// Vrai : la géométrie vient de « Ma maison ». Faux : grille automatique.
    var imported: Bool

    static var file: URL { budSupportDir.appendingPathComponent("house-plan.json") }

    static func load() -> HousePlan? {
        guard let d = try? Data(contentsOf: file) else { return nil }
        return try? JSONDecoder().decode(HousePlan.self, from: d)
    }
    func save() {
        if let d = try? JSONEncoder().encode(self) { try? d.write(to: HousePlan.file, options: .atomic) }
    }

    /// Lit un export de l'application Ma maison. Seule la géométrie est
    /// reprise ; tout le reste de l'export est ignoré.
    static func importMaMaison(_ url: URL) -> Result<HousePlan, HubError> {
        guard let d = try? Data(contentsOf: url),
              let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else {
            return .failure(HubError(message: "fichier illisible"))
        }
        // L'export peut envelopper l'état : on cherche les pièces là où elles sont.
        let root = (o["rooms"] != nil ? o : (o["state"] as? [String: Any]) ?? (o["data"] as? [String: Any]) ?? o)
        guard let rs = root["rooms"] as? [[String: Any]], !rs.isEmpty else {
            return .failure(HubError(message: "aucune pièce dans ce fichier : est-ce un export Ma maison ?"))
        }
        func num(_ a: Any?) -> Double? { (a as? NSNumber)?.doubleValue }
        let rooms: [PlanRoom] = rs.compactMap { r in
            guard let rect = (r["rect"] as? [Any])?.compactMap({ num($0) }), rect.count == 4 else { return nil }
            return PlanRoom(id: r["id"] as? String ?? UUID().uuidString, name: r["name"] as? String ?? "Pièce",
                            rect: rect, level: (r["level"] as? NSNumber)?.intValue ?? 0,
                            outdoor: (r["outdoor"] as? Bool) ?? false)
        }
        guard !rooms.isEmpty else { return .failure(HubError(message: "pièces sans dimensions")) }
        let layout = root["layout"] as? [String: Any] ?? [:]
        let ops: [PlanOpening] = (layout["openings"] as? [[String: Any]] ?? []).compactMap { o in
            guard let x = num(o["x"]), let z = num(o["z"]), let w = num(o["w"]) else { return nil }
            return PlanOpening(kind: o["kind"] as? String ?? "window", x: x, z: z, w: w, h: num(o["h"]) ?? 1.2,
                               sill: num(o["sill"]) ?? 0, level: (o["level"] as? NSNumber)?.intValue ?? 0,
                               shutter: o["shutter"] != nil)
        }
        let name = ((root["house"] as? [String: Any])?["name"] as? String) ?? "Ma maison"
        let levels = max(1, (layout["levels"] as? NSNumber)?.intValue ?? (rooms.map { $0.level }.max() ?? 0) + 1)
        return .success(HousePlan(name: name, rooms: rooms, openings: ops,
                                  wallHeight: num(layout["wallHeight"]) ?? 2.5, levels: levels, imported: true))
    }

    /// Sans plan importé : les pièces que rendent les ponts, rangées sur une
    /// grille de trois de front. C'est une disposition, pas une géométrie.
    static func automatic(rooms: [String]) -> HousePlan {
        let names = rooms.isEmpty ? [] : rooms
        let side = 4.2
        let list = names.enumerated().map { i, n -> PlanRoom in
            let c = Double(i % 3), r = Double(i / 3)
            return PlanRoom(id: "auto-\(i)", name: n, rect: [c * side, r * side, (c + 1) * side, (r + 1) * side])
        }
        return HousePlan(name: "Plan automatique", rooms: list, openings: [], wallHeight: 2.4, levels: 1, imported: false)
    }
}

/// Retire accents, casse et ponctuation pour rapprocher « Chambre parentale »
/// et « chambre-parentale ».
private func key(_ s: String) -> String { BudToolManager.normalize(s) }

/// Les appareils de chaque pièce du plan : même nom de pièce d'abord, puis
/// un nom contenu dans l'autre (« Chambre » ↔ « Chambre parentale »).
func devicesByRoom(_ plan: HousePlan, _ devices: [HomeDevice]) -> (byRoom: [String: [HomeDevice]], unplaced: [HomeDevice]) {
    var out: [String: [HomeDevice]] = [:]
    var rest: [HomeDevice] = []
    for d in devices {
        let k = key(d.room)
        if let r = plan.rooms.first(where: { key($0.name) == k })
            ?? plan.rooms.filter({ !k.isEmpty && (key($0.name).contains(k) || k.contains(key($0.name))) })
                .max(by: { key($0.name).count < key($1.name).count }) {
            out[r.id, default: []].append(d)
        } else {
            rest.append(d)
        }
    }
    return (out, rest)
}

// ─────────────────────────────────────────────────────────
//  Ce que dit une pastille
// ─────────────────────────────────────────────────────────

enum PillTone { case ok, light, warm, warn, fail, off }

struct RoomSummary {
    var text: String
    var tone: PillTone
    var tip: String

    /// Seulement des valeurs remontées par les ponts. Un pont en échec
    /// affiche « ✕ Échec » et non sa dernière valeur ; un appareil
    /// injoignable, « Non connecté ».
    static func of(_ devs: [HomeDevice], hub: SmartHomeHub) -> RoomSummary {
        guard !devs.isEmpty else { return RoomSummary(text: "Aucun appareil", tone: .off, tip: "Aucun appareil des ponts dans cette pièce.") }
        let live = devs.filter { !$0.stale }
        if live.isEmpty {
            let why = Set(devs.compactMap { hub.errors[$0.bridgeID] }).joined(separator: " · ")
            return RoomSummary(text: "✕ Échec", tone: .fail, tip: why.isEmpty ? "Le pont ne répond pas." : why)
        }
        var parts: [String] = []
        var tone: PillTone = .ok
        if let t = live.first(where: { $0.kind == .thermostat }) {
            var s = t.measured.map { String(format: "%.1f°", $0) } ?? "—"
            if let sp = t.setpoint { s += " → " + String(format: "%.1f°", sp) }
            parts.append(s)
            if t.heating == true { tone = .warm }
        } else if let m = live.first(where: { $0.kind == .sensor && $0.measured != nil }) {
            parts.append(String(format: "%.1f°", m.measured!) + (m.humidity.map { " · \(Int($0.rounded())) %" } ?? ""))
        }
        let sh = live.filter { $0.kind == .shutter && $0.position != nil }
        if !sh.isEmpty {
            let avg = sh.map { $0.position! }.reduce(0, +) / sh.count
            parts.append(sh.count == 1 ? (avg == 0 ? "Volet fermé" : "Volet \(avg) %") : "\(sh.count) volets · \(avg) %")
        }
        let open = live.filter { $0.kind == .contact && $0.isOpen == true }
        if !open.isEmpty { parts.append(open.count == 1 ? "Ouvert" : "\(open.count) ouverts"); tone = .warn }
        let on = live.filter { $0.kind == .plug && $0.isOn == true }
        if !on.isEmpty { parts.append(on.count == 1 ? "Prise allumée" : "\(on.count) prises"); if tone == .ok { tone = .light } }
        if live.contains(where: { $0.kind == .camera }) { parts.append("Caméra") }
        let off = devs.filter { !$0.reachable || $0.stale }
        if !off.isEmpty {
            parts.append(off.count == devs.count ? "Non connecté" : "\(off.count) non connecté\(off.count > 1 ? "s" : "")")
            tone = .warn
        }
        if parts.isEmpty { parts.append("\(devs.count) appareil\(devs.count > 1 ? "s" : "")") }
        let lines: [String] = devs.map { d -> String in
            if d.stale { return d.name + " — échec" }
            return d.reachable ? d.name : d.name + " — non connecté"
        }
        let text: String = parts.prefix(2).joined(separator: " · ")
        return RoomSummary(text: text, tone: tone, tip: lines.joined(separator: "\n"))
    }
}

/// La pastille d'une pièce, à la manière de Ma maison : verre sombre, icône
/// ronde, nom en gras, résumé dessous, point d'état à droite.
final class HousePillView: NSView {
    let roomID: String
    var name: String { didSet { needsDisplay = true } }
    var summary = RoomSummary(text: "", tone: .off, tip: "") { didSet { needsDisplay = true; toolTip = summary.tip } }
    var selected = false { didSet { needsDisplay = true } }
    var onClick: ((String) -> Void)?

    init(roomID: String, name: String) {
        self.roomID = roomID
        self.name = name
        super.init(frame: .zero)
        wantsLayer = true
        setAccessibilityRole(.button)
    }
    required init?(coder: NSCoder) { fatalError() }

    func fit() {
        let w = max(textWidth(name, size: 11.5, weight: .bold), textWidth(summary.text, size: 10.5, weight: .medium)) + 52
        setFrameSize(NSSize(width: min(220, w), height: 36))
        setAccessibilityLabel("\(name) : \(summary.text)")
    }

    override func mouseUp(with e: NSEvent) { onClick?(roomID) }

    static func color(_ t: PillTone) -> NSColor {
        switch t {
        case .ok:    return NSColor(srgbRed: 0.30, green: 0.85, blue: 0.50, alpha: 1)
        case .light: return NSColor(srgbRed: 1.00, green: 0.82, blue: 0.30, alpha: 1)
        case .warm:  return NSColor(srgbRed: 1.00, green: 0.55, blue: 0.25, alpha: 1)
        case .warn:  return NSColor(srgbRed: 1.00, green: 0.62, blue: 0.20, alpha: 1)
        case .fail:  return NSColor(srgbRed: 1.00, green: 0.36, blue: 0.36, alpha: 1)
        case .off:   return NSColor(srgbRed: 0.35, green: 0.38, blue: 0.43, alpha: 1)
        }
    }

    override func draw(_ dirty: NSRect) {
        let r = bounds.insetBy(dx: 0.5, dy: 0.5)
        let p = NSBezierPath(roundedRect: r, xRadius: 14, yRadius: 14)
        NSColor(srgbRed: 13 / 255, green: 21 / 255, blue: 38 / 255, alpha: 0.80).setFill()
        p.fill()
        (selected ? NSColor(srgbRed: 0.30, green: 0.70, blue: 1, alpha: 0.9) : NSColor(white: 1, alpha: 0.13)).setStroke()
        p.lineWidth = selected ? 1.4 : 0.8
        p.stroke()
        let c = NSPoint(x: r.minX + 17, y: r.midY)
        NSColor(white: 1, alpha: 0.10).setFill()
        NSBezierPath(ovalIn: NSRect(x: c.x - 12, y: c.y - 12, width: 24, height: 24)).fill()
        drawSymbol(HousePillView.icon(for: name), center: c, size: 10, weight: .semibold, color: .white)
        drawString(name, in: NSRect(x: r.minX + 34, y: r.midY, width: r.width - 50, height: 15),
                   size: 11.5, weight: .bold, color: .white)
        drawString(summary.text, in: NSRect(x: r.minX + 34, y: r.midY - 14, width: r.width - 50, height: 14),
                   size: 10.5, weight: .medium,
                   color: summary.tone == .fail ? HousePillView.color(.fail) : NSColor(white: 0.88, alpha: 0.62))
        let dc = HousePillView.color(summary.tone)
        let dot = NSRect(x: r.maxX - 13, y: r.midY - 3.5, width: 7, height: 7)
        if summary.tone != .off {
            dc.withAlphaComponent(0.35).setFill()
            NSBezierPath(ovalIn: dot.insetBy(dx: -3, dy: -3)).fill()
        }
        dc.setFill()
        NSBezierPath(ovalIn: dot).fill()
    }

    static func icon(for name: String) -> String {
        let n = key(name)
        if n.contains("salon") || n.contains("sejour") { return "sofa.fill" }
        if n.contains("chambre") { return "bed.double.fill" }
        if n.contains("cuisine") { return "fork.knife" }
        if n.contains("bain") || n.contains("douche") || n.contains("sdb") { return "drop.fill" }
        if n.contains("garage") { return "car.fill" }
        if n.contains("bureau") { return "desktopcomputer" }
        if n.contains("jardin") || n.contains("terrasse") || n.contains("balcon") { return "leaf.fill" }
        if n.contains("entree") || n.contains("couloir") { return "door.left.hand.closed" }
        return "square.split.bottomrightquarter.fill"
    }
}

// ─────────────────────────────────────────────────────────
//  La scène 3D
// ─────────────────────────────────────────────────────────

final class HouseSceneView: SCNView, SCNSceneRendererDelegate {
    private(set) var plan: HousePlan?
    var onRoom: ((String) -> Void)?
    /// Prévenu, sur le fil principal, quand la caméra a bougé : les
    /// pastilles se replacent.
    var onCamera: (() -> Void)?

    private let world = SCNNode()
    private var floors: [String: SCNNode] = [:]
    private var shutters: [String: (node: SCNNode, height: CGFloat)] = [:]   // id appareil → panneau
    private var halos: [String: SCNNode] = [:]
    private var rings: [String: SCNNode] = [:]
    private var center = SCNVector3Zero
    private var lastCam: SCNMatrix4?
    private var level = 0

    override init(frame: NSRect, options: [String: Any]? = nil) {
        super.init(frame: frame, options: options)
        backgroundColor = NSColor(srgbRed: 0.03, green: 0.05, blue: 0.09, alpha: 1)
        antialiasingMode = .multisampling4X
        allowsCameraControl = true
        defaultCameraController.interactionMode = .orbitTurntable
        defaultCameraController.inertiaEnabled = true
        defaultCameraController.maximumVerticalAngle = 80
        defaultCameraController.minimumVerticalAngle = 12
        preferredFramesPerSecond = 60
        // On ne redessine qu'au mouvement : immobile, la scène ne coûte rien.
        rendersContinuously = false
        delegate = self
        let s = SCNScene()
        s.rootNode.addChildNode(world)
        scene = s
    }
    required init?(coder: NSCoder) { fatalError() }

    // ── Construction ──

    private func material(_ c: NSColor, alpha: CGFloat = 1, emission: NSColor? = nil) -> SCNMaterial {
        let m = SCNMaterial()
        m.lightingModel = .blinn
        m.diffuse.contents = c
        m.specular.contents = NSColor(white: 0.25, alpha: 1)
        m.shininess = 0.3
        m.transparency = alpha
        if alpha < 1 { m.blendMode = .alpha; m.writesToDepthBuffer = false }
        if let e = emission { m.emission.contents = e }
        return m
    }

    /// Construit la maison d'un niveau. Appelée quand le plan change, jamais
    /// à chaque relevé : les relevés ne font que bouger ce qui existe.
    func build(_ plan: HousePlan, level: Int, devices: [String: [HomeDevice]]) {
        self.plan = plan
        self.level = level
        world.childNodes.forEach { $0.removeFromParentNode() }
        floors = [:]; shutters = [:]; halos = [:]; rings = [:]
        let rooms = plan.rooms.filter { $0.level == level }
        guard !rooms.isEmpty else { return }

        let minX = rooms.map { $0.x1 }.min()!, maxX = rooms.map { $0.x2 }.max()!
        let minZ = rooms.map { $0.z1 }.min()!, maxZ = rooms.map { $0.z2 }.max()!
        center = SCNVector3((minX + maxX) / 2, 0, (minZ + maxZ) / 2)
        world.position = SCNVector3(-center.x, CGFloat(0), -center.z)
        let H = CGFloat(plan.wallHeight)

        // Le socle : une dalle sombre, à peine plus grande que la maison.
        let base = SCNBox(width: CGFloat(maxX - minX) + 2.4, height: 0.08, length: CGFloat(maxZ - minZ) + 2.4, chamferRadius: 0.4)
        base.materials = [material(NSColor(srgbRed: 0.07, green: 0.09, blue: 0.14, alpha: 1))]
        let baseNode = SCNNode(geometry: base)
        baseNode.position = SCNVector3((minX + maxX) / 2, -0.09, (minZ + maxZ) / 2)
        world.addChildNode(baseNode)

        let wallMat = material(NSColor(srgbRed: 0.62, green: 0.72, blue: 0.88, alpha: 1), alpha: 0.20)
        let edgeMat = material(.black, emission: NSColor(srgbRed: 0.45, green: 0.65, blue: 0.95, alpha: 0.55))
        for r in rooms {
            let w = CGFloat(r.x2 - r.x1), d = CGFloat(r.z2 - r.z1)
            // Le sol de la pièce : c'est lui qu'on touche pour la choisir.
            let fl = SCNBox(width: w - 0.08, height: 0.05, length: d - 0.08, chamferRadius: 0.03)
            fl.materials = [material(r.outdoor ? NSColor(srgbRed: 0.10, green: 0.17, blue: 0.13, alpha: 1)
                                               : NSColor(srgbRed: 0.15, green: 0.18, blue: 0.25, alpha: 1))]
            let fn = SCNNode(geometry: fl)
            fn.name = "room:\(r.id)"
            fn.position = SCNVector3(r.cx, 0, r.cz)
            world.addChildNode(fn)
            floors[r.id] = fn
            guard !r.outdoor else { continue }

            // Les murs : quatre plaques de verre fumé, rentrées de 4 cm dans la
            // pièce. Deux pièces voisines ont donc deux plaques parallèles —
            // une épaisseur de mur, et aucun scintillement de faces confondues.
            let inset = 0.04, t: CGFloat = 0.05
            let sides: [(Double, Double, CGFloat, CGFloat)] = [
                (r.cx, r.z1 + inset, w - 0.08, t), (r.cx, r.z2 - inset, w - 0.08, t),
                (r.x1 + inset, r.cz, t, d - 0.08), (r.x2 - inset, r.cz, t, d - 0.08)
            ]
            for (x, z, sw, sd) in sides {
                let wall = SCNBox(width: sw, height: H, length: sd, chamferRadius: 0)
                wall.materials = [wallMat]
                let wn = SCNNode(geometry: wall)
                wn.position = SCNVector3(x, Double(H / 2), z)
                wn.renderingOrder = 10
                world.addChildNode(wn)
                // Le liseré du haut : c'est lui qui dessine la maison.
                let edge = SCNBox(width: max(sw, 0.02), height: 0.02, length: max(sd, 0.02), chamferRadius: 0)
                edge.materials = [edgeMat]
                let en = SCNNode(geometry: edge)
                en.position = SCNVector3(x, Double(H), z)
                world.addChildNode(en)
            }
        }

        // Les fenêtres et leurs volets.
        let glass = material(NSColor(srgbRed: 0.55, green: 0.75, blue: 1, alpha: 1), alpha: 0.30,
                             emission: NSColor(srgbRed: 0.10, green: 0.20, blue: 0.35, alpha: 1))
        let slats = material(NSColor(srgbRed: 0.78, green: 0.80, blue: 0.84, alpha: 1))
        var free = plan.openings.filter { $0.level == level && ["window", "glass"].contains($0.kind) }
        for r in rooms where !r.outdoor {
            let devs = (devices[r.id] ?? []).filter { $0.kind == .shutter }.sorted { $0.name < $1.name }
            guard !devs.isEmpty else { continue }
            // Les fenêtres de la pièce, celles marquées « volet » d'abord.
            var mine = free.filter { onEdge($0, of: r) }.sorted { $0.shutter && !$1.shutter }
            for (i, d) in devs.enumerated() {
                var o: PlanOpening
                if !mine.isEmpty {
                    o = mine.removeFirst()
                    free.removeAll { $0.x == o.x && $0.z == o.z }
                } else {
                    // Une fenêtre placée sur la façade sud, à intervalles
                    // réguliers : la position du volet est réelle, son
                    // emplacement est une disposition.
                    let n = Double(devs.count)
                    o = PlanOpening(kind: "window", x: r.x1 + (r.x2 - r.x1) * (Double(i) + 1) / (n + 1), z: r.z2,
                                    w: min(1.4, (r.x2 - r.x1) / (n + 1)), h: 1.3, sill: 0.9, shutter: true)
                }
                placeShutter(o, room: r, device: d, glass: glass, slats: slats)
            }
        }

        // Les halos des prises et les anneaux des contacts.
        for r in rooms {
            for d in devices[r.id] ?? [] {
                if d.kind == .plug { addHalo(d, room: r) }
                if d.kind == .contact { addRing(d, room: r) }
            }
        }

        // La lumière : un ciel bleuté doux et une lumière principale chaude,
        // sans ombres portées — légères à calculer, et plus lisibles.
        let amb = SCNNode()
        amb.light = SCNLight()
        amb.light!.type = .ambient
        amb.light!.intensity = 420
        amb.light!.color = NSColor(srgbRed: 0.55, green: 0.65, blue: 0.85, alpha: 1)
        world.addChildNode(amb)
        let sun = SCNNode()
        sun.light = SCNLight()
        sun.light!.type = .directional
        sun.light!.intensity = 650
        sun.light!.color = NSColor(srgbRed: 1, green: 0.95, blue: 0.88, alpha: 1)
        sun.eulerAngles = SCNVector3(CGFloat(-0.95), CGFloat(0.6), CGFloat(0))
        world.addChildNode(sun)

        // La caméra : trois quarts, assez loin pour toute la maison.
        let span = max(maxX - minX, maxZ - minZ)
        let cam = SCNNode()
        cam.camera = SCNCamera()
        cam.camera!.fieldOfView = 38
        cam.camera!.zFar = 400
        cam.position = SCNVector3(span * 0.55, span * 0.95 + 4, span * 0.95 + 4)
        cam.look(at: SCNVector3Zero)
        scene?.rootNode.childNodes.filter { $0.camera != nil }.forEach { $0.removeFromParentNode() }
        scene?.rootNode.addChildNode(cam)
        pointOfView = cam
        defaultCameraController.target = SCNVector3Zero
        update(devices: devices)
    }

    private func onEdge(_ o: PlanOpening, of r: PlanRoom) -> Bool {
        let e = 0.05
        let horiz = (abs(o.z - r.z1) < e || abs(o.z - r.z2) < e) && o.x >= r.x1 - e && o.x <= r.x2 + e
        let vert = (abs(o.x - r.x1) < e || abs(o.x - r.x2) < e) && o.z >= r.z1 - e && o.z <= r.z2 + e
        return horiz || vert
    }

    private func placeShutter(_ o: PlanOpening, room r: PlanRoom, device d: HomeDevice, glass: SCNMaterial, slats: SCNMaterial) {
        let vertical = abs(o.x - r.x1) < 0.05 || abs(o.x - r.x2) < 0.05
        // Vers l'extérieur de la pièce : le volet se pose devant la vitre.
        let out = 0.09
        var x = o.x, z = o.z
        if vertical { x += o.x < r.cx ? -out : out } else { z += o.z < r.cz ? -out : out }
        let w = CGFloat(o.w), h = CGFloat(o.h)

        let pane = SCNBox(width: w, height: h, length: 0.02, chamferRadius: 0)
        pane.materials = [glass]
        let pn = SCNNode(geometry: pane)
        pn.position = SCNVector3(o.x, o.sill + o.h / 2, o.z)
        if vertical { pn.eulerAngles.y = .pi / 2 }
        world.addChildNode(pn)

        // Le tablier : ancré en haut, il s'allonge vers le bas en se fermant.
        let box = SCNBox(width: w + 0.06, height: h, length: 0.04, chamferRadius: 0.01)
        box.materials = [slats]
        let sn = SCNNode(geometry: box)
        sn.pivot = SCNMatrix4MakeTranslation(0, h / 2, 0)
        sn.position = SCNVector3(x, o.sill + o.h, z)
        if vertical { sn.eulerAngles.y = .pi / 2 }
        sn.name = "dev:\(d.id)"
        world.addChildNode(sn)
        shutters[d.id] = (sn, h)
    }

    private func addHalo(_ d: HomeDevice, room r: PlanRoom) {
        let n = SCNNode()
        n.position = SCNVector3(r.cx + Double(halos.count % 3) * 0.4 - 0.4, 1.1, r.cz)
        let bulb = SCNSphere(radius: 0.09)
        bulb.materials = [material(NSColor(white: 0.3, alpha: 1))]
        n.geometry = bulb
        let l = SCNLight()
        l.type = .omni
        l.color = NSColor(srgbRed: 1, green: 0.78, blue: 0.45, alpha: 1)
        l.attenuationStartDistance = 0.2
        l.attenuationEndDistance = 3.2
        l.intensity = 0
        n.light = l
        world.addChildNode(n)
        halos[d.id] = n
    }

    private func addRing(_ d: HomeDevice, room r: PlanRoom) {
        let t = SCNTorus(ringRadius: 0.35, pipeRadius: 0.025)
        t.materials = [material(.black, emission: HousePillView.color(.warn))]
        let n = SCNNode(geometry: t)
        n.position = SCNVector3(r.cx + 0.6, 0.06, r.cz + 0.6)
        n.opacity = 0
        world.addChildNode(n)
        rings[d.id] = n
    }

    // ── Mise à jour ──

    /// L'état réel des appareils, appliqué en douceur.
    func update(devices: [String: [HomeDevice]]) {
        guard let plan = plan else { return }
        let all = devices.values.flatMap { $0 }
        SCNTransaction.begin()
        SCNTransaction.animationDuration = 0.9
        SCNTransaction.animationTimingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        for d in all {
            if let s = shutters[d.id] {
                // Position inconnue ou pont en échec : tablier relevé et grisé,
                // plutôt qu'une position inventée.
                let known = d.position != nil && !d.stale && d.reachable
                let closed = known ? CGFloat(100 - d.position!) / 100 : 0.0
                s.node.scale = SCNVector3(1, max(0.03, closed), 1)
                s.node.opacity = known ? 1 : 0.35
            }
            if let h = halos[d.id] {
                let on = d.isOn == true && !d.stale && d.reachable
                h.light?.intensity = on ? 900 : 0
                h.geometry?.firstMaterial?.emission.contents = on ? NSColor(srgbRed: 1, green: 0.82, blue: 0.5, alpha: 1) : NSColor.black
            }
            if let r = rings[d.id] {
                r.opacity = (d.isOpen == true && !d.stale) ? 1 : 0
            }
        }
        // Le sol chauffe quand Netatmo dit qu'il chauffe ; il rougit quand le
        // pont de la pièce est en échec.
        for r in plan.rooms where r.level == level {
            guard let f = floors[r.id] else { continue }
            let devs = devices[r.id] ?? []
            let heating = devs.contains { $0.kind == .thermostat && $0.heating == true && !$0.stale }
            let failed = !devs.isEmpty && devs.allSatisfy { $0.stale }
            f.geometry?.firstMaterial?.emission.contents =
                failed ? NSColor(srgbRed: 0.30, green: 0.05, blue: 0.06, alpha: 1)
                : (heating ? NSColor(srgbRed: 0.35, green: 0.14, blue: 0.04, alpha: 1) : NSColor.black)
        }
        SCNTransaction.commit()
    }

    /// Le point d'écran au-dessus du centre d'une pièce, ou nil si derrière
    /// la caméra.
    func anchor(of r: PlanRoom) -> NSPoint? {
        guard let plan = plan else { return nil }
        let p = projectPoint(SCNVector3(r.cx - Double(center.x), plan.wallHeight + 0.5, r.cz - Double(center.z)))
        guard p.z > 0, p.z < 1 else { return nil }
        return NSPoint(x: CGFloat(p.x), y: CGFloat(p.y))
    }

    func renderer(_ r: SCNSceneRenderer, updateAtTime t: TimeInterval) {
        guard let m = pointOfView?.worldTransform else { return }
        if let l = lastCam, SCNMatrix4EqualToMatrix4(l, m) { return }
        lastCam = m
        DispatchQueue.main.async { [weak self] in self?.onCamera?() }
    }

    private var downAt: NSPoint?
    override func mouseDown(with e: NSEvent) {
        downAt = e.locationInWindow
        super.mouseDown(with: e)
    }
    override func mouseUp(with e: NSEvent) {
        super.mouseUp(with: e)
        // Un clic sans glisser : on choisit la pièce touchée. Un glisser
        // fait tourner la maison, il ne choisit rien.
        guard e.clickCount == 1, let d = downAt,
              hypot(d.x - e.locationInWindow.x, d.y - e.locationInWindow.y) < 4 else { return }
        let p = convert(e.locationInWindow, from: nil)
        for h in hitTest(p, options: [.searchMode: SCNHitTestSearchMode.all.rawValue]) {
            var n: SCNNode? = h.node
            while let x = n {
                if let name = x.name, name.hasPrefix("room:") { onRoom?(String(name.dropFirst(5))); return }
                n = x.parent
            }
        }
    }
}

// ─────────────────────────────────────────────────────────
//  Le plan vu de dessus (« Homekits »)
// ─────────────────────────────────────────────────────────

final class HousePlan2DView: NSView {
    var plan: HousePlan? { didSet { needsDisplay = true } }
    var level = 0 { didSet { needsDisplay = true } }
    var devices: [String: [HomeDevice]] = [:] { didSet { needsDisplay = true } }
    var selected: String? { didSet { needsDisplay = true } }
    var onRoom: ((String) -> Void)?
    private var scale: CGFloat = 1, origin = NSPoint.zero

    /// Plan → vue : on garde les proportions, nord en haut.
    func point(_ x: Double, _ z: Double) -> NSPoint {
        NSPoint(x: origin.x + CGFloat(x) * scale, y: origin.y - CGFloat(z) * scale)
    }

    private func layoutScale() {
        guard let p = plan else { return }
        let rooms = p.rooms.filter { $0.level == level }
        guard !rooms.isEmpty else { return }
        let minX = rooms.map { $0.x1 }.min()!, maxX = rooms.map { $0.x2 }.max()!
        let minZ = rooms.map { $0.z1 }.min()!, maxZ = rooms.map { $0.z2 }.max()!
        let pad: CGFloat = 40
        scale = min((bounds.width - pad * 2) / CGFloat(maxX - minX), (bounds.height - pad * 2) / CGFloat(maxZ - minZ))
        let w = CGFloat(maxX - minX) * scale, h = CGFloat(maxZ - minZ) * scale
        origin = NSPoint(x: (bounds.width - w) / 2 - CGFloat(minX) * scale,
                         y: bounds.height - (bounds.height - h) / 2 + CGFloat(minZ) * scale)
    }

    func anchor(of r: PlanRoom) -> NSPoint {
        layoutScale()
        return point(r.cx, r.cz)
    }

    override func draw(_ dirty: NSRect) {
        NSColor(srgbRed: 0.03, green: 0.05, blue: 0.09, alpha: 1).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 18, yRadius: 18).fill()
        guard let p = plan else { return }
        layoutScale()
        for r in p.rooms.filter({ $0.level == level }) {
            let a = point(r.x1, r.z1), b = point(r.x2, r.z2)
            let rect = NSRect(x: a.x, y: b.y, width: b.x - a.x, height: a.y - b.y).insetBy(dx: 2, dy: 2)
            let path = NSBezierPath(roundedRect: rect, xRadius: 6, yRadius: 6)
            let devs = devices[r.id] ?? []
            let heating = devs.contains { $0.kind == .thermostat && $0.heating == true && !$0.stale }
            let failed = !devs.isEmpty && devs.allSatisfy { $0.stale }
            let fill: NSColor
            if r.outdoor { fill = NSColor(srgbRed: 0.10, green: 0.17, blue: 0.13, alpha: 1) }
            else if failed { fill = NSColor(srgbRed: 0.28, green: 0.09, blue: 0.10, alpha: 1) }
            else if heating { fill = NSColor(srgbRed: 0.30, green: 0.17, blue: 0.10, alpha: 1) }
            else { fill = NSColor(srgbRed: 0.13, green: 0.17, blue: 0.25, alpha: 1) }
            fill.setFill()
            path.fill()
            (selected == r.id ? NSColor(srgbRed: 0.30, green: 0.70, blue: 1, alpha: 0.9) : NSColor(white: 1, alpha: 0.18)).setStroke()
            path.lineWidth = selected == r.id ? 2 : 1.2
            path.stroke()
            // Les volets, sur leur façade : une barre qui se remplit de la
            // part fermée — la vraie.
            let sh = devs.filter { $0.kind == .shutter }
            for (i, d) in sh.enumerated() {
                let n = CGFloat(sh.count)
                let w = min(44, rect.width / (n + 1))
                let x = rect.minX + rect.width * (CGFloat(i) + 1) / (n + 1) - w / 2
                let bar = NSRect(x: x, y: rect.minY - 3, width: w, height: 6)
                NSColor(white: 1, alpha: 0.15).setFill()
                capsule(bar).fill()
                if let pos = d.position, !d.stale {
                    NSColor(srgbRed: 0.78, green: 0.82, blue: 0.9, alpha: 1).setFill()
                    capsule(NSRect(x: bar.minX, y: bar.minY, width: max(6, w * CGFloat(100 - pos) / 100), height: 6)).fill()
                }
            }
        }
        // Les ouvertures du plan importé, en traits clairs.
        for o in p.openings where o.level == level && ["window", "glass"].contains(o.kind) {
            let c = point(o.x, o.z)
            let vertical = p.rooms.contains { abs(o.x - $0.x1) < 0.05 || abs(o.x - $0.x2) < 0.05 }
                && !p.rooms.contains { abs(o.z - $0.z1) < 0.05 || abs(o.z - $0.z2) < 0.05 }
            let half = CGFloat(o.w) * scale / 2
            NSColor(srgbRed: 0.55, green: 0.78, blue: 1, alpha: 0.8).setFill()
            (vertical ? NSRect(x: c.x - 1.5, y: c.y - half, width: 3, height: half * 2)
                      : NSRect(x: c.x - half, y: c.y - 1.5, width: half * 2, height: 3)).fill()
        }
    }

    override func mouseUp(with e: NSEvent) {
        guard let p = plan else { return }
        layoutScale()
        let at = convert(e.locationInWindow, from: nil)
        for r in p.rooms.filter({ $0.level == level }).reversed() {
            let a = point(r.x1, r.z1), b = point(r.x2, r.z2)
            if NSRect(x: a.x, y: b.y, width: b.x - a.x, height: a.y - b.y).contains(at) { onRoom?(r.id); return }
        }
    }
}

// ─────────────────────────────────────────────────────────
//  La vue d'ensemble : scène ou plan, pastilles, tiroir
// ─────────────────────────────────────────────────────────

final class HouseVolumeView: NSView {
    enum Style { case plan2D, scene3D }
    var style: Style = .scene3D { didSet { applyStyle() } }

    private var scene3D: HouseSceneView?
    private let plan2D = HousePlan2DView()
    private let pills = NSView()
    private var pillViews: [String: HousePillView] = [:]
    private let drawer = NSView()
    private let drawerScroll = NSScrollView()
    private let info = NSTextField(labelWithString: "")
    private var levelBar: SegmentedBar?
    private var plan: HousePlan
    private var level = 0
    private var selected: String?
    private var builtSignature = ""

    override init(frame: NSRect) {
        plan = HousePlan.load() ?? HousePlan.automatic(rooms: SmartHomeHub.shared.rooms)
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = 18
        layer?.masksToBounds = true

        plan2D.frame = bounds
        plan2D.autoresizingMask = [.width, .height]
        plan2D.onRoom = { [weak self] id in self?.select(id) }
        addSubview(plan2D)

        pills.frame = bounds
        pills.autoresizingMask = [.width, .height]
        addSubview(pills)

        info.frame = NSRect(x: 14, y: bounds.height - 26, width: bounds.width - 28, height: 16)
        info.font = NSFont.systemFont(ofSize: 10.5, weight: .medium)
        info.textColor = NSColor(white: 1, alpha: 0.5)
        addSubview(info)

        drawer.wantsLayer = true
        drawer.layer?.cornerRadius = 16
        drawer.layer?.backgroundColor = NSColor(srgbRed: 13 / 255, green: 21 / 255, blue: 38 / 255, alpha: 0.86).cgColor
        drawer.layer?.borderWidth = 0.8
        drawer.layer?.borderColor = NSColor(white: 1, alpha: 0.13).cgColor
        drawer.frame = NSRect(x: 10, y: 10, width: bounds.width - 20, height: 192)
        drawer.isHidden = true
        drawerScroll.frame = NSRect(x: 8, y: 8, width: drawer.frame.width - 16, height: 152)
        drawerScroll.drawsBackground = false
        drawerScroll.hasHorizontalScroller = true
        drawerScroll.autohidesScrollers = true
        drawer.addSubview(drawerScroll)
        addSubview(drawer)

        applyStyle()
    }
    required init?(coder: NSCoder) { fatalError() }

    /// La scène n'est créée qu'au premier passage en 3D : qui ne s'en sert
    /// pas ne charge pas SceneKit.
    private func ensureScene() -> HouseSceneView {
        if let s = scene3D { return s }
        let s = HouseSceneView(frame: bounds, options: nil)
        s.autoresizingMask = [.width, .height]
        s.onRoom = { [weak self] id in self?.select(id) }
        s.onCamera = { [weak self] in self?.placePills() }
        addSubview(s, positioned: .below, relativeTo: pills)
        scene3D = s
        return s
    }

    private func applyStyle() {
        plan2D.isHidden = style != .plan2D
        if style == .scene3D { _ = ensureScene() }
        scene3D?.isHidden = style != .scene3D
        builtSignature = ""
        refresh()
    }

    // ── Le plan ──

    func importPlan() {
        let p = NSOpenPanel()
        p.allowedContentTypes = [.json]
        p.message = "Choisissez l'export JSON de Ma maison (Menu ⋯ → Exporter). Seule la géométrie sera reprise."
        NSApp.activate(ignoringOtherApps: true)
        guard p.runModal() == .OK, let u = p.url else { return }
        switch HousePlan.importMaMaison(u) {
        case .success(let plan):
            plan.save()
            self.plan = plan
            level = 0
            builtSignature = ""
            SmartHomeHub.shared.onStatus?("Plan « \(plan.name) » importé : \(plan.rooms.count) pièces.")
            SmartHomeHub.shared.onMood?(.happy, 2.5)
            refresh()
        case .failure(let e):
            SmartHomeHub.shared.onStatus?("Import impossible : \(e.message)")
            SmartHomeHub.shared.onMood?(.sad, 3)
        }
    }

    func forgetPlan() {
        try? FileManager.default.removeItem(at: HousePlan.file)
        plan = HousePlan.automatic(rooms: SmartHomeHub.shared.rooms)
        builtSignature = ""
        refresh()
    }

    var hasImportedPlan: Bool { plan.imported }

    // ── Les données ──

    /// À chaque relevé du hub : la géométrie ne se reconstruit que si le plan
    /// ou les appareils placés changent ; sinon on anime l'existant.
    func refresh() {
        let hub = SmartHomeHub.shared
        if !plan.imported {
            let auto = HousePlan.automatic(rooms: hub.rooms)
            if auto.rooms.map({ $0.name }) != plan.rooms.map({ $0.name }) { plan = auto }
        }
        let (byRoom, unplaced) = devicesByRoom(plan, hub.devices)
        var parts: [String] = ["\(style)", "\(level)", plan.rooms.map { $0.id }.joined(separator: ",")]
        for k in byRoom.keys.sorted() {
            let ids: [String] = (byRoom[k] ?? []).map { $0.id }.sorted()
            parts.append(k + ":" + ids.joined(separator: ","))
        }
        let sig = parts.joined(separator: "|")
        if style == .scene3D, let s = scene3D {
            if sig != builtSignature { s.build(plan, level: level, devices: byRoom); builtSignature = sig }
            else { s.update(devices: byRoom) }
        }
        plan2D.plan = plan
        plan2D.level = level
        plan2D.devices = byRoom
        rebuildPills(byRoom)
        updateLevels()

        var line = plan.imported ? "Plan « \(plan.name) »" : "Plan automatique — importez votre plan Ma maison pour la vraie géométrie"
        if !unplaced.isEmpty {
            line += " · \(unplaced.count) appareil\(unplaced.count > 1 ? "s" : "") hors plan (pièce inconnue : clic droit sur sa tuile en mode Natif)"
        }
        if hub.bridges.isEmpty { line = "Aucun pont connecté : ajoutez-en un pour voir la maison s'animer." }
        info.stringValue = line
        if let sel = selected { fillDrawer(sel, byRoom) }
    }

    private func updateLevels() {
        levelBar?.removeFromSuperview()
        levelBar = nil
        guard plan.levels > 1 else { return }
        let items = (0..<plan.levels).map { SegmentedBar.Item(title: $0 == 0 ? "RDC" : "Étage \($0)", icon: nil) }
        let bar = SegmentedBar(frame: NSRect(x: bounds.width - 70 * CGFloat(plan.levels) - 14, y: bounds.height - 40,
                                             width: 70 * CGFloat(plan.levels), height: 28), items: items, selected: level)
        bar.onSelect = { [weak self] i in
            self?.level = i
            self?.selected = nil
            self?.drawer.isHidden = true
            self?.refresh()
        }
        addSubview(bar)
        levelBar = bar
    }

    // ── Les pastilles ──

    private func rebuildPills(_ byRoom: [String: [HomeDevice]]) {
        let hub = SmartHomeHub.shared
        let rooms = plan.rooms.filter { $0.level == level }
        let keep = Set(rooms.map { $0.id })
        for (id, v) in pillViews where !keep.contains(id) { v.removeFromSuperview(); pillViews[id] = nil }
        for r in rooms {
            // Un extérieur sans appareil n'a pas de pastille : il encombrerait.
            if r.outdoor && (byRoom[r.id] ?? []).isEmpty { pillViews[r.id]?.removeFromSuperview(); pillViews[r.id] = nil; continue }
            let v: HousePillView
            if let old = pillViews[r.id] { v = old } else {
                v = HousePillView(roomID: r.id, name: r.name)
                v.onClick = { [weak self] id in self?.select(id) }
                pills.addSubview(v)
                pillViews[r.id] = v
            }
            v.name = r.name
            v.summary = RoomSummary.of(byRoom[r.id] ?? [], hub: hub)
            v.selected = selected == r.id
            v.fit()
        }
        placePills()
    }

    /// Chaque pastille au-dessus de sa pièce ; celles qui se chevauchent
    /// sont décalées vers le haut, une par une.
    func placePills() {
        var placed: [NSRect] = []
        for r in plan.rooms.filter({ $0.level == level }) {
            guard let v = pillViews[r.id] else { continue }
            let a: NSPoint?
            if style == .scene3D { a = scene3D?.anchor(of: r) } else { a = plan2D.anchor(of: r) }
            guard let p = a, bounds.contains(p) else { v.isHidden = true; continue }
            var f = NSRect(x: p.x - v.frame.width / 2, y: p.y - v.frame.height / 2, width: v.frame.width, height: v.frame.height)
            var tries = 0
            while placed.contains(where: { $0.insetBy(dx: -3, dy: -3).intersects(f) }) && tries < 6 { f.origin.y += f.height + 4; tries += 1 }
            f.origin.x = max(6, min(bounds.width - f.width - 6, f.origin.x))
            f.origin.y = max(6, min(bounds.height - f.height - 30, f.origin.y))
            v.frame = f
            v.isHidden = false
            placed.append(f)
        }
    }

    // ── Le tiroir d'une pièce ──

    private func select(_ id: String) {
        selected = selected == id ? nil : id
        plan2D.selected = selected
        pillViews.values.forEach { $0.selected = $0.roomID == selected }
        guard let sel = selected else { drawer.isHidden = true; return }
        fillDrawer(sel, devicesByRoom(plan, SmartHomeHub.shared.devices).byRoom)
    }

    /// Les vraies tuiles de la pièce — les mêmes qu'en mode Natif, donc les
    /// mêmes commandes, la même réponse réelle, le même BUDs.
    private func fillDrawer(_ id: String, _ byRoom: [String: [HomeDevice]]) {
        guard let r = plan.rooms.first(where: { $0.id == id }) else { drawer.isHidden = true; return }
        drawer.subviews.filter { $0 !== drawerScroll }.forEach { $0.removeFromSuperview() }
        let devs = byRoom[id] ?? []
        let title = mkLabel(r.name, NSRect(x: 16, y: drawer.frame.height - 28, width: 300, height: 18), 13.5, .bold)
        title.textColor = .white
        drawer.addSubview(title)
        let close = GlassButton(frame: NSRect(x: drawer.frame.width - 40, y: drawer.frame.height - 34, width: 28, height: 26),
                                title: "", icon: "xmark", compact: true)
        close.onClick = { [weak self] _ in self?.select(id) }
        drawer.addSubview(close)

        let doc = NSView()
        if devs.isEmpty {
            doc.frame = NSRect(x: 0, y: 0, width: drawerScroll.frame.width, height: 150)
            let l = mkLabel("Aucun appareil des ponts dans cette pièce. En mode Natif, clic droit sur une tuile → « Changer de pièce… » et donnez-lui ce nom.",
                            NSRect(x: 10, y: 60, width: drawerScroll.frame.width - 20, height: 34), 11.5, .medium, alpha: 0.6)
            l.textColor = NSColor(white: 1, alpha: 0.6)
            l.cell?.wraps = true
            l.maximumNumberOfLines = 2
            doc.addSubview(l)
        } else {
            let tw: CGFloat = 196, th: CGFloat = 148
            doc.frame = NSRect(x: 0, y: 0, width: max(drawerScroll.frame.width, CGFloat(devs.count) * (tw + 8)), height: th + 2)
            for (i, d) in devs.enumerated() {
                let f = NSRect(x: CGFloat(i) * (tw + 8), y: 1, width: tw, height: th)
                let t: HomeTileBase
                switch d.kind {
                case .shutter:    t = ShutterTile(frame: f, device: d)
                case .thermostat: t = ThermostatTile(frame: f, device: d)
                case .camera:     t = CameraTile(frame: f, device: d)
                default:          t = SensorTile(frame: f, device: d)
                }
                doc.addSubview(t)
            }
        }
        drawerScroll.documentView = doc
        drawer.isHidden = false
        addSubview(drawer, positioned: .above, relativeTo: nil)
        ThemeRegistry.shared.prune()
    }

    override func layout() {
        super.layout()
        placePills()
    }
}
