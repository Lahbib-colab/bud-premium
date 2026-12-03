import Cocoa
import Network

// ═══════════════════════════════════════════════════════════
//  Le panneau Maison
//
//  En haut, les ponts — une pastille par pont, verte quand il
//  répond, rouge avec la raison quand il ne répond pas —, et
//  « + Ajouter un pont ». Puis les pièces en filtres, les
//  scènes en un clic, et la grille des tuiles : volets, chauffage,
//  caméra, capteurs, prises.
//
//  Une tuile qui commande affiche la vraie réponse : la box a
//  accepté, Netatmo a confirmé, ou la raison du refus.
// ═══════════════════════════════════════════════════════════

/// Une vue dont l'origine est en haut : les grilles se remplissent de haut
/// en bas, comme on les lit.
final class FlippedView: NSView {
    override var isFlipped: Bool { true }
}

// ─────────────────────────────────────────────────────────
//  Les tuiles
// ─────────────────────────────────────────────────────────

class HomeTileBase: NSView {
    var device: HomeDevice
    var busy = false { didSet { needsDisplay = true } }
    var note: (Bool, String)? { didSet { needsDisplay = true; updateTip() } }

    init(frame: NSRect, device: HomeDevice) {
        self.device = device
        super.init(frame: frame)
        wantsLayer = true
        menu = makeMenu()
        updateTip()
    }

    /// Le texte complet au survol : nom, pièce, dernier message.
    func updateTip() {
        toolTip = [device.name, device.room, note?.1].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "\n")
    }
    required init?(coder: NSCoder) { fatalError() }

    var tint: NSColor {
        switch device.kind {
        case .shutter:    return NSColor(srgbRed: 0.45, green: 0.72, blue: 1, alpha: 1)
        case .thermostat: return NSColor(srgbRed: 1, green: 0.55, blue: 0.30, alpha: 1)
        case .camera:     return NSColor(srgbRed: 0.95, green: 0.42, blue: 0.48, alpha: 1)
        case .plug:       return NSColor(srgbRed: 0.35, green: 0.85, blue: 0.55, alpha: 1)
        case .contact:    return NSColor(srgbRed: 0.75, green: 0.55, blue: 1, alpha: 1)
        default:          return NSColor(srgbRed: 0.40, green: 0.80, blue: 0.85, alpha: 1)
        }
    }
    var icon: String {
        switch device.kind {
        case .shutter:    return "rectangle.split.3x1.fill"
        case .thermostat: return "thermometer"
        case .camera:     return "video.fill"
        case .plug:       return "powerplug.fill"
        case .contact:    return device.isOpen == true ? "door.left.hand.open" : "door.left.hand.closed"
        default:          return "thermometer.sun.fill"
        }
    }

    /// Clic droit : la pièce, et pour un capteur, « dehors ».
    private func makeMenu() -> NSMenu {
        let m = NSMenu()
        let r = NSMenuItem(title: "Changer de pièce…", action: #selector(renameRoom), keyEquivalent: "")
        r.target = self
        m.addItem(r)
        if device.measured != nil && device.kind != .thermostat {
            let o = NSMenuItem(title: device.outdoor ? "Ne plus utiliser comme capteur extérieur"
                                                     : "Capteur extérieur (carte Météo)",
                               action: #selector(toggleOutdoor), keyEquivalent: "")
            o.target = self
            m.addItem(o)
        }
        return m
    }
    @objc private func renameRoom() {
        let a = NSAlert()
        a.messageText = "Pièce de « \(device.name) »"
        let f = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        f.stringValue = device.room
        a.accessoryView = f
        a.addButton(withTitle: "Enregistrer")
        a.addButton(withTitle: "Annuler")
        if a.runModal() == .alertFirstButtonReturn { SmartHomeHub.shared.setRoom(f.stringValue, for: device.id) }
    }
    @objc private func toggleOutdoor() { SmartHomeHub.shared.toggleOutdoor(device.id) }

    /// Lance une commande et affiche la vraie réponse quelques secondes.
    func send(_ c: HomeCommand) {
        busy = true
        note = nil
        SmartHomeHub.shared.run(c, on: device.id) { [weak self] r in
            guard let s = self else { return }
            s.busy = false
            switch r {
            case .success(let m): s.note = (true, m)
            case .failure(let e): s.note = (false, e.message)
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak s] in s?.note = nil }
        }
    }

    /// Le fond, l'en-tête et la ligne d'état communs.
    func drawChrome() {
        let b = bounds
        let on = (device.kind == .plug && device.isOn == true) || (device.kind == .thermostat && device.heating == true)
        let p = NSBezierPath(roundedRect: b.insetBy(dx: 0.5, dy: 0.5), xRadius: 18, yRadius: 18)
        if on && TH.dark {
            NSGradient(colors: [tint.withAlphaComponent(0.22), TH.fill(0.06)])?.draw(in: p, angle: -90)
        } else {
            TH.fill(TH.dark ? 0.07 : 0.05).setFill()
            p.fill()
        }
        (device.reachable ? TH.fill(0.10) : dangerColor.withAlphaComponent(0.5)).setStroke()
        p.lineWidth = 0.8
        p.stroke()

        let disc = NSRect(x: 12, y: b.maxY - 38, width: 26, height: 26)
        tint.setFill()
        NSBezierPath(ovalIn: disc).fill()
        drawSymbol(icon, center: NSPoint(x: disc.midX, y: disc.midY), size: 11, weight: .semibold, color: .white)
        drawString(device.name, in: NSRect(x: 44, y: b.maxY - 26, width: b.width - 52, height: 16),
                   size: 12, weight: .semibold, color: TH.text)
        let sub = device.stale ? " · ✕ échec, dernière valeur" : (device.reachable ? "" : " · non connecté")
        drawString(device.room + sub,
                   in: NSRect(x: 44, y: b.maxY - 40, width: b.width - 52, height: 13),
                   size: 10, weight: .medium, color: device.reachable && !device.stale ? TH.dim(0.5) : dangerColor)
        if busy {
            drawString("Envoi…", in: NSRect(x: 12, y: 6, width: b.width - 24, height: 13),
                       size: 10, weight: .semibold, color: TH.accent)
        } else if let n = note {
            drawString(n.1, in: NSRect(x: 12, y: 6, width: b.width - 24, height: 13),
                       size: 10, weight: .semibold, color: n.0 ? NSColor.systemGreen : dangerColor)
        }
    }

    override func draw(_ dirty: NSRect) { drawChrome() }
}

/// Volet : ouverture en grand, curseur, ↑ My ↓.
final class ShutterTile: HomeTileBase {
    private let slider = NSSlider(value: 0, minValue: 0, maxValue: 100, target: nil, action: nil)

    override init(frame: NSRect, device: HomeDevice) {
        super.init(frame: frame, device: device)
        slider.frame = NSRect(x: 12, y: 56, width: frame.width - 24, height: 20)
        slider.doubleValue = Double(device.position ?? 0)
        slider.isContinuous = false
        slider.target = self
        slider.action = #selector(slid)
        slider.controlSize = .small
        addSubview(slider)
        let w = (frame.width - 24 - 12) / 3
        let hasMy = device.native["favorite"] == "1"
        for (i, (t, ic, c)) in [("", "chevron.up", HomeCommand.open),
                                (hasMy ? "My" : "Stop", hasMy ? "star.fill" : "stop.fill", hasMy ? HomeCommand.my : HomeCommand.stop),
                                ("", "chevron.down", HomeCommand.close)].enumerated() {
            let b = GlassButton(frame: NSRect(x: 12 + CGFloat(i) * (w + 6), y: 22, width: w, height: 28),
                                title: t, icon: ic, compact: true)
            b.onClick = { [weak self] _ in self?.send(c) }
            addSubview(b)
        }
    }
    required init?(coder: NSCoder) { fatalError() }

    @objc private func slid() { send(.setPosition(Int(slider.doubleValue.rounded()))) }

    override func draw(_ dirty: NSRect) {
        drawChrome()
        let b = bounds
        let p = device.position
        let text = p.map { $0 == 0 ? "Fermé" : ($0 == 100 ? "Ouvert" : "Ouvert à \($0) %") } ?? "Position inconnue"
        drawString(text, in: NSRect(x: 12, y: b.maxY - 70, width: b.width - 24, height: 22),
                   size: 17, weight: .semibold, color: TH.text)
    }
}

/// Chauffage : la mesure en grand, la consigne avec − et +, le mode.
final class ThermostatTile: HomeTileBase {
    private var pending: Double?
    private var debounce: DispatchWorkItem?
    private let modes = NSPopUpButton(frame: .zero, pullsDown: false)

    override init(frame: NSRect, device: HomeDevice) {
        super.init(frame: frame, device: device)
        let minus = GlassButton(frame: NSRect(x: 12, y: 22, width: 34, height: 28), title: "", icon: "minus", compact: true)
        minus.onClick = { [weak self] _ in self?.nudge(-0.5) }
        let plus = GlassButton(frame: NSRect(x: 50, y: 22, width: 34, height: 28), title: "", icon: "plus", compact: true)
        plus.onClick = { [weak self] _ in self?.nudge(0.5) }
        addSubview(minus)
        addSubview(plus)
        modes.frame = NSRect(x: 90, y: 22, width: frame.width - 102, height: 26)
        modes.controlSize = .small
        modes.font = NSFont.systemFont(ofSize: 11)
        // HomeKit : arrêt, chauffage, auto ; Netatmo : planning, absent, hors-gel.
        let list = device.native["hapModes"] == "1" ? ["off", "heat", "auto"] : ["schedule", "away", "hg"]
        for m in list {
            modes.addItem(withTitle: NetatmoHeatingProvider.modeLabel(m))
            modes.lastItem?.representedObject = m
        }
        if let cur = device.mode, let i = list.firstIndex(of: cur) { modes.selectItem(at: i) }
        modes.target = self
        modes.action = #selector(modeChanged)
        addSubview(modes)
    }
    required init?(coder: NSCoder) { fatalError() }

    /// Les clics rapides s'additionnent : une seule consigne part, 1,2 s
    /// après le dernier.
    private func nudge(_ d: Double) {
        let base = pending ?? device.setpoint ?? device.measured ?? 19
        pending = max(7, min(30, base + d))
        needsDisplay = true
        debounce?.cancel()
        let w = DispatchWorkItem { [weak self] in
            guard let s = self, let v = s.pending else { return }
            s.pending = nil
            s.send(.setpoint(v))
        }
        debounce = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2, execute: w)
    }

    @objc private func modeChanged() {
        guard let m = modes.selectedItem?.representedObject as? String else { return }
        send(.setMode(m))
    }

    override func draw(_ dirty: NSRect) {
        drawChrome()
        let b = bounds
        let t = device.measured.map { String(format: "%.1f°", $0) } ?? "—"
        drawString(t, in: NSRect(x: 12, y: b.maxY - 84, width: 110, height: 38),
                   size: 32, weight: .light, color: TH.text)
        let sp = pending ?? device.setpoint
        drawString("Consigne " + (sp.map { String(format: "%.1f°", $0) } ?? "—"),
                   in: NSRect(x: 12, y: b.maxY - 100, width: b.width - 24, height: 15),
                   size: 11, weight: .semibold, color: pending != nil ? TH.accent : TH.dim(0.6))
        if device.heating == true {
            drawSymbol("flame.fill", center: NSPoint(x: b.maxX - 24, y: b.maxY - 66), size: 16, weight: .semibold, color: tint)
        }
    }
}

/// Caméra : une image du flux, rafraîchie à la demande.
final class CameraTile: HomeTileBase {
    private var image: NSImage?

    override init(frame: NSRect, device: HomeDevice) {
        super.init(frame: frame, device: device)
        let w = (frame.width - 30) / 2
        let shot = GlassButton(frame: NSRect(x: 12, y: 22, width: w, height: 28), title: "Image", icon: "camera.fill", compact: true)
        shot.onClick = { [weak self] _ in self?.snapshot() }
        let open = GlassButton(frame: NSRect(x: 18 + w, y: 22, width: w, height: 28), title: "Flux", icon: "play.rectangle.fill", compact: true)
        open.onClick = { [weak self] _ in self?.openStream() }
        addSubview(shot)
        addSubview(open)
    }
    required init?(coder: NSCoder) { fatalError() }

    private var g3: AqaraG3Provider? { SmartHomeHub.shared.provider(device.bridgeID) as? AqaraG3Provider }

    func snapshot() {
        if let h = SmartHomeHub.shared.provider(device.bridgeID) as? HAPLocalProvider, let aid = Int(device.native["aid"] ?? "") {
            busy = true
            h.snapshot(aid: aid) { [weak self] r in
                DispatchQueue.main.async {
                    guard let s = self else { return }
                    s.busy = false
                    switch r {
                    case .success(let img): s.image = img; s.note = (true, "image HomeKit")
                    case .failure(let e): s.note = (false, e.message)
                    }
                }
            }
            return
        }
        guard let p = g3 else { note = (false, "caméra Aqara sans flux RTSP configuré"); return }
        busy = true
        SmartHomeHub.shared.onMood?(.working, 15)
        p.snapshot { [weak self] r in
            DispatchQueue.main.async {
                guard let s = self else { return }
                s.busy = false
                switch r {
                case .success(let img): s.image = img; s.note = (true, "image du flux")
                    SmartHomeHub.shared.onMood?(.happy, 2)
                case .failure(let e): s.note = (false, e.message)
                    SmartHomeHub.shared.onMood?(.sad, 3)
                }
            }
        }
    }

    private func openStream() {
        guard let p = g3 else { note = (false, "caméra Aqara sans flux RTSP configuré"); return }
        if let why = p.openStream() { note = (false, why) }
    }

    override func draw(_ dirty: NSRect) {
        drawChrome()
        let b = bounds
        let r = NSRect(x: 12, y: 56, width: b.width - 24, height: b.height - 56 - 46)
        let clip = NSBezierPath(roundedRect: r, xRadius: 10, yRadius: 10)
        NSColor.black.withAlphaComponent(0.5).setFill()
        clip.fill()
        if let img = image {
            NSGraphicsContext.current?.saveGraphicsState()
            clip.addClip()
            img.draw(in: r, from: .zero, operation: .sourceOver, fraction: 1)
            NSGraphicsContext.current?.restoreGraphicsState()
        } else {
            drawString(device.reachable ? "Toucher « Image »" : "Caméra injoignable",
                       in: NSRect(x: r.minX, y: r.midY - 7, width: r.width, height: 14),
                       size: 10.5, weight: .medium, color: NSColor.white.withAlphaComponent(0.6), align: .center)
        }
    }
}

/// Capteur, contact ou prise.
final class SensorTile: HomeTileBase {
    private var toggle: NSSwitch?

    override init(frame: NSRect, device: HomeDevice) {
        super.init(frame: frame, device: device)
        if device.kind == .plug {
            let s = NSSwitch(frame: NSRect(x: frame.width - 56, y: 22, width: 44, height: 24))
            s.state = device.isOn == true ? .on : .off
            s.target = self
            s.action = #selector(flipped)
            addSubview(s)
            toggle = s
        }
    }
    required init?(coder: NSCoder) { fatalError() }

    @objc private func flipped() { send(.power(toggle?.state == .on)) }

    override func draw(_ dirty: NSRect) {
        drawChrome()
        let b = bounds
        var main = "—"
        if device.kind == .plug { main = device.isOn == true ? "Allumée" : "Éteinte" }
        else if device.kind == .contact { main = device.isOpen == true ? "Ouvert" : "Fermé" }
        else if let t = device.measured { main = String(format: "%.1f°", t) }
        drawString(main, in: NSRect(x: 12, y: b.maxY - 82, width: b.width - 24, height: 34),
                   size: device.kind == .sensor ? 28 : 18, weight: device.kind == .sensor ? .light : .semibold, color: TH.text)
        // Les badges : humidité, batterie, dehors.
        var x: CGFloat = 12
        var badges: [(String, String)] = []
        if let h = device.humidity { badges.append(("humidity.fill", "\(Int(h.rounded())) %")) }
        if let bat = device.battery { badges.append((bat < 20 ? "battery.25" : "battery.75", "\(bat) %")) }
        if device.outdoor { badges.append(("sun.max.fill", "Dehors")) }
        for (ic, txt) in badges {
            let w = textWidth(txt, size: 10, weight: .semibold) + 26
            let r = NSRect(x: x, y: 26, width: w, height: 18)
            TH.fill(0.10).setFill()
            capsule(r).fill()
            drawSymbol(ic, center: NSPoint(x: r.minX + 10, y: r.midY), size: 8.5, weight: .semibold, color: tint)
            drawString(txt, in: NSRect(x: r.minX + 19, y: r.minY + 2, width: w - 20, height: 14), size: 10, weight: .semibold, color: TH.text)
            x += w + 6
        }
    }
}

// ─────────────────────────────────────────────────────────
//  La feuille « Ajouter un pont »
// ─────────────────────────────────────────────────────────

final class AddBridgeSheetView: NSView, NSTextFieldDelegate {
    /// HomeKit direct (par défaut), Apple Maison, ou les ponts cloud.
    enum Mode { case hap, matter, apple, cloud }

    private var mode: Mode
    private var kind: BridgeKind            // le pont cloud choisi (mode avancé)
    private var existing: BridgeConfig?
    private let card = NSView()
    private var fields: [String: NSTextField] = [:]
    private let status = NSTextField(labelWithString: "")
    private var regionPop: NSPopUpButton?
    private var bid: String
    var onClose: (() -> Void)?
    /// Les annonces trouvées sur le réseau, et le panneau qui les montre.
    private var found: [HomeAnnounce] = []
    private var foundPanel: NSView?
    private var scanning = false
    /// L'accessoire HomeKit choisi dans la détection.
    private var target: HomeAnnounce?
    private var pinField: NSTextField?
    private var matterField: NSTextField?
    private var pairButton: GlassButton?
    private var pairing = false
    private var pairedHelp = false

    init(frame: NSRect, editing: BridgeConfig? = nil, mode start: Mode? = nil) {
        existing = editing
        switch editing?.kind {
        case .hap?: mode = .hap
        case .appleHome?: mode = .apple
        case .matter?: mode = .matter
        case .some: mode = .cloud
        case nil: mode = start ?? .hap
        }
        kind = (editing.map { BridgeKind.cloudKinds.contains($0.kind) ? $0.kind : .tahoma }) ?? .tahoma
        bid = editing?.id ?? UUID().uuidString
        super.init(frame: frame)
        wantsLayer = true
        build()
    }
    required init?(coder: NSCoder) { fatalError() }

    override func mouseDown(with e: NSEvent) {}
    override func draw(_ dirty: NSRect) {
        NSColor.black.withAlphaComponent(TH.dark ? 0.55 : 0.3).setFill()
        bounds.fill()
    }

    private func build() {
        let keep = (status.stringValue, status.textColor)
        let pinKeep = pinField?.stringValue ?? ""
        let matterKeep = matterField?.stringValue ?? ""
        subviews.forEach { $0.removeFromSuperview() }
        card.subviews.forEach { $0.removeFromSuperview() }
        fields = [:]
        pinField = nil
        matterField = nil
        pairButton = nil
        regionPop = nil
        let W: CGFloat = min(540, bounds.width - 30), H: CGFloat = min(500, bounds.height - 30)
        card.frame = NSRect(x: (bounds.width - W) / 2, y: (bounds.height - H) / 2, width: W, height: H)
        card.wantsLayer = true
        card.layer?.cornerRadius = 20
        card.layer?.backgroundColor = (TH.dark ? NSColor(calibratedWhite: 0.10, alpha: 0.98) : NSColor(calibratedWhite: 0.98, alpha: 0.98)).cgColor
        card.layer?.borderWidth = 0.8
        card.layer?.borderColor = TH.fill(0.18).cgColor
        addSubview(card)

        card.addSubview(mkLabel(existing == nil ? "Ajouter un pont" : "Modifier « \(existing!.name) »",
                                NSRect(x: 20, y: H - 40, width: W - 240, height: 22), 16, .bold))
        if existing == nil {
            let modes: [Mode] = [.hap, .matter, .apple, .cloud]
            let seg = SegmentedBar(frame: NSRect(x: 20, y: H - 84, width: W - 40, height: 34),
                                   items: [.init(title: "HomeKit", icon: "house.fill"),
                                           .init(title: "Matter", icon: "circle.hexagongrid.fill"),
                                           .init(title: "Apple Maison", icon: "square.stack.3d.up.fill"),
                                           .init(title: "Cloud", icon: "cloud.fill")],
                                   selected: modes.firstIndex(of: mode) ?? 0)
            seg.onSelect = { [weak self] i in self?.mode = modes[i]; self?.build() }
            card.addSubview(seg)
            let detect = GlassButton(frame: NSRect(x: W - 210, y: H - 44, width: 190, height: 28),
                                     title: scanning ? "Recherche…" : "Détecter sur le réseau",
                                     icon: "dot.radiowaves.left.and.right", compact: true)
            detect.toolTip = "Écoute les annonces HomeKit (_hap._tcp), Matter et TaHoma du réseau local."
            detect.enabledFlag = !scanning
            detect.onClick = { [weak self] _ in self?.detect() }
            card.addSubview(detect)
        }
        // Le formulaire défile : rien n'est rogné, quelle que soit la hauteur.
        let top = existing == nil ? H - 100 : H - 56
        let formScroll = NSScrollView(frame: NSRect(x: 0, y: 100, width: W, height: top - 100))
        formScroll.drawsBackground = false
        formScroll.hasVerticalScroller = true
        formScroll.autohidesScrollers = true
        formScroll.verticalScrollElasticity = .allowed
        let form = NSView(frame: NSRect(x: 0, y: 0, width: W, height: 4000))
        var y: CGFloat = 4000 - 8
        func note(_ t: String, lines: Int = 0) {
            let l = NSTextField(wrappingLabelWithString: t)
            l.font = NSFont.systemFont(ofSize: 10.5, weight: .medium)
            l.textColor = TH.dim(0.6)
            l.maximumNumberOfLines = 0
            let h = ceil(l.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: W - 40, height: 2000)).height ?? 40) + 2
            l.frame = NSRect(x: 20, y: y - h, width: W - 40, height: h)
            form.addSubview(l)
            y -= h + 8
        }
        func field(_ key: String, _ label: String, secure: Bool = false, value: String = "", placeholder: String = "") {
            let lab = mkLabel(label, NSRect(x: 20, y: y - 18, width: 146, height: 16), 11.5, .semibold, alpha: 0.75)
            lab.toolTip = label
            form.addSubview(lab)
            let f: NSTextField = secure ? NSSecureTextField(frame: .zero) : NSTextField(frame: .zero)
            f.frame = NSRect(x: 170, y: y - 22, width: W - 190, height: 24)
            f.stringValue = value
            f.placeholderString = placeholder
            f.bezelStyle = .roundedBezel
            f.font = NSFont.systemFont(ofSize: 12)
            form.addSubview(f)
            fields[key] = f
            y -= 32
        }
        let p = existing?.params ?? [:]
        let hasSecret = !KeychainHelper.secrets(bid).isEmpty
        let kept = hasSecret ? "•••• enregistré — laisser vide pour garder" : ""
        var bottomSave = false

        switch mode {
        // ── HomeKit direct ──
        case .hap:
            note("Le code d'installation HomeKit — 8 chiffres, au format 123-45-678 — est imprimé sur l'appareil, "
                 + "sa notice ou sa boîte. BUD s'appaire directement, sur votre réseau local : ni cloud, ni compte développeur. "
                 + "Ses clés restent dans le trousseau de ce Mac.")
            form.addSubview(mkLabel("Accessoire", NSRect(x: 20, y: y - 18, width: 150, height: 16), 11.5, .semibold, alpha: 0.75))
            var what = "Aucun — touchez « Détecter sur le réseau »"
            if let t = target {
                what = [t.name, t.categoryLabel, t.host.map { $0 + (t.port.map { ":\($0)" } ?? "") } ?? ""]
                    .filter { !$0.isEmpty }.joined(separator: " · ")
            } else if let e = existing {
                what = [p["service"] ?? e.name, p["host"].map { $0 + (p["port"].map { ":\($0)" } ?? "") } ?? "",
                        p["accessoryID"].map { "id \($0)" } ?? ""].filter { !$0.isEmpty }.joined(separator: " · ")
            }
            let whatLabel = mkLabel(what, NSRect(x: 170, y: y - 18, width: W - 190, height: 16), 11.5, .medium,
                                    alpha: target == nil && existing == nil ? 0.45 : 0.9)
            whatLabel.toolTip = what
            form.addSubview(whatLabel)
            y -= 30
            field("name", "Nom", value: existing?.name ?? target?.name ?? "")
            if target == nil && existing == nil {
                field("host", "Ou son adresse", value: "", placeholder: "192.168.1.x (sans détection)")
                field("port", "Port HomeKit", value: "", placeholder: "affiché par la détection")
            }
            form.addSubview(mkLabel("Code HomeKit", NSRect(x: 20, y: y - 24, width: 150, height: 16), 11.5, .semibold, alpha: 0.75))
            let pin = NSTextField(frame: NSRect(x: 170, y: y - 32, width: 150, height: 32))
            pin.placeholderString = "123-45-678"
            pin.font = NSFont.monospacedDigitSystemFont(ofSize: 19, weight: .semibold)
            pin.alignment = .center
            pin.bezelStyle = .roundedBezel
            pin.stringValue = pinKeep
            pin.delegate = self
            form.addSubview(pin)
            pinField = pin
            let go = GlassButton(frame: NSRect(x: 330, y: y - 32, width: W - 350, height: 32),
                                 title: pairing ? "Appairage…" : (existing == nil ? "Appairer avec BUD" : "Ré-appairer"),
                                 icon: "link", prominent: true, compact: true)
            go.enabledFlag = !pairing
            go.onClick = { [weak self] _ in self?.pair() }
            form.addSubview(go)
            pairButton = go
            y -= 46

            if pairedHelp || target?.paired == true {
                let box = NSView(frame: NSRect(x: 20, y: y - 104, width: W - 40, height: 104))
                box.wantsLayer = true
                box.layer?.cornerRadius = 12
                box.layer?.backgroundColor = warnColor.withAlphaComponent(0.10).cgColor
                box.layer?.borderWidth = 0.7
                box.layer?.borderColor = warnColor.withAlphaComponent(0.45).cgColor
                form.addSubview(box)
                let t = NSTextField(wrappingLabelWithString:
                    "Cet appareil est déjà appairé à un contrôleur — sans doute Apple Maison. HomeKit n'accepte qu'un "
                    + "contrôleur principal : BUD ne peut pas s'y ajouter tant qu'il y est. Deux possibilités :")
                t.frame = NSRect(x: 12, y: 42, width: box.bounds.width - 24, height: 56)
                t.font = NSFont.systemFont(ofSize: 10.5, weight: .medium)
                t.textColor = TH.dim(0.85)
                box.addSubview(t)
                let viaApple = GlassButton(frame: NSRect(x: 12, y: 10, width: 200, height: 28),
                                           title: "Piloter via Apple Maison", icon: "square.stack.3d.up.fill", compact: true)
                viaApple.onClick = { [weak self] _ in self?.mode = .apple; self?.build() }
                box.addSubview(viaApple)
                let reset = GlassButton(frame: NSRect(x: 220, y: 10, width: box.bounds.width - 232, height: 28),
                                        title: "Le libérer pour BUD", icon: "arrow.uturn.backward", compact: true)
                reset.onClick = { [weak self] _ in
                    self?.say("Dans l'app Maison : touchez l'accessoire → Réglages (roue) → « Supprimer l'accessoire ». "
                              + "Il redevient appairable (et quitte Apple Maison) ; relancez la détection. S'il reste appairé, "
                              + "réinitialisez-le depuis son app ou son bouton, selon sa notice.", ok: nil)
                }
                box.addSubview(reset)
                y -= 114
            }

            let adv = GlassButton(frame: NSRect(x: 20, y: y - 26, width: 200, height: 26),
                                  title: "Mode avancé / Cloud ▸", icon: "cloud", compact: true)
            adv.toolTip = "TaHoma, Aqara, Netatmo par leurs services en ligne : identifiants de développeur ou jetons."
            adv.onClick = { [weak self] _ in
                guard let s = self else { return }
                if let k = s.target?.suggested { s.kind = k }
                s.mode = .cloud
                s.build()
            }
            form.addSubview(adv)
            y -= 34

        // ── Matter : code d'appairage, second contrôleur possible ──
        case .matter:
            if let why = MatterService.unavailableReason {
                note("Matter n'est pas disponible ici : " + why)
                break
            }
            note("Le code d'appairage Matter a 11 chiffres (sous le QR code de l'appareil ou sur sa notice) ; "
                 + "le texte du QR code « MT:… » marche aussi. BUD crée son propre réseau Matter, sur ce Mac.")
            note("Déjà dans Apple Maison ? Dans l'app Maison : touchez l'appareil → Réglages → « Activer le mode "
                 + "d'appairage ». Un code temporaire s'affiche : saisissez-le ici. L'appareil reste dans Apple Maison, "
                 + "BUD s'y ajoute en second contrôleur.")
            if let t = target, t.isMatter {
                let l = mkLabel("Appareil : \(t.name) · \(t.categoryLabel)", NSRect(x: 20, y: y - 18, width: W - 40, height: 16),
                                11.5, .semibold, alpha: 0.85)
                l.toolTip = t.name
                form.addSubview(l)
                y -= 26
            }
            field("name", "Nom (facultatif)", value: target?.isMatter == true ? target!.name : "", placeholder: "ex. Lampe du salon")
            form.addSubview(mkLabel("Code Matter", NSRect(x: 20, y: y - 24, width: 146, height: 16), 11.5, .semibold, alpha: 0.75))
            let code = NSTextField(frame: NSRect(x: 170, y: y - 32, width: 170, height: 32))
            code.placeholderString = "3497-011-2332"
            code.font = NSFont.monospacedDigitSystemFont(ofSize: 17, weight: .semibold)
            code.alignment = .center
            code.bezelStyle = .roundedBezel
            code.stringValue = matterKeep
            code.delegate = self
            form.addSubview(code)
            matterField = code
            let go = GlassButton(frame: NSRect(x: 350, y: y - 32, width: W - 370, height: 32),
                                 title: pairing ? "Appairage…" : "Appairer avec BUD", icon: "link", prominent: true, compact: true)
            go.enabledFlag = !pairing
            go.onClick = { [weak self] _ in self?.pairMatter() }
            form.addSubview(go)
            pairButton = go
            y -= 46
            if let e = existing, e.kind == .matter {
                let n = MatterService.nodes(e)
                note(n.isEmpty ? "Aucun appareil Matter appairé."
                     : "Appairés : " + n.map { $0.name.isEmpty ? "nœud \($0.id)" : $0.name }.joined(separator: ", ")
                       + ". « Retirer » fait quitter le réseau de BUD à chacun (ils restent dans leurs autres réseaux).")
            }

        // ── Apple Maison par Raccourcis ──
        case .apple:
            note("Vos accessoires restent dans l'app Maison d'Apple. macOS n'ouvre pas HomeKit aux apps comme BUD : "
                 + "BUD exécute donc les raccourcis du dossier « \(ShortcutsHomeBridge.folder) » de l'app Raccourcis. "
                 + "Rien ne passe par un serveur.", lines: 3)
            note("1. Dans Raccourcis : Fichier → Nouveau dossier « \(ShortcutsHomeBridge.folder) ».", lines: 1)
            note("2. Un raccourci par action, avec « Contrôler la maison » : « Salon · Allumer », « Salon · Éteindre », "
                 + "« Volets · Ouvrir », « Volets · Fermer », « Salon · État » (renvoie un texte), ou une scène « Soirée ».",
                 lines: 3)
            let open = GlassButton(frame: NSRect(x: 20, y: y - 30, width: 150, height: 30), title: "Ouvrir Raccourcis",
                                   icon: "arrow.up.forward.app", compact: true)
            open.onClick = { _ in if let u = URL(string: "shortcuts://") { NSWorkspace.shared.open(u) } }
            form.addSubview(open)
            let new = GlassButton(frame: NSRect(x: 176, y: y - 30, width: 150, height: 30), title: "Nouveau raccourci",
                                  icon: "plus", compact: true)
            new.onClick = { _ in if let u = URL(string: "shortcuts://create-shortcut") { NSWorkspace.shared.open(u) } }
            form.addSubview(new)
            let sync = GlassButton(frame: NSRect(x: 332, y: y - 30, width: W - 352, height: 30), title: "Synchroniser",
                                   icon: "arrow.triangle.2.circlepath", prominent: true, compact: true)
            sync.onClick = { [weak self] _ in
                self?.say("Lecture du dossier « \(ShortcutsHomeBridge.folder) »…", ok: nil)
                ShortcutsHomeBridge.sync { r in
                    switch r {
                    case .success(let n) where n > 0:
                        self?.say("✓ \(n) raccourci\(n > 1 ? "s" : "") importé\(n > 1 ? "s" : "") : ils apparaissent dans l'onglet Homekits.", ok: true)
                    case .success: self?.say("Le dossier est vide : ajoutez-y un raccourci (étape 2).", ok: nil)
                    case .failure(let e): self?.say("✕ " + e.message, ok: false)
                    }
                }
            }
            form.addSubview(sync)
            y -= 40

        // ── Avancé : les ponts cloud ──
        case .cloud:
            if existing == nil {
                form.addSubview(mkLabel("Service", NSRect(x: 20, y: y - 18, width: 150, height: 16), 11.5, .semibold, alpha: 0.75))
                let pop = NSPopUpButton(frame: NSRect(x: 168, y: y - 24, width: W - 188, height: 26), pullsDown: false)
                for k in BridgeKind.cloudKinds { pop.addItem(withTitle: k.title); pop.lastItem?.representedObject = k.rawValue }
                pop.selectItem(at: BridgeKind.cloudKinds.firstIndex(of: kind) ?? 0)
                pop.target = self
                pop.action = #selector(cloudKindChanged(_:))
                form.addSubview(pop)
                y -= 32
            }
            field("name", "Nom", value: existing?.name ?? kind.title)
            bottomSave = true
            switch kind {
            case .tahoma:
                note("Activez le mode développeur dans l'app TaHoma (Paramètres → touchez le PIN 7 fois), générez un jeton, puis collez-le ici. Les volets se pilotent ensuite en local, sans Internet.")
                field("pin", "Code PIN de la box", value: p["pin"] ?? "", placeholder: "1234-5678-9012")
                field("host", "Adresse (facultatif)", value: p["host"] ?? "", placeholder: "gateway-…local ou 192.168.1.x")
                field("token", "Jeton local", secure: true, placeholder: kept)
                let scan = GlassButton(frame: NSRect(x: 170, y: y - 26, width: 200, height: 28),
                                       title: "Rechercher sur le réseau", icon: "dot.radiowaves.left.and.right", compact: true)
                scan.onClick = { [weak self] _ in self?.scanTaHoma() }
                form.addSubview(scan)
                y -= 36
            case .aqara:
                note("Créez un projet sur developer.aqara.com pour obtenir Appid, Keyid et AppKey. Un hub chinois répond sur open-cn : choisissez bien la région.", lines: 2)
                form.addSubview(mkLabel("Région", NSRect(x: 20, y: y - 18, width: 150, height: 16), 11.5, .semibold, alpha: 0.75))
                let pop = NSPopUpButton(frame: NSRect(x: 168, y: y - 24, width: W - 188, height: 26), pullsDown: false)
                for r in AqaraProvider.regions { pop.addItem(withTitle: r.label); pop.lastItem?.representedObject = r.code }
                if let i = AqaraProvider.regions.firstIndex(where: { $0.code == (p["region"] ?? "cn") }) { pop.selectItem(at: i) }
                form.addSubview(pop)
                regionPop = pop
                y -= 32
                field("appId", "Appid", value: p["appId"] ?? "")
                field("keyId", "Keyid", value: p["keyId"] ?? "")
                field("appKey", "AppKey", secure: true, placeholder: kept)
                field("account", "Compte Aqara", value: p["account"] ?? "", placeholder: "e-mail ou téléphone")
                field("code", "Code reçu", placeholder: "après « Envoyer le code »")
                let send = GlassButton(frame: NSRect(x: 170, y: y - 26, width: 150, height: 28), title: "Envoyer le code", icon: "envelope.fill", compact: true)
                send.onClick = { [weak self] _ in self?.aqaraCode() }
                let ok = GlassButton(frame: NSRect(x: 326, y: y - 26, width: 150, height: 28), title: "Valider le code", icon: "checkmark", compact: true)
                ok.onClick = { [weak self] _ in self?.aqaraConfirm() }
                form.addSubview(send)
                form.addSubview(ok)
                y -= 36
            case .aqaraG3:
                note("Dans Aqara Home : caméra G3 → Paramètres → RTSP LAN, activez-le et copiez l'adresse rtsp://… L'aperçu utilise ffmpeg et VLC ou IINA s'ils sont installés : macOS ne lit pas le RTSP seul.")
                field("rtsp", "Adresse RTSP", secure: true, placeholder: kept.isEmpty ? "rtsp://utilisateur:motdepasse@192.168.1.x:8554/360p" : kept)
                field("room", "Pièce", value: p["room"] ?? "")
                let test = GlassButton(frame: NSRect(x: 170, y: y - 26, width: 140, height: 28), title: "Tester", icon: "network", compact: true)
                test.onClick = { [weak self] _ in self?.testG3() }
                form.addSubview(test)
                y -= 36
            case .netatmo:
                note("Créez une application sur dev.netatmo.com et déclarez l'adresse de retour ci-dessous. La connexion se fait dans une fenêtre Netatmo : BUD ne voit pas votre mot de passe.")
                field("clientId", "Client ID", value: p["clientId"] ?? "")
                field("clientSecret", "Client secret", secure: true, placeholder: kept)
                field("redirect", "Adresse de retour", value: p["redirect"] ?? NetatmoHeatingProvider.defaultRedirect)
                let go = GlassButton(frame: NSRect(x: 170, y: y - 26, width: 210, height: 28), title: "Se connecter à Netatmo", icon: "person.badge.key.fill", compact: true)
                go.onClick = { [weak self] _ in self?.netatmoConnect() }
                form.addSubview(go)
                y -= 36
            case .hap, .appleHome, .matter:
                break
            }
        }

        // Le contenu posé, on le ramène à sa vraie hauteur et on montre le haut.
        let used = 4000 - y + 8
        for v in form.subviews { v.frame.origin.y -= 4000 - used }
        form.frame = NSRect(x: 0, y: 0, width: formScroll.contentSize.width, height: max(used, formScroll.contentSize.height))
        if used < formScroll.contentSize.height {
            for v in form.subviews { v.frame.origin.y += formScroll.contentSize.height - used }
        }
        formScroll.documentView = form
        formScroll.contentView.scroll(to: NSPoint(x: 0, y: max(0, form.bounds.height - formScroll.contentSize.height)))
        formScroll.reflectScrolledClipView(formScroll.contentView)
        card.addSubview(formScroll)

        status.frame = NSRect(x: 20, y: 52, width: W - 40, height: 44)
        status.font = NSFont.systemFont(ofSize: 11, weight: .semibold)
        status.lineBreakMode = .byWordWrapping
        status.maximumNumberOfLines = 3
        status.stringValue = keep.0
        status.textColor = keep.1
        card.addSubview(status)

        if let ex = existing {
            let del = GlassButton(frame: NSRect(x: 20, y: 14, width: 110, height: 30), title: "Retirer", icon: "trash")
            del.destructive = true
            del.onClick = { [weak self] _ in self?.removeBridge(ex) }
            card.addSubview(del)
        }
        if bottomSave {
            let cancel = GlassButton(frame: NSRect(x: W - 236, y: 14, width: 100, height: 30), title: "Fermer")
            cancel.onClick = { [weak self] _ in self?.close() }
            let save = GlassButton(frame: NSRect(x: W - 128, y: 14, width: 108, height: 30), title: "Enregistrer", icon: "checkmark", prominent: true)
            save.onClick = { [weak self] _ in self?.saveBridge(); self?.close() }
            card.addSubview(cancel)
            card.addSubview(save)
        } else {
            let cancel = GlassButton(frame: NSRect(x: W - 120, y: 14, width: 100, height: 30), title: "Fermer")
            cancel.onClick = { [weak self] _ in self?.close() }
            card.addSubview(cancel)
        }
        if foundPanel != nil { showFound() }
        ThemeRegistry.shared.prune()
    }

    @objc private func cloudKindChanged(_ p: NSPopUpButton) {
        guard let raw = p.selectedItem?.representedObject as? String, let k = BridgeKind(rawValue: raw) else { return }
        kind = k
        build()
    }

    /// Le code se met en forme pendant la frappe : 123-45-678.
    func controlTextDidChange(_ n: Notification) {
        if let f = n.object as? NSTextField, f === matterField {
            let out = MatterSetupCode.format(f.stringValue)
            if out != f.stringValue { f.stringValue = out }
            return
        }
        guard let f = n.object as? NSTextField, f === pinField else { return }
        let d = Array(f.stringValue.filter { $0.isNumber && $0.isASCII }.prefix(8))
        var out = ""
        for (i, ch) in d.enumerated() {
            if i == 3 || i == 5 { out += "-" }
            out.append(ch)
        }
        if out != f.stringValue { f.stringValue = out }
    }

    // ── Détection réseau ──

    private func detect() {
        scanning = true
        build()
        say("Écoute des annonces HomeKit, Matter et TaHoma sur le réseau local…", ok: nil)
        HomeNetworkScan.runWithFlux { [weak self] r in
            guard let s = self else { return }
            s.scanning = false
            switch r {
            case .failure(let e):
                s.foundPanel?.removeFromSuperview(); s.foundPanel = nil
                s.build()
                s.say("✕ Échec : \(e.message)", ok: false)
            case .success(let list):
                s.found = list.sorted { ($0.isHAP ? 0 : 1, $0.name) < ($1.isHAP ? 0 : 1, $1.name) }
                s.foundPanel = NSView()
                s.build()
                if list.isEmpty {
                    s.say("Rien d'annoncé sur ce réseau. Même Wi-Fi que vos appareils ? « Réseau local » autorisé pour BUD ?", ok: nil)
                } else {
                    s.say("", ok: nil)
                }
            }
        }
    }

    /// La liste des annonces, par-dessus le formulaire.
    private func showFound() {
        foundPanel?.removeFromSuperview()
        let W = card.bounds.width, H = card.bounds.height
        let panel = NSView(frame: NSRect(x: 12, y: 50, width: W - 24, height: H - 148))
        panel.wantsLayer = true
        panel.layer?.cornerRadius = 14
        panel.layer?.backgroundColor = (TH.dark ? NSColor(calibratedWhite: 0.14, alpha: 1) : NSColor(calibratedWhite: 0.94, alpha: 1)).cgColor
        card.addSubview(panel)
        foundPanel = panel
        let pw = panel.bounds.width, ph = panel.bounds.height

        panel.addSubview(mkLabel("Sur le réseau local — HomeKit, Matter, TaHoma", NSRect(x: 12, y: ph - 26, width: pw - 130, height: 16), 12, .bold))
        let back = GlassButton(frame: NSRect(x: pw - 112, y: ph - 32, width: 100, height: 26), title: "Formulaire", icon: "chevron.left", compact: true)
        back.onClick = { [weak self] _ in self?.foundPanel?.removeFromSuperview(); self?.foundPanel = nil }
        panel.addSubview(back)
        let why = NSTextField(wrappingLabelWithString: "« Prêt à appairer » : BUD peut s'y relier avec son code. « Déjà appairé » : il est dans Apple Maison — pilotez-le par Raccourcis, ou libérez-le.")
        why.frame = NSRect(x: 12, y: ph - 62, width: pw - 24, height: 30)
        why.font = NSFont.systemFont(ofSize: 10, weight: .medium)
        why.textColor = TH.dim(0.55)
        panel.addSubview(why)

        let scroll = NSScrollView(frame: NSRect(x: 6, y: 6, width: pw - 12, height: ph - 72))
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        let rowH: CGFloat = 46
        let doc = FlippedView(frame: NSRect(x: 0, y: 0, width: pw - 14, height: max(scroll.bounds.height, CGFloat(found.count) * rowH)))
        if found.isEmpty {
            doc.addSubview(mkLabel("Aucune annonce reçue.", NSRect(x: 0, y: 20, width: doc.bounds.width, height: 18), 12, .medium, alpha: 0.5, .center))
        }
        for (i, a) in found.enumerated() {
            let y = CGFloat(i) * rowH
            doc.addSubview(mkLabel(a.name, NSRect(x: 8, y: y + 6, width: doc.bounds.width - 170, height: 17), 12.5, .semibold))
            var line = [a.categoryLabel]
            if !a.model.isEmpty { line.append(a.model) }
            if let h = a.host { line.append(h + (a.port.map { ":\($0)" } ?? "")) }
            if a.isHAP, let p = a.paired { line.append(p ? "déjà appairé" : "prêt à appairer") }
            doc.addSubview(mkLabel(line.joined(separator: " · "), NSRect(x: 8, y: y + 24, width: doc.bounds.width - 170, height: 15), 10.5, .medium, alpha: 0.55))
            let bx = NSRect(x: doc.bounds.width - 156, y: y + 8, width: 150, height: 28)
            if a.isHAP {
                let b = GlassButton(frame: bx, title: "Utiliser", icon: "house.fill", prominent: a.paired != true, compact: true)
                b.onClick = { [weak self] _ in self?.useHAP(a) }
                doc.addSubview(b)
            } else if a.isMatter {
                let b = GlassButton(frame: bx, title: a.matterCommissionable ? "Appairer · Matter" : "Matter",
                                    icon: "circle.hexagongrid.fill", prominent: a.matterCommissionable, compact: true)
                b.onClick = { [weak self] _ in
                    guard let s = self else { return }
                    s.target = a
                    s.foundPanel = nil
                    s.mode = .matter
                    s.build()
                    s.say(a.matterCommissionable ? "Mode d'appairage ouvert : saisissez le code Matter de l'appareil."
                          : "Cet appareil Matter est déjà dans un réseau : ouvrez son mode d'appairage dans l'app Maison pour obtenir un code.",
                          ok: a.matterCommissionable ? true : nil)
                    s.window?.makeFirstResponder(s.matterField)
                }
                doc.addSubview(b)
            } else if let k = a.suggested {
                let b = GlassButton(frame: bx, title: "Utiliser · \(k.title)", icon: k.safeIcon, prominent: true, compact: true)
                b.onClick = { [weak self] _ in self?.use(a) }
                doc.addSubview(b)
            }
        }
        scroll.documentView = doc
        panel.addSubview(scroll)
    }

    /// Un accessoire HomeKit choisi : la connexion locale par code, d'abord.
    private func useHAP(_ a: HomeAnnounce) {
        target = a
        pairedHelp = false
        mode = .hap
        foundPanel = nil
        build()
        fields["name"]?.stringValue = a.name
        if a.paired == true {
            say("« \(a.name) » est déjà appairé (Apple Maison ?) : voyez les deux possibilités ci-dessous.", ok: nil)
        } else {
            say("« \(a.name) » est prêt : saisissez son code HomeKit à 8 chiffres, puis « Appairer avec BUD ».", ok: true)
            window?.makeFirstResponder(pinField)
        }
    }

    /// Un pont cloud choisi depuis la détection (TaHoma en mode développeur).
    private func use(_ a: HomeAnnounce) {
        guard let k = a.suggested else { return }
        kind = k
        mode = .cloud
        foundPanel = nil
        build()
        fields["name"]?.stringValue = a.name
        let at = a.host.map { " (\($0))" } ?? ""
        switch k {
        case .tahoma:
            if let p = a.pin { fields["pin"]?.stringValue = p }
            if let h = a.host { fields["host"]?.stringValue = h }
            say(a.pin != nil ? "PIN et adresse repris de l'annonce\(at). Collez le jeton local généré dans l'app TaHoma."
                             : "Box Somfy trouvée\(at), mais sans mode développeur : activez-le pour obtenir PIN et jeton.", ok: a.pin != nil ? true : nil)
        case .aqaraG3:
            if let h = a.host {
                fields["rtsp"]?.placeholderString = "rtsp://…@\(h):8554/… — copiez l'adresse exacte d'Aqara Home"
            }
            say("Caméra trouvée\(at). L'adresse RTSP complète, avec ses identifiants, ne s'annonce pas : copiez-la depuis Aqara Home.", ok: nil)
        case .aqara:
            say("Hub Aqara trouvé\(at). En mode cloud, Appid, Keyid et AppKey restent à saisir.", ok: nil)
        case .netatmo:
            say("Équipement Netatmo trouvé\(at). En mode cloud, Client ID et secret restent à saisir.", ok: nil)
        case .hap, .appleHome, .matter:
            break
        }
    }

    // ── L'appairage HomeKit ──

    private func pair() {
        guard !pairing else { return }
        var params = existing?.params ?? [:]
        let ep: NWEndpoint
        if let t = target {
            ep = .service(name: t.name, type: "_hap._tcp", domain: "local.", interface: nil)
            params["service"] = t.name
            params["host"] = t.host ?? ""
            params["port"] = t.port.map { String($0) } ?? ""
            params["model"] = t.model
            params["category"] = "\(t.category)"
        } else if let e = existing, let x = HAPLocalProvider.endpoint(e, host: false) {
            ep = x
        } else if !v("host").isEmpty, let pn = UInt16(v("port")), let port = NWEndpoint.Port(rawValue: pn) {
            ep = .hostPort(host: NWEndpoint.Host(v("host")), port: port)
            params["host"] = v("host")
            params["port"] = v("port")
        } else {
            return say("Choisissez l'accessoire (« Détecter sur le réseau »), ou saisissez son adresse et son port HomeKit.", ok: false)
        }
        guard let code = HAPSetupCode.normalize(pinField?.stringValue ?? "") else {
            return say("Code invalide : 8 chiffres, au format 123-45-678 (les suites comme 123-45-678 ou 111-11-111 sont refusées par HomeKit).", ok: false)
        }
        pairing = true
        pairButton?.title = "Appairage…"
        pairButton?.enabledFlag = false
        SmartHomeHub.shared.onMood?(.working, 30)
        let name = v("name").isEmpty ? (target?.name ?? existing?.name ?? "HomeKit") : v("name")
        HAPPairing.setup(endpoint: ep, code: code, queue: DispatchQueue(label: "bud.hap.pair"),
                         progress: { [weak self] m in DispatchQueue.main.async { self?.say(m, ok: nil) } }) { [weak self] r in
            DispatchQueue.main.async {
                guard let s = self else { return }
                s.pairing = false
                s.pairButton?.title = s.existing == nil ? "Appairer avec BUD" : "Ré-appairer"
                s.pairButton?.enabledFlag = true
                switch r {
                case .success(let keys):
                    params["accessoryID"] = keys.accessoryID
                    let b = BridgeConfig(id: s.bid, kind: .hap, name: name, params: params)
                    (SmartHomeHub.shared.provider(s.bid) as? HAPLocalProvider)?.reset()
                    SmartHomeHub.shared.upsert(b, secrets: ["hap": HAPLocalProvider.encode(keys)])
                    s.existing = b
                    s.pinField?.stringValue = ""
                    s.say("✓ « \(name) » est appairé à BUD (identifiant \(keys.accessoryID)). Ses accessoires arrivent dans l'onglet Homekits.", ok: true)
                    SmartHomeHub.shared.onMood?(.happy, 3)
                case .failure(let e):
                    SmartHomeHub.shared.onMood?(.sad, 3)
                    if e.tlv == 6 && !s.pairedHelp { s.pairedHelp = true; s.build() }
                    s.say("✕ " + e.message, ok: false)
                }
            }
        }
    }

    private func pairMatter() {
        guard !pairing else { return }
        guard MatterSetupCode.normalize(matterField?.stringValue ?? "") != nil else {
            return say("Code Matter invalide : 11 chiffres (ex. 3497-011-2332), ou le texte du QR code « MT:… ».", ok: false)
        }
        pairing = true
        pairButton?.title = "Appairage…"
        pairButton?.enabledFlag = false
        SmartHomeHub.shared.onMood?(.working, 60)
        let name = v("name")
        MatterService.commission(code: matterField?.stringValue ?? "", name: name,
                                 progress: { [weak self] m in self?.say(m, ok: nil) }) { [weak self] r in
            guard let s = self else { return }
            s.pairing = false
            s.pairButton?.title = "Appairer avec BUD"
            s.pairButton?.enabledFlag = true
            switch r {
            case .success(let res):
                s.matterField?.stringValue = ""
                s.existing = SmartHomeHub.shared.bridges.first { $0.id == MatterService.bridgeID }
                s.say("✓ Appairé au réseau Matter de BUD (nœud \(String(res.node, radix: 16))). "
                      + (res.attested ? "Authenticité du fabricant vérifiée." : "Authenticité du fabricant non vérifiée par BUD.")
                      + " Il apparaît dans l'onglet Homekits.", ok: true)
                SmartHomeHub.shared.onMood?(.happy, 3)
            case .failure(let e):
                s.say("✕ " + e.message, ok: false)
                SmartHomeHub.shared.onMood?(.sad, 3)
            }
        }
    }

    private func removeBridge(_ b: BridgeConfig) {
        if b.kind == .matter, let p = SmartHomeHub.shared.provider(b.id) as? MatterProvider {
            say("Retrait du réseau Matter de BUD sur chaque appareil…", ok: nil)
            p.unpairAll { [weak self] failures in
                SmartHomeHub.shared.remove(b.id)
                if failures.isEmpty { self?.close() } else {
                    self?.existing = nil
                    self?.say("Retiré de BUD. Certains appareils n'ont pas pu être prévenus : " + failures.joined(separator: " ; "), ok: false)
                }
            }
            return
        }
        guard b.kind == .hap, let p = SmartHomeHub.shared.provider(b.id) as? HAPLocalProvider else {
            SmartHomeHub.shared.remove(b.id)
            return close()
        }
        say("Retrait de l'appairage sur l'accessoire…", ok: nil)
        p.unpair { [weak self] r in
            DispatchQueue.main.async {
                SmartHomeHub.shared.remove(b.id)
                switch r {
                case .success: self?.close()
                case .failure(let e):
                    self?.say("Retiré de BUD, mais l'accessoire n'a pas pu être prévenu (\(e.message)) : "
                              + "réinitialisez-le avant de l'appairer ailleurs.", ok: false)
                    self?.existing = nil
                }
            }
        }
    }

    private func v(_ k: String) -> String { fields[k]?.stringValue.trimmingCharacters(in: .whitespacesAndNewlines) ?? "" }

    private func say(_ t: String, ok: Bool?) {
        status.stringValue = t
        status.textColor = ok == nil ? TH.dim(0.7) : (ok! ? NSColor.systemGreen : dangerColor)
    }

    /// Le pont cloud tel que saisi : les paramètres en clair, les secrets à part.
    @discardableResult
    private func saveBridge() -> BridgeConfig {
        var params: [String: String] = [:]
        var secrets: [String: String] = [:]
        switch kind {
        case .tahoma:  params = ["pin": v("pin"), "host": v("host")]; secrets = ["token": v("token")]
        case .aqara:   params = ["region": regionPop?.selectedItem?.representedObject as? String ?? "cn",
                                 "appId": v("appId"), "keyId": v("keyId"), "account": v("account")]
                       secrets = ["appKey": v("appKey")]
        case .aqaraG3: params = ["room": v("room")]; secrets = ["rtsp": v("rtsp")]
        case .netatmo: params = ["clientId": v("clientId"), "redirect": v("redirect")]; secrets = ["clientSecret": v("clientSecret")]
        case .hap, .appleHome, .matter: break
        }
        let b = BridgeConfig(id: bid, kind: kind, name: v("name").isEmpty ? kind.title : v("name"), params: params)
        SmartHomeHub.shared.upsert(b, secrets: secrets)
        existing = b
        return b
    }

    private func scanTaHoma() {
        say("Recherche des box en mode développeur…", ok: nil)
        TaHomaLocalProvider.discover { [weak self] pins in
            guard let s = self else { return }
            if let first = pins.first {
                s.fields["pin"]?.stringValue = first
                s.say("Trouvée : \(pins.joined(separator: ", ")).", ok: true)
            } else {
                s.say("Aucune box trouvée : mode développeur actif ? Même réseau Wi-Fi ? Autorisation « Réseau local » accordée à BUD ?", ok: false)
            }
        }
    }

    private func aqaraCode() {
        let b = saveBridge()
        guard let p = SmartHomeHub.shared.provider(b.id) as? AqaraProvider else { return }
        say("Envoi du code…", ok: nil)
        p.requestCode(account: v("account")) { [weak self] r in
            DispatchQueue.main.async {
                switch r {
                case .success: self?.say("Code envoyé : regardez vos e-mails ou SMS.", ok: true)
                case .failure(let e): self?.say(e.message, ok: false)
                }
            }
        }
    }

    private func aqaraConfirm() {
        let b = saveBridge()
        guard let p = SmartHomeHub.shared.provider(b.id) as? AqaraProvider else { return }
        say("Validation…", ok: nil)
        p.confirm(account: v("account"), code: v("code")) { [weak self] r in
            DispatchQueue.main.async {
                switch r {
                case .success: self?.say("Connecté. Lecture des appareils…", ok: true); SmartHomeHub.shared.refresh()
                case .failure(let e): self?.say(e.message, ok: false)
                }
            }
        }
    }

    private func testG3() {
        saveBridge()
        let url = KeychainHelper.secrets(bid)["rtsp"] ?? ""
        say("Test de la caméra…", ok: nil)
        AqaraG3Provider.probe(url) { [weak self] ok in
            DispatchQueue.main.async {
                var t = ok ? "La caméra répond sur le réseau." : "La caméra ne répond pas : adresse, port ou RTSP désactivé ?"
                if ok && AqaraG3Provider.ffmpeg == nil { t += " Pour l'image, installez ffmpeg." }
                self?.say(t, ok: ok)
            }
        }
    }

    private func netatmoConnect() {
        let b = saveBridge()
        guard let p = SmartHomeHub.shared.provider(b.id) as? NetatmoHeatingProvider else { return }
        say("Ouverture de la page Netatmo…", ok: nil)
        p.connect { [weak self] r in
            DispatchQueue.main.async {
                switch r {
                case .success: self?.say("Connecté à Netatmo. Lecture des pièces…", ok: true); SmartHomeHub.shared.refresh()
                case .failure(let e): self?.say(e.message, ok: false)
                }
            }
        }
    }

    private func close() {
        removeFromSuperview()
        onClose?()
    }
}

// ─────────────────────────────────────────────────────────
//  Le panneau
// ─────────────────────────────────────────────────────────

final class HomeHubView: NSView {
    private let bridgesRow = NSView()
    private let roomsRow = NSView()
    private let scenesRow = NSView()
    private let scroll = NSScrollView()
    private let grid = FlippedView()
    private var room = "Toutes"
    private var timer: Timer?
    private var sheet: AddBridgeSheetView?
    /// 0 Natif (la grille), 1 Homekits (les cartes HomeKit locales),
    /// 2 Plan (vu de dessus), 3 3D.
    private var mode: Int = {
        let d = UserDefaults.standard
        if d.object(forKey: "bud.home.view") != nil { return d.integer(forKey: "bud.home.view") }
        // L'ancien réglage : 1 était le plan, 2 la 3D.
        return [0: 0, 1: 2, 2: 3][d.integer(forKey: "bud.home.mode")] ?? 0
    }() {
        didSet { UserDefaults.standard.set(mode, forKey: "bud.home.view") }
    }
    private var homekits: HomekitsTabView?
    private var volume: HouseVolumeView?
    private var planButton: GlassButton!

    override init(frame: NSRect) {
        super.init(frame: frame)
        let W = frame.width, H = frame.height
        addSubview(mkLabel("Maison", NSRect(x: 0, y: H - 34, width: 200, height: 28), 22, .bold))
        let add = GlassButton(frame: NSRect(x: W - 172, y: H - 36, width: 136, height: 28),
                              title: "Ajouter un pont", icon: "plus", prominent: true, compact: true)
        add.onClick = { [weak self] _ in self?.openSheet(nil) }
        addSubview(add)
        let re = GlassButton(frame: NSRect(x: W - 30, y: H - 36, width: 30, height: 28), title: "", icon: "arrow.clockwise", compact: true)
        re.toolTip = "Relire tous les ponts"
        re.onClick = { _ in SmartHomeHub.shared.refresh() }
        addSubview(re)

        let modes = SegmentedBar(frame: NSRect(x: 100, y: H - 36, width: 326, height: 28),
                                 items: [.init(title: "Natif", icon: "square.grid.2x2"),
                                         .init(title: "Homekits", icon: "house.fill"),
                                         .init(title: "Plan", icon: "map"),
                                         .init(title: "3D", icon: "cube.transparent")],
                                 selected: min(3, max(0, mode)))
        modes.onSelect = { [weak self] i in self?.mode = i; self?.applyMode() }
        addSubview(modes)
        planButton = GlassButton(frame: NSRect(x: W - 206, y: H - 36, width: 30, height: 28),
                                 title: "", icon: "square.and.arrow.down", compact: true)
        planButton.onClick = { [weak self] b in self?.planMenu(b) }
        addSubview(planButton)

        bridgesRow.frame = NSRect(x: 0, y: H - 74, width: W, height: 28)
        roomsRow.frame = NSRect(x: 0, y: H - 110, width: W, height: 28)
        scenesRow.frame = NSRect(x: 0, y: H - 146, width: W, height: 28)
        [bridgesRow, roomsRow, scenesRow].forEach { addSubview($0) }
        scroll.frame = NSRect(x: 0, y: 0, width: W, height: H - 156)
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.documentView = grid
        addSubview(scroll)

        SmartHomeHub.shared.onChange = { [weak self] in self?.rebuild() }
        applyMode()
    }
    required init?(coder: NSCoder) { fatalError() }

    /// Natif garde la grille et ses filtres de pièces ; Homekits et 3D
    /// montrent la maison, et la pièce se choisit en la touchant.
    private func applyMode() {
        let kits = mode == 1
        let house = mode >= 2
        scroll.isHidden = house || kits
        roomsRow.isHidden = house || kits
        scenesRow.isHidden = kits
        planButton.isHidden = !house
        if kits {
            let k: HomekitsTabView
            if let old = homekits { k = old } else {
                k = HomekitsTabView(frame: NSRect(x: 0, y: 0, width: bounds.width, height: bounds.height - 84))
                k.autoresizingMask = [.width, .height]
                k.onPair = { [weak self] in self?.openSheet(nil, mode: .hap) }
                addSubview(k, positioned: .below, relativeTo: sheet)
                homekits = k
            }
            k.isHidden = false
            k.start()
        } else {
            homekits?.isHidden = true
        }
        if house {
            let v: HouseVolumeView
            if let old = volume { v = old } else {
                v = HouseVolumeView(frame: NSRect(x: 0, y: 0, width: bounds.width, height: bounds.height - 120))
                v.autoresizingMask = [.width, .height]
                addSubview(v, positioned: .below, relativeTo: sheet)
                volume = v
            }
            // Sans la rangée des pièces, les scènes remontent d'un cran.
            scenesRow.frame.origin.y = bounds.height - 110
            v.style = mode == 2 ? .plan2D : .scene3D
            v.isHidden = false
        } else {
            scenesRow.frame.origin.y = bounds.height - 146
            volume?.isHidden = true
        }
        planButton.toolTip = (volume?.hasImportedPlan ?? false) ? "Plan Ma maison importé — remplacer ou oublier"
            : "Importer votre plan Ma maison (export JSON)"
        rebuild()
    }

    private func planMenu(_ b: GlassButton) {
        let m = NSMenu()
        let imp = NSMenuItem(title: "Importer un plan Ma maison…", action: #selector(importPlan), keyEquivalent: "")
        imp.target = self
        m.addItem(imp)
        if volume?.hasImportedPlan == true {
            let f = NSMenuItem(title: "Revenir au plan automatique", action: #selector(forgetPlan), keyEquivalent: "")
            f.target = self
            m.addItem(f)
        }
        m.popUp(positioning: nil, at: NSPoint(x: 0, y: -4), in: b)
    }
    @objc private func importPlan() { volume?.importPlan(); applyMode() }
    @objc private func forgetPlan() { volume?.forgetPlan(); applyMode() }

    /// Relit en arrivant, puis toutes les deux minutes tant que le panneau
    /// est ouvert : les services en ligne comptent leurs requêtes.
    func reload() {
        SmartHomeHub.shared.refresh()
        if timer == nil {
            let t = Timer(timeInterval: 120, repeats: true) { [weak self] _ in
                guard let s = self, !s.isHiddenOrHasHiddenAncestor, s.window?.isVisible == true else { return }
                SmartHomeHub.shared.refresh()
            }
            t.tolerance = 15
            RunLoop.main.add(t, forMode: .common)
            timer = t
        }
    }

    private func openSheet(_ b: BridgeConfig?, mode: AddBridgeSheetView.Mode? = nil) {
        guard sheet == nil else { return }
        let s = AddBridgeSheetView(frame: bounds, editing: b, mode: mode)
        s.onClose = { [weak self] in self?.sheet = nil }
        addSubview(s)
        sheet = s
    }

    private func chip(_ title: String, icon: String?, x: inout CGFloat, in row: NSView, selected: Bool = false,
                      tint: NSColor? = nil, action: @escaping () -> Void) -> GlassButton {
        let b = GlassButton(frame: NSRect(x: x, y: 0, width: 100, height: 28), title: title, icon: icon, compact: true)
        b.frame.size.width = b.idealWidth()
        b.selected = selected
        if let t = tint { b.accentTint = t }
        b.onClick = { _ in action() }
        row.addSubview(b)
        x += b.frame.width + 6
        return b
    }

    private func rebuild() {
        let hub = SmartHomeHub.shared
        [bridgesRow, roomsRow, scenesRow].forEach { r in r.subviews.forEach { $0.removeFromSuperview() } }
        grid.subviews.forEach { $0.removeFromSuperview() }

        // Les ponts, avec leur état réel.
        var x: CGFloat = 0
        if hub.bridges.isEmpty {
            bridgesRow.addSubview(mkLabel("Aucun pont : ajoutez votre TaHoma, votre hub Aqara, votre caméra G3 ou Netatmo.",
                                          NSRect(x: 0, y: 6, width: bridgesRow.bounds.width, height: 16), 11.5, .medium, alpha: 0.55))
        }
        for b in hub.bridges {
            let err = hub.errors[b.id]
            let ok = err == nil && hub.lastRefresh != nil
            let c = chip(b.name, icon: b.kind.safeIcon, x: &x, in: bridgesRow,
                         tint: err != nil ? dangerColor : (ok ? NSColor.systemGreen : nil)) { [weak self] in self?.openSheet(b) }
            c.selected = err != nil || ok
            c.toolTip = err.map { "\(b.kind.title) : \($0)" } ?? (ok ? "\(b.kind.title) : répond" : "\(b.kind.title) : relevé en cours…")
        }
        if hub.refreshing {
            bridgesRow.addSubview(mkLabel("Relevé…", NSRect(x: x + 4, y: 6, width: 80, height: 16), 11, .medium, alpha: 0.5))
        }

        // Les pièces.
        x = 0
        let rooms = hub.rooms
        if !rooms.contains(room) && room != "Toutes" { room = "Toutes" }
        if !rooms.isEmpty {
            for r in ["Toutes"] + rooms {
                _ = chip(r, icon: nil, x: &x, in: roomsRow, selected: r == room) { [weak self] in
                    self?.room = r
                    self?.rebuild()
                }
            }
        }

        // Les scènes multi-ponts.
        x = 0
        for sc in hub.scenes {
            let b = chip(sc.title, icon: sc.icon, x: &x, in: scenesRow) {
                hub.play(sc) { _, _ in }
            }
            b.toolTip = sc.steps.map { id, c in "\(hub.devices.first { $0.id == id }?.name ?? id) : \(c.label)" }.joined(separator: "\n")
        }

        if mode == 1 {
            homekits?.reload()
            return
        }
        if mode >= 2 {
            volume?.refresh()
            return
        }

        // La grille.
        let list = hub.devices.filter { (room == "Toutes" || $0.room == room) && !["bridge", "scene"].contains($0.native["card"] ?? "") }
            .sorted { ($0.kind.rawValue, $0.room, $0.name) < ($1.kind.rawValue, $1.room, $1.name) }
        let W = scroll.contentSize.width
        // Des tuiles d'au moins 230 points : noms et messages restent lisibles.
        let cols = max(1, Int((W + 10) / 240))
        let tw = (W - CGFloat(cols - 1) * 10) / CGFloat(cols)
        let th: CGFloat = 150
        if list.isEmpty {
            let msg = hub.bridges.isEmpty ? "Ajoutez un pont pour voir vos volets, votre chauffage et vos capteurs ici."
                : (hub.errors.isEmpty ? (hub.refreshing ? "Lecture des appareils…" : "Aucun appareil dans cette pièce.")
                   : "Les ponts n'ont rien rendu : touchez une pastille rouge pour voir la raison.")
            grid.frame = NSRect(x: 0, y: 0, width: W, height: scroll.contentSize.height)
            grid.addSubview(mkLabel(msg, NSRect(x: 0, y: 40, width: W, height: 18), 12.5, .medium, alpha: 0.5, .center))
            return
        }
        for (i, d) in list.enumerated() {
            let f = NSRect(x: CGFloat(i % cols) * (tw + 10), y: CGFloat(i / cols) * (th + 10), width: tw, height: th)
            let tile: HomeTileBase
            switch d.kind {
            case .shutter:    tile = ShutterTile(frame: f, device: d)
            case .thermostat: tile = ThermostatTile(frame: f, device: d)
            case .camera:     tile = CameraTile(frame: f, device: d)
            default:          tile = SensorTile(frame: f, device: d)
            }
            grid.addSubview(tile)
        }
        let rows = (list.count + cols - 1) / cols
        grid.frame = NSRect(x: 0, y: 0, width: W, height: max(scroll.contentSize.height, CGFloat(rows) * (th + 10)))
        ThemeRegistry.shared.prune()
    }
}
