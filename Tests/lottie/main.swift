import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

// Test du lecteur Lottie de BUD sur les vraies animations :
// chargement, fonctions toutes rendues, images non vides, mouvement
// réel entre deux images, coût du rendu. Écrit une planche PNG.
//   lottietest <dossier des JSON> <planche.png>

setvbuf(stdout, nil, _IONBF, 0)
let args = CommandLine.arguments
let dir = URL(fileURLWithPath: args.count > 1 ? args[1] : "Art")
let sheetURL = URL(fileURLWithPath: args.count > 2 ? args[2] : "lottie-sheet.png")
let states = ["idle", "hello", "thinking", "happy", "sleep", "dizzy", "angry"]
let frames: [CGFloat] = [0, 30, 60, 90, 120, 150]
let cell = 150
/// Le cadrage utilisé dans l'app (BudLottieLibrary.crop).
let appCrop = CGRect(x: 55, y: 50, width: 490, height: 490)
var failed = false
func check(_ ok: Bool, _ what: String) {
    print(ok ? "✓ \(what)" : "✕ ÉCHEC : \(what)")
    if !ok { failed = true }
}

let space = CGColorSpace(name: CGColorSpace.sRGB)!
func context(_ w: Int, _ h: Int) -> CGContext {
    CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: space,
              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
}
/// Le repère de la composition (Y vers le bas) inscrit dans un carré.
func place(_ ctx: CGContext, _ a: LottieAnimation, x: CGFloat, y: CGFloat, side: CGFloat, crop: CGRect? = nil) {
    let src = crop ?? CGRect(x: 0, y: 0, width: a.width, height: a.height)
    let k = side / max(src.width, src.height)
    ctx.translateBy(x: x, y: y + side)
    ctx.scaleBy(x: k, y: -k)
    ctx.translateBy(x: -src.minX, y: -src.minY)
}
/// Les pixels sombres et opaques d'une zone (en pixels, ligne 0 en haut) :
/// les yeux et la bouche, s'ils sont bien dessinés au-dessus du corps.
func darkPixels(_ ctx: CGContext, x: Range<Int>, y: Range<Int>) -> Int {
    let bpr = ctx.bytesPerRow
    let p = ctx.data!.assumingMemoryBound(to: UInt8.self)
    var n = 0
    for yy in y { for xx in x {
        let o = yy * bpr + xx * 4
        let a = Int(p[o + 3]), lum = (Int(p[o]) * 3 + Int(p[o + 1]) * 6 + Int(p[o + 2])) / 10
        if a > 200 && lum < 90 { n += 1 }
    } }
    return n
}
func pixels(_ ctx: CGContext) -> (opaque: Int, sum: Int) {
    let w = ctx.width, h = ctx.height, bpr = ctx.bytesPerRow
    let p = ctx.data!.assumingMemoryBound(to: UInt8.self)
    var n = 0, s = 0
    for yy in 0..<h { for xx in 0..<w { let a = Int(p[yy * bpr + xx * 4 + 3]); if a > 8 { n += 1 }; s &+= a &* (xx + 1) &* (yy + 1) } }
    return (n, s)
}

let sheet = context(cell * frames.count, cell * states.count)
sheet.setFillColor(CGColor(srgbRed: 0.10, green: 0.11, blue: 0.12, alpha: 1))
sheet.fill(CGRect(x: 0, y: 0, width: sheet.width, height: sheet.height))

for (row, st) in states.enumerated() {
    let url = dir.appendingPathComponent("bud_\(st).json")
    let anim: LottieAnimation
    do { anim = try LottieAnimation(url: url) } catch {
        check(false, "\(st) : chargement — \((error as? LottieError)?.message ?? "\(error)")"); continue
    }
    check(true, "\(st) : \(anim.layers.count) calques, \(Int(anim.frames)) images à \(Int(anim.frameRate)) i/s (\(String(format: "%.1f", anim.duration)) s)")
    check(anim.unsupported.isEmpty, "\(st) : toutes les fonctions rendues" + (anim.unsupported.isEmpty ? "" : " — manque : \(anim.unsupported.sorted())"))
    var sums: [Int] = []
    for (col, f) in frames.enumerated() {
        let c = context(160, 160)
        c.saveGState(); place(c, anim, x: 0, y: 0, side: 160); anim.draw(in: c, frame: f); c.restoreGState()
        let px = pixels(c)
        sums.append(px.sum)
        if col == 0 {
            check(px.opaque > 160 * 160 / 8, "\(st) : image 0 dessinée (\(px.opaque) pixels)")
            // Le visage (x 250…350, y 265…350 sur 600) doit être visible.
            let face = darkPixels(c, x: 66..<94, y: 70..<94)
            check(face > 8, "\(st) : visage visible au-dessus du corps (\(face) pixels sombres)")
        }
        sheet.saveGState()
        // La planche est en Y montant : la rangée 0 en haut.
        place(sheet, anim, x: CGFloat(col * cell) + 5, y: CGFloat((states.count - 1 - row) * cell) + 5, side: CGFloat(cell - 10), crop: appCrop)
        anim.draw(in: sheet, frame: f)
        sheet.restoreGState()
    }
    check(Set(sums).count > 1, "\(st) : l'animation bouge d'une image à l'autre")
    // Coût : une boucle complète à la taille du panneau.
    let c = context(200, 200)
    let t0 = Date()
    for f in 0..<Int(anim.frames) {
        c.clear(CGRect(x: 0, y: 0, width: 200, height: 200))
        c.saveGState(); place(c, anim, x: 0, y: 0, side: 200); anim.draw(in: c, frame: CGFloat(f)); c.restoreGState()
    }
    let ms = Date().timeIntervalSince(t0) * 1000 / Double(anim.frames)
    check(ms < 8, String(format: "\(st) : %.2f ms par image (200 pt)", ms))
}

// Les 30 expressions 3D (habillage Animé) : présentes, détourées, alignées.
let poses = ["joyeux", "salut", "enthousiaste", "sceptique", "question", "amour", "sanglots", "fache", "surpris",
             "emerveille", "cool", "endormi", "bisou", "baille", "etourdi", "idee", "triste", "inquiet", "clin-oeil",
             "rire", "boude", "taquin", "adore", "choque", "gene", "stresse", "determine", "pleure", "furieux", "dort"]
var orbTops: [Int] = []
var posesOK = 0
for p in poses {
    let url = dir.appendingPathComponent("budx-\(p).png")
    guard let src = CGImageSourceCreateWithURL(url as CFURL, nil), let img = CGImageSourceCreateImageAtIndex(src, 0, nil) else {
        check(false, "expression \(p) : illisible"); continue
    }
    let c = context(img.width, img.height)
    c.draw(img, in: CGRect(x: 0, y: 0, width: img.width, height: img.height))
    let bpr = c.bytesPerRow, px = c.data!.assumingMemoryBound(to: UInt8.self)
    func alpha(_ x: Int, _ y: Int) -> Int { Int(px[y * bpr + x * 4 + 3]) }
    let corners = [alpha(0, 0), alpha(img.width - 1, 0), alpha(0, img.height - 1), alpha(img.width - 1, img.height - 1)]
    // Le vert de fond ne doit plus apparaître : aucun pixel opaque nettement vert.
    var green = 0, opaque = 0
    for y in 0..<img.height { for x in 0..<img.width {
        let o = y * bpr + x * 4
        if px[o + 3] > 200 { opaque += 1; if Int(px[o + 1]) > Int(max(px[o], px[o + 2])) + 40 { green += 1 } }
    } }
    // Le haut des boules : première ligne avec du blanc opaque au centre.
    var top = -1
    for y in 0..<img.height where top < 0 {
        for x in (img.width / 2 - 50)..<(img.width / 2 + 50) where alpha(x, y) > 200 && px[y * bpr + x * 4] > 200 { top = y; break }
    }
    if p != "dort" { orbTops.append(top) }
    if img.width == 240 && img.height == 240 && corners.allSatisfy({ $0 == 0 }) && opaque > 12_000 && green < 40 { posesOK += 1 }
    else { check(false, "expression \(p) : \(img.width)×\(img.height), coins \(corners), \(opaque) opaques, \(green) verts") }
}
check(posesOK == poses.count, "\(posesOK)/\(poses.count) expressions détourées (fond transparent, sans vert)")
let spread = (orbTops.max() ?? 0) - (orbTops.min() ?? 0)
check(spread <= 12, "expressions alignées : haut des boules à \(orbTops.min() ?? 0)…\(orbTops.max() ?? 0) px")

// Ce qui est vérifié aussi : une courbe d'accélération et une valeur tenue.
check(abs(LottieProperty.ease(0.5, 0.333, 0, 0.667, 1) - 0.5) < 0.01, "courbe d'accélération symétrique : milieu à 0,5")
let held = LottieProperty(fixed: [], keys: [.init(t: 0, s: [1], e: [5], hold: true, outX: 0, outY: 0, inX: 1, inY: 1),
                                          .init(t: 10, s: [5], e: nil, hold: false, outX: 0, outY: 0, inX: 1, inY: 1)])
check(held.scalar(5) == 1 && held.scalar(12) == 5, "image clé tenue (h) respectée")

if let img = sheet.makeImage(), let d = CGImageDestinationCreateWithURL(sheetURL as CFURL, UTType.png.identifier as CFString, 1, nil) {
    CGImageDestinationAddImage(d, img, nil)
    CGImageDestinationFinalize(d)
    print("planche : \(sheetURL.path)")
    // Recopiée dans le journal : les artefacts ne sont pas toujours lisibles.
    if let png = try? Data(contentsOf: sheetURL) {
        print("PLANCHE-BASE64-DEBUT")
        let b = png.base64EncodedString()
        var i = b.startIndex
        while i < b.endIndex { let j = b.index(i, offsetBy: 120, limitedBy: b.endIndex) ?? b.endIndex; print(b[i..<j]); i = j }
        print("PLANCHE-BASE64-FIN")
    }
}
print(failed ? "DES TESTS LOTTIE ONT ÉCHOUÉ" : "TOUS LES TESTS LOTTIE SONT PASSÉS")
exit(failed ? 1 : 0)
