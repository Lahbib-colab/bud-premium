import Cocoa

// ═══════════════════════════════════════════════════════════
//  L'onglet « Homekits » de la Maison
//
//  Une grille de cartes en verre sombre : chaque accessoire
//  HomeKit appairé à BUD (badge « HAP Local ») et chaque action
//  Apple Maison venue de Raccourcis (badge « Apple Maison »).
//  Sur chaque carte : l'état réel, et la commande en un clic —
//  interrupteur, volet, consigne, scène, aperçu de caméra —, puis
//  la vraie réponse de l'appareil.
//
//  Les cartes sont gardées d'un relevé à l'autre : une
//  notification HomeKit met la carte à jour sans la reconstruire.
// ═══════════════════════════════════════════════════════════

private let hapBadge = NSColor(calibratedRed: 0.36, green: 0.84, blue: 0.62, alpha: 1)
private let appleBadge = NSColor(calibratedRed: 1.00, green: 0.66, blue: 0.30, alpha: 1)
private let matterBadge = NSColor(calibratedRed: 0.55, green: 0.62, blue: 1.00, alpha: 1)

// ─────────────────────────────────────────────────────────
//  Une carte
// ─────────────────────────────────────────────────────────

/// Le dessin de la carte : non retourné, pour que les symboles soient droits.
private final class CardFace: NSView {
    weak var card: HomeGlassCard?
    override func hitTest(_ p: NSPoint) -> NSView? { nil }
    override func draw(_ dirty: NSRect) { card?.paint(in: bounds) }
}

final class HomeGlassCard: NSView {
    private(set) var device: HomeDevice
    private let blur = NSVisualEffectView()
    private let face = CardFace()
    private var controls: [NSView] = []
    private var toggle: NSSwitch?
    private var busy = false { didSet { face.needsDisplay = true } }
    private var note: (Bool, String)? { didSet { face.needsDisplay = true; updateTip() } }
    private var image: NSImage?
    private var pendingSetpoint: Double?
    private var debounce: DispatchWorkItem?
    private var builtFor = ""

    init(frame: NSRect, device: HomeDevice) {
        self.device = device
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = 16
        layer?.masksToBounds = true
        layer?.borderWidth = 0.7
        blur.material = .hudWindow
        blur.blendingMode = .withinWindow
        blur.state = .active
        blur.appearance = NSAppearance(named: .darkAqua)
        blur.frame = bounds
        blur.autoresizingMask = [.width, .height]
        addSubview(blur)
        face.card = self
        face.frame = bounds
        face.autoresizingMask = [.width, .height]
        addSubview(face)
        buildControls()
        updateBorder()
        updateTip()
    }
    required init?(coder: NSCoder) { fatalError() }

    private func updateTip() {
        toolTip = [device.name, device.room, device.native["model"], device.native["error"], note?.1]
            .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "\n")
    }

    private var card: String { device.native["card"] ?? device.kind.rawValue }
    private var isHAP: Bool { device.native["proto"] == "hap" }
    private var isApple: Bool { device.native["proto"] == "apple" }
    private var isMatter: Bool { device.native["proto"] == "matter" }
    private var online: Bool { device.reachable && !device.stale && device.native["error"] == nil }

    private var tint: NSColor {
        switch device.kind {
        case .shutter:    return NSColor(srgbRed: 0.45, green: 0.72, blue: 1, alpha: 1)
        case .thermostat: return NSColor(srgbRed: 1, green: 0.55, blue: 0.30, alpha: 1)
        case .camera:     return NSColor(srgbRed: 0.95, green: 0.42, blue: 0.48, alpha: 1)
        case .plug:       return card == "light" ? NSColor(srgbRed: 1, green: 0.82, blue: 0.35, alpha: 1)
                                                 : NSColor(srgbRed: 0.35, green: 0.85, blue: 0.55, alpha: 1)
        case .contact:    return NSColor(srgbRed: 0.75, green: 0.55, blue: 1, alpha: 1)
        default:
            if card == "scene" { return NSColor(srgbRed: 0.85, green: 0.55, blue: 1, alpha: 1) }
            if card == "bridge" { return NSColor(srgbRed: 0.42, green: 0.70, blue: 1, alpha: 1) }
            return NSColor(srgbRed: 0.40, green: 0.80, blue: 0.85, alpha: 1)
        }
    }

    private var icon: String {
        switch card {
        case "bridge": return "dot.radiowaves.left.and.right"
        case "scene": return "sparkles"
        case "light": return "lightbulb.fill"
        case "outlet": return "powerplug.fill"
        case "switch": return "switch.2"
        case "motion": return "figure.walk"
        default:
            switch device.kind {
            case .shutter: return "rectangle.split.3x1.fill"
            case .thermostat: return "thermometer"
            case .camera: return "video.fill"
            case .contact: return device.isOpen == true ? "door.left.hand.open" : "door.left.hand.closed"
            default: return "sensor.tag.radiowaves.forward.fill"
            }
        }
    }

    /// L'état, en une ligne, sans rien supposer.
    private var stateText: String {
        if card == "bridge" { return online ? "En ligne" : "Hors ligne" }
        if card == "scene" { return "Scène" }
        if card == "motion" { return device.native["motion"] == "1" ? "Mouvement" : (device.native["motion"] == "0" ? "Calme" : "—") }
        switch device.kind {
        case .plug:
            guard let on = device.isOn else { return "État inconnu" }
            if on, let b = device.native["bri"], card == "light" { return "Allumé · \(b) %" }
            return on ? "Allumé" : "Éteint"
        case .shutter:
            guard let p = device.position else { return "Position inconnue" }
            return p == 0 ? "Fermé" : (p == 100 ? "Ouvert" : "Ouvert à \(p) %")
        case .thermostat:
            return device.measured.map { String(format: "%.1f°", $0).replacingOccurrences(of: ".", with: ",") } ?? "—"
        case .contact:
            return device.isOpen.map { $0 ? "Ouvert" : "Fermé" } ?? "—"
        case .camera:
            return image == nil ? "Caméra" : ""
        default:
            if let t = device.measured, device.native["text"] == nil || !isApple {
                return String(format: "%.1f°", t).replacingOccurrences(of: ".", with: ",")
            }
            if let t = device.native["text"], !t.isEmpty { return String(t.prefix(28)) }
            return "—"
        }
    }

    private var detailText: String {
        var bits: [String] = []
        if device.kind == .thermostat {
            let sp = pendingSetpoint ?? device.setpoint
            bits.append("Consigne " + (sp.map { String(format: "%.1f°", $0).replacingOccurrences(of: ".", with: ",") } ?? "—"))
            if device.heating == true { bits.append("chauffe") }
        }
        if let h = device.humidity { bits.append("\(Int(h.rounded())) % HR") }
        if card == "bridge", let n = device.native["count"] { bits.append("\(n) accessoire\(n == "1" ? "" : "s")") }
        if let b = device.battery { bits.append("batterie \(b) %") }
        return bits.joined(separator: " · ")
    }

    private func updateBorder() {
        layer?.borderColor = (online ? NSColor.white.withAlphaComponent(0.12) : dangerColor.withAlphaComponent(0.45)).cgColor
    }

    /// Une nouvelle valeur de l'appareil ; les commandes ne sont refaites
    /// que si la forme de la carte change.
    func update(_ d: HomeDevice) {
        device = d
        if signature != builtFor { buildControls() }
        if !busy { toggle?.state = d.isOn == true ? .on : .off }
        updateBorder()
        updateTip()
        face.needsDisplay = true
    }

    private var signature: String {
        "\(card)|\(device.isOn == nil)|\(device.native["hold"] ?? device.native["stop"] ?? "")|\(Int(bounds.width))"
    }

    override func setFrameSize(_ s: NSSize) {
        let changed = Int(s.width) != Int(frame.width)
        super.setFrameSize(s)
        if changed && !builtFor.isEmpty { buildControls() }
    }

    private func button(_ title: String, _ icon: String?, _ x: CGFloat, _ w: CGFloat, prominent: Bool = false,
                        _ action: @escaping () -> Void) {
        let b = GlassButton(frame: NSRect(x: x, y: 12, width: w, height: 28), title: title, icon: icon,
                            prominent: prominent, compact: true)
        b.onClick = { _ in action() }
        addSubview(b)
        controls.append(b)
    }

    private func buildControls() {
        controls.forEach { $0.removeFromSuperview() }
        controls = []
        toggle = nil
        builtFor = signature
        let W = bounds.width
        let inner = W - 28
        switch (card, device.kind) {
        case ("scene", _):
            button("Lancer", "play.fill", 14, inner, prominent: true) { [weak self] in self?.send(.power(true)) }
        case ("bridge", _):
            button("Relire", "arrow.clockwise", 14, 110) { [weak self] in
                self?.note = (true, "relecture…")
                SmartHomeHub.shared.refresh(kinds: [.hap]) { self?.note = nil }
            }
        case (_, .plug):
            if device.isOn == nil && isApple {
                // Raccourcis sans « État » : deux boutons, aucun état supposé.
                let w = (inner - 8) / 2
                button("Allumer", "power", 14, w) { [weak self] in self?.send(.power(true)) }
                button("Éteindre", "poweroff", 22 + w, w) { [weak self] in self?.send(.power(false)) }
            } else {
                let s = NSSwitch(frame: NSRect(x: W - 58, y: 14, width: 44, height: 24))
                s.state = device.isOn == true ? .on : .off
                s.target = self
                s.action = #selector(flipped)
                addSubview(s)
                controls.append(s)
                toggle = s
            }
        case (_, .shutter):
            let hasStop = device.native["hold"] != nil || device.native["stop"] != nil
            let n: CGFloat = hasStop ? 3 : 2
            let w = (inner - (n - 1) * 6) / n
            var x: CGFloat = 14
            button("", "chevron.up", x, w) { [weak self] in self?.send(.open) }
            x += w + 6
            if hasStop {
                button("", "stop.fill", x, w) { [weak self] in self?.send(.stop) }
                x += w + 6
            }
            button("", "chevron.down", x, w) { [weak self] in self?.send(.close) }
        case (_, .thermostat):
            button("", "minus", 14, 40) { [weak self] in self?.nudge(-0.5) }
            button("", "plus", 60, 40) { [weak self] in self?.nudge(0.5) }
        case (_, .camera):
            if isHAP { button("Aperçu", "camera.fill", 14, 110) { [weak self] in self?.snapshot() } }
        default:
            break
        }
    }

    @objc private func flipped() {
        let on = toggle?.state == .on
        device.isOn = on                      // retour immédiat…
        face.needsDisplay = true
        send(.power(on))                      // …puis la vraie réponse
    }

    private func nudge(_ d: Double) {
        let base = pendingSetpoint ?? device.setpoint ?? device.measured ?? 19
        pendingSetpoint = max(7, min(30, base + d))
        face.needsDisplay = true
        debounce?.cancel()
        let w = DispatchWorkItem { [weak self] in
            guard let s = self, let v = s.pendingSetpoint else { return }
            s.send(.setpoint(v)) { s.pendingSetpoint = nil }
        }
        debounce = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.1, execute: w)
    }

    private func send(_ c: HomeCommand, then: (() -> Void)? = nil) {
        busy = true
        note = nil
        SmartHomeHub.shared.run(c, on: device.id) { [weak self] r in
            guard let s = self else { return }
            s.busy = false
            then?()
            switch r {
            case .success(let m): s.note = (true, m)
            case .failure(let e):
                s.note = (false, e.message)
                // L'interrupteur revient à l'état connu.
                if case .power = c, let t = s.toggle { t.state = s.device.isOn == true ? .off : .on; s.device.isOn = t.state == .on }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 4.5) { [weak s] in s?.note = nil }
        }
    }

    private func snapshot() {
        guard let p = SmartHomeHub.shared.provider(device.bridgeID) as? HAPLocalProvider,
              let aid = Int(device.native["aid"] ?? "") else { note = (false, "caméra non appairée"); return }
        busy = true
        p.snapshot(aid: aid) { [weak self] r in
            DispatchQueue.main.async {
                guard let s = self else { return }
                s.busy = false
                switch r {
                case .success(let img): s.image = img; s.note = (true, "image de la caméra")
                case .failure(let e): s.note = (false, e.message)
                }
            }
        }
    }

    // ── Le dessin ──

    fileprivate func paint(in b: NSRect) {
        // L'image de la caméra, en fond, assombrie pour garder le texte lisible.
        if let img = image {
            let ratio = max(b.width / img.size.width, b.height / img.size.height)
            let sz = NSSize(width: img.size.width * ratio, height: img.size.height * ratio)
            img.draw(in: NSRect(x: b.midX - sz.width / 2, y: b.midY - sz.height / 2, width: sz.width, height: sz.height),
                     from: .zero, operation: .sourceOver, fraction: 1)
            NSGradient(colors: [NSColor.black.withAlphaComponent(0.75), NSColor.black.withAlphaComponent(0.15),
                                NSColor.black.withAlphaComponent(0.7)])?.draw(in: b, angle: 90)
        }
        let on = (device.kind == .plug && device.isOn == true) || (device.kind == .thermostat && device.heating == true)
        if on {
            NSGradient(colors: [tint.withAlphaComponent(0.26), tint.withAlphaComponent(0.04)])?.draw(in: b, angle: -90)
        }
        let white = NSColor.white
        // Pastille et icône.
        let disc = NSRect(x: 14, y: b.maxY - 44, width: 30, height: 30)
        tint.withAlphaComponent(online ? 1 : 0.45).setFill()
        NSBezierPath(ovalIn: disc).fill()
        drawSymbol(icon, center: NSPoint(x: disc.midX, y: disc.midY), size: 13, weight: .semibold, color: .white)

        // Badge de connexion.
        let badge = isHAP ? "HAP Local" : (isMatter ? "Matter" : "Apple Maison")
        let bc = isHAP ? hapBadge : (isMatter ? matterBadge : appleBadge)
        let bw = textWidth(badge, size: 9.5, weight: .bold) + 14
        let br = NSRect(x: b.maxX - bw - 12, y: b.maxY - 32, width: bw, height: 17)
        bc.withAlphaComponent(0.18).setFill()
        NSBezierPath(roundedRect: br, xRadius: 8.5, yRadius: 8.5).fill()
        bc.withAlphaComponent(0.55).setStroke()
        let bp = NSBezierPath(roundedRect: br.insetBy(dx: 0.5, dy: 0.5), xRadius: 8, yRadius: 8)
        bp.lineWidth = 0.6
        bp.stroke()
        drawString(badge, in: NSRect(x: br.minX, y: br.minY + 2, width: br.width, height: 13),
                   size: 9.5, weight: .bold, color: bc, align: .center)

        // Nom et sous-titre.
        drawString(device.name, in: NSRect(x: 52, y: b.maxY - 30, width: br.minX - 58, height: 16),
                   size: 12.5, weight: .semibold, color: white)
        let sub = [device.room, device.native["model"] ?? ""].filter { !$0.isEmpty }.joined(separator: " · ")
        drawString(sub, in: NSRect(x: 52, y: b.maxY - 45, width: b.width - 66, height: 13),
                   size: 10, weight: .medium, color: white.withAlphaComponent(0.5))

        // L'état, en grand.
        let st = stateText
        if !st.isEmpty {
            let big = device.kind == .thermostat || (device.kind == .sensor && device.measured != nil)
            drawString(st, in: NSRect(x: 14, y: b.maxY - (big ? 92 : 84), width: b.width - 28, height: big ? 34 : 24),
                       size: big ? 28 : 19, weight: big ? .light : .semibold,
                       color: pendingSetpoint != nil && device.kind == .thermostat ? TH.accent : white)
        }

        // La ligne d'état : envoi, réponse, ou en ligne / hors ligne.
        let lineY = b.maxY - 110
        let lineR = NSRect(x: 26, y: lineY, width: b.width - 40, height: 14)
        if busy {
            drawString("Envoi…", in: lineR.offsetBy(dx: -12, dy: 0), size: 10.5, weight: .semibold, color: TH.accent)
        } else if let n = note {
            drawString((n.0 ? "✓ " : "✕ ") + n.1, in: lineR.offsetBy(dx: -12, dy: 0), size: 10.5, weight: .semibold,
                       color: n.0 ? NSColor.systemGreen : dangerColor)
        } else {
            let err = device.native["error"]
            let dot = NSRect(x: 14, y: lineY + 4, width: 7, height: 7)
            let col: NSColor = online ? NSColor.systemGreen : dangerColor
            col.setFill()
            NSBezierPath(ovalIn: dot).fill()
            var text = online ? "En ligne" : (device.stale ? "Hors ligne · dernière valeur" : "Hors ligne")
            if let e = err { text = "✕ " + e }
            if isApple && err == nil && device.native["state"] == nil && card != "scene" { text = "via Raccourcis · sans « État »" }
            let d = detailText
            if !d.isEmpty && err == nil { text += " · " + d }
            drawString(text, in: lineR, size: 10.5, weight: .medium,
                       color: err != nil ? dangerColor : white.withAlphaComponent(0.62))
        }
    }
}

// ─────────────────────────────────────────────────────────
//  L'onglet
// ─────────────────────────────────────────────────────────

final class HomekitsTabView: NSView {
    /// Ouvre la modale « Ajouter un pont », en mode HomeKit local.
    var onPair: (() -> Void)?

    private let summary = NSTextField(labelWithString: "")
    private let status = NSTextField(labelWithString: "")
    private let scroll = NSScrollView()
    private let grid = FlippedView()
    private var cards: [String: HomeGlassCard] = [:]
    private var empty: NSView?
    private var wizard: NSView?
    private var syncButton: GlassButton!
    private var syncing = false
    private var timer: Timer?

    override init(frame: NSRect) {
        super.init(frame: frame)
        let W = frame.width, H = frame.height
        summary.frame = NSRect(x: 0, y: H - 58, width: W, height: 18)
        summary.font = NSFont.systemFont(ofSize: 12, weight: .semibold)
        summary.textColor = TH.dim(0.7)
        summary.autoresizingMask = [.width, .minYMargin]
        summary.lineBreakMode = .byTruncatingTail
        addSubview(summary)
        let title = mkLabel("HomeKit, Matter, Apple Maison", NSRect(x: 0, y: H - 28, width: max(80, W - 410), height: 18), 13, .bold)
        title.autoresizingMask = [.minYMargin]
        title.lineBreakMode = .byTruncatingTail
        addSubview(title)

        let pair = GlassButton(frame: NSRect(x: W - 150, y: H - 32, width: 150, height: 28),
                               title: "Appairer (code)", icon: "plus", prominent: true, compact: true)
        pair.toolTip = "Appairer un accessoire HomeKit avec le code à 8 chiffres imprimé dessus"
        pair.onClick = { [weak self] _ in self?.onPair?() }
        pair.autoresizingMask = [.minXMargin, .minYMargin]
        addSubview(pair)
        syncButton = GlassButton(frame: NSRect(x: W - 400, y: H - 32, width: 242, height: 28),
                                 title: "Synchroniser avec Apple Maison", icon: "arrow.triangle.2.circlepath", compact: true)
        syncButton.toolTip = "Importe les raccourcis du dossier « \(ShortcutsHomeBridge.folder) » de l'app Raccourcis"
        syncButton.onClick = { [weak self] _ in self?.sync() }
        syncButton.autoresizingMask = [.minXMargin, .minYMargin]
        addSubview(syncButton)

        status.frame = NSRect(x: 0, y: H - 78, width: W, height: 18)
        status.font = NSFont.systemFont(ofSize: 11, weight: .medium)
        status.lineBreakMode = .byTruncatingTail
        status.autoresizingMask = [.width, .minYMargin]
        addSubview(status)

        scroll.frame = NSRect(x: 0, y: 0, width: W, height: H - 86)
        scroll.autoresizingMask = [.width, .height]
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.documentView = grid
        addSubview(scroll)
    }
    required init?(coder: NSCoder) { fatalError() }

    /// Relevé en arrivant, puis toutes les 20 s tant que l'onglet est visible.
    func start() {
        SmartHomeHub.shared.refresh(kinds: [.hap, .appleHome, .matter])
        guard timer == nil else { return }
        let t = Timer(timeInterval: 20, repeats: true) { [weak self] _ in
            guard let s = self, !s.isHiddenOrHasHiddenAncestor, s.window?.isVisible == true else { return }
            SmartHomeHub.shared.refresh(kinds: [.hap, .appleHome])
        }
        t.tolerance = 4
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func say(_ t: String, ok: Bool?) {
        status.stringValue = t
        status.textColor = ok == nil ? TH.dim(0.6) : (ok! ? NSColor.systemGreen : dangerColor)
    }

    /// Met la grille à jour depuis le hub ; les cartes existantes sont gardées.
    func reload() {
        let hub = SmartHomeHub.shared
        let local = hub.bridges.filter { $0.kind.isLocalHomeKit }
        let ids = Set(local.map { $0.id })
        let list = hub.devices.filter { ids.contains($0.bridgeID) }.sorted {
            func rank(_ d: HomeDevice) -> Int {
                switch d.native["card"] {
                case "bridge": return 0
                case "scene": return 9
                default: return d.kind == .camera ? 1 : 2
                }
            }
            return (rank($0), $0.room, $0.name) < (rank($1), $1.room, $1.name)
        }
        let hap = list.filter { $0.native["proto"] == "hap" && $0.native["card"] != "bridge" }.count
        let apple = list.filter { $0.native["proto"] == "apple" }.count
        let matter = list.filter { $0.native["proto"] == "matter" }.count
        summary.stringValue = list.isEmpty ? "Aucun appareil HomeKit, Matter ou Apple Maison relié à BUD"
            : "\(hap) HomeKit local · \(matter) Matter · \(apple) action\(apple > 1 ? "s" : "") Apple Maison"
        if !syncing {
            let errs = local.compactMap { b in hub.errors[b.id].map { "\(b.name) : \($0)" } }
            if let e = errs.first { say("✕ " + e, ok: false) }
            else if status.textColor == dangerColor { say("", ok: nil) }
        }

        empty?.removeFromSuperview()
        empty = nil
        if list.isEmpty {
            cards.values.forEach { $0.removeFromSuperview() }
            cards = [:]
            showEmpty()
            return
        }
        // Les cartes : gardées, mises à jour, ajoutées ou retirées.
        let live = Set(list.map { $0.id })
        for (id, c) in cards where !live.contains(id) { c.removeFromSuperview(); cards[id] = nil }
        let W = scroll.contentSize.width
        let gap: CGFloat = 12
        let cols = max(1, Int((W + gap) / (220 + gap)))
        let cw = floor((W - CGFloat(cols - 1) * gap) / CGFloat(cols))
        let ch: CGFloat = 150
        for (i, d) in list.enumerated() {
            let f = NSRect(x: CGFloat(i % cols) * (cw + gap), y: CGFloat(i / cols) * (ch + gap), width: cw, height: ch)
            if let c = cards[d.id] {
                c.frame = f
                c.update(d)
            } else {
                let c = HomeGlassCard(frame: f, device: d)
                grid.addSubview(c)
                cards[d.id] = c
            }
        }
        let rows = (list.count + cols - 1) / cols
        grid.frame = NSRect(x: 0, y: 0, width: W, height: max(scroll.contentSize.height, CGFloat(rows) * (ch + gap)))
    }

    override func resizeSubviews(withOldSize old: NSSize) {
        super.resizeSubviews(withOldSize: old)
        if old.width != bounds.width { reload() }
    }

    // ── État vide ──

    private func showEmpty() {
        let W = scroll.contentSize.width
        grid.frame = NSRect(x: 0, y: 0, width: W, height: scroll.contentSize.height)
        let pw = min(620, W - 20), ph: CGFloat = 272
        let panel = NSView(frame: NSRect(x: (W - pw) / 2, y: 20, width: pw, height: ph))
        panel.wantsLayer = true
        panel.layer?.cornerRadius = 20
        panel.layer?.masksToBounds = true
        panel.layer?.borderWidth = 0.7
        panel.layer?.borderColor = NSColor.white.withAlphaComponent(0.12).cgColor
        let blur = NSVisualEffectView(frame: panel.bounds)
        blur.material = .hudWindow
        blur.blendingMode = .withinWindow
        blur.state = .active
        blur.appearance = NSAppearance(named: .darkAqua)
        panel.addSubview(blur)
        grid.addSubview(panel)
        empty = panel

        func text(_ s: String, _ r: NSRect, _ size: CGFloat, _ w: NSFont.Weight, _ a: CGFloat, lines: Int = 1) {
            let l = NSTextField(wrappingLabelWithString: s)
            l.frame = r
            l.font = NSFont.systemFont(ofSize: size, weight: w)
            l.textColor = NSColor.white.withAlphaComponent(a)
            l.maximumNumberOfLines = 0
            l.toolTip = s
            panel.addSubview(l)
        }
        text("Votre maison HomeKit, en local", NSRect(x: 22, y: ph - 44, width: pw - 44, height: 24), 17, .bold, 1)
        text("Sans portail développeur, sans clé d'API. Deux chemins, au choix ou ensemble :",
             NSRect(x: 22, y: ph - 74, width: pw - 44, height: 32), 11.5, .medium, 0.6)
        let colW = (pw - 58) / 2
        text("① HomeKit ou Matter, en direct", NSRect(x: 22, y: ph - 100, width: colW, height: 18), 13, .semibold, 1)
        text("BUD s'appaire avec le code de l'appareil, puis le pilote sur votre réseau. Matter : même s'il est déjà "
             + "dans Apple Maison (app Maison → « Activer le mode d'appairage »). HomeKit : seulement hors d'Apple Maison.",
             NSRect(x: 22, y: 62, width: colW, height: ph - 166), 11, .regular, 0.62, lines: 6)
        text("② Apple Maison", NSRect(x: 36 + colW, y: ph - 100, width: colW, height: 18), 13, .semibold, 1)
        text("Vos accessoires restent dans l'app Maison ; BUD lance les raccourcis du dossier « \(ShortcutsHomeBridge.folder) » "
             + "(allumer, fermer, scènes, état).",
             NSRect(x: 36 + colW, y: 62, width: colW, height: ph - 166), 11, .regular, 0.62, lines: 6)
        let a = GlassButton(frame: NSRect(x: 22, y: 20, width: colW, height: 32), title: "Détecter et appairer",
                            icon: "dot.radiowaves.left.and.right", prominent: true, compact: true)
        a.onClick = { [weak self] _ in self?.onPair?() }
        panel.addSubview(a)
        let b = GlassButton(frame: NSRect(x: 36 + colW, y: 20, width: colW, height: 32), title: "Synchroniser avec Apple Maison",
                            icon: "arrow.triangle.2.circlepath", compact: true)
        b.onClick = { [weak self] _ in self?.sync() }
        panel.addSubview(b)
    }

    // ── Apple Maison ──

    private func sync() {
        guard !syncing else { return }
        syncing = true
        syncButton.title = "Synchronisation…"
        syncButton.enabledFlag = false
        say("Lecture du dossier « \(ShortcutsHomeBridge.folder) » dans Raccourcis…", ok: nil)
        SmartHomeHub.shared.onMood?(.working, 15)
        ShortcutsHomeBridge.sync { [weak self] r in
            guard let s = self else { return }
            s.syncing = false
            s.syncButton.title = "Synchroniser avec Apple Maison"
            s.syncButton.enabledFlag = true
            switch r {
            case .success(let n) where n > 0:
                s.wizard?.removeFromSuperview(); s.wizard = nil
                s.say("✓ \(n) raccourci\(n > 1 ? "s" : "") Apple Maison importé\(n > 1 ? "s" : "") — états en lecture…", ok: true)
                SmartHomeHub.shared.onMood?(.happy, 2)
            case .success:
                s.say("Le dossier « \(ShortcutsHomeBridge.folder) » est vide : ajoutez-y un raccourci.", ok: nil)
                s.showWizard(step: 2)
            case .failure(let e):
                s.say("✕ " + e.message, ok: false)
                SmartHomeHub.shared.onMood?(.annoyed, 3)
                s.showWizard(step: e.message.contains("introuvable dans Raccourcis") ? 1 : 0)
            }
        }
    }

    /// L'assistant en deux étapes pour relier Apple Maison.
    private func showWizard(step: Int) {
        wizard?.removeFromSuperview()
        guard step > 0 else { return }
        let W = bounds.width, H = bounds.height
        let pw = min(560, W - 20), ph: CGFloat = 300
        let v = NSView(frame: NSRect(x: (W - pw) / 2, y: (H - ph) / 2 - 20, width: pw, height: ph))
        v.wantsLayer = true
        v.layer?.cornerRadius = 20
        v.layer?.masksToBounds = true
        v.layer?.backgroundColor = NSColor(calibratedWhite: 0.09, alpha: 0.97).cgColor
        v.layer?.borderWidth = 0.8
        v.layer?.borderColor = NSColor.white.withAlphaComponent(0.16).cgColor
        addSubview(v)
        wizard = v
        func text(_ s: String, _ y: CGFloat, _ h: CGFloat, _ size: CGFloat, _ w: NSFont.Weight, _ a: CGFloat, x: CGFloat = 22) {
            let l = NSTextField(wrappingLabelWithString: s)
            l.frame = NSRect(x: x, y: y, width: pw - x - 22, height: h)
            l.font = NSFont.systemFont(ofSize: size, weight: w)
            l.textColor = NSColor.white.withAlphaComponent(a)
            v.addSubview(l)
        }
        text("Relier Apple Maison en 2 étapes", ph - 44, 24, 16, .bold, 1)
        text((step == 1 ? "● " : "✓ ") + "1. Dans Raccourcis : Fichier → Nouveau dossier, nommé « \(ShortcutsHomeBridge.folder) ».",
             ph - 84, 34, 12, .semibold, step == 1 ? 1 : 0.5)
        text("● 2. Ajoutez-y un raccourci par action, avec l'action « Contrôler la maison » (choisissez l'accessoire ou la scène), "
             + "et nommez-le ainsi :", ph - 134, 44, 12, .semibold, 1)
        text("« Salon · Allumer » et « Salon · Éteindre » → interrupteur\n"
             + "« Volets · Ouvrir » et « Volets · Fermer » → volet\n"
             + "« Salon · État » (qui renvoie un texte : « Allumé », « 21,5° ») → l'état réel\n"
             + "« Soirée » → une scène", ph - 216, 78, 11, .regular, 0.7, x: 40)
        let open = GlassButton(frame: NSRect(x: 22, y: 18, width: 150, height: 30), title: "Ouvrir Raccourcis", icon: "arrow.up.forward.app", compact: true)
        open.onClick = { _ in if let u = URL(string: "shortcuts://") { NSWorkspace.shared.open(u) } }
        v.addSubview(open)
        let new = GlassButton(frame: NSRect(x: 178, y: 18, width: 150, height: 30), title: "Nouveau raccourci", icon: "plus", compact: true)
        new.onClick = { _ in if let u = URL(string: "shortcuts://create-shortcut") { NSWorkspace.shared.open(u) } }
        v.addSubview(new)
        let check = GlassButton(frame: NSRect(x: pw - 214, y: 18, width: 120, height: 30), title: "Vérifier", icon: "checkmark", prominent: true, compact: true)
        check.onClick = { [weak self] _ in self?.sync() }
        v.addSubview(check)
        let close = GlassButton(frame: NSRect(x: pw - 88, y: 18, width: 66, height: 30), title: "Fermer", compact: true)
        close.onClick = { [weak self] _ in self?.wizard?.removeFromSuperview(); self?.wizard = nil }
        v.addSubview(close)
    }
}
