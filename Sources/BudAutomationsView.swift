import Cocoa

// ═══════════════════════════════════════════════════════════
//  Flux → Automatisations
//
//  Chaque règle est une chaîne de trois nœuds reliés par des
//  courbes, comme dans n8n :
//
//     [⏱ Déclencheur] ⌒ [◇ Condition] ⌒ [▶ Action 🔒]
//
//  • le déclencheur porte une horloge (temps) ou un éclair
//    (événement), et un point vert quand la règle est active ;
//  • la condition est pointillée quand il n'y en a pas
//    (« Toujours ») ;
//  • l'action porte un cadenas quand elle passe par votre
//    validation (ApprovalManager).
//
//  Sous la chaîne : les dernières exécutions, en pastilles
//  (exécuté, en attente d'approbation, rejeté, échec), et à
//  droite l'interrupteur, « Tester » et le menu de la règle.
//
//  Rien ne s'anime en continu : seuls les survols (0,16 s).
// ═══════════════════════════════════════════════════════════

final class AutomationsView: NSView {

    private let scroll = NSScrollView()
    private let list = FlippedView()
    private var observer: Any?

    override init(frame: NSRect) {
        super.init(frame: frame)
        scroll.frame = bounds
        scroll.autoresizingMask = [.width, .height]
        scroll.drawsBackground = false
        // Pas de barre (elle passait sur le contenu) : on défile au pavé.
        scroll.hasVerticalScroller = false
        scroll.hasHorizontalScroller = false
        scroll.documentView = list
        addSubview(scroll)
        observer = NotificationCenter.default.addObserver(forName: .budAutomationsChanged, object: nil,
                                                          queue: .main) { [weak self] _ in self?.reload() }
        reload()
    }
    required init?(coder: NSCoder) { fatalError() }
    deinit { if let o = observer { NotificationCenter.default.removeObserver(o) } }

    func reload() {
        list.subviews.forEach { $0.removeFromSuperview() }
        let W = bounds.width
        let rules = AutomationEngine.shared.rules
        guard !rules.isEmpty else { return emptyState() }
        var y: CGFloat = 2
        for r in rules {
            let row = AutomationRowView(frame: NSRect(x: 0, y: y, width: W, height: AutomationRowView.height), rule: r)
            list.addSubview(row)
            y += AutomationRowView.height + 10
        }
        list.frame = NSRect(x: 0, y: 0, width: W, height: max(bounds.height, y))
    }

    private func emptyState() {
        let W = bounds.width, H = bounds.height
        list.frame = NSRect(x: 0, y: 0, width: W, height: H)
        let card = NSView(frame: NSRect(x: 0, y: 0, width: W, height: H))
        _ = mkCard(card, card.bounds, radius: Radius.l, alpha: 0.05)
        list.addSubview(card)
        let top = H / 2 - 92
        let icon = NSImageView(frame: NSRect(x: W / 2 - 18, y: top, width: 36, height: 36))
        icon.image = NSImage(systemSymbolName: "bolt.horizontal.circle.fill", accessibilityDescription: nil)
        icon.symbolConfiguration = .init(pointSize: 28, weight: .semibold)
        icon.contentTintColor = TH.accent
        list.addSubview(icon)
        list.addSubview(mkLabel("Aucune automatisation", NSRect(x: 0, y: top + 44, width: W, height: 22), 15, .bold,
                                alpha: 1, .center))
        list.addSubview(mkLabel("Un déclencheur, une condition, une action. Les actions sensibles attendent votre validation.",
                                NSRect(x: 20, y: top + 68, width: W - 40, height: 18), 11.5, .medium, alpha: 0.55, .center))
        var x: CGFloat = 0
        var buttons: [GlassButton] = []
        for (title, ic, make) in AutomationTemplates.all {
            let b = GlassButton(frame: NSRect(x: 0, y: top + 100, width: 100, height: 32), title: title, icon: ic, compact: true)
            b.frame.size.width = b.idealWidth()
            b.onClick = { _ in AutomationEngine.shared.add(make()) }
            buttons.append(b)
            x += b.frame.width + 8
        }
        var bx = max(12, (W - (x - 8)) / 2)
        for b in buttons {
            b.frame.origin.x = bx
            list.addSubview(b)
            bx += b.frame.width + 8
        }
    }

    /// Le menu « + Nouvelle automatisation » : les modèles, puis l'éditeur.
    static func showNewMenu(from b: NSView) {
        let menu = NSMenu()
        for (title, icon, make) in AutomationTemplates.all {
            let t = MenuTarget { AutomationEngine.shared.add(make()) }
            let i = NSMenuItem(title: title, action: #selector(MenuTarget.fire(_:)), keyEquivalent: "")
            i.target = t; i.representedObject = t
            i.image = NSImage(systemSymbolName: icon, accessibilityDescription: nil)
            menu.addItem(i)
        }
        menu.addItem(.separator())
        let t = MenuTarget { AutomationEditor.show(from: b, rule: nil) }
        let custom = NSMenuItem(title: "Personnalisée…", action: #selector(MenuTarget.fire(_:)), keyEquivalent: "")
        custom.target = t; custom.representedObject = t
        custom.image = NSImage(systemSymbolName: "slider.horizontal.3", accessibilityDescription: nil)
        menu.addItem(custom)
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: b.bounds.height + 4), in: b)
    }
}

// ─────────────────────────────────────────────────────────
//  Une règle
// ─────────────────────────────────────────────────────────

final class AutomationRowView: NSView {

    static let height: CGFloat = 138

    private let rule: AutomationRule
    private var nodes: [AutoNodeView] = []
    private var hover: CGFloat = 0
    private var hoverTarget: CGFloat = 0
    private var anim: Timer?
    private var tracking: NSTrackingArea?

    override var isFlipped: Bool { true }

    init(frame: NSRect, rule: AutomationRule) {
        self.rule = rule
        super.init(frame: frame)
        build()
    }
    required init?(coder: NSCoder) { fatalError() }

    private func build() {
        let W = bounds.width
        let r = rule

        // ── Le titre, l'interrupteur ──
        addSubview(mkLabel(r.name, NSRect(x: 16, y: 10, width: W - 150, height: 20), 14, .bold))
        let state = r.enabled ? "Active" : "En pause"
        let next: String
        if r.enabled, let d = AutomationEngine.shared.nextFire(r) {
            let f = DateFormatter()
            f.locale = Locale(identifier: "fr_FR")
            f.dateFormat = Calendar.current.isDateInToday(d) ? "'aujourd’hui à' HH:mm" : "EEEE 'à' HH:mm"
            next = " · prochaine : " + f.string(from: d)
        } else { next = "" }
        addSubview(mkLabel(state + next, NSRect(x: 16, y: 30, width: W - 150, height: 15), 10.5, .medium, alpha: 0.5))

        let sw = NSSwitch(frame: NSRect(x: W - 58, y: 12, width: 42, height: 24))
        sw.state = r.enabled ? .on : .off
        sw.controlSize = .small
        sw.target = self
        sw.action = #selector(toggled(_:))
        sw.toolTip = r.enabled ? "Mettre en pause" : "Activer"
        addSubview(sw)

        // ── La chaîne ──
        let chainY: CGFloat = 52
        let gap: CGFloat = 34
        let nw = (W - 32 - gap * 2) / 3
        let t = r.trigger
        let trigger = AutoNodeView(frame: NSRect(x: 16, y: chainY, width: nw, height: 44),
                                   role: "DÉCLENCHEUR", icon: t.type.isTimed ? "clock.fill" : "bolt.fill",
                                   title: t.summary, tint: NSColor(calibratedRed: 0.38, green: 0.66, blue: 1, alpha: 1))
        trigger.badge = r.enabled ? .active : .inactive
        trigger.toolTip = t.type.title
        let cond = AutoNodeView(frame: NSRect(x: 16 + nw + gap, y: chainY + 10, width: nw, height: 44),
                                role: "CONDITION", icon: r.condition.kind.icon, title: r.condition.summary,
                                tint: NSColor(calibratedRed: 1, green: 0.72, blue: 0.25, alpha: 1))
        cond.dashed = r.condition.kind == .none
        cond.toolTip = r.condition.kind.title
        let act = AutoNodeView(frame: NSRect(x: 16 + (nw + gap) * 2, y: chainY, width: nw, height: 44),
                               role: r.action.kind.requiresApproval ? "ACTION · VALIDATION" : "ACTION",
                               icon: r.action.kind.icon, title: r.action.summary,
                               tint: r.action.kind.requiresApproval ? NodeStatus.needsApproval.color : NodeStatus.success.color)
        act.badge = r.action.kind.requiresApproval ? .lock : .none
        act.toolTip = r.action.kind.requiresApproval
            ? "\(r.action.kind.title) — soumis à votre validation (section Agents)" : r.action.kind.title
        nodes = [trigger, cond, act]
        for n in nodes {
            n.onClick = { [weak self] in
                guard let s = self else { return }
                AutomationEditor.show(from: n, rule: s.rule)
            }
            addSubview(n)
        }

        // ── L'historique, et les commandes ──
        let rowY: CGFloat = 106
        let more = GlassButton(frame: NSRect(x: W - 16 - 30, y: rowY, width: 30, height: 24),
                               title: "", icon: "ellipsis", compact: true)
        more.toolTip = "Modifier, dupliquer, supprimer"
        more.onClick = { [weak self] b in self?.showMenu(from: b) }
        addSubview(more)
        let test = GlassButton(frame: NSRect(x: 0, y: rowY, width: 100, height: 24),
                               title: "Tester maintenant", icon: "play.fill", compact: true)
        test.frame.size.width = test.idealWidth()
        test.frame.origin.x = more.frame.minX - 8 - test.frame.width
        test.toolTip = r.action.kind.requiresApproval
            ? "Crée une vraie demande de validation : rien ne s'exécute sans vous." : "Exécute l'action maintenant."
        let id = r.id
        test.onClick = { _ in AutomationEngine.shared.test(id) }
        addSubview(test)

        var x: CGFloat = 16
        let maxX = test.frame.minX - 8
        if r.history.isEmpty {
            addSubview(mkLabel("Jamais exécutée", NSRect(x: x, y: rowY + 5, width: maxX - x, height: 15), 11, .medium, alpha: 0.4))
        }
        for rec in r.history.prefix(4) {
            let pill = RunPillView(record: rec)
            pill.frame.origin = NSPoint(x: x, y: rowY + 1)
            guard pill.frame.maxX <= maxX else { break }
            addSubview(pill)
            x += pill.frame.width + 6
        }
    }

    @objc private func toggled(_ s: NSSwitch) {
        AutomationEngine.shared.setEnabled(rule.id, s.state == .on)
    }

    private func showMenu(from b: NSView) {
        let menu = NSMenu()
        let r = rule
        func add(_ title: String, _ icon: String, _ f: @escaping () -> Void) {
            let t = MenuTarget(f)
            let i = NSMenuItem(title: title, action: #selector(MenuTarget.fire(_:)), keyEquivalent: "")
            i.target = t; i.representedObject = t
            i.image = NSImage(systemSymbolName: icon, accessibilityDescription: nil)
            menu.addItem(i)
        }
        add("Modifier…", "slider.horizontal.3") { AutomationEditor.show(from: b, rule: r) }
        add("Dupliquer", "plus.square.on.square") {
            var c = r
            c.id = UUID().uuidString
            c.name = r.name + " (copie)"
            c.history = []
            c.lastFired = nil
            c.enabled = false
            AutomationEngine.shared.add(c)
        }
        if !r.history.isEmpty {
            menu.addItem(.separator())
            let f = DateFormatter()
            f.locale = Locale(identifier: "fr_FR")
            f.dateFormat = "d MMM HH:mm"
            for rec in r.history {
                let i = NSMenuItem(title: "\(f.string(from: rec.date)) — \(rec.status.label)\(rec.test ? " (test)" : "") : \(rec.detail)",
                                   action: nil, keyEquivalent: "")
                i.isEnabled = false
                menu.addItem(i)
            }
        }
        menu.addItem(.separator())
        add("Supprimer", "trash") { AutomationEngine.shared.remove(r.id) }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: b.bounds.height + 4), in: b)
    }

    // ── Survol ──

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let t = tracking { removeTrackingArea(t) }
        let t = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                               owner: self, userInfo: nil)
        addTrackingArea(t)
        tracking = t
    }
    override func mouseEntered(with e: NSEvent) { animate(to: 1) }
    override func mouseExited(with e: NSEvent) { animate(to: 0) }

    private func animate(to v: CGFloat) {
        hoverTarget = v
        guard anim == nil else { return }
        let t = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] tm in
            guard let s = self else { tm.invalidate(); return }
            let step: CGFloat = 1.0 / (0.16 * 60)
            s.hover = s.hover < s.hoverTarget ? min(s.hoverTarget, s.hover + step) : max(s.hoverTarget, s.hover - step)
            s.needsDisplay = true
            if s.hover == s.hoverTarget { tm.invalidate(); s.anim = nil }
        }
        RunLoop.main.add(t, forMode: .common)
        anim = t
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { anim?.invalidate(); anim = nil }
    }

    // ── Dessin : la carte, puis les liens ──

    override func draw(_ dirty: NSRect) {
        let k = 1 - pow(1 - hover, 3)
        let card = bounds.insetBy(dx: 0.5, dy: 0.5)
        let path = NSBezierPath(roundedRect: card, xRadius: Radius.l, yRadius: Radius.l)
        let base = TH.fill(0.05)
        (base.blended(withFraction: k * 0.5, of: TH.fill(0.12)) ?? base).setFill()
        path.fill()
        let edge = TH.fill(0.10)
        (edge.blended(withFraction: k, of: TH.accent.withAlphaComponent(0.45)) ?? edge).setStroke()
        path.lineWidth = 1
        path.stroke()

        // Les liens : une courbe de Bézier de la sortie d'un nœud à l'entrée
        // du suivant, pleine et colorée si la règle est active.
        guard nodes.count == 3 else { return }
        for i in 0..<2 {
            let a = nodes[i].frame, b = nodes[i + 1].frame
            let p0 = NSPoint(x: a.maxX, y: a.midY), p3 = NSPoint(x: b.minX, y: b.midY)
            let dx = (p3.x - p0.x) * 0.6
            let link = NSBezierPath()
            link.move(to: p0)
            link.curve(to: p3, controlPoint1: NSPoint(x: p0.x + dx, y: p0.y), controlPoint2: NSPoint(x: p3.x - dx, y: p3.y))
            link.lineWidth = 2
            if rule.enabled {
                TH.accent.withAlphaComponent(0.55 + 0.35 * k).setStroke()
            } else {
                TH.fill(0.28).setStroke()
                link.setLineDash([4, 4], count: 2, phase: 0)
            }
            link.stroke()
            // Les ports : un point à chaque bout.
            for (p, c) in [(p0, nodes[i].tint), (p3, nodes[i + 1].tint)] {
                let dot = NSBezierPath(ovalIn: NSRect(x: p.x - 3.5, y: p.y - 3.5, width: 7, height: 7))
                (rule.enabled ? c : TH.fill(0.35)).setFill()
                dot.fill()
            }
        }
    }
}

// ─────────────────────────────────────────────────────────
//  Un nœud de la chaîne
// ─────────────────────────────────────────────────────────

final class AutoNodeView: NSView {

    enum Badge { case none, active, inactive, lock }

    let role: String, icon: String, title: String, tint: NSColor
    var badge: Badge = .none { didSet { needsDisplay = true } }
    var dashed = false { didSet { needsDisplay = true } }
    var onClick: (() -> Void)?

    private var hover: CGFloat = 0
    private var target: CGFloat = 0
    private var anim: Timer?
    private var tracking: NSTrackingArea?

    init(frame: NSRect, role: String, icon: String, title: String, tint: NSColor) {
        self.role = role; self.icon = icon; self.title = title; self.tint = tint
        super.init(frame: frame)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let t = tracking { removeTrackingArea(t) }
        let t = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                               owner: self, userInfo: nil)
        addTrackingArea(t)
        tracking = t
    }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }
    override func mouseEntered(with e: NSEvent) { animate(to: 1) }
    override func mouseExited(with e: NSEvent) { animate(to: 0) }
    override func mouseUp(with e: NSEvent) {
        if bounds.contains(convert(e.locationInWindow, from: nil)) { onClick?() }
    }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { anim?.invalidate(); anim = nil }
    }

    private func animate(to v: CGFloat) {
        target = v
        guard anim == nil else { return }
        let t = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] tm in
            guard let s = self else { tm.invalidate(); return }
            let step: CGFloat = 1.0 / (0.16 * 60)
            s.hover = s.hover < s.target ? min(s.target, s.hover + step) : max(s.target, s.hover - step)
            s.needsDisplay = true
            if s.hover == s.target { tm.invalidate(); s.anim = nil }
        }
        RunLoop.main.add(t, forMode: .common)
        anim = t
    }

    override func draw(_ dirty: NSRect) {
        let k = 1 - pow(1 - hover, 3)
        let r = bounds.insetBy(dx: 1, dy: 1)
        let path = NSBezierPath(roundedRect: r, xRadius: 11, yRadius: 11)
        let fill = TH.fill(0.07)
        (fill.blended(withFraction: k, of: tint.withAlphaComponent(0.20)) ?? fill).setFill()
        path.fill()
        let edge = dashed ? TH.fill(0.22) : tint.withAlphaComponent(0.45)
        (edge.blended(withFraction: k, of: tint.withAlphaComponent(0.85)) ?? edge).setStroke()
        path.lineWidth = 1.2
        if dashed { path.setLineDash([4, 3], count: 2, phase: 0) }
        path.stroke()

        // L'icône, dans sa pastille.
        let ic = NSRect(x: 8, y: (bounds.height - 26) / 2, width: 26, height: 26)
        tint.withAlphaComponent(dashed ? 0.10 : 0.20).setFill()
        NSBezierPath(roundedRect: ic, xRadius: 8, yRadius: 8).fill()
        drawSymbol(icon, center: NSPoint(x: ic.midX, y: ic.midY), size: 12, weight: .semibold,
                   color: dashed ? TH.dim(0.55) : tint)

        let x = ic.maxX + 8
        let w = bounds.width - x - (badge == .none ? 8 : 22)
        drawString(role, in: NSRect(x: x, y: bounds.height / 2 + 2, width: w, height: 12), size: 8.5, weight: .bold,
                   color: TH.dim(0.5))
        drawString(title, in: NSRect(x: x, y: bounds.height / 2 - 15, width: w, height: 15), size: 11.5, weight: .semibold,
                   color: TH.text.withAlphaComponent(dashed ? 0.6 : 0.92))

        // Le badge : actif (point vert), inactif (point gris), validation (cadenas).
        let bc = NSPoint(x: bounds.width - 12, y: bounds.height - 12)
        switch badge {
        case .active, .inactive:
            let col = badge == .active ? NodeStatus.success.color : NodeStatus.idle.color
            if badge == .active {
                col.withAlphaComponent(0.25).setFill()
                NSBezierPath(ovalIn: NSRect(x: bc.x - 6, y: bc.y - 6, width: 12, height: 12)).fill()
            }
            col.setFill()
            NSBezierPath(ovalIn: NSRect(x: bc.x - 3.5, y: bc.y - 3.5, width: 7, height: 7)).fill()
        case .lock:
            drawSymbol("lock.fill", center: bc, size: 10, weight: .bold, color: NodeStatus.needsApproval.color)
        case .none:
            break
        }
    }
}

// ─────────────────────────────────────────────────────────
//  Une exécution, en pastille
// ─────────────────────────────────────────────────────────

final class RunPillView: NSView {
    private let record: RunRecord
    private let text: String

    init(record: RunRecord) {
        self.record = record
        let f = RelativeDateTimeFormatter()
        f.locale = Locale(identifier: "fr_FR")
        f.unitsStyle = .short
        let when = f.localizedString(for: record.date, relativeTo: Date())
        text = record.status.label + " · " + when + (record.test ? " · test" : "")
        let w = textWidth(text, size: 10, weight: .semibold) + 24
        super.init(frame: NSRect(x: 0, y: 0, width: w, height: 22))
        toolTip = record.detail
    }
    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirty: NSRect) {
        let c = record.status.color
        let r = bounds.insetBy(dx: 0.5, dy: 0.5)
        let p = NSBezierPath(roundedRect: r, xRadius: r.height / 2, yRadius: r.height / 2)
        c.withAlphaComponent(0.14).setFill()
        p.fill()
        c.withAlphaComponent(0.4).setStroke()
        p.stroke()
        c.setFill()
        NSBezierPath(ovalIn: NSRect(x: 8, y: bounds.midY - 3, width: 6, height: 6)).fill()
        drawString(text, in: NSRect(x: 18, y: (bounds.height - 13) / 2, width: bounds.width - 22, height: 13),
                   size: 10, weight: .semibold, color: TH.text.withAlphaComponent(0.85))
    }
}

// ═══════════════════════════════════════════════════════════
//  L'éditeur
// ═══════════════════════════════════════════════════════════

final class AutomationEditor: NSViewController, NSTextFieldDelegate {

    private static var popover: NSPopover?

    static func show(from anchor: NSView, rule: AutomationRule?) {
        popover?.close()
        let p = NSPopover()
        p.contentViewController = AutomationEditor(rule: rule)
        p.behavior = .transient
        p.appearance = NSAppearance(named: TH.dark ? .darkAqua : .aqua)
        p.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .maxY)
        popover = p
    }

    private var draft: AutomationRule
    private let isNew: Bool
    private let W: CGFloat = 420
    private var root: FlippedView!

    private var nameField: NSTextField?
    private var hourField: NSTextField?
    private var paramField: NSTextField?
    private var condField: NSTextField?
    private var actionField: NSTextField?
    private var cooldownField: NSTextField?
    private var note: NSTextField?

    init(rule: AutomationRule?) {
        isNew = rule == nil
        draft = rule ?? AutomationRule(name: "Nouvelle automatisation", trigger: TriggerSpec(type: .schedule),
                                       action: AutomationAction(.notify, text: "C'est l'heure !"))
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        root = FlippedView(frame: NSRect(x: 0, y: 0, width: W, height: 400))
        view = root
        rebuild()
    }

    /// Relit les champs dans le brouillon (avant une reconstruction).
    private func collect() {
        if let f = nameField { draft.name = f.stringValue.trimmingCharacters(in: .whitespaces) }
        if let f = hourField {
            let parts = f.stringValue.split(whereSeparator: { ":hH. ".contains($0) }).compactMap { Int($0) }
            if let h = parts.first, (0...23).contains(h) { draft.trigger.hour = h }
            draft.trigger.minute = parts.count > 1 && (0...59).contains(parts[1]) ? parts[1] : 0
        }
        if let f = paramField {
            let v = f.stringValue.trimmingCharacters(in: .whitespaces)
            switch draft.trigger.type {
            case .interval: draft.trigger.intervalMinutes = max(5, Int(v) ?? 60)
            case .diskLow:  draft.trigger.thresholdGB = max(1, Double(v.replacingOccurrences(of: ",", with: ".")) ?? 20)
            default:        draft.trigger.text = v
            }
        }
        if let f = condField { draft.condition.batteryPercent = min(95, max(5, Int(f.stringValue) ?? 30)) }
        if let f = actionField {
            let v = f.stringValue.trimmingCharacters(in: .whitespaces)
            if draft.action.kind == .startFocus { draft.action.minutes = min(120, max(5, Int(v) ?? 25)) }
            else { draft.action.text = v }
        }
        if let f = cooldownField { draft.cooldownMinutes = max(0, Int(f.stringValue) ?? 0) }
    }

    private func rebuild() {
        root.subviews.forEach { $0.removeFromSuperview() }
        nameField = nil; hourField = nil; paramField = nil; condField = nil; actionField = nil; cooldownField = nil
        var y: CGFloat = 16

        root.addSubview(mkLabel(isNew ? "Nouvelle automatisation" : "Modifier l'automatisation",
                                NSRect(x: 18, y: y, width: W - 36, height: 22), 15, .semibold))
        y += 32
        nameField = field(at: &y, label: "Nom", value: draft.name)

        // ── Déclencheur ──
        section("DÉCLENCHEUR", &y)
        let tp = popup(at: &y, label: "Quand", items: TriggerType.allCases.map { ($0.title, $0.icon) },
                       selected: TriggerType.allCases.firstIndex(of: draft.trigger.type) ?? 0)
        tp.action = #selector(triggerChanged(_:))
        switch draft.trigger.type {
        case .schedule:
            hourField = field(at: &y, label: "Heure", value: String(format: "%02d:%02d", draft.trigger.hour, draft.trigger.minute),
                              width: 80)
            dayChips(&y)
        case .interval:
            paramField = field(at: &y, label: "Minutes", value: String(draft.trigger.intervalMinutes), width: 80)
        case .appLaunch, .appQuit:
            paramField = field(at: &y, label: "App", value: draft.trigger.text, placeholder: "Safari, Xcode…")
        case .priorityMail:
            paramField = field(at: &y, label: "Mots-clés", value: draft.trigger.text,
                               placeholder: "urgent, important (par défaut)")
        case .diskLow:
            paramField = field(at: &y, label: "Seuil (Go)", value: String(Int(draft.trigger.thresholdGB)), width: 80)
        case .wake, .unlock:
            break
        }

        // ── Condition ──
        section("CONDITION", &y)
        let cp = popup(at: &y, label: "Si", items: ConditionKind.allCases.map { ($0.title, $0.icon) },
                       selected: ConditionKind.allCases.firstIndex(of: draft.condition.kind) ?? 0)
        cp.action = #selector(conditionChanged(_:))
        if draft.condition.kind == .batteryBelow {
            condField = field(at: &y, label: "Sous (%)", value: String(draft.condition.batteryPercent), width: 80)
        }

        // ── Action ──
        section("ACTION", &y)
        let ap = popup(at: &y, label: "Faire", items: ActionKind.allCases.map {
            ($0.title + ($0.requiresApproval ? "  🔒" : ""), $0.icon)
        }, selected: ActionKind.allCases.firstIndex(of: draft.action.kind) ?? 0)
        ap.action = #selector(actionChanged(_:))
        switch draft.action.kind {
        case .notify:
            actionField = field(at: &y, label: "Message", value: draft.action.text, placeholder: "Le texte de la notification")
        case .terminal:
            actionField = field(at: &y, label: "Commande", value: draft.action.text, placeholder: "ex. brew update")
            actionField?.font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
        case .homeScene:
            actionField = field(at: &y, label: "Scène", value: draft.action.text, placeholder: "Départ, Retour, Nuit…")
        case .startFocus:
            actionField = field(at: &y, label: "Minutes", value: String(draft.action.minutes), width: 80)
        default:
            break
        }
        if draft.action.kind.requiresApproval {
            let n = mkLabel("🔒 Ne s'exécute jamais seule : chaque déclenchement crée une demande dans Agents, que vous "
                            + "validez ou refusez.", NSRect(x: 18, y: y, width: W - 36, height: 30), 10.5, .medium, alpha: 0.6)
            n.maximumNumberOfLines = 2
            n.lineBreakMode = .byWordWrapping
            n.cell?.usesSingleLineMode = false
            root.addSubview(n)
            y += 34
        }

        section("OPTIONS", &y)
        cooldownField = field(at: &y, label: "Délai (min)", value: String(draft.cooldownMinutes), width: 80,
                              hint: "entre deux déclenchements, 0 : aucun")

        // ── Boutons ──
        y += 6
        let save = GlassButton(frame: NSRect(x: W - 18 - 130, y: y, width: 130, height: 32),
                               title: isNew ? "Créer" : "Enregistrer", icon: "checkmark", prominent: true)
        save.onClick = { [weak self] _ in self?.commit() }
        root.addSubview(save)
        let cancel = GlassButton(frame: NSRect(x: save.frame.minX - 10 - 100, y: y, width: 100, height: 32),
                                 title: "Annuler", icon: "xmark")
        cancel.onClick = { [weak self] _ in self?.close() }
        root.addSubview(cancel)
        note = mkLabel("", NSRect(x: 18, y: y + 8, width: cancel.frame.minX - 26, height: 16), 11, .medium, alpha: 0.7)
        root.addSubview(note!)
        y += 46

        root.frame.size = NSSize(width: W, height: y)
        preferredContentSize = root.frame.size
    }

    // ── Petits constructeurs ──

    private func section(_ title: String, _ y: inout CGFloat) {
        y += 4
        root.addSubview(mkLabel(title, NSRect(x: 18, y: y, width: W - 36, height: 13), 9.5, .bold, alpha: 0.45))
        y += 18
    }

    private func field(at y: inout CGFloat, label: String, value: String, placeholder: String = "",
                       width: CGFloat? = nil, hint: String = "") -> NSTextField {
        root.addSubview(mkLabel(label, NSRect(x: 18, y: y + 4, width: 90, height: 18), 12, .medium))
        let f = NSTextField(frame: NSRect(x: 112, y: y, width: width ?? (W - 130), height: 24))
        f.stringValue = value
        f.placeholderString = placeholder
        f.delegate = self
        root.addSubview(f)
        if !hint.isEmpty, let w = width {
            root.addSubview(mkLabel(hint, NSRect(x: 112 + w + 8, y: y + 5, width: W - 112 - w - 26, height: 15),
                                    10.5, .medium, alpha: 0.5))
        }
        y += 32
        return f
    }

    private func popup(at y: inout CGFloat, label: String, items: [(String, String)], selected: Int) -> NSPopUpButton {
        root.addSubview(mkLabel(label, NSRect(x: 18, y: y + 4, width: 90, height: 18), 12, .medium))
        let p = NSPopUpButton(frame: NSRect(x: 110, y: y - 1, width: W - 126, height: 26), pullsDown: false)
        for (t, ic) in items {
            p.addItem(withTitle: t)
            p.lastItem?.image = NSImage(systemSymbolName: ic, accessibilityDescription: nil)
        }
        p.selectItem(at: selected)
        p.target = self
        root.addSubview(p)
        y += 34
        return p
    }

    /// Les jours, en pastilles à cocher (aucune cochée : tous les jours).
    private func dayChips(_ y: inout CGFloat) {
        root.addSubview(mkLabel("Jours", NSRect(x: 18, y: y + 5, width: 90, height: 18), 12, .medium))
        var x: CGFloat = 112
        let w: CGFloat = (W - 130 - 6 * 5) / 7
        for d in Weekdays.order {
            let on = draft.trigger.weekdays.contains(d)
            let b = GlassButton(frame: NSRect(x: x, y: y, width: w, height: 26), title: Weekdays.short[d] ?? "",
                                compact: true)
            b.selected = on
            b.onClick = { [weak self] btn in
                guard let s = self else { return }
                s.collect()
                if let i = s.draft.trigger.weekdays.firstIndex(of: d) { s.draft.trigger.weekdays.remove(at: i) }
                else { s.draft.trigger.weekdays.append(d) }
                (btn as? GlassButton)?.selected = s.draft.trigger.weekdays.contains(d)
            }
            root.addSubview(b)
            x += w + 5
        }
        y += 30
        root.addSubview(mkLabel(draft.trigger.weekdays.isEmpty ? "Aucun jour coché : tous les jours." : "",
                                NSRect(x: 112, y: y - 2, width: W - 130, height: 14), 10, .medium, alpha: 0.45))
        y += 14
    }

    // ── Réactions ──

    @objc private func triggerChanged(_ p: NSPopUpButton) {
        collect()
        let t = TriggerType.allCases[max(0, p.indexOfSelectedItem)]
        if t != draft.trigger.type {
            let keepDays = draft.trigger.weekdays
            draft.trigger = TriggerSpec(type: t)
            draft.trigger.weekdays = keepDays
        }
        rebuild()
    }

    @objc private func conditionChanged(_ p: NSPopUpButton) {
        collect()
        draft.condition.kind = ConditionKind.allCases[max(0, p.indexOfSelectedItem)]
        rebuild()
    }

    @objc private func actionChanged(_ p: NSPopUpButton) {
        collect()
        let k = ActionKind.allCases[max(0, p.indexOfSelectedItem)]
        if k != draft.action.kind { draft.action = AutomationAction(k) }
        rebuild()
    }

    private func commit() {
        collect()
        if draft.name.isEmpty { draft.name = draft.action.kind.title }
        // Ce qui manque se dit avant d'enregistrer, pas au premier déclenchement.
        var missing: String?
        if (draft.trigger.type == .appLaunch || draft.trigger.type == .appQuit) && draft.trigger.text.isEmpty {
            missing = "Indiquez l'app à surveiller."
        }
        if draft.action.kind == .terminal {
            if draft.action.text.isEmpty { missing = "Saisissez la commande." }
            else if CommandAnalyzer.assess(draft.action.text).risk == .refused {
                missing = "Cette commande est refusée par l'analyseur du Terminal."
            }
        }
        if draft.action.kind == .homeScene && draft.action.text.isEmpty { missing = "Indiquez la scène." }
        if let m = missing { note?.stringValue = m; note?.textColor = dangerColor; return }
        if isNew { AutomationEngine.shared.add(draft) } else { AutomationEngine.shared.replace(draft) }
        close()
    }

    private func close() { Self.popover?.close() }
}
