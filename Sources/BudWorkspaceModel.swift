import Foundation
import CoreGraphics

// ═══════════════════════════════════════════════════════════
//  BUD Workspace — le modèle
//
//  Ce que le plan de travail plein écran sait, sans rien
//  dessiner : où sont les cartes, quels câbles les relient,
//  quels agents sont actifs, quel profil est appliqué, quel
//  point de couleur dit l'état de chacun — et comment lire ce
//  que répond un serveur IMAP en IDLE.
//
//  Foundation et CoreGraphics seulement : la CI vérifie la
//  grille, le seuil de glissement, l'interdiction des boucles,
//  le test de clic sur un câble, les profils, et la lecture des
//  réponses IDLE, sans fenêtre ni serveur.
//
//  Un câble veut dire « déclenche » : quand la carte de gauche
//  a fini (ou, pour Courrier, quand un message arrive), la carte
//  de droite se lance si elle est active. Le graphe doit donc
//  rester sans boucle, sinon deux agents se relanceraient sans
//  fin.
// ═══════════════════════════════════════════════════════════

/// La carte « Courrier » : la boîte mail, source des autres.
let workspaceMailNode = "mail"

struct WorkspaceLink: Codable, Hashable {
    var from: String
    var to: String
}

enum WorkspaceConnectResult: Equatable {
    case added
    case duplicate
    /// Relier une carte à elle-même.
    case selfLink
    /// Le câble fermerait une boucle : `to` mène déjà à `from`.
    case cycle
}

struct WorkspaceLayout: Codable, Equatable {
    var positions: [String: CGPoint] = [:]
    var links: [WorkspaceLink] = []
    /// Actif (true) ou en veille (false). Absent : actif.
    var enabled: [String: Bool] = [:]
    /// Le dernier profil appliqué, s'il n'a pas été modifié depuis.
    var profile: String?

    static let grid: CGFloat = 16
    static let dragThreshold: CGFloat = 4
    static let cardSize = CGSize(width: 232, height: 104)

    /// L'aimant de la grille : on arrondit au pas de 16 pt.
    static func snap(_ p: CGPoint) -> CGPoint {
        CGPoint(x: (p.x / grid).rounded() * grid, y: (p.y / grid).rounded() * grid)
    }

    /// Au-delà de 4 pt, c'est un glissement ; en deçà, un clic (sélection,
    /// interrupteur, Exécuter) que le glissement ne doit pas avaler.
    static func isDrag(from a: CGPoint, to b: CGPoint) -> Bool {
        let dx = b.x - a.x, dy = b.y - a.y
        return (dx * dx + dy * dy).squareRoot() >= dragThreshold
    }

    func isEnabled(_ id: String) -> Bool { enabled[id] ?? true }

    /// Ceux que `id` déclenche, directement.
    func downstream(of id: String) -> [String] {
        links.filter { $0.from == id }.map { $0.to }
    }

    /// `to` mène-t-il, par les câbles, jusqu'à `from` ?
    func reaches(_ start: String, _ target: String) -> Bool {
        var seen: Set<String> = []
        var stack = [start]
        while let n = stack.popLast() {
            if n == target { return true }
            guard seen.insert(n).inserted else { continue }
            stack.append(contentsOf: downstream(of: n))
        }
        return false
    }

    @discardableResult
    mutating func connect(_ from: String, _ to: String) -> WorkspaceConnectResult {
        if from == to { return .selfLink }
        let l = WorkspaceLink(from: from, to: to)
        if links.contains(l) { return .duplicate }
        if reaches(to, from) { return .cycle }
        links.append(l)
        return .added
    }

    mutating func disconnect(_ l: WorkspaceLink) {
        links.removeAll { $0 == l }
    }

    /// Une carte disparue (agent désinstallé) emporte ses câbles.
    mutating func prune(keeping ids: Set<String>) {
        links.removeAll { !ids.contains($0.from) || !ids.contains($0.to) }
        positions = positions.filter { ids.contains($0.key) }
    }

    /// La disposition de départ : Courrier à gauche, les agents en
    /// colonne à droite, et le câble qui a le plus de sens — le courrier
    /// qui arrive part à l'analyse de Cybersécurité.
    static func standard(nodes: [String]) -> WorkspaceLayout {
        var l = WorkspaceLayout()
        let others = nodes.filter { $0 != workspaceMailNode }
        let colX: CGFloat = 448, gapY: CGFloat = 144
        let top = CGFloat(max(0, others.count - 1)) * gapY / 2
        if nodes.contains(workspaceMailNode) {
            l.positions[workspaceMailNode] = snap(CGPoint(x: 96, y: 0))
        }
        for (i, id) in others.enumerated() {
            l.positions[id] = snap(CGPoint(x: colX, y: top - CGFloat(i) * gapY))
        }
        if nodes.contains(workspaceMailNode) && nodes.contains("security") {
            l.connect(workspaceMailNode, "security")
        }
        return l
    }

    /// Une carte nouvelle (agent ajouté) prend la première place libre
    /// sous les autres.
    mutating func place(_ id: String) {
        guard positions[id] == nil else { return }
        let lowest = positions.values.map { $0.y }.min() ?? 0
        positions[id] = Self.snap(CGPoint(x: 448, y: lowest - 144))
    }

    // ── Persistance ──

    func save(to url: URL) throws {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        try e.encode(self).write(to: url, options: .atomic)
    }

    static func load(from url: URL) -> WorkspaceLayout? {
        guard let d = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(WorkspaceLayout.self, from: d)
    }
}

// ─────────────────────────────────────────────────────────
//  Les câbles
// ─────────────────────────────────────────────────────────

enum WorkspaceWire {
    /// Une courbe qui part et arrive à l'horizontale, comme dans n8n.
    static func controls(_ a: CGPoint, _ b: CGPoint) -> (CGPoint, CGPoint) {
        let d = max(60, abs(b.x - a.x) * 0.5)
        return (CGPoint(x: a.x + d, y: a.y), CGPoint(x: b.x - d, y: b.y))
    }

    static func point(_ a: CGPoint, _ b: CGPoint, t: CGFloat) -> CGPoint {
        let (c1, c2) = controls(a, b)
        let u = 1 - t
        let x = u * u * u * a.x + 3 * u * u * t * c1.x + 3 * u * t * t * c2.x + t * t * t * b.x
        let y = u * u * u * a.y + 3 * u * u * t * c1.y + 3 * u * t * t * c2.y + t * t * t * b.y
        return CGPoint(x: x, y: y)
    }

    /// Distance d'un point au câble, par échantillonnage : assez précis
    /// pour un clic, et sans algèbre fragile.
    static func distance(from p: CGPoint, _ a: CGPoint, _ b: CGPoint, samples: Int = 48) -> CGFloat {
        var best = CGFloat.greatestFiniteMagnitude
        var prev = a
        for i in 1...samples {
            let q = point(a, b, t: CGFloat(i) / CGFloat(samples))
            best = min(best, segmentDistance(p, prev, q))
            prev = q
        }
        return best
    }

    private static func segmentDistance(_ p: CGPoint, _ a: CGPoint, _ b: CGPoint) -> CGFloat {
        let dx = b.x - a.x, dy = b.y - a.y
        let len2 = dx * dx + dy * dy
        var t: CGFloat = 0
        if len2 > 0 { t = max(0, min(1, ((p.x - a.x) * dx + (p.y - a.y) * dy) / len2)) }
        let x = a.x + t * dx - p.x, y = a.y + t * dy - p.y
        return (x * x + y * y).squareRoot()
    }
}

// ─────────────────────────────────────────────────────────
//  Profils et statuts
// ─────────────────────────────────────────────────────────

enum WorkspaceProfile: String, CaseIterable {
    case work, home, eco

    var label: String {
        switch self {
        case .work: return "Travail"
        case .home: return "Maison"
        case .eco: return "Éco / Silence"
        }
    }

    var icon: String {
        switch self {
        case .work: return "briefcase.fill"
        case .home: return "house.fill"
        case .eco: return "leaf.fill"
        }
    }

    /// Les cartes actives ; toutes les autres passent en veille.
    var active: Set<String> {
        switch self {
        case .work: return [workspaceMailNode, "security", "files", "machealth"]
        case .home: return ["weatherhome", workspaceMailNode, "machealth"]
        case .eco: return ["security"]
        }
    }

    /// Applique le profil à des cartes données.
    func apply(to layout: inout WorkspaceLayout, nodes: [String]) {
        for n in nodes { layout.enabled[n] = active.contains(n) }
        layout.profile = rawValue
    }
}

/// Le point de couleur unique de chaque carte.
enum WorkspaceStatus: Equatable {
    case off        // gris : en veille
    case ready      // vert : actif, prêt
    case running    // cyan, pulsant : en cours
    case action     // ambre : une action est requise
    case alert      // rouge : alerte ou erreur

    init(enabled: Bool, running: Bool, needsAction: Bool, alert: Bool) {
        if !enabled { self = .off }
        else if running { self = .running }
        else if alert { self = .alert }
        else if needsAction { self = .action }
        else { self = .ready }
    }

    var rgb: (CGFloat, CGFloat, CGFloat) {
        switch self {
        case .off: return (0.52, 0.54, 0.58)
        case .ready: return (0.30, 0.84, 0.50)
        case .running: return (0.28, 0.82, 0.98)
        case .action: return (1.0, 0.70, 0.22)
        case .alert: return (1.0, 0.33, 0.30)
        }
    }

    var pulses: Bool { self == .running }

    var label: String {
        switch self {
        case .off: return "En veille"
        case .ready: return "Prêt"
        case .running: return "En cours"
        case .action: return "Action requise"
        case .alert: return "Alerte"
        }
    }
}

// ─────────────────────────────────────────────────────────
//  IMAP IDLE (RFC 2177)
// ─────────────────────────────────────────────────────────

enum IMAPIdle {
    /// Le serveur peut couper une session IDLE après 29 minutes ; on la
    /// renouvelle (DONE, puis IDLE) avant, toutes les 24 minutes.
    static let renewAfter: TimeInterval = 24 * 60

    enum Event: Equatable {
        /// « + idling » : le serveur écoute.
        case continuation
        /// « * 42 EXISTS » : la boîte compte maintenant 42 messages.
        case exists(Int)
        /// « * 7 EXPUNGE » : un message a été supprimé.
        case expunge(Int)
        /// « * 3 FETCH (FLAGS …) » : des drapeaux ont changé (lu, etc.).
        case fetch(Int)
        /// « * BYE … » : le serveur ferme.
        case bye(String)
        /// Réponse étiquetée : `ok` vaut false pour NO ou BAD.
        case tagged(String, ok: Bool)
        case other(String)
    }

    static func parse(_ line: String) -> Event {
        let l = line.trimmingCharacters(in: .whitespacesAndNewlines)
        if l.hasPrefix("+") { return .continuation }
        let parts = l.split(separator: " ", maxSplits: 3, omittingEmptySubsequences: true).map(String.init)
        if parts.first == "*" {
            if parts.count >= 2 && parts[1].uppercased() == "BYE" {
                return .bye(parts.count > 2 ? parts[2...].joined(separator: " ") : "")
            }
            if parts.count >= 3, let n = Int(parts[1]) {
                switch parts[2].uppercased() {
                case "EXISTS": return .exists(n)
                case "EXPUNGE": return .expunge(n)
                case "FETCH": return .fetch(n)
                default: break
                }
            }
            return .other(l)
        }
        if parts.count >= 2 {
            let status = parts[1].uppercased()
            if status == "OK" { return .tagged(parts[0], ok: true) }
            if status == "NO" || status == "BAD" { return .tagged(parts[0], ok: false) }
        }
        return .other(l)
    }

    /// Attente avant une nouvelle tentative de connexion : courte au
    /// début, plafonnée à deux minutes.
    static func backoff(attempt: Int) -> TimeInterval {
        let steps: [TimeInterval] = [2, 5, 15, 30, 60, 120]
        return steps[min(max(0, attempt), steps.count - 1)]
    }

    /// Les UID à rapatrier : ceux au-delà du plus grand déjà connu.
    static func newUIDs(_ all: [String], above known: Int) -> [String] {
        all.filter { (Int($0) ?? 0) > known }
    }
}
