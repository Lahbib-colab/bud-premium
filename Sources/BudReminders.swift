import Cocoa

// ═══════════════════════════════════════════════════════════
//  Rappels et alarmes
//  Stockage local : reminders.json. L'alarme sonne dans le notch,
//  avec report ou validation, même si aucune autre app n'est ouverte.
// ═══════════════════════════════════════════════════════════

/// Une tâche de BUD. Avec une alarme, c'est un rappel qui sonne dans le
/// notch ; sans, une tâche à faire. Le même fichier `reminders.json` garde
/// les deux : les rappels d'avant se relisent tels quels, comme des tâches
/// à faire avec alarme.
struct Reminder: Codable {
    enum Status: Int, Codable, CaseIterable {
        case todo, doing, done
        var title: String {
            switch self {
            case .todo:  return "À faire"
            case .doing: return "En cours"
            case .done:  return "Terminé"
            }
        }
        var icon: String {
            switch self {
            case .todo:  return "circle"
            case .doing: return "circle.lefthalf.filled"
            case .done:  return "checkmark.circle.fill"
            }
        }
        var color: NSColor {
            switch self {
            case .todo:  return NSColor(calibratedRed: 0.42, green: 0.66, blue: 1.00, alpha: 1)
            case .doing: return NSColor(calibratedRed: 1.00, green: 0.70, blue: 0.28, alpha: 1)
            case .done:  return NSColor(calibratedRed: 0.36, green: 0.82, blue: 0.55, alpha: 1)
            }
        }
    }

    var id: String
    var title: String
    var fireAt: TimeInterval
    var repeatMode: Int        // 0 aucun · 1 chaque jour · 2 chaque semaine
    var done: Bool
    // — Tâches (26.10) —
    var status: Status = .todo
    var hasAlarm: Bool = true
    var note: String = ""
    var parent: String? = nil
    var createdAt: TimeInterval = Date().timeIntervalSince1970

    init(id: String = UUID().uuidString, title: String, fireAt: TimeInterval = 0, repeatMode: Int = 0,
         done: Bool = false, status: Status = .todo, hasAlarm: Bool = true, note: String = "", parent: String? = nil) {
        self.id = id; self.title = title; self.fireAt = fireAt; self.repeatMode = repeatMode
        self.done = done; self.status = status; self.hasAlarm = hasAlarm; self.note = note; self.parent = parent
    }

    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        title = try c.decode(String.self, forKey: .title)
        fireAt = try c.decodeIfPresent(TimeInterval.self, forKey: .fireAt) ?? 0
        repeatMode = try c.decodeIfPresent(Int.self, forKey: .repeatMode) ?? 0
        done = try c.decodeIfPresent(Bool.self, forKey: .done) ?? false
        status = try c.decodeIfPresent(Status.self, forKey: .status) ?? (done ? .done : .todo)
        hasAlarm = try c.decodeIfPresent(Bool.self, forKey: .hasAlarm) ?? (fireAt > 0)
        note = try c.decodeIfPresent(String.self, forKey: .note) ?? ""
        parent = try c.decodeIfPresent(String.self, forKey: .parent)
        createdAt = try c.decodeIfPresent(TimeInterval.self, forKey: .createdAt) ?? fireAt
    }

    var date: Date { Date(timeIntervalSince1970: fireAt) }
    /// Une alarme encore à sonner.
    var isAlarm: Bool { hasAlarm && fireAt > 0 && status != .done }
    var repeatLabel: String {
        switch repeatMode {
        case 1: return "chaque jour"
        case 2: return "chaque semaine"
        default: return "une fois"
        }
    }
    var whenLabel: String {
        guard hasAlarm, fireAt > 0 else { return "sans échéance" }
        let f = DateFormatter()
        f.locale = Locale(identifier: "fr_FR")
        if Calendar.current.isDateInToday(date) { f.dateFormat = "'aujourd''hui à' HH'h'mm" }
        else if Calendar.current.isDateInTomorrow(date) { f.dateFormat = "'demain à' HH'h'mm" }
        else { f.dateFormat = "EEEE d MMMM 'à' HH'h'mm" }
        return f.string(from: date)
    }
}

final class ReminderStore {
    static let shared = ReminderStore()
    private let url = budSupportDir.appendingPathComponent("reminders.json")
    private(set) var items: [Reminder] = []

    init() { load() }

    func load() {
        if let d = try? Data(contentsOf: url),
           let r = try? JSONDecoder().decode([Reminder].self, from: d) { items = r }
        sort()
    }
    /// Les alarmes d'abord, par heure ; puis les tâches, par création.
    private func sort() {
        items.sort { a, b in
            if a.isAlarm != b.isAlarm { return a.isAlarm }
            return a.isAlarm ? a.fireAt < b.fireAt : a.createdAt < b.createdAt
        }
    }

    func save() {
        sort()
        let e = JSONEncoder()
        e.outputFormatting = .prettyPrinted
        if let d = try? e.encode(items) { try? d.write(to: url, options: .atomic) }
    }

    /// Les alarmes encore à sonner : ce que regarde le notch.
    var alarms: [Reminder] { items.filter { $0.isAlarm } }

    @discardableResult
    func add(title: String, at date: Date, repeatMode: Int = 0) -> Reminder {
        let r = Reminder(title: title, fireAt: date.timeIntervalSince1970, repeatMode: repeatMode)
        items.append(r)
        save()
        return r
    }

    /// Une tâche sans alarme.
    @discardableResult
    func addTask(title: String, note: String = "", status: Reminder.Status = .todo, parent: String? = nil) -> Reminder {
        let r = Reminder(title: title, status: status, hasAlarm: false, note: note, parent: parent)
        items.append(r)
        save()
        return r
    }

    func update(_ r: Reminder) {
        guard let i = items.firstIndex(where: { $0.id == r.id }) else { return }
        items[i] = r
        save()
    }

    /// Supprime une tâche ; ses sous-tâches remontent d'un niveau.
    func remove(id: String) {
        let up = items.first { $0.id == id }?.parent
        items.removeAll { $0.id == id }
        for i in items.indices where items[i].parent == id { items[i].parent = up }
        save()
    }

    func setStatus(id: String, _ st: Reminder.Status) {
        guard let i = items.firstIndex(where: { $0.id == id }) else { return }
        items[i].status = st
        items[i].done = st == .done
        save()
    }

    /// Rattache une tâche à une autre (nil : à la racine), sans boucle.
    @discardableResult
    func reparent(id: String, to parent: String?) -> Bool {
        guard let i = items.firstIndex(where: { $0.id == id }), parent != id else { return false }
        var p = parent
        while let cur = p {
            if cur == id { return false }
            p = items.first { $0.id == cur }?.parent
        }
        items[i].parent = parent
        save()
        return true
    }

    /// L'alarme est faite : un rappel répété repart, un rappel simple passe
    /// dans « Terminé » — il n'est plus effacé, la tâche reste visible.
    func complete(id: String) {
        guard let i = items.firstIndex(where: { $0.id == id }) else { return }
        if items[i].repeatMode == 0 {
            items[i].status = .done
            items[i].done = true
        } else {
            let step: TimeInterval = items[i].repeatMode == 1 ? 86400 : 604800
            var next = items[i].fireAt
            while next <= Date().timeIntervalSince1970 { next += step }
            items[i].fireAt = next
            items[i].done = false
        }
        save()
    }

    func snooze(id: String, minutes: Int) {
        guard let i = items.firstIndex(where: { $0.id == id }) else { return }
        items[i].fireAt = Date().addingTimeInterval(Double(minutes) * 60).timeIntervalSince1970
        items[i].hasAlarm = true
        items[i].done = false
        if items[i].status == .done { items[i].status = .todo }
        save()
    }

    /// La première alarme dont l'heure est passée.
    func due() -> Reminder? {
        let now = Date().timeIntervalSince1970
        return items.first { $0.isAlarm && !$0.done && $0.fireAt <= now }
    }

    func next() -> Reminder? {
        let now = Date().timeIntervalSince1970
        return alarms.filter { $0.fireAt > now }.min { $0.fireAt < $1.fireAt }
    }
}

enum ReminderParser {
    static func parse(_ raw: String) -> (title: String, date: Date)? {
        let lower = raw.lowercased()
            .folding(options: [.diacriticInsensitive], locale: Locale(identifier: "fr_FR"))
        var when: Date?
        var cut: String?

        if let r = lower.range(of: #"dans\s+(\d+)\s*(min|minute|minutes|h|heure|heures)"#,
                               options: .regularExpression) {
            let frag = String(lower[r])
            let n = Int(frag.filter { $0.isNumber }) ?? 0
            let isHour = frag.contains("h") && !frag.contains("min")
            when = Date().addingTimeInterval(Double(n) * (isHour ? 3600 : 60))
            cut = frag
        } else if let r = lower.range(of: #"(\d{1,2})\s*(h|:)\s*(\d{2})?"#, options: .regularExpression) {
            let frag = String(lower[r])
            let nums = frag.split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }
            guard let hour = nums.first, hour < 24 else { return nil }
            let minute = nums.count > 1 ? min(59, nums[1]) : 0
            var c = Calendar.current.dateComponents([.year, .month, .day], from: Date())
            c.hour = hour
            c.minute = minute
            var d = Calendar.current.date(from: c) ?? Date()
            if lower.contains("demain") { d = d.addingTimeInterval(86400) }
            else if d < Date() { d = d.addingTimeInterval(86400) }
            when = d
            cut = frag
        } else if lower.contains("demain") {
            var c = Calendar.current.dateComponents([.year, .month, .day], from: Date().addingTimeInterval(86400))
            c.hour = 9
            c.minute = 0
            when = Calendar.current.date(from: c)
            cut = "demain"
        }

        guard let date = when else { return nil }

        // Titre : on retire les mots de commande et l'expression temporelle
        var title = raw
        for m in ["rappelle-moi de", "rappelle moi de", "rappelle-moi", "rappelle moi",
                  "rappel :", "rappel:", "n'oublie pas de", "pense à", "pense a"] {
            if let r = title.lowercased().range(of: m) {
                title = String(title[r.upperBound...])
                break
            }
        }
        if let c = cut, let r = title.lowercased().range(of: c) {
            title.removeSubrange(r)
        }
        for w in [" demain", "demain ", " à ", " a "] {
            title = title.replacingOccurrences(of: w, with: " ")
        }
        title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if title.isEmpty { title = "Rappel" }
        return (title, date)
    }
}

