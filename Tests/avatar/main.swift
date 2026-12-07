import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

// Test de l'avatar de BUD (BudAvatarModel) : la machine à états, les
// poses de chaque état, la géométrie des yeux vectoriels — et la preuve,
// pixel par pixel, que le fondu de peau recouvre bien les yeux peints de
// la pose de repos. Puis une planche réelle des états, imprimée en base64.
//   avatartest <dossier Art> <planche.png>

setvbuf(stdout, nil, _IONBF, 0)
let args = CommandLine.arguments
let dir = URL(fileURLWithPath: args.count > 1 ? args[1] : "Art")
let out = URL(fileURLWithPath: args.count > 2 ? args[2] : "avatar.png")
var failed = false
func check(_ ok: Bool, _ what: String) { print(ok ? "✓ \(what)" : "✕ ÉCHEC : \(what)"); if !ok { failed = true } }

// ── La machine à états ──
do {
    let t0 = Date(timeIntervalSince1970: 1_000_000)
    var m = BudAvatarMachine()
    check(m.current(now: t0).state == .idle, "au repos par défaut")
    m.sleep = true
    check(m.current(now: t0).state == .sleep, "la nuit : veille")
    m.music = true
    check(m.current(now: t0).state == .music, "la musique réveille BUD")
    m.hold(.thinking, source: "agents")
    check(m.current(now: t0).state == .thinking, "un agent au travail l'emporte sur la musique")
    m.pulse(.success, for: 2, now: t0)
    check(m.current(now: t0).state == .success, "la réussite passe devant le travail")
    check(m.current(now: t0.addingTimeInterval(2.5)).state == .thinking, "la réussite s'efface seule, le travail reste")
    m.hold(.alert, source: "security")
    check(m.current(now: t0).state == .alert, "l'alerte passe devant tout")
    m.pulse(.alert, for: 5, now: t0)
    m.pulse(.success, for: 2, now: t0.addingTimeInterval(1))
    check(m.active?.state == .alert, "une humeur légère n'efface pas une alerte en cours")
    m.hold(nil, source: "security")
    m.clearPulse()
    check(m.current(now: t0).state == .thinking, "alerte vue : retour au travail en cours")
    m.hold(nil, source: "agents")
    check(m.current(now: t0).state == .music, "travail fini : retour à la musique")
    m.pulse(.idle, pose: "triste", for: 3, now: t0)
    let sad = m.current(now: t0)
    check(sad.state == .music && sad.pose == "cool", "une humeur sans priorité ne coupe pas la musique")
    m.music = false; m.sleep = false
    m.pulse(.idle, pose: "triste", for: 3, now: t0)
    check(m.current(now: t0).pose == "triste", "une humeur passagère impose sa pose")
    check(m.nextExpiry(now: t0) != nil, "l'échéance est connue")
}

func loadImageForDance(_ name: String) -> CGImage? {
    let u = dir.appendingPathComponent("budx-\(name).png")
    guard let src = CGImageSourceCreateWithURL(u as CFURL, nil) else { return nil }
    return CGImageSourceCreateImageAtIndex(src, 0, nil)
}

// ── La danse ──
do {
    let cases: [(String, BudDanceStyle)] = [
        ("Pop", .pop), ("Variété française", .pop), ("K-Pop", .pop), ("", .pop),
        ("Dance", .electro), ("Électronique", .electro), ("House", .electro), ("Dubstep", .electro),
        ("Hip-Hop/Rap", .hiphop), ("Rap français", .hiphop), ("Trap", .hiphop),
        ("Rock", .rock), ("Hard Rock", .rock), ("Metal", .rock), ("Alternative", .rock),
        ("Latino", .latin), ("Reggaeton", .latin), ("Salsa y Tropical", .latin), ("Afrobeats", .latin),
        ("Reggae", .reggae), ("Dancehall", .reggae), ("Dub", .reggae),
        ("Jazz", .jazz), ("R&B/Soul", .jazz), ("Blues", .jazz), ("Funk", .jazz),
        ("Classique", .classical), ("Classical", .classical), ("Bande originale", .classical), ("Opéra", .classical),
        ("Ambient", .chill), ("Lo-Fi", .chill), ("Trip-Hop", .chill), ("Folk", .chill),
    ]
    var wrong: [String] = []
    for (g, want) in cases where BudDanceStyle.from(genre: g) != want {
        wrong.append("\(g) → \(BudDanceStyle.from(genre: g).rawValue) (attendu \(want.rawValue))")
    }
    check(wrong.isEmpty, "genres → styles de danse (\(cases.count) genres)\(wrong.isEmpty ? "" : " : " + wrong.joined(separator: " ; "))")

    check(BudTempo.resolve(tag: 0, style: .hiphop).bpm == BudDanceStyle.hiphop.typicalBPM, "sans balise : le tempo du genre")
    check(BudTempo.resolve(tag: 174, style: .hiphop).bpm == 87, "174 en hip-hop se danse à 87")
    check(BudTempo.resolve(tag: 150, style: .reggae).bpm == 75, "150 en reggae se danse à 75")
    check(BudTempo.resolve(tag: 64, style: .electro).bpm == 128, "64 en électro se danse à 128")
    check(BudTempo.resolve(tag: 128, style: .electro).fromTag, "la balise est reconnue comme telle")

    var bad: [String] = []
    for st in BudDanceStyle.allCases {
        if loadImageForDance(st.pose) == nil { bad.append("\(st.rawValue) : pose \(st.pose) absente") }
        for c in st.moves {
            if c.values.count < 2 { bad.append("\(st.rawValue) : canal vide") }
            if abs((c.values.first ?? 0) - (c.values.last ?? 0)) > 0.0001 { bad.append("\(st.rawValue) : la boucle saute") }
            if c.beats < 1 { bad.append("\(st.rawValue) : cycle nul") }
            let maxAmp: CGFloat
            switch c.kind {
            case .sway: maxAmp = 0.15
            case .bob, .slide: maxAmp = 0.09
            case .squash: maxAmp = 1.1
            case .halo: maxAmp = 1.0
            }
            if c.values.contains(where: { abs($0) > maxAmp }) { bad.append("\(st.rawValue) : amplitude excessive") }
            if c.kind == .squash && c.values.contains(where: { $0 < 0.85 }) { bad.append("\(st.rawValue) : écrasement excessif") }
        }
        let d = st.moves.map { $0.duration(bpm: st.typicalBPM) }
        if d.contains(where: { $0 <= 0 }) { bad.append("\(st.rawValue) : durée nulle") }
    }
    check(bad.isEmpty, "chorégraphies : boucles sans saut, amplitudes mesurées, poses présentes\(bad.isEmpty ? "" : " : " + bad.joined(separator: " ; "))")
}

// ── Les poses ──
func loadImage(_ name: String) -> CGImage? {
    let u = dir.appendingPathComponent("budx-\(name).png")
    guard let src = CGImageSourceCreateWithURL(u as CFURL, nil) else { return nil }
    return CGImageSourceCreateImageAtIndex(src, 0, nil)
}
var table: [String: [BudEye]] = [:]
if let d = try? Data(contentsOf: dir.appendingPathComponent("budx-eyes.json")) { table = BudEyes.load(d) }
check(!table.isEmpty, "budx-eyes.json lu (\(table.count) poses)")
for s in BudAvatarState.allCases {
    check(loadImage(s.pose) != nil, "pose de « \(s.rawValue) » : budx-\(s.pose).png")
}
for s: BudAvatarState in [.idle, .hover, .curious, .dragTarget, .thinking, .alert] {
    check(BudAvatarEyes.eyes(for: s.pose, table: table)?.count == 2, "« \(s.rawValue) » a deux yeux vectoriels")
}

// ── Géométrie des yeux ──
for (pose, eyes) in table.merging(["joyeux": BudAvatarEyes.joyeux], uniquingKeysWith: { a, _ in a }) {
    for e in eyes {
        var worst: CGFloat = 0
        for gx in [-1.0, 0, 1.0] as [CGFloat] {
            for gy in [-1.0, 0, 1.0] as [CGFloat] {
                let o = BudAvatarEyes.gazeOffset(e, gx: gx, gy: gy).pupil
                let k: CGFloat = BudAvatarState.dragTarget.pupil
                // Bord de la pupille, dans l'ellipse du globe ?
                for a in stride(from: 0.0, to: 2 * Double.pi, by: 0.2) {
                    let px = o.x + e.rx * 0.5 * k * CGFloat(cos(a)), py = o.y + e.ry * 0.5 * k * CGFloat(sin(a))
                    worst = max(worst, (px / (e.rx + 0.6)) * (px / (e.rx + 0.6)) + (py / (e.ry + 0.6)) * (py / (e.ry + 0.6)))
                }
            }
        }
        if worst > 1.02 { check(false, "\(pose) : la pupille sort de l'œil (\(worst))") }
        let dip = e.ry * 0.20
        if BudAvatarEyes.lidY(e, closed: 0) + dip > -e.ry { check(false, "\(pose) : paupière ouverte visible") }
        if BudAvatarEyes.lidY(e, closed: 1) < e.ry * 0.95 { check(false, "\(pose) : paupière fermée trop haute") }
    }
}
check(!failed, "pupilles dilatées et regard extrême restent dans l'œil ; paupières hors champ ouvertes, closes fermées")

// ── Le fondu recouvre les yeux peints de « joyeux » ──
func pixels(_ img: CGImage) -> (UnsafeMutablePointer<UInt8>, Int, Int) {
    let w = img.width, h = img.height
    let buf = UnsafeMutablePointer<UInt8>.allocate(capacity: w * h * 4)
    let ctx = CGContext(data: buf, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
    return (buf, w, h)
}
if let joy = loadImage("joyeux") {
    let (buf, w, h) = pixels(joy)
    let k = CGFloat(w) / 240
    var dark = 0, uncovered = 0
    for y in 90..<121 {          // au-dessus de la bouche (y ≥ 121)
        for x in 85..<160 {
            // En mémoire, la ligne 0 d'un contexte bitmap est le haut de
            // l'image : même sens que la toile (y vers le bas).
            let px = Int(CGFloat(x) * k), py = min(h - 1, Int(CGFloat(y) * k))
            let i = (py * w + px) * 4
            let a = CGFloat(buf[i + 3]) / 255
            let lum = (CGFloat(buf[i]) + CGFloat(buf[i + 1]) + CGFloat(buf[i + 2])) / (3 * 255)
            guard a > 0.8, lum < 0.3 else { continue }
            dark += 1
            let inside = BudAvatarEyes.joyeux.contains { e in
                let pr = BudAvatarEyes.patchRadii(e)
                let d = ((CGFloat(x) - e.x) / pr.width) * ((CGFloat(x) - e.x) / pr.width)
                      + ((CGFloat(y) - e.y) / pr.height) * ((CGFloat(y) - e.y) / pr.height)
                return d < 0.84 * 0.84
            }
            if !inside { uncovered += 1 }
        }
    }
    buf.deallocate()
    check(dark > 100, "joyeux : yeux peints trouvés (\(dark) pixels sombres)")
    check(uncovered == 0, "joyeux : le fondu de peau couvre tous les pixels des yeux peints (\(uncovered) hors fondu)")
}

// ── La planche des états ──
func srgb(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: r, green: g, blue: b, alpha: a)
}

func drawEyes(_ ctx: CGContext, _ eyes: [BudEye], covered: Bool, state s: BudAvatarState, gaze: CGPoint, lid: CGFloat) {
    let space = CGColorSpace(name: CGColorSpace.sRGB)!
    for e in eyes {
        let sk = e.skin
        let skin = srgb(sk[0], sk[1], sk[2])
        ctx.saveGState()
        ctx.translateBy(x: e.x, y: e.y)
        if covered {
            let pr = BudAvatarEyes.patchRadii(e)
            ctx.saveGState()
            ctx.scaleBy(x: pr.width, y: pr.height)
            let c = srgb(min(1, sk[0] + 0.01), min(1, sk[1] + 0.01), min(1, sk[2] + 0.01))
            let g = CGGradient(colorsSpace: space, colors: [c, c, srgb(sk[0], sk[1], sk[2], 0)] as CFArray,
                               locations: [0, 0.84, 1])!
            ctx.drawRadialGradient(g, startCenter: .zero, startRadius: 0, endCenter: .zero, endRadius: 1, options: [])
            ctx.restoreGState()
        }
        ctx.saveGState()
        ctx.scaleBy(x: 1, y: s.eyeOpen)
        ctx.addEllipse(in: BudAvatarEyes.ball(e))
        ctx.clip()
        let ball = BudAvatarEyes.ball(e)
        let iris = CGGradient(colorsSpace: space, colors: [srgb(0.24, 0.25, 0.33), srgb(0.07, 0.07, 0.09), srgb(0.01, 0.01, 0.015)] as CFArray,
                              locations: [0, 0.6, 1])!
        let ic = CGPoint(x: ball.minX + ball.width * 0.36, y: ball.minY + ball.height * 0.30)
        ctx.saveGState()
        ctx.translateBy(x: ic.x, y: ic.y)
        ctx.scaleBy(x: ball.width * 0.66, y: ball.height * 0.72)
        ctx.drawRadialGradient(iris, startCenter: .zero, startRadius: 0, endCenter: .zero, endRadius: 1, options: [.drawsAfterEndLocation])
        ctx.restoreGState()
        let o = BudAvatarEyes.gazeOffset(e, gx: gaze.x, gy: gaze.y)
        ctx.saveGState()
        ctx.translateBy(x: o.pupil.x, y: o.pupil.y)
        ctx.scaleBy(x: s.pupil, y: s.pupil)
        ctx.setFillColor(srgb(0, 0, 0.01, 0.92))
        ctx.fillEllipse(in: BudAvatarEyes.pupil(e))
        ctx.restoreGState()
        let (big, small) = BudAvatarEyes.glints(e)
        ctx.setFillColor(srgb(1, 1, 1, 0.95))
        ctx.fillEllipse(in: big.offsetBy(dx: o.glint.x, dy: o.glint.y))
        ctx.setFillColor(srgb(1, 1, 1, 0.78))
        ctx.fillEllipse(in: small.offsetBy(dx: o.glint.x, dy: o.glint.y))
        // Paupière
        let ly = BudAvatarEyes.lidY(e, closed: lid)
        ctx.saveGState()
        ctx.translateBy(x: 0, y: ly)
        ctx.addPath(BudAvatarEyes.lidPath(e))
        ctx.setFillColor(skin)
        ctx.fillPath()
        ctx.restoreGState()
        if lid > 0.85 {
            ctx.addPath(BudAvatarEyes.lashPath(e))
            ctx.setStrokeColor(srgb(0.16, 0.16, 0.2, 0.9))
            ctx.setLineWidth(max(1.4, e.rx * 0.22))
            ctx.setLineCap(.round)
            ctx.strokePath()
        }
        ctx.restoreGState()
        ctx.restoreGState()
    }
    if s == .alert {
        ctx.addPath(BudAvatarEyes.browsPath(eyes))
        ctx.setStrokeColor(srgb(0.17, 0.17, 0.21))
        ctx.setLineWidth((eyes.first?.rx ?? 9) * 0.36)
        ctx.setLineCap(.round)
        ctx.strokePath()
    }
}

let cases: [(BudAvatarState, CGPoint, CGFloat)] = [
    (.idle, .zero, 0), (.hover, CGPoint(x: 1, y: 0.5), 0), (.idle, .zero, 1), (.curious, CGPoint(x: -0.6, y: 0.4), 0),
    (.dragTarget, CGPoint(x: 0.8, y: -0.6), 0), (.thinking, CGPoint(x: -0.7, y: 0.65), 0.18), (.alert, .zero, 0),
    (.success, .zero, 0), (.music, .zero, 0), (.sleep, .zero, 0),
]
let cell = 240, scale = 2
let W = cell * cases.count * scale, H = cell * scale
let ctx = CGContext(data: nil, width: W, height: H, bitsPerComponent: 8, bytesPerRow: 0,
                    space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
ctx.setFillColor(srgb(0.07, 0.07, 0.09))
ctx.fill(CGRect(x: 0, y: 0, width: W, height: H))
ctx.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
for (i, c) in cases.enumerated() {
    let (s, gaze, lid) = c
    ctx.saveGState()
    ctx.translateBy(x: CGFloat(i * cell), y: 0)
    if let h = s.halo {
        let (r, g, b) = h
        let grad = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB)!,
                              colors: [srgb(r, g, b, 0.55), srgb(r, g, b, 0.2), srgb(r, g, b, 0)] as CFArray,
                              locations: [0, 0.48, 1])!
        ctx.drawRadialGradient(grad, startCenter: CGPoint(x: 120, y: 120), startRadius: 0,
                               endCenter: CGPoint(x: 120, y: 120), endRadius: 120, options: [])
    }
    if let img = loadImage(s.pose) { ctx.draw(img, in: CGRect(x: 0, y: 0, width: 240, height: 240)) }
    // La toile des yeux : y vers le bas.
    ctx.translateBy(x: 0, y: 240)
    ctx.scaleBy(x: 1, y: -1)
    if let eyes = BudAvatarEyes.eyes(for: s.pose, table: table) {
        drawEyes(ctx, eyes, covered: BudAvatarEyes.covered.contains(s.pose), state: s, gaze: gaze, lid: max(lid, s.lidRest))
    }
    ctx.restoreGState()
}
if let img = ctx.makeImage(),
   let dest = CGImageDestinationCreateWithURL(out as CFURL, UTType.png.identifier as CFString, 1, nil) {
    CGImageDestinationAddImage(dest, img, nil)
    check(CGImageDestinationFinalize(dest), "planche écrite : \(out.lastPathComponent)")
    // Les artefacts de la CI ne sont pas toujours téléchargeables : la
    // planche réduite part aussi dans le journal.
    let small = CGContext(data: nil, width: W / 4, height: H / 4, bitsPerComponent: 8, bytesPerRow: 0,
                          space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    small.interpolationQuality = .high
    small.draw(img, in: CGRect(x: 0, y: 0, width: W / 4, height: H / 4))
    if let si = small.makeImage() {
        let data = NSMutableData()
        if let d = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) {
            CGImageDestinationAddImage(d, si, nil)
            CGImageDestinationFinalize(d)
            print("PLANCHE-AVATAR-BASE64-DEBUT")
            print((data as Data).base64EncodedString())
            print("PLANCHE-AVATAR-BASE64-FIN")
        }
    }
}
exit(failed ? 1 : 0)
