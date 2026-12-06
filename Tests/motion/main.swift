import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

// Test du corps de BUD (BudBodyMotion) : stabilité des ressorts, sauts
// avec écrasement à l'impact, sursaut, clignements, tassement d'entrée ;
// et une planche d'images réelles des expressions en mouvement.
//   motiontest <dossier Art> <planche.png>

setvbuf(stdout, nil, _IONBF, 0)
let args = CommandLine.arguments
let dir = URL(fileURLWithPath: args.count > 1 ? args[1] : "Art")
let out = URL(fileURLWithPath: args.count > 2 ? args[2] : "motion.png")
var failed = false
func check(_ ok: Bool, _ what: String) { print(ok ? "✓ \(what)" : "✕ ÉCHEC : \(what)"); if !ok { failed = true } }
let dt: CGFloat = 1.0 / 30

// ── La physique ──
let styles: [(BudBodyMotion.Style, String)] = [(.breathe, "respire"), (.bounce, "rebondit"), (.wave, "salue"), (.shake, "tremble"),
                                               (.pop, "sursaute"), (.sob, "sanglote"), (.sway, "dort"), (.wobble, "tournis")]
for (st, name) in styles {
    var b = BudBodyMotion(seed: 42)
    b.enter(st)
    var minSy: CGFloat = 9, maxSy: CGFloat = 0, maxDy: CGFloat = 0, maxDx: CGFloat = 0, maxRot: CGFloat = 0
    var airborne = 0, landings = 0, wasUp = false, finite = true, blinks = 0, wasClosed = false
    var entryDip: CGFloat = 9
    for i in 0..<240 {
        b.step(dt, look: 0.4 * sin(CGFloat(i) * 0.05), canBlink: true)
        let p = b.pose
        if !(p.dx.isFinite && p.dy.isFinite && p.rot.isFinite && p.sx.isFinite && p.sy.isFinite) { finite = false }
        minSy = min(minSy, p.sy); maxSy = max(maxSy, p.sy)
        maxDy = max(maxDy, p.dy); maxDx = max(maxDx, abs(p.dx)); maxRot = max(maxRot, abs(p.rot))
        if i < 6 { entryDip = min(entryDip, p.sy) }
        let up = p.dy > 1.5
        if up { airborne += 1 }
        if wasUp && !up { landings += 1 }
        wasUp = up
        if b.blink > 0.9 && !wasClosed { blinks += 1 }
        wasClosed = b.blink > 0.9
    }
    check(finite && minSy > 0.76 && maxSy < 1.26 && maxDx < 9 && maxRot < 0.3 && maxDy < 16,
          String(format: "%@ : stable (étirement %.3f…%.3f, saut %.1f, décalage %.1f, rotation %.3f)", name, minSy, maxSy, maxDy, maxDx, maxRot))
    if st != .pop { check(entryDip < 0.975, String(format: "%@ : tassement à l'entrée (%.3f)", name, entryDip)) }
    if st == .bounce {
        check(landings >= 6 && airborne > 50, "rebondit : \(landings) atterrissages, \(airborne) images en l'air sur 8 s")
        check(minSy < 0.93 && maxSy > 1.06, String(format: "rebondit : écrasé à l'impact (%.3f), étiré au décollage (%.3f)", minSy, maxSy))
    }
    if st == .pop { check(maxDy > 2, String(format: "sursaute : bond de %.1f", maxDy)) }
    if st == .sway { check(blinks == 0, "dort : ne cligne pas") }
    if st == .breathe { check(blinks >= 1 && blinks <= 6, "respire : \(blinks) clignements en 8 s") }
}
var nb = BudBodyMotion(seed: 7)
for _ in 0..<300 { nb.step(dt, canBlink: false) }
check(nb.blink == 0, "pas de clignement sur une pose sans yeux ouverts")

// ── Planche : les vraies expressions en mouvement ──
let space = CGColorSpace(name: CGColorSpace.sRGB)!
let eyes = BudEyes.load((try? Data(contentsOf: dir.appendingPathComponent("budx-eyes.json"))) ?? Data())
check(eyes.count >= 8, "repères des yeux : \(eyes.count) expressions qui clignent")
func image(_ n: String) -> CGImage? {
    guard let s = CGImageSourceCreateWithURL(dir.appendingPathComponent("budx-\(n).png") as CFURL, nil) else { return nil }
    return CGImageSourceCreateImageAtIndex(s, 0, nil)
}
let cell: CGFloat = 150, cols = 8
let rows: [(String, BudBodyMotion.Style, [Int])] = [
    ("salut", .breathe, []),            // clignements : images choisies plus bas
    ("rire", .bounce, Array(stride(from: 0, to: 64, by: 8))),
    ("surpris", .pop, [0, 2, 4, 6, 9, 13, 20, 30]),
    ("etourdi", .wobble, Array(stride(from: 0, to: 64, by: 8)))
]
let sheet = CGContext(data: nil, width: Int(cell) * cols, height: Int(cell) * rows.count, bitsPerComponent: 8, bytesPerRow: 0,
                      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
sheet.setFillColor(CGColor(srgbRed: 0.1, green: 0.11, blue: 0.12, alpha: 1))
sheet.fill(CGRect(x: 0, y: 0, width: sheet.width, height: sheet.height))
for (ri, row) in rows.enumerated() {
    guard let img = image(row.0) else { check(false, "image \(row.0)"); continue }
    var b = BudBodyMotion(seed: 3)
    b.enter(row.1)
    var frames: [(BudBodyMotion.Pose, CGFloat)] = []
    if row.2.isEmpty {
        // Ligne des yeux : on garde l'ouverture, puis chaque étape du premier clignement.
        var seen: [(BudBodyMotion.Pose, CGFloat)] = []
        for _ in 0..<300 {
            b.step(dt, canBlink: true)
            if b.blink > 0.02 || (seen.count < 2 && Int.random(in: 0..<20) == 0) { seen.append((b.pose, b.blink)) }
            if seen.count >= cols { break }
        }
        frames = Array(seen.prefix(cols))
    } else {
        for f in 0...row.2.max()! {
            b.step(dt, canBlink: false)
            if row.2.contains(f) { frames.append((b.pose, b.blink)) }
        }
    }
    for (ci, fr) in frames.enumerated() {
        let (p, blink) = fr
        // Même géométrie que BudSprite.drawPoses, en Y montant.
        let side = cell * 0.9, D = side * 1.08, unit = side / 100
        let footX = CGFloat(ci) * cell + cell / 2
        let footY = CGFloat(rows.count - 1 - ri) * cell + cell / 2 - D * 0.43
        sheet.saveGState()
        sheet.translateBy(x: footX + p.dx * unit, y: footY + p.dy * unit)
        sheet.rotate(by: p.rot)
        sheet.scaleBy(x: p.sx, y: p.sy)
        let r = CGRect(x: -D / 2, y: -D * 0.07, width: D, height: D)
        sheet.interpolationQuality = .high
        sheet.draw(img, in: r)
        if let e = eyes[row.0] {
            sheet.translateBy(x: r.minX, y: r.maxY)
            sheet.scaleBy(x: D / 240, y: -D / 240)
            BudEyes.drawLids(e, closed: blink, in: sheet)
        }
        sheet.restoreGState()
    }
}
if let img = sheet.makeImage(), let d = CGImageDestinationCreateWithURL(out as CFURL, UTType.png.identifier as CFString, 1, nil) {
    CGImageDestinationAddImage(d, img, nil)
    CGImageDestinationFinalize(d)
    if let png = try? Data(contentsOf: out) {
        print("PLANCHE-MOUVEMENT-BASE64-DEBUT")
        let b = png.base64EncodedString()
        var i = b.startIndex
        while i < b.endIndex { let j = b.index(i, offsetBy: 120, limitedBy: b.endIndex) ?? b.endIndex; print(b[i..<j]); i = j }
        print("PLANCHE-MOUVEMENT-BASE64-FIN")
    }
}
print(failed ? "DES TESTS DE MOUVEMENT ONT ÉCHOUÉ" : "TOUS LES TESTS DE MOUVEMENT SONT PASSÉS")
exit(failed ? 1 : 0)
