import Foundation
import CoreGraphics
import ImageIO

// Les 30 expressions 3D de BUD (Art/budx-*.png), seul habillage depuis
// 26.59 : présentes, détourées, alignées.
//   posetest <dossier Art>

setvbuf(stdout, nil, _IONBF, 0)
let args = CommandLine.arguments
let dir = URL(fileURLWithPath: args.count > 1 ? args[1] : "Art")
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


print(failed ? "DES EXPRESSIONS SONT EN DÉFAUT" : "LES 30 EXPRESSIONS SONT BONNES")
exit(failed ? 1 : 0)
