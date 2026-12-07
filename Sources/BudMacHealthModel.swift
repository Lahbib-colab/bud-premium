import Foundation
import CoreGraphics

// ═══════════════════════════════════════════════════════════
//  Santé du Mac — le modèle
//
//  Tout ce qui se décide sans toucher au système : l'historique
//  circulaire de 60 relevés, la fenêtre de confirmation (une app
//  ne déclenche une alerte qu'après 15 s d'affilée au-dessus du
//  seuil), la liste « Ignorer 1 h » / « Toujours autoriser », les
//  niveaux d'alerte, et la courbe lissée de la sparkline.
//
//  Ce fichier ne dépend que de Foundation et CoreGraphics : il est
//  compilé seul par le test de la CI (Tests/machealth).
// ═══════════════════════════════════════════════════════════

/// Un tampon circulaire de taille fixe : le plus ancien relevé sort
/// quand un nouveau entre. Rien n'est réalloué après la création.
struct HealthRing<T> {
    let capacity: Int
    private var storage: [T?]
    private var head = 0          // prochaine case écrite
    private(set) var count = 0

    init(capacity: Int) {
        precondition(capacity > 0)
        self.capacity = capacity
        storage = Array(repeating: nil, count: capacity)
    }

    mutating func append(_ v: T) {
        storage[head] = v
        head = (head + 1) % capacity
        count = min(capacity, count + 1)
    }

    /// Du plus ancien au plus récent.
    var values: [T] {
        let start = (head - count + capacity) % capacity
        return (0..<count).compactMap { storage[(start + $0) % capacity] }
    }

    var last: T? { count == 0 ? nil : storage[(head - 1 + capacity) % capacity] }
    var isEmpty: Bool { count == 0 }

    mutating func removeAll() {
        storage = Array(repeating: nil, count: capacity)
        head = 0
        count = 0
    }
}

/// Un relevé du système, pour la sparkline.
struct HealthSample: Equatable {
    var date: Date
    /// Charge processeur du Mac entier, 0…100.
    var cpu: Double
    /// Mémoire occupée, 0…100.
    var mem: Double
    /// L'app la plus gourmande à cet instant (nom affiché).
    var top: String
}

enum HealthLevel: Int, Comparable, Codable {
    case ok = 0, warning = 1, critical = 2
    static func < (a: HealthLevel, b: HealthLevel) -> Bool { a.rawValue < b.rawValue }

    var label: String {
        switch self {
        case .ok: return "Normal"
        case .warning: return "Gourmand"
        case .critical: return "Critique"
        }
    }
}

/// Ce qui déclenche une alerte.
enum HealthKind: String, Codable {
    case cpu, memory, disk

    var label: String {
        switch self {
        case .cpu: return "processeur"
        case .memory: return "mémoire"
        case .disk: return "disque"
        }
    }
}

/// Les seuils. Le processeur d'une app se compte comme dans le Moniteur
/// d'activité : 100 % = un cœur entier, et une app peut dépasser 100 %.
struct HealthThresholds: Equatable {
    var appCPUWarning: Double = 80
    var appCPUCritical: Double = 180
    /// Mémoire d'une app, en part de la mémoire physique (0…1), avec un
    /// plancher en octets pour les Mac très dotés.
    var appMemWarningShare: Double = 0.15
    var appMemCriticalShare: Double = 0.30
    var appMemFloor: Double = 2 * 1_073_741_824
    /// Le Mac entier.
    var systemCPU: Double = 85
    var systemMem: Double = 90
    /// Disque de démarrage, en pourcentage libre.
    var diskWarningFree: Int = 10
    var diskCriticalFree: Int = 5
    /// La fenêtre de confirmation.
    var confirm: TimeInterval = 15

    func cpuLevel(_ pct: Double) -> HealthLevel {
        pct >= appCPUCritical ? .critical : (pct >= appCPUWarning ? .warning : .ok)
    }

    func memLevel(_ bytes: Double, physical: Double) -> HealthLevel {
        guard physical > 0 else { return .ok }
        let crit = max(appMemFloor * 2, physical * appMemCriticalShare)
        let warn = max(appMemFloor, physical * appMemWarningShare)
        return bytes >= crit ? .critical : (bytes >= warn ? .warning : .ok)
    }

    func diskLevel(freePercent: Int) -> HealthLevel {
        freePercent <= diskCriticalFree ? .critical : (freePercent <= diskWarningFree ? .warning : .ok)
    }
}

/// La fenêtre de confirmation : une clé (« cpu:com.exemple.app ») n'est
/// confirmée qu'après être restée au-dessus du seuil sans interruption
/// pendant `window` secondes. Un seul relevé en dessous, ou une clé
/// absente d'un relevé (app quittée), remet son compteur à zéro.
struct OverloadTracker {
    let window: TimeInterval
    private(set) var since: [String: Date] = [:]
    private(set) var confirmed: Set<String> = []

    init(window: TimeInterval) { self.window = window }

    struct Change: Equatable {
        var newly: Set<String> = []
        var cleared: Set<String> = []
    }

    mutating func update(over: Set<String>, at now: Date) -> Change {
        var c = Change()
        for k in since.keys where !over.contains(k) { since[k] = nil }
        for k in over where since[k] == nil { since[k] = now }
        let nowConfirmed = Set(since.filter { now.timeIntervalSince($0.value) >= window - 0.001 }.keys)
        c.newly = nowConfirmed.subtracting(confirmed)
        c.cleared = confirmed.subtracting(nowConfirmed)
        confirmed = nowConfirmed
        return c
    }

    /// Depuis combien de temps une clé est au-dessus du seuil.
    func elapsed(_ k: String, at now: Date) -> TimeInterval {
        since[k].map { now.timeIntervalSince($0) } ?? 0
    }

    mutating func reset() {
        since = [:]
        confirmed = []
    }
}

/// « Ignorer 1 h » et « Toujours autoriser », par identifiant d'app.
/// Enregistré en JSON dans le dossier de BUD, sur ce Mac seulement.
struct HealthMuteList: Codable, Equatable {
    var allowed: Set<String> = []
    var mutedUntil: [String: Date] = [:]

    func isMuted(_ app: String, at now: Date) -> Bool {
        if allowed.contains(app) { return true }
        if let d = mutedUntil[app] { return d > now }
        return false
    }

    mutating func mute(_ app: String, for seconds: TimeInterval, at now: Date) {
        mutedUntil[app] = now.addingTimeInterval(seconds)
    }

    mutating func allow(_ app: String) {
        allowed.insert(app)
        mutedUntil[app] = nil
    }

    mutating func forget(_ app: String) {
        allowed.remove(app)
        mutedUntil[app] = nil
    }

    /// Retire les mises en sourdine expirées. Vrai si quelque chose a changé.
    @discardableResult
    mutating func prune(at now: Date) -> Bool {
        let before = mutedUntil.count
        mutedUntil = mutedUntil.filter { $0.value > now }
        return mutedUntil.count != before
    }

    func save(to url: URL) throws {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        e.dateEncodingStrategy = .iso8601
        try e.encode(self).write(to: url, options: .atomic)
    }

    static func load(from url: URL) -> HealthMuteList {
        guard let d = try? Data(contentsOf: url) else { return HealthMuteList() }
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        return (try? dec.decode(HealthMuteList.self, from: d)) ?? HealthMuteList()
    }
}

/// Les clés de la fenêtre de confirmation.
enum HealthKey {
    static func make(_ kind: HealthKind, _ app: String) -> String { kind.rawValue + ":" + app }
    static func split(_ key: String) -> (HealthKind, String)? {
        guard let i = key.firstIndex(of: ":"), let k = HealthKind(rawValue: String(key[..<i])) else { return nil }
        return (k, String(key[key.index(after: i)...]))
    }
}

/// Le temps CPU d'un processus, converti en pourcentage d'un cœur
/// entre deux relevés.
enum HealthCPU {
    /// `cpuNanos` : temps CPU cumulé (utilisateur + système), en ns.
    static func percent(prevNanos: UInt64, nowNanos: UInt64, wallSeconds: Double) -> Double {
        guard wallSeconds > 0, nowNanos >= prevNanos else { return 0 }
        return Double(nowNanos - prevNanos) / (wallSeconds * 1e9) * 100
    }

    /// Ticks Mach → nanosecondes (Apple Silicon : 125/3 ; Intel : 1/1).
    static func nanos(ticks: UInt64, numer: UInt32, denom: UInt32) -> UInt64 {
        guard denom > 0 else { return ticks }
        let (hi, lo) = ticks.multipliedFullWidth(by: UInt64(numer))
        // Le quotient ne tiendrait pas sur 64 bits : on plafonne.
        guard hi < UInt64(denom) else { return UInt64.max }
        return UInt64(denom).dividingFullWidth((hi, lo)).quotient
    }
}

/// La courbe lissée : Catmull-Rom convertie en Bézier cubiques, bornée
/// verticalement pour ne jamais sortir du cadre (pas de dépassement sur
/// un pic).
enum HealthCurve {
    struct Segment: Equatable { var to: CGPoint; var c1: CGPoint; var c2: CGPoint }

    /// Les points d'une série dans `rect`, valeurs entre 0 et `maxValue`.
    /// Le dernier relevé touche le bord droit ; une série courte reste
    /// collée à droite, comme un graphique qui défile.
    static func points(_ values: [Double], capacity: Int, in rect: CGRect, maxValue: Double = 100) -> [CGPoint] {
        guard !values.isEmpty, capacity > 1, maxValue > 0 else { return [] }
        let step = rect.width / CGFloat(capacity - 1)
        let offset = capacity - values.count
        return values.enumerated().map { i, v in
            let t = CGFloat(min(max(v / maxValue, 0), 1))
            return CGPoint(x: rect.minX + CGFloat(i + offset) * step, y: rect.minY + t * rect.height)
        }
    }

    static func segments(_ p: [CGPoint], in rect: CGRect, tension: CGFloat = 1) -> [Segment] {
        guard p.count > 1 else { return [] }
        func clampY(_ q: CGPoint) -> CGPoint { CGPoint(x: q.x, y: min(max(q.y, rect.minY), rect.maxY)) }
        var out: [Segment] = []
        for i in 0..<(p.count - 1) {
            let p0 = p[max(0, i - 1)], p1 = p[i], p2 = p[i + 1], p3 = p[min(p.count - 1, i + 2)]
            let c1 = CGPoint(x: p1.x + (p2.x - p0.x) / 6 * tension, y: p1.y + (p2.y - p0.y) / 6 * tension)
            let c2 = CGPoint(x: p2.x - (p3.x - p1.x) / 6 * tension, y: p2.y - (p3.y - p1.y) / 6 * tension)
            out.append(Segment(to: p2, c1: clampY(c1), c2: clampY(c2)))
        }
        return out
    }

    /// La ligne seule.
    static func line(_ values: [Double], capacity: Int, in rect: CGRect, maxValue: Double = 100) -> CGPath {
        let path = CGMutablePath()
        let p = points(values, capacity: capacity, in: rect, maxValue: maxValue)
        guard let first = p.first else { return path }
        path.move(to: first)
        if p.count == 1 { path.addLine(to: CGPoint(x: rect.maxX, y: first.y)); return path }
        for s in segments(p, in: rect) { path.addCurve(to: s.to, control1: s.c1, control2: s.c2) }
        return path
    }

    /// La surface sous la ligne, fermée sur le bas du cadre.
    static func area(_ values: [Double], capacity: Int, in rect: CGRect, maxValue: Double = 100) -> CGPath {
        let path = CGMutablePath()
        let p = points(values, capacity: capacity, in: rect, maxValue: maxValue)
        guard let first = p.first, let last = p.last else { return path }
        path.move(to: CGPoint(x: first.x, y: rect.minY))
        path.addLine(to: first)
        if p.count == 1 {
            path.addLine(to: CGPoint(x: rect.maxX, y: first.y))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        } else {
            for s in segments(p, in: rect) { path.addCurve(to: s.to, control1: s.c1, control2: s.c2) }
            path.addLine(to: CGPoint(x: last.x, y: rect.minY))
        }
        path.closeSubpath()
        return path
    }
}

/// Mise en forme française.
enum HealthFormat {
    static func percent(_ v: Double) -> String { String(format: "%.0f %%", v) }

    static func memory(_ bytes: Double) -> String {
        let gb = bytes / 1_073_741_824
        if gb >= 10 { return String(format: "%.0f Go", gb).replacingOccurrences(of: ".", with: ",") }
        if gb >= 1 { return String(format: "%.1f Go", gb).replacingOccurrences(of: ".", with: ",") }
        return String(format: "%.0f Mo", bytes / 1_048_576)
    }
}
