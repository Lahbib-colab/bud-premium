import Foundation
import CoreGraphics

// ═══════════════════════════════════════════════════════════
//  Le corps de BUD : un mouvement physique, pas une sinusoïde
//
//  Les 30 expressions sont des images fixes. Ce qui les rend vivantes
//  tient ici, en quelques ressorts et un peu de gravité :
//    • la respiration est asymétrique (on inspire plus vite qu'on
//      n'expire) et jamais tout à fait régulière ;
//    • le volume se conserve : s'étirer amincit, s'écraser élargit ;
//    • un saut part d'un accroupissement (anticipation), décolle étiré,
//      retombe par gravité et s'écrase à l'impact, d'autant plus fort
//      que la chute était rapide ;
//    • le poids passe d'un pied à l'autre, le corps penche vers le
//      curseur et suit avec un temps de retard (inertie) ;
//    • chaque changement d'expression commence par un petit tassement,
//      qui masque le passage d'une image à l'autre ;
//    • les yeux ouverts clignent, à intervalles irréguliers, parfois
//      deux fois de suite — fermeture rapide, réouverture plus lente.
//
//  CoreGraphics et Foundation seulement : la CI simule ce mouvement
//  et rend des images réelles des expressions qui bougent et clignent.
// ═══════════════════════════════════════════════════════════

/// Un œil ouvert d'une expression, et la peau qui l'entoure (toile 240 × 240, Y vers le bas).
struct BudEye: Codable {
    let x: CGFloat, y: CGFloat, rx: CGFloat, ry: CGFloat
    let skin: [CGFloat]
}

enum BudEyes {
    /// Les yeux de chaque expression, lus dans `budx-eyes.json`.
    static func load(_ data: Data) -> [String: [BudEye]] {
        (try? JSONDecoder().decode([String: [BudEye]].self, from: data)) ?? [:]
    }

    /// Dessine les paupières dans le repère de la toile (240 × 240, Y vers
    /// le bas) : elles descendent de `closed` (0 ouvert, 1 fermé) ; fermées,
    /// un trait courbe dit l'œil clos.
    static func drawLids(_ eyes: [BudEye], closed: CGFloat, in ctx: CGContext) {
        guard closed > 0.02 else { return }
        for e in eyes {
            let s = e.skin
            let skin = CGColor(srgbRed: s.first ?? 0.93, green: s.count > 1 ? s[1] : 0.93, blue: s.count > 2 ? s[2] : 0.95, alpha: 1)
            let light = CGColor(srgbRed: min(1, (s.first ?? 0.93) + 0.04), green: min(1, (s.count > 1 ? s[1] : 0.93) + 0.04),
                                blue: min(1, (s.count > 2 ? s[2] : 0.95) + 0.04), alpha: 1)
            let eye = CGRect(x: e.x - e.rx, y: e.y - e.ry, width: e.rx * 2, height: e.ry * 2)
            ctx.saveGState()
            ctx.addEllipse(in: eye)
            ctx.clip()
            // La paupière descend du haut de l'œil, bord légèrement arrondi.
            let bottom = eye.minY + eye.height * min(1, closed * 1.08)
            let lid = CGMutablePath()
            lid.move(to: CGPoint(x: eye.minX - 2, y: eye.minY - 2))
            lid.addLine(to: CGPoint(x: eye.maxX + 2, y: eye.minY - 2))
            lid.addLine(to: CGPoint(x: eye.maxX + 2, y: bottom - e.ry * 0.18))
            lid.addQuadCurve(to: CGPoint(x: eye.minX - 2, y: bottom - e.ry * 0.18),
                             control: CGPoint(x: e.x, y: bottom + e.ry * 0.22))
            lid.closeSubpath()
            ctx.addPath(lid)
            ctx.clip()
            if let g = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: [light, skin] as CFArray,
                                  locations: [0, 1]) {
                ctx.drawLinearGradient(g, start: CGPoint(x: e.x, y: eye.minY), end: CGPoint(x: e.x, y: eye.maxY), options: [])
            }
            ctx.restoreGState()
            // Le bord de la paupière : une ombre fine, puis le trait de l'œil clos.
            let edge = min(1, max(0, (closed - 0.55) / 0.45))
            if edge > 0 {
                ctx.saveGState()
                ctx.setStrokeColor(CGColor(srgbRed: 0.16, green: 0.16, blue: 0.20, alpha: 0.85 * edge))
                ctx.setLineWidth(max(1.4, e.rx * 0.22))
                ctx.setLineCap(.round)
                let y = e.y + e.ry * 0.25
                ctx.move(to: CGPoint(x: e.x - e.rx * 0.85, y: y - e.ry * 0.08))
                ctx.addQuadCurve(to: CGPoint(x: e.x + e.rx * 0.85, y: y - e.ry * 0.08),
                                 control: CGPoint(x: e.x, y: y + e.ry * 0.38))
                ctx.strokePath()
                ctx.restoreGState()
            }
        }
    }
}

struct BudBodyMotion {
    /// La façon de bouger d'une expression.
    enum Style { case breathe, bounce, wave, shake, pop, sob, sway, wobble }

    /// La transformation à appliquer, autour des pieds : décalages en
    /// centièmes de la taille (y vers le haut), rotation en radians,
    /// étirements (1 = repos).
    struct Pose { var dx: CGFloat; var dy: CGFloat; var rot: CGFloat; var sx: CGFloat; var sy: CGFloat }

    private(set) var style: Style = .breathe
    private(set) var t: CGFloat = 0
    private var since: CGFloat = 0
    // Ressorts : hauteur et vitesse de saut, écrasement, inclinaison, décalage.
    private var y: CGFloat = 0, vy: CGFloat = 0
    private var sq: CGFloat = 0, vsq: CGFloat = 0
    private var lean: CGFloat = 0, vlean: CGFloat = 0
    private var dx: CGFloat = 0, vdx: CGFloat = 0
    private var tremor: CGFloat = 0
    // Les événements à venir.
    private var nextHop: CGFloat = 0.4
    private var crouchUntil: CGFloat = -1
    private var nextHiccup: CGFloat = 0.3
    private var burstUntil: CGFloat = 0, nextBurst: CGFloat = 0
    private var nextBlink: CGFloat = 1.6
    private var blinkStart: CGFloat = -10
    private var secondBlink = false
    private var breathPeriod: CGFloat = 3.4
    private var breathPhase: CGFloat = 0
    private var rng: UInt64

    /// Les yeux se ferment (0 ouvert, 1 fermé).
    private(set) var blink: CGFloat = 0

    init(seed: UInt64 = UInt64.random(in: 1...UInt64.max)) { rng = seed | 1 }

    /// Un nombre pseudo-aléatoire dans [a, b] (graine fixe en test).
    private mutating func rand(_ a: CGFloat, _ b: CGFloat) -> CGFloat {
        rng ^= rng << 13; rng ^= rng >> 7; rng ^= rng << 17
        return a + (b - a) * CGFloat(rng % 1_000_000) / 1_000_000
    }

    /// Une nouvelle expression : un petit tassement (qui masque le passage
    /// d'une image à l'autre), puis l'élan propre à la pose.
    mutating func enter(_ s: Style) {
        style = s
        since = t
        vsq -= 1.4
        switch s {
        case .pop:
            vy = max(vy, 72)            // sursaut
            vsq += 2.6
            tremor = 1
        case .bounce:
            nextHop = t + 0.12
        case .sob:
            nextHiccup = t + 0.25
        case .shake:
            burstUntil = t + 0.55
            nextBurst = t + rand(1.3, 2.0)
        default:
            break
        }
        breathPeriod = s == .sway ? 4.8 : (s == .bounce ? 2.2 : 3.4)
    }

    /// Avance de `dt` secondes. `look` : -1…1, le curseur à gauche ou à
    /// droite ; `canBlink` : la pose a des yeux ouverts.
    mutating func step(_ dt: CGFloat, look: CGFloat = 0, canBlink: Bool = true) {
        // Deux sous-pas : les ressorts raides restent stables à 30 i/s.
        let h = dt / 2
        for _ in 0..<2 { substep(h, look: look) }
        updateBlink(canBlink: canBlink && style != .sway)
    }

    private mutating func substep(_ dt: CGFloat, look: CGFloat) {
        t += dt
        let u = t - since
        let tau = 2 * CGFloat.pi

        // Respiration : inspiration rapide, expiration lente, rythme qui flotte.
        breathPhase += dt / breathPeriod * (1 + 0.08 * sin(t * 0.37) + 0.05 * sin(t * 0.91 + 1))
        let p = breathPhase.truncatingRemainder(dividingBy: 1)
        func smooth(_ x: CGFloat) -> CGFloat { x * x * (3 - 2 * x) }
        let breath = p < 0.4 ? smooth(p / 0.4) : 1 - smooth((p - 0.4) / 0.6)
        let amp: CGFloat = style == .sway ? 0.034 : (style == .breathe || style == .wave ? 0.020 : 0.012)

        // Cibles des ressorts.
        var sqTarget = amp * (breath - 0.5) * 2
        var leanTarget = look * 0.045 + 0.007 * sin(t * 0.53) + 0.004 * sin(t * 1.37 + 2)   // le poids qui change de pied
        var dxTarget = look * 1.1 + 0.5 * sin(t * 0.41)

        switch style {
        case .wave:
            leanTarget += 0.075 * sin(tau * 1.5 * u)
        case .sway:
            leanTarget += 0.045 * sin(tau * u / 5.2)
            dxTarget += 0.8 * sin(tau * u / 5.2 - 0.6)
        case .wobble:
            // Le tournis : le corps décrit un cercle, la tête suit en retard.
            let w = tau * 1.05 * u
            dxTarget += 2.2 * cos(w)
            leanTarget += 0.12 * sin(w - 0.5)
            sqTarget += 0.02 * sin(2 * w)
        case .shake:
            if t >= nextBurst { burstUntil = t + rand(0.35, 0.6); nextBurst = t + rand(1.2, 2.2) }
            let on: CGFloat = t < burstUntil ? 1 : 0
            tremor += (on - tremor) * min(1, dt * 18)
            sqTarget -= 0.025 * tremor   // le corps se raidit, tassé
        case .pop:
            tremor *= exp(-dt * 2.2)
        case .sob:
            if t >= nextHiccup {
                // Un hoquet : petite secousse vers le haut puis tassement.
                vsq -= 1.1
                vy += 22
                nextHiccup = t + rand(0.32, 0.7)
            }
        case .bounce:
            if y <= 0 && vy <= 0 {
                if crouchUntil < 0 && t >= nextHop {
                    crouchUntil = t + 0.075     // anticipation : on s'accroupit d'abord
                    vsq -= 1.8
                } else if crouchUntil >= 0 && t >= crouchUntil {
                    crouchUntil = -1
                    vy = 92 * rand(0.82, 1.18)   // décollage, étiré
                    vsq += 2.6
                }
            }
        case .breathe:
            break
        }

        // Gravité et sol : la chute se termine par un écrasement.
        if y > 0 || vy > 0 {
            vy -= 880 * dt
            y += vy * dt
            if y <= 0 {
                let impact = -vy
                y = 0; vy = 0
                vsq -= impact * 0.026
                nextHop = t + rand(0.1, 0.32)
            }
        }

        // Ressorts amortis (sous-amortis : un peu de « gelée »).
        func spring(_ x: inout CGFloat, _ v: inout CGFloat, _ target: CGFloat, _ k: CGFloat, _ zeta: CGFloat) {
            let c = 2 * zeta * sqrt(k)
            v += ((target - x) * k - v * c) * dt
            x += v * dt
        }
        spring(&sq, &vsq, sqTarget, 260, 0.38)
        spring(&lean, &vlean, leanTarget, 55, 0.55)
        spring(&dx, &vdx, dxTarget, 40, 0.75)
        sq = max(-0.22, min(0.22, sq))
    }

    private mutating func updateBlink(canBlink: Bool) {
        guard canBlink else { blink = 0; nextBlink = max(nextBlink, t + 0.8); return }
        if t >= nextBlink && t - blinkStart > 0.4 {
            blinkStart = t
            secondBlink = rand(0, 1) < 0.18
            nextBlink = t + (secondBlink ? 0.32 : rand(2.4, 5.8))
        }
        // Fermeture en 60 ms, tenue 30 ms, réouverture en 110 ms.
        let a = t - blinkStart
        if a < 0.06 { blink = a / 0.06 }
        else if a < 0.09 { blink = 1 }
        else if a < 0.20 { let k = (a - 0.09) / 0.11; blink = 1 - k * k * (3 - 2 * k) }
        else { blink = 0 }
    }

    /// La transformation du moment. Le volume est conservé : étiré en
    /// hauteur, le corps s'amincit d'autant.
    var pose: Pose {
        let tau = 2 * CGFloat.pi
        let shiver = tremor * (1.2 * sin(tau * 11 * t) + 0.6 * sin(tau * 17.3 * t + 1))
        let sy = 1 + sq
        let sx = 1 / sqrt(max(0.5, sy))
        let lift = max(0, sq) * 2      // en s'étirant, le corps monte un peu
        return Pose(dx: dx + shiver, dy: y + lift, rot: lean + tremor * 0.012 * sin(tau * 13 * t), sx: sx, sy: sy)
    }
}
