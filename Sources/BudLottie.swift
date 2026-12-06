import Foundation
import CoreGraphics

// ═══════════════════════════════════════════════════════════
//  Lecteur Lottie natif
//
//  BUD n'est pas un projet Xcode : build.sh le compile avec swiftc,
//  et l'installeur le recompile sur le Mac, sans gestionnaire de
//  paquets. La bibliothèque Lottie d'Airbnb (des centaines de
//  fichiers, téléchargée par SwiftPM) n'a donc pas sa place ici.
//
//  Ce lecteur lit les fichiers Lottie (Bodymovin JSON) tels quels
//  et les dessine en CoreGraphics. Il couvre ce que les animations
//  de BUD emploient, et un peu plus :
//    • calques de formes (4) et aplats (1), parenté, points
//      d'entrée et de sortie, opacité ;
//    • transformations animées : ancre, position (y compris
//      séparée en x/y), échelle, rotation, opacité ;
//    • formes : groupes, ellipses, rectangles arrondis, tracés de
//      Bézier (animés aussi), remplissages, contours, transformations
//      de groupe ;
//    • images clés : ancien format (s/e) et nouveau (s seul),
//      courbes d'accélération de Bézier, maintien (h).
//  Ce qu'il ne gère pas (masques, caches, effets, dégradés…) est
//  relevé dans `unsupported` : rien n'est ignoré en silence.
//
//  CoreGraphics et Foundation seulement : la CI compile ce fichier
//  seul, rend des images réelles de chaque animation et les vérifie.
// ═══════════════════════════════════════════════════════════

struct LottieError: Error {
    let message: String
    init(_ m: String) { message = m }
}

/// Une propriété : fixe, ou animée par images clés.
struct LottieProperty {
    struct Key {
        let t: CGFloat
        let s: [CGFloat]
        let e: [CGFloat]?
        let hold: Bool
        let outX: CGFloat, outY: CGFloat, inX: CGFloat, inY: CGFloat
    }
    let fixed: [CGFloat]
    let keys: [Key]

    static let zero = LottieProperty(fixed: [0, 0, 0], keys: [])

    init(fixed: [CGFloat], keys: [Key]) {
        self.fixed = fixed
        self.keys = keys
    }

    var animated: Bool { !keys.isEmpty }

    /// La valeur à l'image `f`.
    func value(_ f: CGFloat) -> [CGFloat] {
        guard let first = keys.first else { return fixed }
        if f <= first.t { return first.s }
        for i in 0..<keys.count {
            let k = keys[i]
            let next = i + 1 < keys.count ? keys[i + 1] : nil
            guard let n = next else { return k.s }
            if f >= n.t { continue }
            let end = k.e ?? n.s
            if k.hold || end.count != k.s.count { return k.s }
            let span = n.t - k.t
            let p = span > 0 ? (f - k.t) / span : 1
            let y = LottieProperty.ease(p, k.outX, k.outY, k.inX, k.inY)
            return zip(k.s, end).map { $0 + ($1 - $0) * y }
        }
        return keys.last!.s
    }

    func scalar(_ f: CGFloat, _ i: Int = 0, _ d: CGFloat = 0) -> CGFloat {
        let v = value(f)
        return i < v.count ? v[i] : d
    }
    func point(_ f: CGFloat) -> CGPoint {
        let v = value(f)
        return CGPoint(x: v.first ?? 0, y: v.count > 1 ? v[1] : 0)
    }

    /// Courbe d'accélération : Bézier cubique (0,0) (ox,oy) (ix,iy) (1,1),
    /// résolue en x par dichotomie (monotone sur [0, 1]).
    static func ease(_ x: CGFloat, _ ox: CGFloat, _ oy: CGFloat, _ ix: CGFloat, _ iy: CGFloat) -> CGFloat {
        if ox == oy && ix == iy { return x }      // linéaire
        func bez(_ t: CGFloat, _ a: CGFloat, _ b: CGFloat) -> CGFloat {
            let u = 1 - t
            return 3 * u * u * t * a + 3 * u * t * t * b + t * t * t
        }
        var lo: CGFloat = 0, hi: CGFloat = 1, t = x
        for _ in 0..<28 {
            t = (lo + hi) / 2
            if bez(t, ox, ix) < x { lo = t } else { hi = t }
        }
        return bez(t, oy, iy)
    }
}

/// Une transformation (de calque ou de groupe).
struct LottieTransform {
    var anchor = LottieProperty.zero
    var position = LottieProperty.zero
    var positionX: LottieProperty?
    var positionY: LottieProperty?
    var scale = LottieProperty(fixed: [100, 100, 100], keys: [])
    var rotation = LottieProperty(fixed: [0], keys: [])
    var opacity = LottieProperty(fixed: [100], keys: [])

    func apply(_ ctx: CGContext, _ f: CGFloat) {
        var p = position.point(f)
        if let x = positionX, let y = positionY { p = CGPoint(x: x.scalar(f), y: y.scalar(f)) }
        let a = anchor.point(f)
        let s = scale.value(f)
        ctx.translateBy(x: p.x, y: p.y)
        let r = rotation.scalar(f)
        if r != 0 { ctx.rotate(by: r * .pi / 180) }
        ctx.scaleBy(x: (s.first ?? 100) / 100, y: (s.count > 1 ? s[1] : 100) / 100)
        ctx.translateBy(x: -a.x, y: -a.y)
    }
    func alpha(_ f: CGFloat) -> CGFloat { max(0, min(1, opacity.scalar(f, 0, 100) / 100)) }
}

/// Un élément de forme.
indirect enum LottieShape {
    case group([LottieShape], LottieTransform?)
    case ellipse(position: LottieProperty, size: LottieProperty)
    case rect(position: LottieProperty, size: LottieProperty, radius: LottieProperty)
    case path(LottiePathProperty)
    case fill(color: LottieProperty, opacity: LottieProperty, evenOdd: Bool)
    case stroke(color: LottieProperty, opacity: LottieProperty, width: LottieProperty,
                cap: CGLineCap, join: CGLineJoin, miter: CGFloat)
    case transform(LottieTransform)

    var isGeometry: Bool {
        switch self {
        case .ellipse, .rect, .path, .group: return true
        default: return false
        }
    }
}

/// Un tracé de Bézier, fixe ou animé.
struct LottiePathProperty {
    struct Shape {
        let v: [CGPoint], i: [CGPoint], o: [CGPoint]
        let closed: Bool
    }
    struct Key {
        let t: CGFloat
        let s: Shape
        let e: Shape?
        let hold: Bool
        let outX: CGFloat, outY: CGFloat, inX: CGFloat, inY: CGFloat
    }
    let fixed: Shape?
    let keys: [Key]

    func shape(_ f: CGFloat) -> Shape? {
        guard let first = keys.first else { return fixed }
        if f <= first.t { return first.s }
        for i in 0..<keys.count {
            let k = keys[i]
            guard i + 1 < keys.count else { return k.s }
            let n = keys[i + 1]
            if f >= n.t { continue }
            let end = k.e ?? n.s
            if k.hold || end.v.count != k.s.v.count { return k.s }
            let p = LottieProperty.ease((f - k.t) / max(0.0001, n.t - k.t), k.outX, k.outY, k.inX, k.inY)
            func mix(_ a: [CGPoint], _ b: [CGPoint]) -> [CGPoint] {
                zip(a, b).map { CGPoint(x: $0.x + ($1.x - $0.x) * p, y: $0.y + ($1.y - $0.y) * p) }
            }
            return Shape(v: mix(k.s.v, end.v), i: mix(k.s.i, end.i), o: mix(k.s.o, end.o), closed: k.s.closed)
        }
        return keys.last?.s
    }

    static func cgPath(_ s: Shape) -> CGPath {
        let p = CGMutablePath()
        guard let first = s.v.first else { return p }
        p.move(to: first)
        let n = s.v.count
        let segments = s.closed ? n : n - 1
        for k in 0..<max(0, segments) {
            let a = s.v[k], b = s.v[(k + 1) % n]
            let c1 = CGPoint(x: a.x + (k < s.o.count ? s.o[k].x : 0), y: a.y + (k < s.o.count ? s.o[k].y : 0))
            let j = (k + 1) % n
            let c2 = CGPoint(x: b.x + (j < s.i.count ? s.i[j].x : 0), y: b.y + (j < s.i.count ? s.i[j].y : 0))
            p.addCurve(to: b, control1: c1, control2: c2)
        }
        if s.closed { p.closeSubpath() }
        return p
    }
}

struct LottieLayer {
    let index: Int?
    let parent: Int?
    let name: String
    let inPoint: CGFloat
    let outPoint: CGFloat
    let start: CGFloat
    let stretch: CGFloat
    let transform: LottieTransform
    let shapes: [LottieShape]
    /// Aplat (calque de type 1).
    let solid: (color: CGColor, width: CGFloat, height: CGFloat)?
    let hidden: Bool
}

final class LottieAnimation {
    let name: String
    let width: CGFloat
    let height: CGFloat
    let frameRate: CGFloat
    let inPoint: CGFloat
    let outPoint: CGFloat
    let layers: [LottieLayer]
    /// Les fonctions Lottie rencontrées et non rendues (vide = rendu complet).
    private(set) var unsupported = Set<String>()
    private let byIndex: [Int: Int]

    var frames: CGFloat { outPoint - inPoint }
    var duration: TimeInterval { TimeInterval(frames / max(1, frameRate)) }

    init(data: Data, name: String) throws {
        self.name = name
        guard let j = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw LottieError("\(name) : ce n'est pas un objet JSON")
        }
        guard let w = LottieAnimation.num(j["w"]), let h = LottieAnimation.num(j["h"]),
              let fr = LottieAnimation.num(j["fr"]), let ip = LottieAnimation.num(j["ip"]),
              let op = LottieAnimation.num(j["op"]), op > ip, fr > 0 else {
            throw LottieError("\(name) : en-tête Lottie incomplet (w, h, fr, ip, op)")
        }
        width = w; height = h; frameRate = fr; inPoint = ip; outPoint = op
        var notes = Set<String>()
        if let assets = j["assets"] as? [[String: Any]], !assets.isEmpty { notes.insert("ressources (images, précompositions)") }
        let raw = j["layers"] as? [[String: Any]] ?? []
        var list: [LottieLayer] = []
        for l in raw {
            if let layer = LottieAnimation.layer(l, notes: &notes) { list.append(layer) }
        }
        guard !list.isEmpty else { throw LottieError("\(name) : aucun calque lisible") }
        layers = list
        var map: [Int: Int] = [:]
        for (k, l) in list.enumerated() { if let i = l.index { map[i] = k } }
        byIndex = map
        unsupported = notes
    }

    convenience init(url: URL) throws {
        try self.init(data: try Data(contentsOf: url), name: url.deletingPathExtension().lastPathComponent)
    }

    // ── Lecture ──

    static func num(_ v: Any?) -> CGFloat? {
        if let n = v as? NSNumber { return CGFloat(truncating: n) }
        if let a = v as? [Any], let n = a.first as? NSNumber { return CGFloat(truncating: n) }
        return nil
    }
    static func nums(_ v: Any?) -> [CGFloat]? {
        if let a = v as? [Any] { let r = a.compactMap { ($0 as? NSNumber).map { CGFloat(truncating: $0) } }; return r.count == a.count ? r : nil }
        if let n = v as? NSNumber { return [CGFloat(truncating: n)] }
        return nil
    }
    static func easing(_ k: [String: Any], _ key: String, _ d: CGFloat) -> (CGFloat, CGFloat) {
        guard let e = k[key] as? [String: Any] else { return (d, d) }
        return (num(e["x"]) ?? d, num(e["y"]) ?? d)
    }

    static func property(_ v: Any?, _ d: [CGFloat], _ notes: inout Set<String>) -> LottieProperty {
        guard let p = v as? [String: Any] else { return LottieProperty(fixed: d, keys: []) }
        if p["x"] is String { notes.insert("expressions") }
        let animated = (p["a"] as? NSNumber)?.intValue == 1
        if !animated { return LottieProperty(fixed: nums(p["k"]) ?? d, keys: []) }
        guard let ks = p["k"] as? [[String: Any]] else { return LottieProperty(fixed: d, keys: []) }
        var keys: [LottieProperty.Key] = []
        for k in ks {
            guard let t = num(k["t"]) else { continue }
            if k["to"] != nil || k["ti"] != nil {
                // Trajectoires courbes : rendues en ligne droite entre les clés.
                if let to = nums(k["to"]), to.contains(where: { $0 != 0 }) { notes.insert("trajectoires de position courbes") }
            }
            let s = nums(k["s"]) ?? keys.last?.e ?? keys.last?.s ?? d
            let (ox, oy) = easing(k, "o", 0.333)
            let (ix, iy) = easing(k, "i", 0.667)
            keys.append(.init(t: t, s: s, e: nums(k["e"]), hold: (k["h"] as? NSNumber)?.intValue == 1,
                              outX: ox, outY: oy, inX: ix, inY: iy))
        }
        return LottieProperty(fixed: d, keys: keys)
    }

    static func transform(_ ks: [String: Any]?, _ notes: inout Set<String>) -> LottieTransform {
        var t = LottieTransform()
        guard let ks = ks else { return t }
        t.anchor = property(ks["a"], [0, 0, 0], &notes)
        if let p = ks["p"] as? [String: Any], (p["s"] as? NSNumber)?.boolValue == true {
            t.positionX = property(p["x"], [0], &notes)
            t.positionY = property(p["y"], [0], &notes)
        } else {
            t.position = property(ks["p"], [0, 0, 0], &notes)
        }
        t.scale = property(ks["s"], [100, 100, 100], &notes)
        t.rotation = property(ks["r"] ?? ks["rz"], [0], &notes)
        t.opacity = property(ks["o"], [100], &notes)
        if let sk = ks["sk"] as? [String: Any], (num(sk["k"]) ?? 0) != 0 || (sk["a"] as? NSNumber)?.intValue == 1 {
            notes.insert("inclinaison (skew)")
        }
        return t
    }

    static func pathShape(_ v: Any?) -> LottiePathProperty.Shape? {
        guard let d = (v as? [String: Any]) ?? ((v as? [Any])?.first as? [String: Any]) else { return nil }
        func pts(_ k: String) -> [CGPoint] {
            (d[k] as? [[Any]] ?? []).map { CGPoint(x: num($0.first) ?? 0, y: $0.count > 1 ? (num($0[1]) ?? 0) : 0) }
        }
        return .init(v: pts("v"), i: pts("i"), o: pts("o"), closed: (d["c"] as? NSNumber)?.boolValue ?? false)
    }

    static func pathProperty(_ v: Any?) -> LottiePathProperty {
        guard let p = v as? [String: Any] else { return .init(fixed: nil, keys: []) }
        if (p["a"] as? NSNumber)?.intValue != 1 { return .init(fixed: pathShape(p["k"]), keys: []) }
        var keys: [LottiePathProperty.Key] = []
        for k in p["k"] as? [[String: Any]] ?? [] {
            guard let t = num(k["t"]), let s = pathShape(k["s"]) ?? keys.last?.e ?? keys.last?.s else { continue }
            let (ox, oy) = easing(k, "o", 0.333)
            let (ix, iy) = easing(k, "i", 0.667)
            keys.append(.init(t: t, s: s, e: pathShape(k["e"]), hold: (k["h"] as? NSNumber)?.intValue == 1,
                              outX: ox, outY: oy, inX: ix, inY: iy))
        }
        return .init(fixed: nil, keys: keys)
    }

    static func shapes(_ items: [[String: Any]], _ notes: inout Set<String>) -> [LottieShape] {
        var out: [LottieShape] = []
        for s in items {
            if (s["hd"] as? NSNumber)?.boolValue == true { continue }
            switch s["ty"] as? String ?? "" {
            case "gr":
                let inner = shapes(s["it"] as? [[String: Any]] ?? [], &notes)
                out.append(.group(inner, nil))
            case "el":
                out.append(.ellipse(position: property(s["p"], [0, 0], &notes), size: property(s["s"], [0, 0], &notes)))
            case "rc":
                out.append(.rect(position: property(s["p"], [0, 0], &notes), size: property(s["s"], [0, 0], &notes),
                                 radius: property(s["r"], [0], &notes)))
            case "sh":
                out.append(.path(pathProperty(s["ks"])))
            case "fl":
                out.append(.fill(color: property(s["c"], [0, 0, 0, 1], &notes), opacity: property(s["o"], [100], &notes),
                                 evenOdd: (s["r"] as? NSNumber)?.intValue == 2))
            case "st":
                let cap: CGLineCap = [1: .butt, 2: .round, 3: .square][(s["lc"] as? NSNumber)?.intValue ?? 2] ?? .round
                let join: CGLineJoin = [1: .miter, 2: .round, 3: .bevel][(s["lj"] as? NSNumber)?.intValue ?? 2] ?? .round
                if s["d"] != nil { notes.insert("pointillés de contour") }
                out.append(.stroke(color: property(s["c"], [0, 0, 0, 1], &notes), opacity: property(s["o"], [100], &notes),
                                   width: property(s["w"], [1], &notes), cap: cap, join: join,
                                   miter: num(s["ml"]) ?? 4))
            case "tr":
                out.append(.transform(transform(s, &notes)))
            case let other:
                let names = ["gf": "remplissages en dégradé", "gs": "contours en dégradé", "tm": "découpe de tracé",
                             "rp": "répéteur", "sr": "étoiles et polygones", "mm": "fusion de tracés",
                             "rd": "arrondi de coins", "op": "décalage de tracé", "tw": "torsion"]
                notes.insert(names[other] ?? "forme « \(other) »")
            }
        }
        // Un groupe porte sa transformation en dernier élément.
        var transform: LottieTransform?
        var body: [LottieShape] = []
        for s in out {
            if case .transform(let t) = s { transform = t } else { body.append(s) }
        }
        return transform.map { [.group(body, $0)] } ?? body
    }

    static func layer(_ l: [String: Any], notes: inout Set<String>) -> LottieLayer? {
        let ty = (l["ty"] as? NSNumber)?.intValue ?? -1
        if l["masksProperties"] != nil { notes.insert("masques") }
        if l["tt"] != nil { notes.insert("caches de calque (track mattes)") }
        if let ef = l["ef"] as? [Any], !ef.isEmpty { notes.insert("effets") }
        if let bm = (l["bm"] as? NSNumber)?.intValue, bm != 0 { notes.insert("modes de fusion") }
        if (l["ddd"] as? NSNumber)?.intValue == 1 { notes.insert("calques 3D") }
        var solid: (CGColor, CGFloat, CGFloat)?
        var shapeList: [LottieShape] = []
        switch ty {
        case 4: shapeList = shapes(l["shapes"] as? [[String: Any]] ?? [], &notes)
        case 3: break     // calque vide (nul) : sert de parent
        case 1:
            if let hex = l["sc"] as? String, let c = color(hex: hex),
               let w = num(l["sw"]), let h = num(l["sh"]) { solid = (c, w, h) }
        default:
            notes.insert(["0": "précompositions", "2": "calques d'image", "5": "calques de texte"]["\(ty)"] ?? "calque de type \(ty)")
            return nil
        }
        let shapeTransform = transform(l["ks"] as? [String: Any], &notes)
        return LottieLayer(index: (l["ind"] as? NSNumber)?.intValue, parent: (l["parent"] as? NSNumber)?.intValue,
                           name: l["nm"] as? String ?? "", inPoint: num(l["ip"]) ?? 0, outPoint: num(l["op"]) ?? .greatestFiniteMagnitude,
                           start: num(l["st"]) ?? 0, stretch: num(l["sr"]) ?? 1, transform: shapeTransform,
                           shapes: shapeList, solid: solid.map { (color: $0.0, width: $0.1, height: $0.2) },
                           hidden: (l["hd"] as? NSNumber)?.boolValue == true)
    }

    static func color(hex: String) -> CGColor? {
        let h = hex.trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        guard h.count == 6, let v = UInt32(h, radix: 16) else { return nil }
        return CGColor(srgbRed: CGFloat((v >> 16) & 0xFF) / 255, green: CGFloat((v >> 8) & 0xFF) / 255,
                       blue: CGFloat(v & 0xFF) / 255, alpha: 1)
    }

    // ── Rendu ──

    /// Dessine l'image `frame` dans le repère de la composition (Y vers le
    /// bas, 0…width × 0…height). L'appelant place ce repère.
    func draw(in ctx: CGContext, frame f: CGFloat) {
        for layer in layers.reversed() where !layer.hidden {
            guard f >= layer.inPoint && f < layer.outPoint else { continue }
            let lf = (f - layer.start) / max(0.0001, layer.stretch)
            ctx.saveGState()
            // Les parents d'abord : leur transformation porte celle de l'enfant.
            var chain: [LottieLayer] = []
            var p = layer.parent
            var guardCount = 0
            while let pi = p, let k = byIndex[pi], guardCount < 32 {
                chain.insert(layers[k], at: 0)
                p = layers[k].parent
                guardCount += 1
            }
            for parent in chain { parent.transform.apply(ctx, (f - parent.start) / max(0.0001, parent.stretch)) }
            layer.transform.apply(ctx, lf)
            // Un calque translucide passe par une couche à part : ses formes
            // superposées ne doivent pas s'additionner. Opaque, c'est inutile
            // (et coûteux à 30 images par seconde).
            let alpha = layer.transform.alpha(lf)
            guard alpha > 0 else { ctx.restoreGState(); continue }
            if alpha < 1 { ctx.setAlpha(alpha); ctx.beginTransparencyLayer(auxiliaryInfo: nil) }
            if let s = layer.solid {
                ctx.setFillColor(s.color)
                ctx.fill(CGRect(x: 0, y: 0, width: s.width, height: s.height))
            }
            LottieAnimation.render(layer.shapes, ctx, lf)
            if alpha < 1 { ctx.endTransparencyLayer() }
            ctx.restoreGState()
        }
    }

    /// La géométrie d'une liste d'éléments, dans le repère courant de `ctx`.
    private static func geometry(_ items: [LottieShape], _ f: CGFloat, _ base: CGAffineTransform, into path: CGMutablePath) {
        for item in items {
            switch item {
            case .ellipse(let p, let s):
                let c = p.point(f), z = s.value(f)
                let w = z.first ?? 0, h = z.count > 1 ? z[1] : w
                path.addEllipse(in: CGRect(x: c.x - w / 2, y: c.y - h / 2, width: w, height: h), transform: base)
            case .rect(let p, let s, let r):
                let c = p.point(f), z = s.value(f)
                let w = z.first ?? 0, h = z.count > 1 ? z[1] : w
                let rr = max(0, min(r.scalar(f), min(w, h) / 2))
                let rect = CGRect(x: c.x - w / 2, y: c.y - h / 2, width: w, height: h)
                if rr > 0 { path.addRoundedRect(in: rect, cornerWidth: rr, cornerHeight: rr, transform: base) }
                else { path.addRect(rect, transform: base) }
            case .path(let pp):
                if let s = pp.shape(f) { path.addPath(LottiePathProperty.cgPath(s), transform: base) }
            case .group(let inner, let t):
                var m = base
                if let t = t { m = matrix(t, f).concatenating(base) }
                geometry(inner, f, m, into: path)
            default:
                break
            }
        }
    }

    private static func matrix(_ t: LottieTransform, _ f: CGFloat) -> CGAffineTransform {
        var p = t.position.point(f)
        if let x = t.positionX, let y = t.positionY { p = CGPoint(x: x.scalar(f), y: y.scalar(f)) }
        let a = t.anchor.point(f), s = t.scale.value(f)
        return CGAffineTransform(translationX: -a.x, y: -a.y)
            .concatenating(CGAffineTransform(scaleX: (s.first ?? 100) / 100, y: (s.count > 1 ? s[1] : 100) / 100))
            .concatenating(CGAffineTransform(rotationAngle: t.rotation.scalar(f) * .pi / 180))
            .concatenating(CGAffineTransform(translationX: p.x, y: p.y))
    }

    /// Rend une liste d'éléments : chaque style (remplissage, contour)
    /// s'applique aux formes qui le précèdent ; le premier style de la
    /// liste est dessiné au-dessus.
    static func render(_ items: [LottieShape], _ ctx: CGContext, _ f: CGFloat) {
        for (idx, item) in items.enumerated().reversed() {
            switch item {
            case .group(let inner, let t):
                ctx.saveGState()
                let alpha = t?.alpha(f) ?? 1
                t?.apply(ctx, f)
                if alpha < 1 { ctx.setAlpha(alpha); ctx.beginTransparencyLayer(auxiliaryInfo: nil) }
                // Les styles du groupe s'appliquent à ses propres formes.
                if alpha > 0 { render(inner, ctx, f) }
                if alpha < 1 { ctx.endTransparencyLayer() }
                ctx.restoreGState()
            case .fill(let c, let o, let evenOdd):
                let path = CGMutablePath()
                geometry(Array(items[..<idx]), f, .identity, into: path)
                guard !path.isEmpty else { continue }
                let col = c.value(f)
                let alpha = (col.count > 3 ? col[3] : 1) * max(0, min(1, o.scalar(f, 0, 100) / 100))
                ctx.setFillColor(CGColor(srgbRed: col.first ?? 0, green: col.count > 1 ? col[1] : 0,
                                         blue: col.count > 2 ? col[2] : 0, alpha: alpha))
                ctx.addPath(path)
                ctx.fillPath(using: evenOdd ? .evenOdd : .winding)
            case .stroke(let c, let o, let w, let cap, let join, let miter):
                let path = CGMutablePath()
                geometry(Array(items[..<idx]), f, .identity, into: path)
                guard !path.isEmpty else { continue }
                let col = c.value(f)
                let alpha = (col.count > 3 ? col[3] : 1) * max(0, min(1, o.scalar(f, 0, 100) / 100))
                ctx.setStrokeColor(CGColor(srgbRed: col.first ?? 0, green: col.count > 1 ? col[1] : 0,
                                           blue: col.count > 2 ? col[2] : 0, alpha: alpha))
                ctx.setLineWidth(max(0, w.scalar(f, 0, 1)))
                ctx.setLineCap(cap)
                ctx.setLineJoin(join)
                ctx.setMiterLimit(miter)
                ctx.addPath(path)
                ctx.strokePath()
            default:
                break
            }
        }
    }

    /// L'image à afficher après `seconds` de lecture, en boucle ou non.
    func frame(at seconds: TimeInterval, loop: Bool) -> CGFloat {
        let f = CGFloat(seconds) * frameRate
        if loop { return inPoint + f.truncatingRemainder(dividingBy: frames) }
        return min(inPoint + f, outPoint - 1)
    }
}
