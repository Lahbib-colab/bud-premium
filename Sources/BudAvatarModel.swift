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
    case idle, hover, curious, dragTarget, thinking, alert, success, music, sleep, listening

    /// Qui l'emporte quand plusieurs choses arrivent en même temps.
    var priority: Int {
        switch self {
        case .alert: return 9
        case .dragTarget: return 8
        case .success: return 7
        case .listening: return 6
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
        case .idle, .hover, .listening: return "joyeux"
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
        case .listening: return (0.36, 0.76, 1.0)     // ondes sonores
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
        case .curious, .hover, .listening: return 1.12
        case .alert: return 0.82
        default: return 1
        }
    }

    /// Le regard s'ouvre (étirement vertical de l'œil).
    var eyeOpen: CGFloat {
        switch self {
        case .hover, .curious, .listening: return 1.10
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
        case .listening: return "écoute la musique pour l'identifier"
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

// ═══════════════════════════════════════════════════════════
//  La danse
//
//  BUD danse selon le genre du morceau et à son tempo. Le genre
//  vient de Musique (`genre` du morceau, ou de la notification
//  qu'elle diffuse) ; le tempo, de la balise BPM du morceau
//  quand elle existe, sinon du tempo typique du genre. Le temps
//  fort est calé sur la position de lecture : le premier temps
//  tombe au début du morceau.
//
//  Ce que BUD ne fait pas : écouter le son. Une vraie détection
//  des temps demanderait de capter l'audio du Mac (autorisation
//  d'enregistrement, macOS 13 au moins). Le tempo d'un morceau
//  sans balise est donc celui de son genre, pas le sien.
//
//  Une chorégraphie est faite de canaux — balancement, rebond,
//  glissé, écrasement, halo — chacun avec son cycle en temps et
//  ses valeurs, réparties régulièrement sur le cycle. La valeur
//  d'indice 0 tombe sur un temps fort ; la dernière égale la
//  première, pour que la boucle ne saute pas.
// ═══════════════════════════════════════════════════════════

enum BudDanceStyle: String, CaseIterable {
    case pop, electro, hiphop, rock, latin, reggae, jazz, classical, chill

    /// Le genre de Musique → un style. Les mots les plus précis passent
    /// d'abord : « dancehall » est du reggae avant d'être de la danse,
    /// « trip-hop » est calme avant d'être du hip-hop.
    static func from(genre: String) -> BudDanceStyle {
        let g = genre.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "fr_FR"))
            .lowercased()
        guard !g.trimmingCharacters(in: .whitespaces).isEmpty else { return .pop }
        let table: [(BudDanceStyle, [String])] = [
            (.chill, ["trip-hop", "trip hop", "lo-fi", "lofi", "ambient", "ambiance", "chill", "relax", "meditation",
                      "sleep", "easy listening", "acoustic", "acoustique", "folk", "new age"]),
            (.reggae, ["reggae", "dancehall", "ska", "roots"]),
            (.jazz, ["jazz", "soul", "blues", "funk", "r&b", "rnb", "r'n'b", "gospel", "swing", "motown", "bossa"]),
            (.hiphop, ["hip-hop", "hip hop", "hiphop", "rap", "trap", "grime", "drill"]),
            (.latin, ["latin", "latino", "salsa", "reggaeton", "bachata", "cumbia", "samba", "tango", "flamenco",
                      "kizomba", "zouk", "afro", "merengue", "kompa", "compas", "rai", "brazil", "bresil", "mpb"]),
            (.rock, ["rock", "metal", "punk", "grunge", "hardcore", "alternative", "alternatif", "emo"]),
            (.electro, ["electro", "electronic", "electronique", "dance", "house", "techno", "edm", "trance",
                        "dubstep", "drum", "dnb", "disco", "club", "garage", "hardstyle"]),
            (.classical, ["classique", "classical", "opera", "baroque", "orchestr", "symphon", "soundtrack",
                          "bande originale", "film", "piano", "instrumental", "chamber"]),
        ]
        // « reggaeton » est latino avant d'être du reggae ; « dub » seul est
        // du reggae, « dubstep » de l'électro.
        if g.contains("reggaeton") { return .latin }
        if g.contains("dub") && !g.contains("dubstep") { return .reggae }
        for (style, words) in table where words.contains(where: { g.contains($0) }) { return style }
        return .pop
    }

    var label: String {
        switch self {
        case .pop: return "pop"
        case .electro: return "électro"
        case .hiphop: return "hip-hop"
        case .rock: return "rock"
        case .latin: return "latino"
        case .reggae: return "reggae"
        case .jazz: return "jazz & soul"
        case .classical: return "classique"
        case .chill: return "chill"
        }
    }

    /// Le tempo typique du genre, quand le morceau n'en dit rien.
    var typicalBPM: Double {
        switch self {
        case .pop: return 116
        case .electro: return 124
        case .hiphop: return 92
        case .rock: return 132
        case .latin: return 100
        case .reggae: return 76
        case .jazz: return 104
        case .classical: return 72
        case .chill: return 84
        }
    }

    /// Plage où BUD danse confortablement : un tempo noté au double ou à
    /// la moitié (fréquent dans les balises) y est ramené.
    var comfortableBPM: ClosedRange<Double> {
        switch self {
        case .pop: return 88...140
        case .electro: return 108...152
        case .hiphop: return 72...112
        case .rock: return 96...184
        case .latin: return 84...132
        case .reggae: return 60...100
        case .jazz: return 76...144
        case .classical: return 48...100
        case .chill: return 60...104
        }
    }

    var pose: String {
        switch self {
        case .pop: return "enthousiaste"
        case .electro: return "cool"
        case .hiphop: return "taquin"
        case .rock: return "determine"
        case .latin: return "rire"
        case .reggae, .classical, .chill: return "joyeux"
        case .jazz: return "clin-oeil"
        }
    }

    /// Les yeux fermés de qui se laisse porter.
    var eyesClosed: Bool { self == .reggae || self == .classical || self == .chill }

    /// La couleur du halo.
    var halo: (CGFloat, CGFloat, CGFloat) {
        switch self {
        case .pop: return (1.0, 0.45, 0.72)
        case .electro: return (0.30, 0.86, 1.0)
        case .hiphop: return (1.0, 0.78, 0.25)
        case .rock: return (1.0, 0.36, 0.26)
        case .latin: return (1.0, 0.56, 0.22)
        case .reggae: return (0.42, 0.86, 0.36)
        case .jazz: return (0.95, 0.68, 0.36)
        case .classical: return (0.72, 0.66, 1.0)
        case .chill: return (0.48, 0.74, 0.96)
        }
    }

    /// La chorégraphie.
    var moves: [BudDanceChannel] {
        typealias C = BudDanceChannel
        switch self {
        case .pop:
            // Pas chassé : un temps à gauche, un temps à droite, un petit
            // plié sur chaque temps.
            return [C(.sway, beats: 2, [-0.07, 0, 0.07, 0, -0.07]),
                    C(.slide, beats: 2, [-0.03, 0, 0.03, 0, -0.03]),
                    C(.bob, beats: 1, [-0.03, 0.008, -0.03]),
                    C(.squash, beats: 1, [0.95, 1.02, 0.95]),
                    C(.halo, beats: 1, [1, 0.55, 1])]
        case .electro:
            // Il saute sur place : en l'air entre deux temps, retombe
            // écrasé sur le temps ; un quart de tour tous les deux temps.
            return [C(.bob, beats: 1, [0, 0.075, 0], sharp: true),
                    C(.squash, beats: 1, [0.88, 1.07, 0.88], sharp: true),
                    C(.sway, beats: 4, [0, 0.06, 0, -0.06, 0]),
                    C(.halo, beats: 1, [1, 0.3, 1], sharp: true)]
        case .hiphop:
            // Hochement de tête sur le temps, déhanché lent sur quatre.
            return [C(.squash, beats: 1, [0.92, 0.97, 1.0, 0.97, 0.92]),
                    C(.bob, beats: 1, [-0.03, -0.012, 0, -0.012, -0.03]),
                    C(.sway, beats: 4, [-0.045, 0.045, -0.045]),
                    C(.slide, beats: 4, [-0.02, 0.02, -0.02]),
                    C(.halo, beats: 1, [1, 0.5, 1])]
        case .rock:
            // Il secoue la tête : d'un côté à l'autre, sec, à chaque temps.
            return [C(.sway, beats: 2, [-0.12, 0.12, -0.12], sharp: true),
                    C(.bob, beats: 1, [-0.035, 0.015, -0.035], sharp: true),
                    C(.squash, beats: 1, [0.9, 1.04, 0.9], sharp: true),
                    C(.halo, beats: 1, [1, 0.35, 1], sharp: true)]
        case .latin:
            // Les hanches : glissé d'un côté à l'autre, le haut du corps en
            // contrepoint, un petit plié sur le contretemps.
            return [C(.slide, beats: 2, [-0.045, 0.045, -0.045]),
                    C(.sway, beats: 2, [0.05, -0.05, 0.05]),
                    C(.bob, beats: 1, [0, -0.02, 0, -0.02, 0]),
                    C(.halo, beats: 1, [1, 0.6, 1])]
        case .reggae:
            // Le skank : on plie sur le contretemps, nonchalant.
            return [C(.bob, beats: 1, [0.01, -0.03, 0.01]),
                    C(.squash, beats: 1, [1.0, 0.95, 1.0]),
                    C(.sway, beats: 4, [-0.05, 0.05, -0.05]),
                    C(.halo, beats: 2, [1, 0.6, 1])]
        case .jazz:
            // Balancement souple sur quatre temps, claquement sur le 2 et le 4.
            return [C(.sway, beats: 4, [-0.06, 0.06, -0.06]),
                    C(.slide, beats: 4, [-0.02, 0.02, -0.02]),
                    C(.squash, beats: 2, [1.0, 1.0, 0.95, 1.0, 1.0]),
                    C(.halo, beats: 2, [0.7, 0.7, 1, 0.7, 0.7])]
        case .classical:
            // Il flotte, yeux fermés, comme un chef qui écoute.
            return [C(.bob, beats: 4, [0, 0.03, 0]),
                    C(.sway, beats: 8, [-0.04, 0.04, -0.04]),
                    C(.halo, beats: 4, [0.75, 1, 0.75])]
        case .chill:
            // Il se berce.
            return [C(.sway, beats: 4, [-0.035, 0.035, -0.035]),
                    C(.bob, beats: 2, [0, -0.012, 0]),
                    C(.halo, beats: 4, [0.7, 1, 0.7])]
        }
    }
}

/// Un canal de chorégraphie : sur `beats` temps, des valeurs réparties
/// régulièrement (la première sur le temps fort, la dernière égale à la
/// première). Balancement en radians ; rebond et glissé en fraction de la
/// taille de BUD ; écrasement en échelle verticale ; halo en opacité.
struct BudDanceChannel {
    enum Kind { case sway, bob, slide, squash, halo }
    let kind: Kind
    let beats: Int
    let values: [CGFloat]
    /// Mouvement sec (frappe sur le temps) plutôt que souple.
    let sharp: Bool

    init(_ kind: Kind, beats: Int, _ values: [CGFloat], sharp: Bool = false) {
        self.kind = kind
        self.beats = beats
        self.values = values
        self.sharp = sharp
    }

    /// Durée du cycle à ce tempo.
    func duration(bpm: Double) -> Double { Double(beats) * 60 / bpm }
}

enum BudTempo {
    /// Le tempo de danse : la balise BPM du morceau si elle est plausible,
    /// ramenée dans la plage du style (moitié, double) ; sinon le tempo
    /// typique du genre.
    static func resolve(tag: Int, style: BudDanceStyle) -> (bpm: Double, fromTag: Bool) {
        guard tag >= 30 && tag <= 300 else { return (style.typicalBPM, false) }
        var b = Double(tag)
        let r = style.comfortableBPM
        while b > r.upperBound { b /= 2 }
        while b < r.lowerBound { b *= 2 }
        // Une plage trop étroite pour ce tempo : on garde le plus proche.
        if !r.contains(b) { b = min(max(b, r.lowerBound), r.upperBound) }
        return (b, true)
    }
}
