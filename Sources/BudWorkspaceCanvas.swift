import Cocoa

// ═══════════════════════════════════════════════════════════
//  BUD Workspace — le canevas
//
//  Le plan de travail façon n8n, en grand :
//
//  · Les cartes se déplacent librement. Il faut glisser de 4 pt
//    pour que ce soit un déplacement : en deçà, c'est un clic
//    (sélection, interrupteur, Exécuter). Elles s'aimantent sur
//    une grille de 16 pt, et leur place est enregistrée.
//  · Chaque carte a un port d'entrée à gauche et de sortie à
//    droite. On tire un câble d'une sortie vers une entrée : une
//    courbe en pointillés suit la souris ; une boucle est refusée
//    (la courbe vire au rouge, et rien n'est relié).
//  · Un câble se supprime par clic droit, ou en le sélectionnant
//    puis Suppr. Quand une carte en déclenche une autre, une
//    impulsion lumineuse le parcourt.
//  · Zoom : ⌘+ / ⌘− / ⌘0, pincement, ou ⌘ + molette ; on se
//    déplace en glissant le fond ou à la molette / au trackpad.
//
//  Tout est dessiné dans le repère du plan (le « monde ») sous
//  une transformation zoom + décalage : le test de clic se fait
//  dans le même repère, en convertissant le point de la souris.
// ═══════════════════════════════════════════════════════════

final class WorkspaceCanvasView: NSView {
    var onSelectNode: ((String?) -> Void)?
    var onZoom: ((CGFloat) -> Void)?
    /// Un message passager en bas du canevas (« Boucle interdite »…).
    var onHint: ((String) -> Void)?

    private(set) var zoom: CGFloat = 1 { didSet { onZoom?(zoom) } }
    private var pan = CGPoint.zero
    private var fitted = false

    private var selectedNode: String?
    private var selectedLink: WorkspaceLink?
    private var hoverLink: WorkspaceLink?
    private var hoverPort: (String, Bool)?           // (carte, sortie ?)

    private enum Gesture {
        case none
        case pending(node: String, start: CGPoint, origin: CGPoint, control: Control?)
        case moving(node: String, start: CGPoint, origin: CGPoint)
        case wiring(from: String, to: CGPoint)
        case panning(last: CGPoint, start: CGPoint)
    }
    private enum Control { case toggle, run }
    private var gesture: Gesture = .none

    private struct Pulse { let link: WorkspaceLink; let start: CFTimeInterval }
    private var pulses: [Pulse] = []
    private var timer: Timer?
    private var phase: CGFloat = 0
    private var tokens: [UUID] = []

    private let ws = BudWorkspace.shared
    private let card = WorkspaceLayout.cardSize
    /// La sparkline compacte de « Santé du Mac », posée sur sa carte.
    private let healthSpark = MacHealthSparklineView(frame: NSRect(x: 0, y: 0, width: 72, height: 18), style: .compact)
    private var healthToken: UUID?

    override var acceptsFirstResponder: Bool { true }
    override var isFlipped: Bool { false }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        tokens.append(ws.observe { [weak self] in self?.needsDisplay = true; self?.updateClock() })
        tokens.append(ws.observePulses { [weak self] l in self?.pulse(l) })
        addSubview(healthSpark)
        // La ligne de la carte (CPU, mémoire, app en tête) suit les relevés.
        healthToken = MacHealthMonitor.shared.observe { [weak self] in
            guard let s = self, s.window?.isVisible == true else { return }
            s.needsDisplay = true
        }
    }
    required init?(coder: NSCoder) { fatalError() }

    deinit {
        tokens.forEach { BudWorkspace.shared.remove($0) }
        if let t = healthToken { MacHealthMonitor.shared.remove(t) }
        timer?.invalidate()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { timer?.invalidate(); timer = nil } else { updateClock() }
    }

    override func layout() {
        super.layout()
        if !fitted && bounds.width > 100 { fit(); fitted = true }
    }

    // ═════════ Repères ═════════

    private func toWorld(_ p: NSPoint) -> CGPoint { CGPoint(x: (p.x - pan.x) / zoom, y: (p.y - pan.y) / zoom) }

    private func rect(_ id: String) -> CGRect {
        let o = ws.position(id)
        return CGRect(x: o.x, y: o.y, width: card.width, height: card.height)
    }

    private func outPort(_ id: String) -> CGPoint { let r = rect(id); return CGPoint(x: r.maxX, y: r.midY) }
    private func inPort(_ id: String) -> CGPoint { let r = rect(id); return CGPoint(x: r.minX, y: r.midY) }
    private func hasInput(_ id: String) -> Bool { id != workspaceMailNode }

    private func toggleRect(_ id: String) -> CGRect { let r = rect(id); return CGRect(x: r.minX + 14, y: r.minY + 12, width: 92, height: 22) }
    private func runRect(_ id: String) -> CGRect { let r = rect(id); return CGRect(x: r.maxX - 14 - 30, y: r.minY + 10, width: 30, height: 26) }

    // ═════════ Navigation ═════════

    /// Tout le plan dans la fenêtre, à 100 % si possible.
    func fit() {
        let ids = ws.nodes
        guard !ids.isEmpty, bounds.width > 0 else { return }
        var box = rect(ids[0])
        ids.dropFirst().forEach { box = box.union(rect($0)) }
        box = box.insetBy(dx: -60, dy: -60)
        zoom = max(0.5, min(1, min(bounds.width / box.width, bounds.height / box.height)))
        pan = CGPoint(x: bounds.midX - box.midX * zoom, y: bounds.midY - box.midY * zoom)
        needsDisplay = true
    }

    /// Zoom autour d'un point de la vue (le centre par défaut).
    func setZoom(_ z: CGFloat, around p: NSPoint? = nil) {
        let c = p ?? NSPoint(x: bounds.midX, y: bounds.midY)
        let w = toWorld(c)
        zoom = max(0.4, min(2, z))
        pan = CGPoint(x: c.x - w.x * zoom, y: c.y - w.y * zoom)
        needsDisplay = true
    }

    func zoomIn() { setZoom(zoom * 1.15) }
    func zoomOut() { setZoom(zoom / 1.15) }
    func zoomActual() { setZoom(1) }

    override func scrollWheel(with e: NSEvent) {
        if e.modifierFlags.contains(.command) {
            setZoom(zoom * (1 + e.scrollingDeltaY * 0.01), around: convert(e.locationInWindow, from: nil))
            return
        }
        let k: CGFloat = e.hasPreciseScrollingDeltas ? 1 : 8
        pan.x += e.scrollingDeltaX * k
        pan.y -= e.scrollingDeltaY * k
        needsDisplay = true
    }

    override func magnify(with e: NSEvent) {
        setZoom(zoom * (1 + e.magnification), around: convert(e.locationInWindow, from: nil))
    }

    // ═════════ Horloge : seulement s'il y a à animer ═════════

    private var needsClock: Bool {
        !pulses.isEmpty || ws.nodes.contains { ws.status($0).pulses }
    }

    private func updateClock() {
        if needsClock && window != nil {
            guard timer == nil else { return }
            let t = Timer(timeInterval: 1.0 / 30.0, repeats: true) { [weak self] _ in self?.tick() }
            RunLoop.main.add(t, forMode: .common)
            timer = t
        } else {
            timer?.invalidate()
            timer = nil
        }
    }

    private func tick() {
        phase += 0.12
        let now = CACurrentMediaTime()
        pulses.removeAll { now - $0.start > 1.0 }
        needsDisplay = true
        if !needsClock { updateClock() }
    }

    private func pulse(_ l: WorkspaceLink) {
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        pulses.append(Pulse(link: l, start: CACurrentMediaTime()))
        updateClock()
    }

    // ═════════ Dessin ═════════

    override func draw(_ dirty: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        NSColor(srgbRed: 0.027, green: 0.031, blue: 0.039, alpha: 1).setFill()
        bounds.fill()
        drawGrid()

        ctx.saveGState()
        ctx.translateBy(x: pan.x, y: pan.y)
        ctx.scaleBy(x: zoom, y: zoom)
        let ids = ws.nodes

        // Les câbles, sous les cartes.
        for l in ws.layout.links where ids.contains(l.from) && ids.contains(l.to) {
            drawWire(outPort(l.from), inPort(l.to), color: ws.tint(l.from),
                     selected: l == selectedLink, hovered: l == hoverLink,
                     live: ws.isEnabled(l.from) && ws.isEnabled(l.to))
        }
        // Le câble en cours de tirage.
        if case let .wiring(from, to) = gesture {
            var end = to
            var ok = true
            if let hp = hoverPort, !hp.1, hasInput(hp.0) {
                let target = hp.0
                end = inPort(target)
                var test = ws.layout
                let r = test.connect(from, target)
                ok = (r == .added || r == .duplicate)
            }
            drawPreview(outPort(from), end, ok: ok)
        }
        // Les impulsions.
        let now = CACurrentMediaTime()
        for p in pulses {
            let t = CGFloat(min(1, (now - p.start) / 0.9))
            let pt = WorkspaceWire.point(outPort(p.link.from), inPort(p.link.to), t: t)
            let c = ws.tint(p.link.from)
            for (r, a) in [(14.0, 0.12), (8.0, 0.3), (4.0, 1.0)] as [(CGFloat, CGFloat)] {
                c.withAlphaComponent(a * (1 - t * 0.3)).setFill()
                NSBezierPath(ovalIn: NSRect(x: pt.x - r, y: pt.y - r, width: r * 2, height: r * 2)).fill()
            }
        }
        for id in ids { drawCard(id) }
        ctx.restoreGState()
        placeHealthSpark(ids)
    }

    /// La sparkline suit la carte : même zoom, même décalage.
    private func placeHealthSpark(_ ids: [String]) {
        guard ids.contains(machealthNode), ws.isEnabled(machealthNode) else { healthSpark.isHidden = true; return }
        let r = healthSparkRect(machealthNode)
        let f = NSRect(x: r.minX * zoom + pan.x, y: r.minY * zoom + pan.y, width: r.width * zoom, height: r.height * zoom)
        healthSpark.isHidden = !bounds.intersects(f)
        if healthSpark.frame != f { healthSpark.frame = f }
    }

    private func healthSparkRect(_ id: String) -> CGRect {
        let r = rect(id)
        return CGRect(x: r.maxX - 14 - 74, y: r.minY + 37, width: 74, height: 18)
    }

    private func drawGrid() {
        let step = WorkspaceLayout.grid * zoom
        guard step >= 7 else { return }
        let ox = pan.x.truncatingRemainder(dividingBy: step), oy = pan.y.truncatingRemainder(dividingBy: step)
        NSColor(white: 1, alpha: 0.06).setFill()
        var y = oy
        while y < bounds.maxY {
            var x = ox
            while x < bounds.maxX {
                NSBezierPath(ovalIn: NSRect(x: x - 0.8, y: y - 0.8, width: 1.6, height: 1.6)).fill()
                x += step
            }
            y += step
        }
    }

    private func wirePath(_ a: CGPoint, _ b: CGPoint) -> NSBezierPath {
        let (c1, c2) = WorkspaceWire.controls(a, b)
        let p = NSBezierPath()
        p.move(to: a)
        p.curve(to: b, controlPoint1: c1, controlPoint2: c2)
        return p
    }

    private func drawWire(_ a: CGPoint, _ b: CGPoint, color: NSColor, selected: Bool, hovered: Bool, live: Bool) {
        let p = wirePath(a, b)
        p.lineCapStyle = .round
        if selected {
            NSColor(white: 1, alpha: 0.18).setStroke()
            p.lineWidth = 8
            p.stroke()
        }
        (selected ? NSColor.white : color.withAlphaComponent(live ? (hovered ? 0.95 : 0.7) : 0.25)).setStroke()
        p.lineWidth = selected || hovered ? 3 : 2.2
        p.stroke()
        // La flèche d'arrivée.
        let arrow = NSBezierPath()
        arrow.move(to: CGPoint(x: b.x - 9, y: b.y + 5))
        arrow.line(to: CGPoint(x: b.x - 2, y: b.y))
        arrow.line(to: CGPoint(x: b.x - 9, y: b.y - 5))
        arrow.lineWidth = 2
        arrow.lineCapStyle = .round
        arrow.lineJoinStyle = .round
        arrow.stroke()
    }

    private func drawPreview(_ a: CGPoint, _ b: CGPoint, ok: Bool) {
        let p = wirePath(a, b)
        p.lineWidth = 2.2
        p.setLineDash([7, 5], count: 2, phase: -phase * 6)
        (ok ? TH.accent : NSColor.systemRed).setStroke()
        p.stroke()
    }

    private func drawCard(_ id: String) {
        let r = rect(id)
        let on = ws.isEnabled(id)
        let tint = ws.tint(id)
        let st = ws.status(id)
        let selected = id == selectedNode
        NSGraphicsContext.current?.saveGraphicsState()
        defer { NSGraphicsContext.current?.restoreGraphicsState() }

        // Ombre douce, fond, voile de la couleur de l'agent.
        let shape = NSBezierPath(roundedRect: r, xRadius: 16, yRadius: 16)
        let sh = NSShadow()
        sh.shadowColor = NSColor(white: 0, alpha: 0.5)
        sh.shadowBlurRadius = 18
        sh.shadowOffset = NSSize(width: 0, height: -6)
        sh.set()
        NSColor(srgbRed: 0.075, green: 0.08, blue: 0.095, alpha: 1).setFill()
        shape.fill()
        NSShadow().set()
        NSGradient(starting: tint.withAlphaComponent(on ? 0.16 : 0.05), ending: tint.withAlphaComponent(0))?
            .draw(in: shape, angle: -90)
        (selected ? tint.withAlphaComponent(0.9) : NSColor(white: 1, alpha: on ? 0.09 : 0.05)).setStroke()
        shape.lineWidth = selected ? 2 : 1
        shape.stroke()

        let a: CGFloat = on ? 1 : 0.5
        // Icône, nom, point d'état.
        let ic = NSRect(x: r.minX + 14, y: r.maxY - 14 - 30, width: 30, height: 30)
        tint.withAlphaComponent(0.2 * a).setFill()
        NSBezierPath(roundedRect: ic, xRadius: 9, yRadius: 9).fill()
        drawSymbol(ws.icon(id), center: NSPoint(x: ic.midX, y: ic.midY), size: 14, weight: .semibold,
                   color: (tint.blended(withFraction: 0.25, of: .white) ?? tint).withAlphaComponent(a))
        drawString(ws.name(id), in: NSRect(x: ic.maxX + 10, y: r.maxY - 32, width: r.width - 80, height: 18),
                   size: 13.5, weight: .bold, color: NSColor(white: 1, alpha: 0.95 * a))
        let (cr, cg, cb) = st.rgb
        let dotColor = NSColor(srgbRed: cr, green: cg, blue: cb, alpha: 1)
        let pulseA: CGFloat = st.pulses ? 0.5 + 0.5 * abs(sin(phase)) : 1
        let dot = NSRect(x: ic.maxX + 10, y: r.maxY - 47, width: 8, height: 8)
        if st.pulses {
            dotColor.withAlphaComponent(0.25 * pulseA).setFill()
            NSBezierPath(ovalIn: dot.insetBy(dx: -4, dy: -4)).fill()
        }
        dotColor.withAlphaComponent(pulseA).setFill()
        NSBezierPath(ovalIn: dot).fill()
        drawString(st.label, in: NSRect(x: dot.maxX + 6, y: dot.midY - 7.5, width: 120, height: 15),
                   size: 11, weight: .semibold, color: dotColor.withAlphaComponent(0.95))

        // La ligne de travail.
        let p = NSMutableParagraphStyle()
        p.lineBreakMode = .byTruncatingTail
        NSAttributedString(string: ws.line(id), attributes: [
            .font: NSFont.systemFont(ofSize: 11.5), .foregroundColor: NSColor(white: 1, alpha: 0.55 * a),
            .paragraphStyle: p])
            .draw(with: NSRect(x: r.minX + 14, y: r.minY + 40,
                               width: r.width - 28 - (id == machealthNode && on ? 82 : 0), height: 15),
                  options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])

        // Interrupteur Actif / Veille.
        let tr = toggleRect(id)
        let sw = NSRect(x: tr.minX, y: tr.midY - 9, width: 32, height: 18)
        (on ? NodeStatus.success.color : NSColor(white: 1, alpha: 0.16)).setFill()
        NSBezierPath(roundedRect: sw, xRadius: 9, yRadius: 9).fill()
        NSColor.white.setFill()
        NSBezierPath(ovalIn: NSRect(x: on ? sw.maxX - 16 : sw.minX + 2, y: sw.minY + 2, width: 14, height: 14)).fill()
        drawString(on ? "Actif" : "Veille", in: NSRect(x: sw.maxX + 8, y: tr.midY - 7.5, width: 60, height: 15),
                   size: 11.5, weight: .semibold, color: NSColor(white: 1, alpha: on ? 0.85 : 0.5))

        // Exécuter.
        let rr = runRect(id)
        let running = st == .running
        let runShape = NSBezierPath(roundedRect: rr, xRadius: 8, yRadius: 8)
        (on ? tint.withAlphaComponent(0.22) : NSColor(white: 1, alpha: 0.05)).setFill()
        runShape.fill()
        drawSymbol(running ? "stop.fill" : (id == workspaceMailNode ? "arrow.clockwise" : "play.fill"),
                   center: NSPoint(x: rr.midX, y: rr.midY), size: 11, weight: .bold,
                   color: NSColor(white: 1, alpha: on ? 0.9 : 0.35))

        // Les ports.
        for (pt, isOut) in [(outPort(id), true)] + (hasInput(id) ? [(inPort(id), false)] : []) {
            let hot = hoverPort.map { $0.0 == id && $0.1 == isOut } ?? false
            let rad: CGFloat = hot ? 7.5 : 5.5
            NSColor(srgbRed: 0.075, green: 0.08, blue: 0.095, alpha: 1).setFill()
            NSBezierPath(ovalIn: NSRect(x: pt.x - rad - 2, y: pt.y - rad - 2, width: (rad + 2) * 2, height: (rad + 2) * 2)).fill()
            (hot ? TH.accent : tint.withAlphaComponent(on ? 0.9 : 0.4)).setFill()
            NSBezierPath(ovalIn: NSRect(x: pt.x - rad, y: pt.y - rad, width: rad * 2, height: rad * 2)).fill()
        }
    }

    // ═════════ Tests de clic ═════════

    private func port(at w: CGPoint) -> (String, Bool)? {
        for id in ws.nodes.reversed() {
            if hypot(w.x - outPort(id).x, w.y - outPort(id).y) <= 11 { return (id, true) }
            if hasInput(id), hypot(w.x - inPort(id).x, w.y - inPort(id).y) <= 11 { return (id, false) }
        }
        return nil
    }

    private func node(at w: CGPoint) -> String? {
        ws.nodes.reversed().first { rect($0).contains(w) }
    }

    private func link(at w: CGPoint) -> WorkspaceLink? {
        let tolerance = 6 / zoom
        return ws.layout.links.first { WorkspaceWire.distance(from: w, outPort($0.from), inPort($0.to)) <= tolerance }
    }

    // ═════════ Souris ═════════

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach { removeTrackingArea($0) }
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseMoved, .activeAlways, .inVisibleRect],
                                       owner: self, userInfo: nil))
    }

    override func mouseMoved(with e: NSEvent) {
        let w = toWorld(convert(e.locationInWindow, from: nil))
        let hp = port(at: w)
        let hl = hp == nil && node(at: w) == nil ? link(at: w) : nil
        if hp?.0 != hoverPort?.0 || hp?.1 != hoverPort?.1 || hl != hoverLink {
            hoverPort = hp
            hoverLink = hl
            needsDisplay = true
        }
        if hp != nil { NSCursor.crosshair.set() } else if hl != nil { NSCursor.pointingHand.set() } else { NSCursor.arrow.set() }
    }

    override func mouseDown(with e: NSEvent) {
        window?.makeFirstResponder(self)
        let v = convert(e.locationInWindow, from: nil)
        let w = toWorld(v)
        if let hp = port(at: w), hp.1 {
            gesture = .wiring(from: hp.0, to: w)
            return
        }
        if let id = node(at: w) {
            var control: Control?
            if toggleRect(id).insetBy(dx: -4, dy: -4).contains(w) { control = .toggle }
            else if runRect(id).insetBy(dx: -3, dy: -3).contains(w) { control = .run }
            gesture = .pending(node: id, start: v, origin: ws.position(id), control: control)
            return
        }
        if let l = link(at: w) {
            selectedLink = l
            selectedNode = nil
            onSelectNode?(nil)
            needsDisplay = true
            gesture = .none
            return
        }
        selectedLink = nil
        gesture = .panning(last: v, start: v)
    }

    override func mouseDragged(with e: NSEvent) {
        let v = convert(e.locationInWindow, from: nil)
        switch gesture {
        case let .pending(id, start, origin, _):
            if WorkspaceLayout.isDrag(from: start, to: v) {
                gesture = .moving(node: id, start: start, origin: origin)
                NSCursor.closedHand.set()
                mouseDragged(with: e)
            }
        case let .moving(id, start, origin):
            let p = CGPoint(x: origin.x + (v.x - start.x) / zoom, y: origin.y + (v.y - start.y) / zoom)
            // Aimantation en direct : la carte saute de case en case.
            ws.move(id, to: p)
            needsDisplay = true
        case let .wiring(from, _):
            let w = toWorld(v)
            gesture = .wiring(from: from, to: w)
            hoverPort = port(at: w)
            needsDisplay = true
        case let .panning(last, start):
            pan.x += v.x - last.x
            pan.y += v.y - last.y
            gesture = .panning(last: v, start: start)
            NSCursor.closedHand.set()
            needsDisplay = true
        case .none:
            break
        }
    }

    override func mouseUp(with e: NSEvent) {
        let v = convert(e.locationInWindow, from: nil)
        defer { gesture = .none; NSCursor.arrow.set(); needsDisplay = true }
        switch gesture {
        case let .pending(id, _, _, control):
            switch control {
            case .toggle?:
                ws.setEnabled(id, !ws.isEnabled(id))
            case .run?:
                run(id)
            case nil:
                selectedNode = id
                selectedLink = nil
                onSelectNode?(id)
            }
        case .moving:
            break
        case let .wiring(from, _):
            let w = toWorld(v)
            guard let hit = port(at: w) ?? node(at: w).map({ ($0, false) }), !hit.1 else { return }
            let target = hit.0
            switch ws.connect(from, target) {
            case .added: onHint?("\(ws.name(from)) déclenchera \(ws.name(target)).")
            case .duplicate: onHint?("Ces deux cartes sont déjà reliées.")
            case .selfLink: onHint?("Une carte ne peut pas se déclencher elle-même.")
            case .cycle: onHint?("Boucle interdite : \(ws.name(target)) mène déjà à \(ws.name(from)).")
            }
        case let .panning(_, start):
            // Un simple clic sur le fond désélectionne.
            if !WorkspaceLayout.isDrag(from: start, to: v) {
                selectedNode = nil
                onSelectNode?(nil)
            }
        case .none:
            break
        }
    }

    private func run(_ id: String) {
        guard ws.isEnabled(id) else {
            onHint?("\(ws.name(id)) est en veille : activez-le d'abord.")
            return
        }
        if id == workspaceMailNode {
            MailSync.shared.sync(force: true)
            onHint?("Synchronisation du courrier…")
            return
        }
        let m = BudAgentManager.shared
        if m.state(id).status == .running { m.cancel(id) } else { m.run(id) }
    }

    override func rightMouseDown(with e: NSEvent) {
        let w = toWorld(convert(e.locationInWindow, from: nil))
        let menu = NSMenu()
        if node(at: w) == nil, let l = link(at: w) {
            selectedLink = l
            needsDisplay = true
            menu.addItem(item("Supprimer le câble \(ws.name(l.from)) → \(ws.name(l.to))") { [weak self] in
                self?.ws.disconnect(l)
                self?.selectedLink = nil
            })
        } else if let id = node(at: w) {
            let on = ws.isEnabled(id)
            menu.addItem(item(id == workspaceMailNode ? "Synchroniser maintenant" : "Exécuter") { [weak self] in self?.run(id) })
            menu.addItem(item(on ? "Mettre en veille" : "Activer") { [weak self] in self?.ws.setEnabled(id, !on) })
            let mine = ws.layout.links.filter { $0.from == id || $0.to == id }
            if !mine.isEmpty {
                menu.addItem(.separator())
                menu.addItem(item("Supprimer ses \(mine.count) câble\(mine.count > 1 ? "s" : "")") { [weak self] in
                    mine.forEach { self?.ws.disconnect($0) }
                })
            }
        } else {
            menu.addItem(item("Tout afficher") { [weak self] in self?.fit() })
            menu.addItem(item("Réinitialiser la disposition") { [weak self] in
                self?.ws.resetLayout()
                self?.fit()
            })
        }
        NSMenu.popUpContextMenu(menu, with: e, for: self)
    }

    private func item(_ title: String, _ f: @escaping () -> Void) -> NSMenuItem {
        let t = MenuTarget(f)
        let i = NSMenuItem(title: title, action: #selector(MenuTarget.fire), keyEquivalent: "")
        i.target = t
        i.representedObject = t
        return i
    }

    // ═════════ Clavier ═════════

    override func keyDown(with e: NSEvent) {
        let cmd = e.modifierFlags.contains(.command)
        let c = e.charactersIgnoringModifiers ?? ""
        if cmd && (c == "+" || c == "=") { zoomIn(); return }
        if cmd && c == "-" { zoomOut(); return }
        if cmd && c == "0" { zoomActual(); return }
        // Suppr / Retour arrière : le câble sélectionné.
        if (e.keyCode == 51 || e.keyCode == 117), let l = selectedLink {
            ws.disconnect(l)
            selectedLink = nil
            needsDisplay = true
            return
        }
        super.keyDown(with: e)
    }
}
