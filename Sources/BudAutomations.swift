import Cocoa

// ═══════════════════════════════════════════════════════════
//  Les automatisations
//
//  Une règle = un déclencheur → une condition (facultative) →
//  une action. Tout est local, enregistré dans
//  automations.json (dossier de support de BUD).
//
//  Léger, pour un Mac Intel sous Monterey :
//
//  • aucun sondage serré. Les règles horaires et périodiques
//    partagent UN minuteur, réglé sur la prochaine échéance
//    (avec une tolérance, que macOS regroupe avec ses propres
//    réveils) ; les événements système arrivent par
//    notification ; l'espace disque se lit toutes les dix
//    minutes, et seulement si une règle le demande.
//  • une échéance manquée pendant la veille (le Mac dormait à
//    8 h) est rattrapée au réveil si elle date de moins d'une
//    heure — pas au-delà : un briefing du matin à 15 h n'a
//    plus de sens.
//
//  Zéro confiance :
//
//  • les actions passives (notification BUD, briefing, état
//    interne de BUD) s'exécutent directement ;
//  • tout ce qui touche le système ou le monde extérieur
//    (commande Terminal, scène domotique, corbeille) ne
//    s'exécute JAMAIS seul : la règle dépose une demande dans
//    l'ApprovalManager — section Agents, et notification —
//    et c'est votre validation qui lance l'opération. Une
//    commande que l'analyseur du Terminal refuse n'est même
//    pas proposée.
//  • l'historique dit ce qui s'est réellement passé :
//    exécuté, en attente d'approbation, rejeté, échoué.
// ═══════════════════════════════════════════════════════════

// ─────────────────────────────────────────────────────────
//  Modèle
// ─────────────────────────────────────────────────────────

enum TriggerType: String, Codable, CaseIterable {
    case schedule, interval, wake, unlock, appLaunch, appQuit, priorityMail, diskLow

    var title: String {
        switch self {
        case .schedule:     return "À heure fixe"
        case .interval:     return "Périodiquement"
        case .wake:         return "Au réveil du Mac"
        case .unlock:       return "Au déverrouillage"
        case .appLaunch:    return "Quand une app s'ouvre"
        case .appQuit:      return "Quand une app se ferme"
        case .priorityMail: return "Mail prioritaire reçu"
        case .diskLow:      return "Espace disque bas"
        }
    }
    var icon: String {
        switch self {
        case .schedule:     return "clock.fill"
        case .interval:     return "arrow.triangle.2.circlepath"
        case .wake:         return "sunrise.fill"
        case .unlock:       return "lock.open.fill"
        case .appLaunch:    return "app.badge"
        case .appQuit:      return "xmark.app"
        case .priorityMail: return "envelope.badge.fill"
        case .diskLow:      return "internaldrive.fill"
        }
    }
    /// Horloge pour le temps, éclair pour l'événement.
    var isTimed: Bool { self == .schedule || self == .interval }
}

struct TriggerSpec: Codable {
    var type: TriggerType = .schedule
    var hour = 8
    var minute = 0
    /// Jours de la semaine (Calendar : 1 = dimanche … 7 = samedi) ; vide = tous.
    var weekdays: [Int] = []
    var intervalMinutes = 60
    /// L'app (nom ou identifiant), ou les mots-clés d'un mail prioritaire.
    var text = ""
    var thresholdGB = 20.0

    init(type: TriggerType = .schedule) { self.type = type }
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        type = try c.decodeIfPresent(TriggerType.self, forKey: .type) ?? .schedule
        hour = try c.decodeIfPresent(Int.self, forKey: .hour) ?? 8
        minute = try c.decodeIfPresent(Int.self, forKey: .minute) ?? 0
        weekdays = try c.decodeIfPresent([Int].self, forKey: .weekdays) ?? []
        intervalMinutes = try c.decodeIfPresent(Int.self, forKey: .intervalMinutes) ?? 60
        text = try c.decodeIfPresent(String.self, forKey: .text) ?? ""
        thresholdGB = try c.decodeIfPresent(Double.self, forKey: .thresholdGB) ?? 20
    }

    /// « 08:00 · Lun–Ven », « Toutes les 30 min », « Safari s'ouvre »…
    var summary: String {
        switch type {
        case .schedule:
            return String(format: "%02d:%02d", hour, minute) + (weekdays.isEmpty ? " · tous les jours" : " · " + Weekdays.label(weekdays))
        case .interval:
            return intervalMinutes % 60 == 0 && intervalMinutes >= 60
                ? "Toutes les \(intervalMinutes / 60) h" : "Toutes les \(intervalMinutes) min"
        case .wake:         return "Sortie de veille"
        case .unlock:       return "Session déverrouillée"
        case .appLaunch:    return text.isEmpty ? "App à choisir" : "\(text) s'ouvre"
        case .appQuit:      return text.isEmpty ? "App à choisir" : "\(text) se ferme"
        case .priorityMail: return text.isEmpty ? "Urgent, important…" : "Mots : \(text)"
        case .diskLow:      return "Moins de \(Int(thresholdGB)) Go libres"
        }
    }
}

enum ConditionKind: String, Codable, CaseIterable {
    case none, weekdays, weekend, workHours, focusActive, focusInactive, batteryBelow

    var title: String {
        switch self {
        case .none:          return "Toujours"
        case .weekdays:      return "En semaine (Lun–Ven)"
        case .weekend:       return "Le week-end"
        case .workHours:     return "Heures de bureau (Lun–Ven, 8 h–18 h)"
        case .focusActive:   return "Si un focus BUD est actif"
        case .focusInactive: return "Si aucun focus n'est actif"
        case .batteryBelow:  return "Si la batterie est basse"
        }
    }
    var icon: String {
        switch self {
        case .none:                         return "infinity"
        case .weekdays, .weekend:           return "calendar"
        case .workHours:                    return "briefcase.fill"
        case .focusActive, .focusInactive:  return "timer"
        case .batteryBelow:                 return "battery.25"
        }
    }
}

struct ConditionRule: Codable {
    var kind: ConditionKind = .none
    var batteryPercent = 30

    init(_ kind: ConditionKind = .none) { self.kind = kind }
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        kind = try c.decodeIfPresent(ConditionKind.self, forKey: .kind) ?? .none
        batteryPercent = try c.decodeIfPresent(Int.self, forKey: .batteryPercent) ?? 30
    }

    var summary: String {
        switch kind {
        case .weekdays:     return "Lun–Ven"
        case .weekend:      return "Sam–Dim"
        case .workHours:    return "Lun–Ven · 8 h–18 h"
        case .batteryBelow: return "Batterie < \(batteryPercent) %"
        default:            return kind.title
        }
    }
}

enum ActionKind: String, Codable, CaseIterable {
    case notify, briefing, workMode, voiceOn, voiceOff, startFocus, terminal, homeScene, emptyTrash

    var title: String {
        switch self {
        case .notify:     return "Notification BUD"
        case .briefing:   return "Briefing vocal (météo, mails, tâches)"
        case .workMode:   return "Mode travail (voix en texte seul)"
        case .voiceOn:    return "Activer la voix de BUD"
        case .voiceOff:   return "Couper la voix de BUD"
        case .startFocus: return "Lancer un focus BUD"
        case .terminal:   return "Commande Terminal"
        case .homeScene:  return "Scène domotique"
        case .emptyTrash: return "Vider la corbeille"
        }
    }
    var icon: String {
        switch self {
        case .notify:     return "bell.fill"
        case .briefing:   return "sun.max.fill"
        case .workMode:   return "briefcase.fill"
        case .voiceOn:    return "speaker.wave.2.fill"
        case .voiceOff:   return "speaker.slash.fill"
        case .startFocus: return "timer"
        case .terminal:   return "terminal.fill"
        case .homeScene:  return "house.fill"
        case .emptyTrash: return "trash.fill"
        }
    }
    /// Ce qui touche le système ou la maison passe par vous, toujours.
    var requiresApproval: Bool { self == .terminal || self == .homeScene || self == .emptyTrash }
}

struct AutomationAction: Codable {
    var kind: ActionKind = .notify
    /// Le message, la commande ou le nom de la scène.
    var text = ""
    var minutes = 25

    init(_ kind: ActionKind = .notify, text: String = "") { self.kind = kind; self.text = text }
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        kind = try c.decodeIfPresent(ActionKind.self, forKey: .kind) ?? .notify
        text = try c.decodeIfPresent(String.self, forKey: .text) ?? ""
        minutes = try c.decodeIfPresent(Int.self, forKey: .minutes) ?? 25
    }

    var summary: String {
        switch kind {
        case .notify:     return text.isEmpty ? "Notification" : "« \(text) »"
        case .terminal:   return text.isEmpty ? "Commande à saisir" : "$ " + text
        case .homeScene:  return text.isEmpty ? "Scène à choisir" : "Scène « \(text) »"
        case .startFocus: return "Focus \(minutes) min"
        default:          return kind.title
        }
    }
}

enum RunStatus: String, Codable {
    case executed, pending, rejected, failed, skipped

    var label: String {
        switch self {
        case .executed: return "Exécuté"
        case .pending:  return "En attente d'approbation"
        case .rejected: return "Rejeté"
        case .failed:   return "Échec"
        case .skipped:  return "Ignoré"
        }
    }
    var color: NSColor {
        switch self {
        case .executed: return NodeStatus.success.color
        case .pending:  return NodeStatus.needsApproval.color
        case .rejected: return NodeStatus.idle.color
        case .failed:   return NodeStatus.failure.color
        case .skipped:  return NodeStatus.warning.color
        }
    }
}

struct RunRecord: Codable {
    var id = UUID().uuidString
    var date = Date()
    var status: RunStatus
    var detail: String
    var test = false
}

struct AutomationRule: Codable {
    var id = UUID().uuidString
    var name: String
    var enabled = true
    var trigger: TriggerSpec
    var condition: ConditionRule
    var action: AutomationAction
    /// Délai minimal entre deux déclenchements automatiques (0 : aucun).
    var cooldownMinutes = 0
    var lastFired: Date?
    var history: [RunRecord] = []

    init(name: String, trigger: TriggerSpec, condition: ConditionRule = ConditionRule(),
         action: AutomationAction, cooldownMinutes: Int = 0) {
        self.name = name
        self.trigger = trigger
        self.condition = condition
        self.action = action
        self.cooldownMinutes = cooldownMinutes
    }
}

enum Weekdays {
    /// L'ordre français : lundi d'abord.
    static let order = [2, 3, 4, 5, 6, 7, 1]
    static let short = [1: "Dim", 2: "Lun", 3: "Mar", 4: "Mer", 5: "Jeu", 6: "Ven", 7: "Sam"]

    static func label(_ days: [Int]) -> String {
        let s = Set(days)
        if s == [2, 3, 4, 5, 6] { return "Lun–Ven" }
        if s == [1, 7] { return "Sam–Dim" }
        if s.count == 7 { return "tous les jours" }
        return order.filter { s.contains($0) }.compactMap { short[$0] }.joined(separator: ", ")
    }
}

// ─────────────────────────────────────────────────────────
//  Les modèles prêts à l'emploi
// ─────────────────────────────────────────────────────────

enum AutomationTemplates {
    static func morningBriefing() -> AutomationRule {
        var t = TriggerSpec(type: .schedule)
        t.hour = 8; t.minute = 0
        return AutomationRule(name: "Briefing du matin", trigger: t, condition: ConditionRule(.weekdays),
                              action: AutomationAction(.briefing))
    }
    static func diskAlert() -> AutomationRule {
        var t = TriggerSpec(type: .diskLow)
        t.thresholdGB = 20
        return AutomationRule(name: "Alerte espace disque", trigger: t,
                              action: AutomationAction(.notify, text: "L'espace disque passe sous 20 Go : un nettoyage s'impose."),
                              cooldownMinutes: 720)
    }
    static func workOnUnlock() -> AutomationRule {
        AutomationRule(name: "Mode Travail au déverrouillage", trigger: TriggerSpec(type: .unlock),
                       condition: ConditionRule(.workHours), action: AutomationAction(.workMode),
                       cooldownMinutes: 240)
    }
    static let all: [(String, String, () -> AutomationRule)] = [
        ("Briefing du matin", "sun.max.fill", morningBriefing),
        ("Alerte espace disque", "internaldrive.fill", diskAlert),
        ("Mode Travail au déverrouillage", "briefcase.fill", workOnUnlock)
    ]
}

// ─────────────────────────────────────────────────────────
//  Ce que l'application fournit au moteur
// ─────────────────────────────────────────────────────────

struct AutomationHooks {
    /// Une notification BUD (notch + centre de notifications).
    var notify: (String, String) -> Void = { _, _ in }
    /// Un message de BUD dans le chat, lu à voix haute si la voix n'est pas coupée.
    var say: (String) -> Void = { _ in }
    /// Le texte du briefing (météo, mails, tâches), éventuellement après un relevé.
    var briefing: (@escaping (String) -> Void) -> Void = { $0("") }
    var startFocus: (Int) -> String = { _ in "" }
    var isFocusActive: () -> Bool = { false }
    var emptyTrash: (@escaping (String) -> Void) -> Void = { $0("") }
}

extension Notification.Name {
    static let budAutomationsChanged = Notification.Name("fr.lahbib.bud.automationsChanged")
}

// ─────────────────────────────────────────────────────────
//  Le moteur
// ─────────────────────────────────────────────────────────

final class AutomationEngine {

    static let shared = AutomationEngine()

    private(set) var rules: [AutomationRule] = []
    var hooks = AutomationHooks()

    private let url = budSupportDir.appendingPathComponent("automations.json")
    private var timer: Timer?
    private var diskTimer: Timer?
    private var diskArmed: [String: Bool] = [:]
    private var started = false
    private let startedAt = Date()
    private var lastUnlock = Date.distantPast
    /// Les demandes d'approbation déposées : identifiant → (règle, exécutée ?).
    private var awaiting: [String: (rule: String, record: String, performed: Bool)] = [:]

    private init() { load() }

    // ── Persistance ──

    private struct File: Codable { var version = 1; var rules: [AutomationRule] }

    private func load() {
        guard let d = try? Data(contentsOf: url) else { return }
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        if let f = try? dec.decode(File.self, from: d) { rules = f.rules }
    }

    private func save() {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        enc.dateEncodingStrategy = .iso8601
        if let d = try? enc.encode(File(rules: rules)) { try? d.write(to: url, options: .atomic) }
        NotificationCenter.default.post(name: .budAutomationsChanged, object: nil)
    }

    // ── Édition ──

    func add(_ r: AutomationRule) { rules.append(r); save(); reschedule() }

    func replace(_ r: AutomationRule) {
        guard let i = rules.firstIndex(where: { $0.id == r.id }) else { return add(r) }
        var r = r
        r.history = rules[i].history
        r.lastFired = rules[i].lastFired
        rules[i] = r
        save(); reschedule()
    }

    func remove(_ id: String) {
        rules.removeAll { $0.id == id }
        diskArmed[id] = nil
        save(); reschedule()
    }

    func setEnabled(_ id: String, _ on: Bool) {
        guard let i = rules.firstIndex(where: { $0.id == id }) else { return }
        rules[i].enabled = on
        save(); reschedule()
    }

    func rule(_ id: String) -> AutomationRule? { rules.first { $0.id == id } }

    // ── Démarrage : les sources d'événements ──

    func start() {
        guard !started else { return }
        started = true
        let ws = NSWorkspace.shared.notificationCenter
        ws.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            self?.reschedule(catchUp: true)
            self?.event(.wake)
        }
        ws.addObserver(forName: NSWorkspace.sessionDidBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            self?.unlocked()
        }
        // Le déverrouillage de l'écran n'a pas de notification NSWorkspace :
        // c'est une notification distribuée du système.
        DistributedNotificationCenter.default().addObserver(forName: Notification.Name("com.apple.screenIsUnlocked"),
                                                            object: nil, queue: .main) { [weak self] _ in
            self?.unlocked()
        }
        ws.addObserver(forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: .main) { [weak self] n in
            let app = n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            self?.event(.appLaunch, app: app)
        }
        ws.addObserver(forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main) { [weak self] n in
            let app = n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            self?.event(.appQuit, app: app)
        }
        NotificationCenter.default.addObserver(forName: .budApprovalResolved, object: nil, queue: .main) { [weak self] n in
            guard let id = n.object as? String else { return }
            self?.approvalResolved(id)
        }
        reschedule(catchUp: true)
    }

    private func unlocked() {
        // Les deux notifications peuvent arriver ensemble : une seule fois.
        guard Date().timeIntervalSince(lastUnlock) > 5 else { return }
        lastUnlock = Date()
        event(.unlock)
    }

    /// Un mail vient d'arriver : prioritaire si son sujet ou son expéditeur
    /// contient un des mots-clés de la règle (par défaut : urgent,
    /// important, prioritaire, asap).
    func mailArrived(sender: String, subject: String) {
        let hay = BudToolManager.normalize(sender + " " + subject)
        for r in rules where r.enabled && r.trigger.type == .priorityMail {
            let words = r.trigger.text.isEmpty ? ["urgent", "important", "prioritaire", "asap", "urgence"]
                : r.trigger.text.split(separator: ",").map { BudToolManager.normalize(String($0)) }.filter { !$0.isEmpty }
            if words.contains(where: { hay.contains($0) }) {
                fire(r.id, detail: "\(sender) · \(subject)")
            }
        }
    }

    private func event(_ type: TriggerType, app: NSRunningApplication? = nil) {
        for r in rules where r.enabled && r.trigger.type == type {
            if type == .appLaunch || type == .appQuit {
                guard let a = app else { continue }
                let want = BudToolManager.normalize(r.trigger.text)
                guard !want.isEmpty else { continue }
                let name = BudToolManager.normalize(a.localizedName ?? "")
                let bid = (a.bundleIdentifier ?? "").lowercased()
                guard name == want || name.contains(want) || bid == r.trigger.text.lowercased() else { continue }
                fire(r.id, detail: a.localizedName ?? "")
            } else {
                fire(r.id, detail: type.title)
            }
        }
    }

    // ── Le temps : un seul minuteur, réglé sur la prochaine échéance ──

    /// La prochaine échéance d'une règle horaire ou périodique.
    func nextFire(_ r: AutomationRule, after now: Date = Date()) -> Date? {
        guard r.enabled else { return nil }
        let cal = Calendar.current
        switch r.trigger.type {
        case .schedule:
            for d in 0...8 {
                guard let day = cal.date(byAdding: .day, value: d, to: now),
                      let at = cal.date(bySettingHour: r.trigger.hour, minute: r.trigger.minute, second: 0, of: day),
                      at > now else { continue }
                if r.trigger.weekdays.isEmpty || r.trigger.weekdays.contains(cal.component(.weekday, from: at)) {
                    return at
                }
            }
            return nil
        case .interval:
            let every = TimeInterval(max(5, r.trigger.intervalMinutes) * 60)
            let anchor = max(r.lastFired ?? startedAt, startedAt.addingTimeInterval(-every))
            var next = anchor.addingTimeInterval(every)
            if next <= now { next = now.addingTimeInterval(every) }
            return next
        default:
            return nil
        }
    }

    func reschedule(catchUp: Bool = false) {
        timer?.invalidate(); timer = nil
        let now = Date()
        let cal = Calendar.current

        // Une échéance horaire manquée pendant la veille, de moins d'une
        // heure, et pas encore tenue aujourd'hui : on la tient maintenant.
        if catchUp {
            for r in rules where r.enabled && r.trigger.type == .schedule {
                guard let due = cal.date(bySettingHour: r.trigger.hour, minute: r.trigger.minute, second: 0, of: now),
                      due <= now, now.timeIntervalSince(due) < 3600,
                      r.trigger.weekdays.isEmpty || r.trigger.weekdays.contains(cal.component(.weekday, from: due)),
                      (r.lastFired ?? .distantPast) < due else { continue }
                fire(r.id, detail: "rattrapé après la veille")
            }
        }

        let upcoming = rules.compactMap { nextFire($0, after: now) }
        if let soonest = upcoming.min() {
            let delay = max(1, soonest.timeIntervalSince(now))
            let t = Timer(timeInterval: delay, repeats: false) { [weak self] _ in self?.tick() }
            // Une tolérance : macOS regroupe ce réveil avec les siens.
            t.tolerance = min(60, delay * 0.1)
            RunLoop.main.add(t, forMode: .common)
            timer = t
        }
        scheduleDiskWatch()
    }

    private func tick() {
        let now = Date()
        for r in rules where r.enabled && r.trigger.type.isTimed {
            // Ce qui était dû dans la dernière minute.
            if let due = nextFire(r, after: now.addingTimeInterval(-61)), due <= now.addingTimeInterval(1) {
                fire(r.id, detail: r.trigger.summary)
            }
        }
        reschedule()
    }

    // ── L'espace disque : dix minutes, et seulement si une règle le veut ──

    private func scheduleDiskWatch() {
        let wanted = rules.contains { $0.enabled && $0.trigger.type == .diskLow }
        if !wanted { diskTimer?.invalidate(); diskTimer = nil; return }
        guard diskTimer == nil else { return }
        let t = Timer(timeInterval: 600, repeats: true) { [weak self] _ in self?.checkDisk() }
        t.tolerance = 60
        RunLoop.main.add(t, forMode: .common)
        diskTimer = t
        DispatchQueue.main.asyncAfter(deadline: .now() + 20) { [weak self] in self?.checkDisk() }
    }

    private func freeGB() -> Double? {
        let u = URL(fileURLWithPath: "/")
        guard let v = try? u.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]),
              let b = v.volumeAvailableCapacityForImportantUsage else { return nil }
        return Double(b) / 1_000_000_000
    }

    private func checkDisk() {
        guard let free = freeGB() else { return }
        for r in rules where r.enabled && r.trigger.type == .diskLow {
            let armed = diskArmed[r.id] ?? true
            if free < r.trigger.thresholdGB && armed {
                diskArmed[r.id] = false
                fire(r.id, detail: String(format: "%.1f Go libres", free))
            } else if free > r.trigger.thresholdGB + 1 {
                // Repasser au-dessus du seuil (avec une marge) réarme l'alerte.
                diskArmed[r.id] = true
            }
        }
    }

    // ── Les conditions ──

    /// nil si la condition est remplie, sinon pourquoi elle ne l'est pas.
    func conditionFails(_ c: ConditionRule, at now: Date = Date()) -> String? {
        let cal = Calendar.current
        let wd = cal.component(.weekday, from: now)
        let h = cal.component(.hour, from: now)
        let weekday = (2...6).contains(wd)
        switch c.kind {
        case .none:          return nil
        case .weekdays:      return weekday ? nil : "on est le week-end"
        case .weekend:       return weekday ? "on est en semaine" : nil
        case .workHours:     return weekday && (8..<18).contains(h) ? nil : "hors des heures de bureau"
        case .focusActive:   return hooks.isFocusActive() ? nil : "aucun focus actif"
        case .focusInactive: return hooks.isFocusActive() ? "un focus est en cours" : nil
        case .batteryBelow:
            let b = macBattery()
            if !b.has { return "ce Mac n'a pas de batterie" }
            return b.percent < c.batteryPercent ? nil : "batterie à \(b.percent) %"
        }
    }

    // ── Déclencher ──

    /// Le déclencheur s'est produit : délai, condition, puis action.
    private func fire(_ id: String, detail: String) {
        guard let i = rules.firstIndex(where: { $0.id == id }), rules[i].enabled else { return }
        let r = rules[i]
        if r.cooldownMinutes > 0, let last = r.lastFired,
           Date().timeIntervalSince(last) < TimeInterval(r.cooldownMinutes * 60) { return }
        rules[i].lastFired = Date()
        // Une condition non remplie n'encombre pas l'historique : elle est
        // normale (le briefing du samedi, par exemple).
        if conditionFails(r.condition) != nil { save(); return }
        perform(r, detail: detail, test: false)
    }

    /// « Tester maintenant » : l'action tout de suite, condition ignorée — mais
    /// les actions sensibles passent quand même par l'approbation.
    func test(_ id: String) {
        guard let r = rule(id) else { return }
        perform(r, detail: "test manuel", test: true)
    }

    private func record(_ ruleID: String, _ status: RunStatus, _ detail: String, test: Bool) -> String {
        let rec = RunRecord(status: status, detail: detail, test: test)
        if let i = rules.firstIndex(where: { $0.id == ruleID }) {
            rules[i].history.insert(rec, at: 0)
            rules[i].history = Array(rules[i].history.prefix(8))
        }
        save()
        return rec.id
    }

    private func update(_ ruleID: String, record: String, _ status: RunStatus, _ detail: String) {
        guard let i = rules.firstIndex(where: { $0.id == ruleID }),
              let j = rules[i].history.firstIndex(where: { $0.id == record }) else { return }
        rules[i].history[j].status = status
        rules[i].history[j].detail = detail
        rules[i].history[j].date = Date()
        save()
    }

    private func perform(_ r: AutomationRule, detail: String, test: Bool) {
        let a = r.action
        let h = hooks
        if a.kind.requiresApproval {
            requestApproval(r, detail: detail, test: test)
            return
        }
        switch a.kind {
        case .notify:
            let msg = a.text.isEmpty ? detail : a.text
            h.notify(r.name, msg)
            _ = record(r.id, .executed, "Notification : \(msg)", test: test)
        case .briefing:
            let rec = record(r.id, .executed, "Briefing en préparation…", test: test)
            h.briefing { [weak self] text in
                guard let s = self else { return }
                if text.isEmpty {
                    s.update(r.id, record: rec, .failed, "Briefing vide : aucune source disponible")
                } else {
                    h.say(text)
                    h.notify(r.name, "Briefing prêt dans le chat")
                    s.update(r.id, record: rec, .executed, "Briefing lu")
                }
            }
        case .workMode:
            VoiceSynthesizerManager.shared.mode = .off
            h.notify("Mode travail", "Voix en texte seul. Bonne journée !")
            _ = record(r.id, .executed, "Voix passée en texte seul", test: test)
        case .voiceOn:
            VoiceSynthesizerManager.shared.mode = .always
            h.notify(r.name, "Voix activée pour toutes les réponses")
            _ = record(r.id, .executed, "Voix activée", test: test)
        case .voiceOff:
            VoiceSynthesizerManager.shared.mode = .off
            h.notify(r.name, "Voix coupée")
            _ = record(r.id, .executed, "Voix coupée", test: test)
        case .startFocus:
            let msg = h.startFocus(a.minutes)
            h.notify(r.name, msg)
            _ = record(r.id, .executed, msg, test: test)
        case .terminal, .homeScene, .emptyTrash:
            break
        }
    }

    // ── Les actions sensibles : jamais sans vous ──

    private func requestApproval(_ r: AutomationRule, detail: String, test: Bool) {
        let a = r.action
        var item: ApprovalItem
        var message: String
        var icon = a.kind.icon
        var tint = warnColor
        var asRoot = false
        var command = a.text

        switch a.kind {
        case .terminal:
            guard !a.text.trimmingCharacters(in: .whitespaces).isEmpty else {
                _ = record(r.id, .failed, "Aucune commande saisie", test: test); return
            }
            let assess = CommandAnalyzer.assess(a.text)
            if assess.risk == .refused {
                // Une commande que BUD refuserait au Terminal n'est même pas proposée.
                _ = record(r.id, .failed, "Commande refusée par l'analyseur : " + assess.reasons.joined(separator: " ; "),
                           test: test)
                hooks.notify(r.name, "Commande refusée : elle ne sera pas proposée.")
                return
            }
            asRoot = assess.risk == .root
            command = asRoot ? assess.effective : a.text
            tint = asRoot ? dangerColor : warnColor
            icon = asRoot ? "lock.shield.fill" : "terminal.fill"
            let risks = assess.reasons.isEmpty ? "Lecture seule d'après l'analyse." : assess.reasons.joined(separator: " ; ")
            message = "L'automatisation « \(r.name) » veut exécuter :\n$ \(a.text)\n\(risks)"
                + (asRoot ? "\nPrivilèges administrateur : macOS demandera votre mot de passe." : "")
            item = ApprovalItem(id: "cmd", label: "$ " + a.text, detail: risks, icon: "terminal", selected: true)
        case .homeScene:
            message = "L'automatisation « \(r.name) » veut lancer la scène « \(a.text) »."
            item = ApprovalItem(id: "scene", label: "Scène « \(a.text) »", detail: "Domotique", icon: "house", selected: true)
        case .emptyTrash:
            message = "L'automatisation « \(r.name) » veut vider la corbeille. C'est définitif."
            tint = dangerColor
            item = ApprovalItem(id: "trash", label: "Vider la corbeille", detail: "Suppression définitive",
                                icon: "trash", selected: true)
        default:
            return
        }

        let approvalID = "auto:\(r.id):\(Int(Date().timeIntervalSince1970))"
        let rec = record(r.id, .pending, "En attente de votre validation (\(detail))", test: test)
        awaiting[approvalID] = (rule: r.id, record: rec, performed: false)
        let ruleID = r.id, name = r.name, kind = a.kind, sceneName = a.text, root = asRoot, cmd = command

        let req = ApprovalRequest(title: name, message: message, items: [item],
                                  confirmLabel: kind == .terminal ? "Exécuter" : (kind == .emptyTrash ? "Vider" : "Lancer"),
                                  destructive: kind != .homeScene) { [weak self] _, finish in
            DispatchQueue.main.async {
                guard let s = self else { return }
                s.awaiting[approvalID]?.performed = true
                let end: (Bool, String) -> Void = { ok, text in
                    s.update(ruleID, record: rec, ok ? .executed : .failed, text)
                    s.awaiting[approvalID] = nil
                    finish(AgentResult(status: ok ? .success : .failure, expression: ok ? .happy : .sad,
                                       headline: "\(name) : \(text)"))
                }
                switch kind {
                case .terminal:
                    var out = ""
                    _ = TerminalManager.shared.run(cmd, asRoot: root, output: { out += $0 }) { status, note in
                        let tail = out.trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: "\n").suffix(2)
                            .joined(separator: " ⏎ ")
                        if root && out.contains("(-128)") { return end(false, "élévation annulée, rien n'a été exécuté") }
                        end(status == 0 && note == nil,
                            (status == 0 ? "terminée" : "code \(status)") + (tail.isEmpty ? "" : " — " + String(tail.prefix(120))))
                    }
                case .homeScene:
                    let want = BudToolManager.normalize(sceneName)
                    guard let sc = SmartHomeHub.shared.scenes.first(where: {
                        BudToolManager.normalize($0.title) == want || BudToolManager.normalize($0.title).contains(want)
                    }) else { return end(false, "scène « \(sceneName) » introuvable") }
                    SmartHomeHub.shared.play(sc) { msg, ok in end(ok, msg) }
                case .emptyTrash:
                    s.hooks.emptyTrash { msg in end(true, msg) }
                default:
                    end(false, "action inconnue")
                }
            }
        }
        ApprovalManager.shared.submit(id: approvalID, node: "automations", source: "Automatisation", title: name,
                                      message: message, icon: icon, tint: tint, request: req)
    }

    /// La demande a quitté la file. Si elle n'a pas été exécutée dans la
    /// seconde, c'est qu'elle a été refusée.
    private func approvalResolved(_ id: String) {
        guard awaiting[id] != nil else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
            guard let s = self, let w = s.awaiting[id], !w.performed else { return }
            s.awaiting[id] = nil
            s.update(w.rule, record: w.record, .rejected, "Rejeté : rien n'a été exécuté")
        }
    }
}
