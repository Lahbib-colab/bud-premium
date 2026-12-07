import Cocoa

// ═══════════════════════════════════════════════════════════
//  Identifier un morceau — la fiche
//
//  Posée par-dessus le panneau Musique. Elle suit les étapes du
//  service : clé à saisir, prêt, écoute (niveau du micro, durée),
//  recherche, puis la carte du morceau (pochette, titre, artiste,
//  album, genres) avec Apple Music, la page du morceau et la
//  copie — ou ce qui n'a pas marché, et comment y remédier.
//
//  Fermer la fiche, changer d'onglet ou replier BUD coupe le
//  micro sur-le-champ.
// ═══════════════════════════════════════════════════════════

final class RecognizeOverlay: NSView {
    var onClose: (() -> Void)?

    private let card: NSView
    private let body = NSView()
    private var token: UUID?
    private var shownKind = ""
    // Les éléments vivants de l'écoute, mis à jour sans tout reconstruire.
    private var meter: LevelMeter?
    private var bar: ProgressBar?
    private var listenLabel: NSTextField?
    private var keyField: NSSecureTextField?
    private var art: NSImageView?

    private let service = MusicRecognitionService.shared

    override init(frame: NSRect) {
        let w: CGFloat = min(480, frame.width - 40), h: CGFloat = min(360, frame.height - 40)
        card = NSView(frame: NSRect(x: (frame.width - w) / 2, y: (frame.height - h) / 2, width: w, height: h))
        super.init(frame: frame)
        wantsLayer = true
        autoresizingMask = [.width, .height]
        card.wantsLayer = true
        card.layer?.cornerRadius = 22
        card.layer?.backgroundColor = NSColor(calibratedRed: 0.06, green: 0.065, blue: 0.08, alpha: 0.97).cgColor
        card.layer?.borderWidth = 1
        card.layer?.borderColor = NSColor(white: 1, alpha: 0.08).cgColor
        card.autoresizingMask = [.minXMargin, .maxXMargin, .minYMargin, .maxYMargin]
        addSubview(card)

        let title = mkLabel("Identifier un morceau", NSRect(x: 22, y: h - 44, width: w - 80, height: 24), 17, .bold)
        title.textColor = .white
        card.addSubview(title)
        let sub = mkLabel("Avec votre micro et le service AudD", NSRect(x: 22, y: h - 62, width: w - 80, height: 16),
                          11.5, .medium)
        sub.textColor = NSColor(white: 1, alpha: 0.5)
        card.addSubview(sub)
        let close = GlassButton(frame: NSRect(x: w - 50, y: h - 50, width: 32, height: 32), title: "", icon: "xmark")
        close.forceDark = true
        close.toolTip = "Fermer (coupe le micro)"
        close.onClick = { [weak self] _ in self?.close() }
        card.addSubview(close)

        body.frame = NSRect(x: 0, y: 0, width: w, height: h - 74)
        card.addSubview(body)

        token = service.observe { [weak self] p in self?.render(p) }
        render(service.phase)
    }
    required init?(coder: NSCoder) { fatalError() }

    deinit { if let t = token { MusicRecognitionService.shared.remove(t) } }

    // Le fond assombrit le panneau ; un clic dehors ferme.
    override func draw(_ dirty: NSRect) {
        NSColor(white: 0, alpha: 0.55).setFill()
        bounds.fill()
    }

    override func mouseDown(with e: NSEvent) {
        let p = convert(e.locationInWindow, from: nil)
        if !card.frame.contains(p) { close() }
    }

    func close() {
        service.cancel()
        onClose?()
        removeFromSuperview()
    }

    // Le panneau disparaît (autre onglet, BUD replié) : micro coupé.
    override func viewDidHide() {
        super.viewDidHide()
        service.cancel()
    }

    override func viewWillMove(toWindow w: NSWindow?) {
        super.viewWillMove(toWindow: w)
        if w == nil { service.cancel() }
    }

    // ═════════ Rendu par étape ═════════

    private func kind(_ p: MusicRecognitionService.Phase) -> String {
        switch p {
        case .idle: return "idle"
        case .needsKey: return "key"
        case .preparing: return "preparing"
        case .listening: return "listening"
        case .identifying: return "identifying"
        case .matched: return "matched"
        case .noMatch: return "nomatch"
        case .failed: return "failed"
        }
    }

    private func render(_ p: MusicRecognitionService.Phase) {
        let k = kind(p)
        // Pendant l'écoute, seuls le niveau et la durée bougent.
        if k == shownKind, case let .listening(el, total, level, searching) = p {
            updateListening(el, total, level, searching)
            return
        }
        shownKind = k
        body.subviews.forEach { $0.removeFromSuperview() }
        meter = nil; bar = nil; listenLabel = nil; keyField = nil; art = nil
        switch p {
        case .needsKey: buildKey()
        case .idle: buildReady()
        case .preparing: buildMessage("Autorisation du micro…", detail: "Répondez à la demande de macOS pour que BUD puisse écouter.", icon: "mic")
        case let .listening(el, total, level, searching):
            buildListening()
            updateListening(el, total, level, searching)
        case .identifying: buildIdentifying()
        case .matched(let t): buildMatch(t)
        case .noMatch:
            buildMessage("Aucun morceau reconnu",
                         detail: "La musique était peut-être trop faible, trop courte, ou absente du catalogue. Rapprochez le micro de la source et réessayez.",
                         icon: "questionmark.circle", retry: true)
        case let .failed(msg, fix):
            buildMessage("Impossible d'identifier", detail: msg, icon: "exclamationmark.triangle", retry: true, fix: fix)
        }
    }

    private var W: CGFloat { body.bounds.width }
    private var H: CGFloat { body.bounds.height }

    private func text(_ s: String, _ r: NSRect, _ size: CGFloat, _ w: NSFont.Weight = .regular, alpha: CGFloat = 1,
                      _ align: NSTextAlignment = .left, lines: Int = 1) -> NSTextField {
        let t: NSTextField
        if lines > 1 {
            t = NSTextField(wrappingLabelWithString: s)
            t.frame = r
            t.maximumNumberOfLines = lines
            t.font = NSFont.systemFont(ofSize: size, weight: w)
            t.alignment = align
        } else {
            t = mkLabel(s, r, size, w, alpha: 1, align)
            t.lineBreakMode = .byTruncatingTail
        }
        t.textColor = NSColor(white: 1, alpha: alpha)
        body.addSubview(t)
        return t
    }

    private func button(_ title: String, _ icon: String, prominent: Bool = false, _ f: @escaping () -> Void) -> GlassButton {
        let b = GlassButton(frame: NSRect(x: 0, y: 0, width: 100, height: 34), title: title, icon: icon, prominent: prominent)
        b.forceDark = true
        b.frame.size.width = b.idealWidth()
        b.onClick = { _ in f() }
        return b
    }

    /// Une rangée de boutons centrée.
    private func row(_ buttons: [GlassButton], y: CGFloat) {
        let total = buttons.reduce(CGFloat(0)) { $0 + $1.frame.width } + 10 * CGFloat(max(0, buttons.count - 1))
        var x = max(16, (W - total) / 2)
        for b in buttons {
            b.frame.origin = NSPoint(x: x, y: y)
            body.addSubview(b)
            x += b.frame.width + 10
        }
    }

    // ── La clé ──

    private func buildKey() {
        text("BUD a besoin d'une clé AudD pour identifier un morceau. Créez-la sur le tableau de bord AudD, puis collez-la ici : elle est rangée dans le Trousseau de ce Mac, jamais dans un fichier ni dans la discussion.",
             NSRect(x: 24, y: H - 92, width: W - 48, height: 80), 12.5, .regular, alpha: 0.78, .left, lines: 4)
        let f = NSSecureTextField(frame: NSRect(x: 24, y: H - 140, width: W - 48, height: 28))
        f.placeholderString = "Clé API AudD"
        f.font = NSFont.monospacedSystemFont(ofSize: 12.5, weight: .regular)
        f.bezelStyle = .roundedBezel
        f.focusRingType = .default
        f.target = self
        f.action = #selector(saveKey)
        body.addSubview(f)
        keyField = f
        DispatchQueue.main.async { [weak self] in self?.window?.makeFirstResponder(f) }
        row([button("Obtenir une clé", "arrow.up.forward.square") {
                if let u = URL(string: "https://dashboard.audd.io/") { NSWorkspace.shared.open(u) }
             },
             button("Enregistrer", "lock.fill", prominent: true) { [weak self] in self?.saveKey() }],
            y: H - 196)
        text("AudD facture à la requête selon votre forfait ; BUD en fait au plus deux par écoute, et seulement quand vous le demandez.",
             NSRect(x: 24, y: 14, width: W - 48, height: 34), 11, .regular, alpha: 0.42, .center, lines: 2)
    }

    @objc private func saveKey() {
        guard let f = keyField else { return }
        let v = f.stringValue
        f.stringValue = ""
        if v.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return }
        if !service.saveKey(v) {
            text("Le Trousseau a refusé d'enregistrer la clé.", NSRect(x: 24, y: H - 228, width: W - 48, height: 18),
                 11.5, .medium, alpha: 0.8, .center).textColor = dangerColor
        }
    }

    // ── Prêt ──

    private func buildReady() {
        let mic = service.inputName
        let b = GlassButton(frame: NSRect(x: (W - 180) / 2, y: H - 120, width: 180, height: 64),
                            title: "Écouter", icon: "waveform.and.magnifyingglass", prominent: true)
        b.forceDark = true
        b.onClick = { [weak self] _ in self?.service.start() }
        body.addSubview(b)
        let micLine = mic.map { "Micro : \($0)." } ?? "Aucun micro détecté : branchez-en un pour écouter."
        text(micLine, NSRect(x: 24, y: H - 150, width: W - 48, height: 18), 12, .semibold, alpha: 0.85, .center)
        text("BUD écoute au plus \(Int(MusicRecognitionService.maxDuration)) secondes. L'extrait est envoyé à AudD pour l'identification, puis oublié : rien n'est enregistré sur ce Mac.",
             NSRect(x: 34, y: H - 200, width: W - 68, height: 44), 11.5, .regular, alpha: 0.55, .center, lines: 3)
        row([button("Changer la clé", "key") { [weak self] in self?.service.askForKey() },
             button("Supprimer la clé", "trash") { [weak self] in self?.service.forgetKey() }], y: 14)
    }

    // ── Écoute ──

    private func buildListening() {
        let m = LevelMeter(frame: NSRect(x: (W - 220) / 2, y: H - 110, width: 220, height: 64))
        body.addSubview(m)
        meter = m
        let b = ProgressBar(frame: NSRect(x: 40, y: H - 140, width: W - 80, height: 8))
        b.tint = NSColor(srgbRed: 0.36, green: 0.76, blue: 1, alpha: 1)
        body.addSubview(b)
        bar = b
        listenLabel = text("J'écoute…", NSRect(x: 24, y: H - 172, width: W - 48, height: 20), 13, .semibold, alpha: 0.9, .center)
        text("Approchez le micro de la musique.", NSRect(x: 24, y: H - 194, width: W - 48, height: 16), 11.5,
             .regular, alpha: 0.5, .center)
        row([button("Annuler", "xmark") { [weak self] in self?.service.cancel() }], y: 14)
    }

    private func updateListening(_ el: Double, _ total: Double, _ level: Float, _ searching: Bool) {
        bar?.value = CGFloat(min(1, el / max(1, total)))
        meter?.push(CGFloat(min(1, level * 6)))
        let s = Int(el.rounded(.down))
        listenLabel?.stringValue = searching
            ? "J'écoute… \(s) s — je cherche déjà"
            : "J'écoute… \(s) s / \(Int(total)) s"
    }

    // ── Recherche ──

    private func buildIdentifying() {
        let sp = NSProgressIndicator(frame: NSRect(x: (W - 32) / 2, y: H - 110, width: 32, height: 32))
        sp.style = .spinning
        sp.appearance = NSAppearance(named: .darkAqua)
        sp.startAnimation(nil)
        body.addSubview(sp)
        text("Recherche du morceau…", NSRect(x: 24, y: H - 150, width: W - 48, height: 20), 13, .semibold, alpha: 0.9, .center)
        text("Micro coupé. AudD compare l'extrait à son catalogue.", NSRect(x: 24, y: H - 172, width: W - 48, height: 16),
             11.5, .regular, alpha: 0.5, .center)
        row([button("Annuler", "xmark") { [weak self] in self?.service.cancel() }], y: 14)
    }

    // ── Le morceau ──

    private func buildMatch(_ t: RecognizedTrack) {
        let side: CGFloat = 132
        let iv = NSImageView(frame: NSRect(x: 24, y: H - 18 - side, width: side, height: side))
        iv.wantsLayer = true
        iv.layer?.cornerRadius = 14
        iv.layer?.masksToBounds = true
        iv.layer?.backgroundColor = NSColor(white: 1, alpha: 0.06).cgColor
        iv.imageScaling = .scaleProportionallyUpOrDown
        iv.image = NSImage(systemSymbolName: "music.note", accessibilityDescription: nil)
        iv.contentTintColor = NSColor(white: 1, alpha: 0.3)
        body.addSubview(iv)
        art = iv
        if let u = t.artworkURL {
            URLSession.shared.dataTask(with: u) { [weak iv] d, _, _ in
                guard let d = d, let img = NSImage(data: d) else { return }
                DispatchQueue.main.async { iv?.image = img; iv?.contentTintColor = nil }
            }.resume()
        }
        let x = iv.frame.maxX + 18, w = W - x - 20
        text(t.title, NSRect(x: x, y: H - 46, width: w, height: 26), 19, .bold)
        text(t.artist, NSRect(x: x, y: H - 70, width: w, height: 20), 14, .medium, alpha: 0.78)
        if !t.subtitle.isEmpty {
            text(t.subtitle, NSRect(x: x, y: H - 90, width: w, height: 18), 12, .regular, alpha: 0.5)
        }
        if !t.genres.isEmpty {
            text(t.genres.prefix(3).joined(separator: " · "), NSRect(x: x, y: H - 112, width: w, height: 18), 12,
                 .semibold, alpha: 0.9).textColor = NSColor(srgbRed: 0.36, green: 0.76, blue: 1, alpha: 1)
        }
        if !t.timecode.isEmpty {
            text("Extrait reconnu à \(t.timecode) du morceau", NSRect(x: x, y: H - 134, width: w, height: 16), 11,
                 .regular, alpha: 0.42)
        }
        var bs: [GlassButton] = []
        if let am = t.appleMusicURL {
            bs.append(button("Ouvrir dans Apple Music", "music.note", prominent: true) { _ = NSWorkspace.shared.open(am) })
        }
        if let page = t.pageURL {
            bs.append(button("Page du morceau", "link") { _ = NSWorkspace.shared.open(page) })
        }
        bs.append(button("Copier", "doc.on.doc") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(t.oneLine, forType: .string)
        })
        row(bs, y: 62)
        row([button("Recommencer", "arrow.clockwise") { [weak self] in
            self?.service.reset()
            self?.service.start()
        }], y: 14)
    }

    // ── Messages ──

    private func buildMessage(_ title: String, detail: String, icon: String, retry: Bool = false,
                              fix: MusicRecognitionService.Fix = .none) {
        let iv = NSImageView(frame: NSRect(x: (W - 40) / 2, y: H - 70, width: 40, height: 40))
        iv.image = NSImage(systemSymbolName: icon, accessibilityDescription: nil)
        iv.contentTintColor = NSColor(white: 1, alpha: 0.7)
        iv.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 28, weight: .regular)
        body.addSubview(iv)
        text(title, NSRect(x: 24, y: H - 102, width: W - 48, height: 22), 15, .bold, alpha: 0.95, .center)
        text(detail, NSRect(x: 30, y: H - 170, width: W - 60, height: 64), 12, .regular, alpha: 0.68, .center, lines: 4)
        var bs: [GlassButton] = []
        switch fix {
        case .microphoneSettings:
            bs.append(button("Réglages du micro", "mic.slash", prominent: true) {
                if let u = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") {
                    NSWorkspace.shared.open(u)
                }
            })
        case .key:
            bs.append(button("Changer la clé", "key", prominent: true) { [weak self] in self?.service.askForKey() })
        case .none:
            break
        }
        if retry {
            bs.append(button("Réessayer", "arrow.clockwise", prominent: bs.isEmpty) { [weak self] in
                self?.service.reset()
                self?.service.start()
            })
        }
        row(bs, y: 14)
    }
}

/// Le niveau du micro : des barres qui suivent l'entrée, de droite à gauche.
final class LevelMeter: NSView {
    private var levels = [CGFloat](repeating: 0.05, count: 28)

    func push(_ v: CGFloat) {
        levels.removeFirst()
        levels.append(max(0.05, min(1, v)))
        needsDisplay = true
    }

    override func draw(_ dirty: NSRect) {
        let n = levels.count
        let gap: CGFloat = 3
        let w = (bounds.width - gap * CGFloat(n - 1)) / CGFloat(n)
        let c = NSColor(srgbRed: 0.36, green: 0.76, blue: 1, alpha: 1)
        for (i, v) in levels.enumerated() {
            let h = max(w, bounds.height * v)
            let r = NSRect(x: CGFloat(i) * (w + gap), y: (bounds.height - h) / 2, width: w, height: h)
            c.withAlphaComponent(0.35 + 0.6 * v).setFill()
            NSBezierPath(roundedRect: r, xRadius: w / 2, yRadius: w / 2).fill()
        }
    }
}
