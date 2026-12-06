import Foundation
import CoreGraphics

// ═══════════════════════════════════════════════════════════
//  L'avatar de BUD — le modèle
//
//  Ce que BUD montre et pourquoi, sans rien dessiner : les
//  états, leur priorité, la pose 3D de chacun, la machine à
//  états qui tranche entre plusieurs sources, et la géométrie
//  des yeux vectoriels posés sur les poses 3D.
//
//  Foundation et CoreGraphics seulement : la CI compile ce
//  fichier seul, fait tourner la machine à états et rend une
//  planche réelle des états, yeux compris.
//
//  Le rendu hybride : le corps reste le personnage 3D (les
//  poses `budx-*`), les yeux sont des calques vectoriels posés
//  exactement sur les yeux peints. Ils peuvent alors suivre le
//  curseur, cligner, se dilater ou sourire, dans toutes les
//  poses qui ont les yeux ouverts — et au repos (`joyeux`),
//  dont les yeux peints en « ^ ^ » sont recouverts d'un fondu
//  de peau puis remplacés par des yeux ouverts.
// ═══════════════════════════════════════════════════════════

enum BudAvatarState: String, CaseIterable {
    case idle, hover, curious, dragTarget, thinking, alert, success, music, sleep

    /// Qui l'emporte quand plusieurs choses arrivent en même temps.
    var priority: Int {
        switch self {
        case .alert: return 8
        case .dragTarget: return 7
        case .success: return 6
        case .thinking: return 5
        case .curious: return 4
        case .hover: return 3
        case .music: return 2
        case .sleep: return 1
        case .idle: return 0
        }
    }

    /// La pose 3D de l'état (nom de fichier `budx-<pose>.png`).
    var pose: String {
        switch self {
        case .idle, .hover: return "joyeux"
        case .curious: return "question"
        case .dragTarget: return "emerveille"
        case .thinking: return "sceptique"
        case .alert: return "choque"
        case .success: return "rire"
        case .music: return "cool"
        case .sleep: return "dort"
        }
    }

    /// La couleur du halo (sRGB), ou nil : pas de halo.
    var halo: (CGFloat, CGFloat, CGFloat)? {
        switch self {
        case .alert: return (1.0, 0.62, 0.18)         // ambre
        case .dragTarget: return (0.30, 0.86, 0.80)   // l'accent de BUD
        case .thinking: return (0.36, 0.62, 1.0)      // bleu « en cours »
        case .success: return (0.36, 0.86, 0.52)      // vert
        case .music: return (0.78, 0.48, 1.0)         // violet
        case .curious: return (0.30, 0.86, 0.80)
        case .idle, .hover, .sleep: return nil
        }
    }

    /// Respiration : période (s) et amplitude de l'échelle verticale.
    var breath: (period: Double, amplitude: CGFloat) {
        switch self {
        case .sleep: return (5.6, 0.03)
        case .thinking: return (2.6, 0.015)
        case .alert: return (1.6, 0.015)
        default: return (3.4, 0.02)
        }
    }

    /// Les paupières au repos (0 ouvert, 1 fermé).
    var lidRest: CGFloat {
        switch self {
        case .sleep: return 0.62
        case .thinking: return 0.18
        default: return 0
        }
    }

    /// Les pupilles : 1 normal, plus grand = dilaté.
    var pupil: CGFloat {
        switch self {
        case .dragTarget: return 1.30
        case .curious, .hover: return 1.12
        case .alert: return 0.82
        default: return 1
        }
    }

    /// Le regard s'ouvre (étirement vertical de l'œil).
    var eyeOpen: CGFloat {
        switch self {
        case .hover, .curious: return 1.10
        case .dragTarget, .alert: return 1.14
        default: return 1
        }
    }

    /// Les états où BUD cligne.
    var blinks: Bool { self != .sleep && self != .success && self != .music }

    /// Les états qui suivent le curseur du regard.
    var followsCursor: Bool {
        switch self {
        case .idle, .hover, .curious, .dragTarget, .alert, .music: return true
        default: return false
        }
    }

    /// Pour la lecture d'écran.
    var label: String {
        switch self {
        case .idle: return "au repos"
        case .hover: return "attentif"
        case .curious: return "curieux"
        case .dragTarget: return "prêt à recevoir le fichier"
        case .thinking: return "au travail"
        case .alert: return "en alerte"
        case .success: return "content, c'est réussi"
        case .music: return "écoute de la musique"
        case .sleep: return "en veille"
        }
    }
}

// ─────────────────────────────────────────────────────────
//  La machine à états
//
//  Trois sortes d'entrées :
//    · des états tenus par une source tant qu'elle le dit
//      (« agents » → au travail, « drop » → fichier au-dessus,
//      « security » → alerte jusqu'à validation) ;
//    · des impulsions qui expirent seules (réussite, curiosité,
//      humeur passagère d'un module) ;
//    · deux fonds : la musique et la nuit.
//  L'état affiché est celui de plus haute priorité. Une humeur
//  passagère peut aussi imposer sa pose (triste, fâché…) sans
//  changer l'état.
// ─────────────────────────────────────────────────────────

struct BudAvatarMachine {
    private(set) var holds: [String: BudAvatarState] = [:]
    private(set) var active: (state: BudAvatarState, pose: String?, until: Date)?
    var music = false
    var sleep = false

    mutating func hold(_ s: BudAvatarState?, source: String) {
        if let s = s { holds[source] = s } else { holds[source] = nil }
    }

    mutating func pulse(_ s: BudAvatarState, pose: String? = nil, for seconds: TimeInterval, now: Date = Date()) {
        // Une alerte en cours n'est pas effacée par une humeur plus légère ;
        // le reste se remplace : la dernière nouvelle est la bonne.
        if let p = active, p.until > now, p.state == .alert, s != .alert { return }
        active = (s, pose, now.addingTimeInterval(seconds))
    }

    mutating func clearPulse() { active = nil }

    /// L'état et la pose à montrer maintenant.
    func current(now: Date = Date()) -> (state: BudAvatarState, pose: String) {
        // La musique réveille BUD : elle passe devant la veille.
        var best: BudAvatarState = music ? .music : (sleep ? .sleep : .idle)
        var pose: String?
        for s in holds.values where s.priority > best.priority { best = s }
        if let p = active, p.until > now, p.state.priority >= best.priority {
            best = p.state
            pose = p.pose
        }
        return (best, pose ?? best.pose)
    }

    /// La prochaine échéance d'impulsion (pour réveiller l'affichage).
    func nextExpiry(now: Date = Date()) -> Date? {
        guard let p = active, p.until > now else { return nil }
        return p.until
    }
}

// ─────────────────────────────────────────────────────────
//  Les yeux vectoriels
//
//  Toile 240 × 240, Y vers le bas (celle de `budx-eyes.json`).
//  Coordonnées locales d'un œil : centrées sur l'œil.
// ─────────────────────────────────────────────────────────

enum BudAvatarEyes {
    /// `joyeux` a les yeux peints fermés (« ^ ^ ») : mesurés sur
    /// l'image, ils sont recouverts d'un fondu de peau, puis remplacés
    /// par des yeux ouverts de la taille des autres poses.
    static let joyeux: [BudEye] = [
        BudEye(x: 106, y: 109.5, rx: 9, ry: 11, skin: [0.831, 0.827, 0.849]),
        BudEye(x: 139, y: 109.5, rx: 9, ry: 11, skin: [0.808, 0.804, 0.824]),
    ]

    /// Les poses dont les yeux peints doivent être recouverts.
    static let covered: Set<String> = ["joyeux"]

    /// Les yeux d'une pose, ou nil (yeux peints conservés : lunettes,
    /// sommeil, rire…).
    static func eyes(for pose: String, table: [String: [BudEye]]) -> [BudEye]? {
        if pose == "joyeux" { return joyeux }
        return table[pose]
    }

    /// Le fondu de peau qui recouvre un œil peint : demi-axes.
    static func patchRadii(_ e: BudEye) -> CGSize {
        CGSize(width: e.rx * 1.85, height: e.ry * 1.18)
    }

    /// Le globe de l'œil, un rien plus grand que l'œil peint pour en
    /// cacher le liseré.
    static func ball(_ e: BudEye) -> CGRect {
        CGRect(x: -e.rx - 0.6, y: -e.ry - 0.6, width: (e.rx + 0.6) * 2, height: (e.ry + 0.6) * 2)
    }

    /// La pupille, autour de son centre.
    static func pupil(_ e: BudEye) -> CGRect {
        CGRect(x: -e.rx * 0.5, y: -e.ry * 0.5, width: e.rx, height: e.ry)
    }

    /// Le grand reflet (en haut à gauche) et le petit (en bas à droite).
    static func glints(_ e: BudEye) -> (CGRect, CGRect) {
        let big = CGRect(x: -e.rx * 0.62, y: -e.ry * 0.66, width: e.rx * 0.64, height: e.ry * 0.52)
        let r = e.rx * 0.17
        let small = CGRect(x: e.rx * 0.30 - r, y: e.ry * 0.34 - r, width: r * 2, height: r * 2)
        return (big, small)
    }

    /// Décalage de la pupille pour un regard (gx, gy) ∈ [-1, 1]
    /// (gy vers le haut), et celui des reflets (parallaxe).
    static func gazeOffset(_ e: BudEye, gx: CGFloat, gy: CGFloat) -> (pupil: CGPoint, glint: CGPoint) {
        // Le regard est borné au disque unité : en diagonale, la pupille
        // ne va pas plus loin que de face, et ne sort jamais du globe.
        var x = gx, y = gy
        let n = (x * x + y * y).squareRoot()
        if n > 1 { x /= n; y /= n }
        return (CGPoint(x: x * e.rx * 0.30, y: -y * e.ry * 0.26),
                CGPoint(x: x * e.rx * 0.12, y: -y * e.ry * 0.10))
    }

    /// La paupière : la peau au-dessus d'une lisière courbe, en
    /// coordonnées locales (lisière en y = 0).
    static func lidPath(_ e: BudEye) -> CGPath {
        let w = e.rx * 1.6, h = e.ry * 3
        let p = CGMutablePath()
        p.move(to: CGPoint(x: -w, y: -h))
        p.addLine(to: CGPoint(x: w, y: -h))
        p.addLine(to: CGPoint(x: w, y: 0))
        p.addQuadCurve(to: CGPoint(x: -w, y: 0), control: CGPoint(x: 0, y: e.ry * 0.40))
        p.closeSubpath()
        return p
    }

    /// Position verticale de la lisière pour une fermeture `c` (0…1).
    static func lidY(_ e: BudEye, closed c: CGFloat) -> CGFloat {
        let open = -e.ry * 1.30, shut = e.ry * 1.05
        return open + (shut - open) * max(0, min(1, c))
    }

    /// Le trait de l'œil clos (sourire vers le bas).
    static func lashPath(_ e: BudEye) -> CGPath {
        let p = CGMutablePath()
        let y = e.ry * 0.22
        p.move(to: CGPoint(x: -e.rx * 0.9, y: y - e.ry * 0.10))
        p.addQuadCurve(to: CGPoint(x: e.rx * 0.9, y: y - e.ry * 0.10), control: CGPoint(x: 0, y: y + e.ry * 0.42))
        return p
    }

    /// Les sourcils d'alerte, en coordonnées de la toile : relevés vers
    /// l'intérieur, le regard inquiet de quelqu'un qui a vu quelque chose.
    static func browsPath(_ eyes: [BudEye]) -> CGPath {
        let p = CGMutablePath()
        guard eyes.count >= 2 else { return p }
        let mid = (eyes[0].x + eyes[1].x) / 2
        for e in eyes {
            let inward: CGFloat = e.x < mid ? 1 : -1
            let outer = CGPoint(x: e.x - inward * e.rx * 1.05, y: e.y - e.ry * 1.42)
            let inner = CGPoint(x: e.x + inward * e.rx * 0.85, y: e.y - e.ry * 1.86)
            p.move(to: outer)
            p.addQuadCurve(to: inner, control: CGPoint(x: e.x, y: e.y - e.ry * 1.78))
        }
        return p
    }
}
