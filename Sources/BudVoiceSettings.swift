import Cocoa
import AVFoundation

// ═══════════════════════════════════════════════════════════
//  Réglages → Voix de BUD
//
//  Un popover vitré, ouvert depuis l'onglet Réglages ou depuis
//  la pastille haut-parleur du chat :
//
//    • quand BUD parle (texte seul, quand je lui parle, toujours)
//    • quelle voix : « Automatique » (la meilleure installée),
//      ou une voix précise, premium et améliorées d'abord
//    • débit (0,42 – 0,58 ; 0,49 par défaut) et hauteur
//    • Tester la voix, Valeurs par défaut
//    • si seules des voix compactes sont installées, le
//      chemin pour en télécharger une meilleure — macOS ne
//      permet pas à une application de le faire à votre place.
//
//  Chaque changement s'applique et s'enregistre aussitôt ; il
//  n'y a pas de bouton « OK ».
// ═══════════════════════════════════════════════════════════

final class VoiceSettingsController: NSViewController {

    private static var popover: NSPopover?

    /// Ouvre le popover sous `anchor`.
    static func show(from anchor: NSView) {
        popover?.close()
        let vc = VoiceSettingsController()
        let p = NSPopover()
        p.contentViewController = vc
        p.behavior = .transient
        p.appearance = NSAppearance(named: TH.dark ? .darkAqua : .aqua)
        p.animates = true
        p.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .maxY)
        popover = p
    }

    private let W: CGFloat = 380
    private var modeBar: SegmentedBar!
    private var voicePop: NSPopUpButton!
    private var rateSlider: NSSlider!
    private var pitchSlider: NSSlider!
    private var rateValue: NSTextField!
    private var pitchValue: NSTextField!
    private var testBtn: GlassButton!
    private var observer: Any?

    private var sp: VoiceSynthesizerManager { .shared }

    override func loadView() {
        // La liste est relue à chaque ouverture : une voix téléchargée
        // depuis Réglages Système apparaît sans relancer BUD.
        sp.reloadVoices()
        let basic = sp.voiceIsBasic
        let H: CGFloat = basic ? 404 : 344
        let v = FlippedView(frame: NSRect(x: 0, y: 0, width: W, height: H))
        var y: CGFloat = 16

        v.addSubview(mkLabel("Voix de BUD", NSRect(x: 18, y: y, width: W - 36, height: 22), 15, .semibold))
        y += 24
        v.addSubview(mkLabel("La réponse s'écrit toujours dans le chat ; la voix la double.",
                             NSRect(x: 18, y: y, width: W - 36, height: 16), 11.5, alpha: 0.55))
        y += 28

        // ── Quand ──
        modeBar = SegmentedBar(frame: NSRect(x: 18, y: y, width: W - 36, height: 32),
                               items: [.init(title: "Texte seul", icon: "speaker.slash.fill"),
                                       .init(title: "Quand je parle", icon: "mic.fill"),
                                       .init(title: "Toujours", icon: "speaker.wave.2.fill")],
                               selected: sp.mode.rawValue)
        modeBar.onSelect = { [weak self] i in self?.sp.mode = VoiceReplyMode(rawValue: i) ?? .auto }
        v.addSubview(modeBar)
        y += 46

        // ── Quelle voix ──
        v.addSubview(mkLabel("Voix", NSRect(x: 18, y: y + 4, width: 70, height: 18), 12.5, .medium))
        voicePop = NSPopUpButton(frame: NSRect(x: 92, y: y, width: W - 110, height: 26), pullsDown: false)
        voicePop.target = self
        voicePop.action = #selector(voiceChosen)
        v.addSubview(voicePop)
        fillVoices()
        y += 40

        // ── Débit ──
        v.addSubview(mkLabel("Débit", NSRect(x: 18, y: y + 2, width: 70, height: 18), 12.5, .medium))
        rateSlider = NSSlider(value: Double(sp.rate),
                              minValue: Double(VoiceSynthesizerManager.rateRange.lowerBound),
                              maxValue: Double(VoiceSynthesizerManager.rateRange.upperBound),
                              target: self, action: #selector(rateMoved))
        rateSlider.frame = NSRect(x: 92, y: y, width: W - 170, height: 22)
        rateSlider.isContinuous = true
        v.addSubview(rateSlider)
        rateValue = mkLabel("", NSRect(x: W - 72, y: y + 2, width: 56, height: 18), 12, .medium, .right, mono: true)
        v.addSubview(rateValue)
        y += 34

        // ── Hauteur ──
        v.addSubview(mkLabel("Hauteur", NSRect(x: 18, y: y + 2, width: 70, height: 18), 12.5, .medium))
        pitchSlider = NSSlider(value: Double(sp.pitch),
                               minValue: Double(VoiceSynthesizerManager.pitchRange.lowerBound),
                               maxValue: Double(VoiceSynthesizerManager.pitchRange.upperBound),
                               target: self, action: #selector(pitchMoved))
        pitchSlider.frame = NSRect(x: 92, y: y, width: W - 170, height: 22)
        pitchSlider.isContinuous = true
        v.addSubview(pitchSlider)
        pitchValue = mkLabel("", NSRect(x: W - 72, y: y + 2, width: 56, height: 18), 12, .medium, .right, mono: true)
        v.addSubview(pitchValue)
        y += 44

        // ── Tester, défaut ──
        testBtn = GlassButton(frame: NSRect(x: 18, y: y, width: (W - 46) * 0.58, height: 36),
                              title: "Tester la voix", icon: "play.fill", prominent: true)
        testBtn.onClick = { [weak self] _ in self?.test() }
        v.addSubview(testBtn)
        let reset = GlassButton(frame: NSRect(x: testBtn.frame.maxX + 10, y: y, width: W - 36 - testBtn.frame.width - 10, height: 36),
                                title: "Par défaut", icon: "arrow.counterclockwise")
        reset.onClick = { [weak self] _ in self?.resetDefaults() }
        v.addSubview(reset)
        y += 50

        // ── Une meilleure voix ──
        if basic {
            let hint = mkLabel("Seules des voix compactes sont installées. Pour une voix bien plus naturelle : "
                               + "Accessibilité → Contenu énoncé → Voix du système → Gérer les voix… → Français, "
                               + "et téléchargez une voix « Premium » ou « Améliorée ».",
                               NSRect(x: 18, y: y, width: W - 36, height: 46), 11, alpha: 0.6)
            hint.cell?.usesSingleLineMode = false
            hint.lineBreakMode = .byWordWrapping
            hint.maximumNumberOfLines = 3
            v.addSubview(hint)
            y += 50
            let open = GlassButton(frame: NSRect(x: 18, y: y, width: W - 36, height: 32),
                                   title: "Ouvrir les réglages d'accessibilité", icon: "arrow.down.circle", compact: true)
            open.onClick = { _ in
                if let u = URL(string: "x-apple.systempreferences:com.apple.preference.universalaccess") {
                    NSWorkspace.shared.open(u)
                }
            }
            v.addSubview(open)
            y += 40
        } else {
            v.addSubview(mkLabel("Voix en service : \(sp.voiceLabel)",
                                 NSRect(x: 18, y: y, width: W - 36, height: 16), 11, alpha: 0.5))
        }

        view = v
        preferredContentSize = v.frame.size
        refreshValues()

        observer = NotificationCenter.default.addObserver(forName: .budVoiceSettingsChanged, object: nil,
                                                          queue: .main) { [weak self] _ in self?.refreshValues() }
    }

    deinit {
        testTimer?.invalidate()
        if let o = observer { NotificationCenter.default.removeObserver(o) }
    }

    override func viewWillDisappear() {
        super.viewWillDisappear()
        // Un aperçu qui continue après la fermeture serait une voix sans visage.
        if sp.isSpeaking { sp.stop() }
    }

    // ─────────────────────────────────────────────────────────

    private func fillVoices() {
        voicePop.removeAllItems()
        let menu = voicePop.menu ?? NSMenu()
        let auto = NSMenuItem(title: "Automatique — la meilleure installée", action: nil, keyEquivalent: "")
        auto.representedObject = ""
        menu.addItem(auto)
        let list = sp.voices
        if list.isEmpty {
            let none = NSMenuItem(title: "Aucune voix française installée", action: nil, keyEquivalent: "")
            none.isEnabled = false
            menu.addItem(none)
        } else {
            menu.addItem(.separator())
            var lastQuality = -1
            for o in list {
                if o.quality != lastQuality && lastQuality != -1 { menu.addItem(.separator()) }
                lastQuality = o.quality
                let i = NSMenuItem(title: o.label, action: nil, keyEquivalent: "")
                i.representedObject = o.id
                menu.addItem(i)
            }
        }
        voicePop.menu = menu
        let current = sp.voiceID
        if let idx = menu.items.firstIndex(where: { ($0.representedObject as? String) == current }) {
            voicePop.selectItem(at: idx)
        } else {
            voicePop.selectItem(at: 0)
        }
    }

    private func refreshValues() {
        modeBar?.selected = sp.mode.rawValue
        rateSlider?.doubleValue = Double(sp.rate)
        pitchSlider?.doubleValue = Double(sp.pitch)
        rateValue?.stringValue = String(format: "%.2f", sp.rate).replacingOccurrences(of: ".", with: ",")
        pitchValue?.stringValue = String(format: "%.2f", sp.pitch).replacingOccurrences(of: ".", with: ",")
        testBtn?.title = sp.isSpeaking ? "Arrêter" : "Tester la voix"
        testBtn?.iconName = sp.isSpeaking ? "stop.fill" : "play.fill"
    }

    @objc private func voiceChosen() {
        sp.voiceID = (voicePop.selectedItem?.representedObject as? String) ?? ""
        sp.preview()
        watchTest()
    }

    @objc private func rateMoved() {
        sp.rate = Float(rateSlider.doubleValue)
        // L'aperçu se lance au relâchement du curseur, pas à chaque cran.
        if NSApp.currentEvent?.type == .leftMouseUp { sp.preview(); watchTest() }
    }

    @objc private func pitchMoved() {
        sp.pitch = Float(pitchSlider.doubleValue)
        if NSApp.currentEvent?.type == .leftMouseUp { sp.preview(); watchTest() }
    }

    private func test() {
        if sp.isSpeaking { sp.stop() } else { sp.preview(); watchTest() }
        refreshValues()
    }

    private func resetDefaults() {
        sp.voiceID = ""
        sp.rate = VoiceSynthesizerManager.defaultRate
        sp.pitch = VoiceSynthesizerManager.defaultPitch
        fillVoices()
        refreshValues()
    }

    /// Le bouton passe à « Arrêter » pendant l'aperçu, puis revient. On
    /// laisse au synthétiseur une seconde pour démarrer avant de conclure
    /// que la lecture est finie.
    private func watchTest() {
        testTimer?.invalidate()
        let started = Date()
        refreshValues()
        testTimer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] t in
            guard let s = self else { t.invalidate(); return }
            s.refreshValues()
            if !s.sp.isSpeaking && Date().timeIntervalSince(started) > 1.2 { t.invalidate() }
        }
    }
    private var testTimer: Timer?
}
