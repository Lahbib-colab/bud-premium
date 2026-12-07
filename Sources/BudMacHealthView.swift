import Cocoa
import QuartzCore

// ═══════════════════════════════════════════════════════════
//  Santé du Mac — la sparkline et le panneau des apps
//
//  MacHealthSparklineView : les 60 derniers relevés (2 min), en
//  Core Animation pure. Une CAShapeLayer trace la courbe lissée
//  (Catmull-Rom, voir HealthCurve), une CAGradientLayer masquée
//  par la surface remplit le dessous, une ligne en pointillés
//  marque le seuil. Pas de drawRect : à chaque relevé, on remplace
//  trois chemins, sans animation implicite. La vue ne s'abonne à
//  la surveillance que tant qu'elle est dans une fenêtre.
//
//  Deux tailles : compacte (sur la carte du Workspace) et complète
//  (dans le tiroir : CPU et mémoire, libellés, app en tête).
// ═══════════════════════════════════════════════════════════

let healthCPUColor = NSColor(srgbRed: 0.36, green: 0.78, blue: 1.0, alpha: 1)
let healthMemColor = NSColor(srgbRed: 0.74, green: 0.56, blue: 1.0, alpha: 1)
let healthWarnColor = NSColor(srgbRed: 1.0, green: 0.70, blue: 0.22, alpha: 1)
let healthCritColor = NSColor(srgbRed: 1.0, green: 0.36, blue: 0.33, alpha: 1)

final class MacHealthSparklineView: NSView {
    enum Style { case compact, full }
    let style: Style

    private let cpuFill = CAGradientLayer()
    private let cpuMask = CAShapeLayer()
    private let cpuLine = CAShapeLayer()
    private let memFill = CAGradientLayer()
    private let memMask = CAShapeLayer()
    private let memLine = CAShapeLayer()
    private let threshold = CAShapeLayer()
    private let head = CAShapeLayer()
    private let cpuLabel = NSTextField(labelWithString: "")
    private let memLabel = NSTextField(labelWithString: "")
    private let topLabel = NSTextField(labelWithString: "")
    private var token: UUID?

    init(frame: NSRect, style: Style) {
        self.style = style
        super.init(frame: frame)
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        guard let root = layer else { return }
        if style == .full {
            root.backgroundColor = NSColor(white: 1, alpha: 0.035).cgColor
            root.cornerRadius = 12
            root.borderWidth = 1
            root.borderColor = NSColor(white: 1, alpha: 0.06).cgColor
        }
        for g in [memFill, cpuFill] {
            g.startPoint = CGPoint(x: 0.5, y: 1)
            g.endPoint = CGPoint(x: 0.5, y: 0)
            root.addSublayer(g)
        }
        cpuFill.mask = cpuMask
        memFill.mask = memMask
        memFill.isHidden = style == .compact
        threshold.fillColor = nil
        threshold.strokeColor = NSColor(white: 1, alpha: 0.28).cgColor
        threshold.lineWidth = 1
        threshold.lineDashPattern = [3, 3]
        root.addSublayer(threshold)
        for l in [memLine, cpuLine] {
            l.fillColor = nil
            l.lineCap = .round
            l.lineJoin = .round
            root.addSublayer(l)
        }
        memLine.lineWidth = style == .full ? 1.4 : 1
        memLine.strokeColor = healthMemColor.withAlphaComponent(style == .full ? 0.95 : 0.55).cgColor
        cpuLine.lineWidth = style == .full ? 2 : 1.5
        head.lineWidth = 2
        head.isHidden = style == .compact
        root.addSublayer(head)
        if style == .full {
            for (t, c) in [(cpuLabel, healthCPUColor), (memLabel, healthMemColor)] {
                t.font = NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .bold)
                t.textColor = c
                addSubview(t)
            }
            topLabel.font = NSFont.systemFont(ofSize: 11, weight: .medium)
            topLabel.textColor = NSColor(white: 1, alpha: 0.55)
            topLabel.alignment = .right
            topLabel.lineBreakMode = .byTruncatingTail
            addSubview(topLabel)
        }
        applyColors(.ok)
    }
    required init?(coder: NSCoder) { fatalError() }

    deinit { if let t = token { MacHealthMonitor.shared.remove(t) } }

    override var isFlipped: Bool { false }

    /// Sur la carte du canevas, les clics vont au canevas (glisser la carte).
    override func hitTest(_ p: NSPoint) -> NSView? { style == .compact ? nil : super.hitTest(p) }

    // Ne coûte rien hors écran : l'abonnement suit la fenêtre.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let t = token { MacHealthMonitor.shared.remove(t); token = nil }
        guard window != nil else { return }
        token = MacHealthMonitor.shared.observe { [weak self] in self?.reload() }
        updateScale()
        reload()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        updateScale()
    }

    private func updateScale() {
        let s = window?.backingScaleFactor ?? 2
        let all: [CALayer?] = [layer, cpuFill, cpuMask, cpuLine, memFill, memMask, memLine, threshold, head]
        for l in all { l?.contentsScale = s }
    }

    override func layout() {
        super.layout()
        if style == .full {
            let b = bounds
            cpuLabel.frame = NSRect(x: 10, y: b.height - 20, width: 110, height: 16)
            memLabel.frame = NSRect(x: 112, y: b.height - 20, width: 120, height: 16)
            topLabel.frame = NSRect(x: 230, y: b.height - 20, width: max(40, b.width - 240), height: 16)
        }
        reload()
    }

    private var plot: CGRect {
        let b = bounds
        switch style {
        case .compact: return b.insetBy(dx: 1, dy: 2)
        case .full: return CGRect(x: 10, y: 8, width: max(1, b.width - 20), height: max(1, b.height - 34))
        }
    }

    private func applyColors(_ lvl: HealthLevel) {
        let c = lvl == .critical ? healthCritColor : (lvl == .warning ? healthWarnColor : healthCPUColor)
        cpuLine.strokeColor = c.cgColor
        cpuFill.colors = [c.withAlphaComponent(style == .full ? 0.42 : 0.38).cgColor, c.withAlphaComponent(0).cgColor]
        memFill.colors = [healthMemColor.withAlphaComponent(0.20).cgColor, healthMemColor.withAlphaComponent(0).cgColor]
        head.fillColor = NSColor(srgbRed: 0.07, green: 0.08, blue: 0.095, alpha: 1).cgColor
        head.strokeColor = c.cgColor
    }

    func reload() {
        let m = MacHealthMonitor.shared
        let values = m.samples.values
        let r = plot
        let cap = MacHealthMonitor.capacity
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        applyColors(m.level)
        for g in [cpuFill, memFill] { g.frame = bounds }
        cpuMask.frame = bounds
        memMask.frame = bounds
        let cpu = values.map { $0.cpu }, mem = values.map { $0.mem }
        cpuLine.path = HealthCurve.line(cpu, capacity: cap, in: r)
        cpuMask.path = HealthCurve.area(cpu, capacity: cap, in: r)
        memLine.path = HealthCurve.line(mem, capacity: cap, in: r)
        memMask.path = HealthCurve.area(mem, capacity: cap, in: r)
        let ty = r.minY + CGFloat(m.thresholds.systemCPU / 100) * r.height
        let tp = CGMutablePath()
        tp.move(to: CGPoint(x: r.minX, y: ty))
        tp.addLine(to: CGPoint(x: r.maxX, y: ty))
        threshold.path = tp
        if let p = HealthCurve.points(cpu, capacity: cap, in: r).last {
            head.path = CGPath(ellipseIn: CGRect(x: p.x - 3, y: p.y - 3, width: 6, height: 6), transform: nil)
        } else {
            head.path = nil
        }
        CATransaction.commit()

        if style == .full {
            if let last = values.last {
                cpuLabel.stringValue = "CPU " + HealthFormat.percent(last.cpu)
                memLabel.stringValue = "Mémoire " + HealthFormat.percent(last.mem)
                topLabel.stringValue = last.top.isEmpty ? "2 dernières minutes" : "En tête : \(last.top)"
            } else {
                cpuLabel.stringValue = "CPU —"
                memLabel.stringValue = "Mémoire —"
                topLabel.stringValue = m.running ? "Premier relevé…" : "En veille"
            }
        }
        toolTip = values.last.map {
            String(format: "Processeur %.0f %% · mémoire %.0f %%", $0.cpu, $0.mem) + ($0.top.isEmpty ? "" : " · \($0.top) en tête")
        }
    }
}

// ─────────────────────────────────────────────────────────
//  Le panneau du tiroir : la courbe, puis les 3 apps en tête
// ─────────────────────────────────────────────────────────

final class MacHealthPanelView: NSView {
    private let spark = MacHealthSparklineView(frame: NSRect(x: 0, y: 0, width: 400, height: 86), style: .full)
    private var rows: [Row] = []
    private var token: UUID?
    private let empty = NSTextField(labelWithString: "")

    private final class Row: NSView {
        let pid: pid_t
        let key: String
        let name: String
        let icon = NSImageView()
        let title = NSTextField(labelWithString: "")
        let cpu = NSTextField(labelWithString: "")
        let ram = NSTextField(labelWithString: "")
        let bar = CALayer()
        let barFill = CALayer()
        var buttons: [GlassButton] = []

        init(_ a: HealthAppUsage, window: @escaping () -> NSWindow?) {
            pid = a.pid
            key = a.key
            name = a.name
            super.init(frame: .zero)
            wantsLayer = true
            layer?.cornerRadius = 9
            layer?.backgroundColor = NSColor(white: 1, alpha: 0.03).cgColor
            icon.image = NSRunningApplication(processIdentifier: a.pid)?.icon
            icon.imageScaling = .scaleProportionallyUpOrDown
            addSubview(icon)
            title.stringValue = a.name
            title.font = NSFont.systemFont(ofSize: 12, weight: .semibold)
            title.textColor = .white
            title.lineBreakMode = .byTruncatingTail
            addSubview(title)
            for t in [cpu, ram] {
                t.font = NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .semibold)
                t.alignment = .right
                addSubview(t)
            }
            cpu.textColor = healthCPUColor
            ram.textColor = healthMemColor
            bar.backgroundColor = NSColor(white: 1, alpha: 0.07).cgColor
            bar.cornerRadius = 1.5
            barFill.cornerRadius = 1.5
            layer?.addSublayer(bar)
            layer?.addSublayer(barFill)
            let m = MacHealthMonitor.shared
            let pid = a.pid, nm = a.name, key = a.key
            let show = GlassButton(frame: .zero, title: "", icon: "macwindow", compact: true)
            show.toolTip = "Afficher l'app"
            show.onClick = { _ in m.show(pid) }
            buttons.append(show)
            if m.canQuit(key) {
                let q = GlassButton(frame: .zero, title: "", icon: "xmark.circle", compact: true)
                q.toolTip = "Quitter \(nm) (forcer seulement après confirmation)"
                q.onClick = { _ in m.quit(pid, name: nm, from: window()) }
                buttons.append(q)
            }
            let mute = GlassButton(frame: .zero, title: "", icon: "bell.slash", compact: true)
            mute.toolTip = "Ignorer 1 h"
            mute.onClick = { _ in m.mute(key, name: nm) }
            buttons.append(mute)
            for b in buttons { b.forceDark = true; addSubview(b) }
            update(a)
        }
        required init?(coder: NSCoder) { fatalError() }

        func update(_ a: HealthAppUsage) {
            let m = MacHealthMonitor.shared
            cpu.stringValue = HealthFormat.percent(a.cpu)
            ram.stringValue = HealthFormat.memory(a.memory)
            let lvl = max(m.thresholds.cpuLevel(a.cpu), m.thresholds.memLevel(a.memory, physical: m.system.memTotal))
            let c = lvl == .critical ? healthCritColor : (lvl == .warning ? healthWarnColor : healthCPUColor)
            cpu.textColor = m.thresholds.cpuLevel(a.cpu) > .ok ? c : healthCPUColor
            frac = CGFloat(min(1, a.cpu / max(100, m.thresholds.appCPUCritical)))
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            barFill.backgroundColor = c.cgColor
            CATransaction.commit()
            needsLayout = true
        }
        private var frac: CGFloat = 0

        override func layout() {
            super.layout()
            let b = bounds
            icon.frame = NSRect(x: 8, y: (b.height - 22) / 2, width: 22, height: 22)
            var x = b.width - 6
            for btn in buttons.reversed() {
                x -= 30
                btn.frame = NSRect(x: x, y: (b.height - 24) / 2, width: 30, height: 24)
                x -= 4
            }
            ram.frame = NSRect(x: x - 64, y: (b.height - 16) / 2, width: 60, height: 16)
            cpu.frame = NSRect(x: ram.frame.minX - 58, y: (b.height - 16) / 2, width: 54, height: 16)
            let tw = max(40, cpu.frame.minX - 38 - 6)
            title.frame = NSRect(x: 38, y: b.height / 2 - 4, width: tw, height: 16)
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            bar.frame = CGRect(x: 38, y: b.height / 2 - 9, width: tw, height: 3)
            barFill.frame = CGRect(x: 38, y: b.height / 2 - 9, width: max(2, tw * frac), height: 3)
            CATransaction.commit()
        }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        addSubview(spark)
        empty.font = NSFont.systemFont(ofSize: 12)
        empty.textColor = NSColor(white: 1, alpha: 0.5)
        addSubview(empty)
    }
    required init?(coder: NSCoder) { fatalError() }

    deinit { if let t = token { MacHealthMonitor.shared.remove(t) } }

    override var isFlipped: Bool { false }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let t = token { MacHealthMonitor.shared.remove(t); token = nil }
        guard window != nil else { return }
        token = MacHealthMonitor.shared.observe { [weak self] in self?.reload() }
        reload()
    }

    private func reload() {
        let m = MacHealthMonitor.shared
        let top = Array(m.apps.filter { !$0.isSelf }.prefix(3))
        if top.map({ $0.pid }) != rows.map({ $0.pid }) {
            rows.forEach { $0.removeFromSuperview() }
            rows = top.map { Row($0, window: { [weak self] in self?.window }) }
            rows.forEach { addSubview($0) }
            needsLayout = true
        } else {
            for (r, a) in zip(rows, top) { r.update(a) }
        }
        empty.isHidden = !rows.isEmpty
        empty.stringValue = m.running ? "Relevé des apps ouvertes…"
            : "Santé du Mac est en veille : activez sa carte pour suivre les apps."
    }

    override func layout() {
        super.layout()
        let b = bounds
        spark.frame = NSRect(x: 0, y: b.height - 86, width: b.width, height: 86)
        let rowH: CGFloat = 32
        for (i, r) in rows.enumerated() {
            r.frame = NSRect(x: 0, y: b.height - 86 - 8 - CGFloat(i + 1) * rowH - CGFloat(i) * 4, width: b.width, height: rowH)
        }
        empty.frame = NSRect(x: 8, y: b.height - 86 - 30, width: b.width - 16, height: 18)
    }
}
