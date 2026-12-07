import Cocoa

// ═══════════════════════════════════════════════════════════
//  BUD dans la barre des menus
//
//  • L'icône est BUD lui-même : son visage, dessiné à la taille
//    de la barre (18 pt dans un cadre de 24 × 18, jamais rogné,
//    encoche ou pas), avec un point d'état — rouge en écoute,
//    bleu en réflexion — et une pastille chiffrée pour les
//    demandes à valider. L'image ne se redessine qu'à un
//    changement d'humeur ou d'état ; elle ne s'anime (6 images/s)
//    que pendant l'écoute, la réflexion ou la parole.
//
//  • Clic : un popover de verre s'ouvre sous l'icône (macOS le
//    place sous l'item, même sur un écran à encoche) et se
//    referme seul au premier clic ailleurs (comportement
//    « transient »). Clic droit ou ⌃-clic : le menu classique.
//
//  • Le popover montre le profil, complet et structuré :
//    identité et état de BUD, ce qu'il sait de vous (vos mots),
//    « en ce moment » (météo, focus, courrier, validations), et
//    les accès rapides. La hauteur suit le contenu, mesuré :
//    rien ne se chevauche, rien n'est tronqué en silence (un
//    souvenir trop long passe à la ligne).
// ═══════════════════════════════════════════════════════════

/// Ce que l'application fournit au panneau.
struct MenuBarContext {
    var focusLine: () -> String? = { nil }
    var unread: () -> Int = { -1 }
    var pending: () -> Int = { 0 }
    var pillMode: () -> Bool = { false }
    var openDashboard: (_ tab: String?) -> Void = { _ in }
    var openChat: (_ prompt: String?) -> Void = { _ in }
    var togglePill: () -> Void = {}
}

final class MenuBarController: NSObject, NSPopoverDelegate {

    let item: NSStatusItem
    private let menu: NSMenu
    private let popover = NSPopover()
    private let sprite = BudSprite()
    private let host = NSView(frame: NSRect(x: 0, y: 0, width: 18, height: 18))
    private var animTimer: Timer?
    private var dot: NSColor?
    private var badge = 0
    /// L'état partagé de l'avatar, reflété dans l'icône.
    private var avatarState: BudAvatarState = .idle
    private var avatarPose = BudAvatarState.idle.pose
    private var avatarToken: UUID?
    private var pulseTimer: Timer?
    private var pulsePhase: CGFloat = 0
    var context = MenuBarContext()

    init(item: NSStatusItem, menu: NSMenu) {
        self.item = item
        self.menu = menu
        super.init()
        popover.behavior = .transient
        popover.animates = true
        popover.delegate = self
        if let b = item.button {
            b.target = self
            b.action = #selector(clicked(_:))
            _ = b.sendAction(on: [.leftMouseUp, .rightMouseUp])
            b.imagePosition = .imageOnly
            b.toolTip = "BUD — clic : profil et accès rapides · clic droit : menu"
        }
        // Pas de menu attaché en permanence : le clic gauche ouvre le popover.
        item.menu = nil
        avatarToken = BudAvatarController.shared.observe { [weak self] c in self?.avatarChanged(c) }
        redraw()
    }

    deinit { if let t = avatarToken { BudAvatarController.shared.remove(t) } }

    /// L'icône suit l'avatar : sa pose, et une pastille qui bat
    /// doucement pendant un travail ou une alerte, puis le calme revient.
    private func avatarChanged(_ c: BudAvatarController) {
        let (st, pose) = c.current
        guard st != avatarState || pose != avatarPose else { return }
        avatarState = st
        avatarPose = pose
        let beats = [.thinking, .alert, .dragTarget, .listening].contains(st) && !c.reduceMotion
        if beats && pulseTimer == nil {
            let t = Timer(timeInterval: 1.0 / 10, repeats: true) { [weak self] _ in
                guard let s = self else { return }
                s.pulsePhase += 0.35
                s.redraw()
            }
            t.tolerance = 0.03
            RunLoop.main.add(t, forMode: .common)
            pulseTimer = t
        } else if !beats {
            pulseTimer?.invalidate()
            pulseTimer = nil
        }
        redraw()
    }

    /// La couleur de la pastille d'état, ou nil (au calme).
    private var stateDot: NSColor? {
        switch avatarState {
        case .thinking: return NodeStatus.running.color
        case .alert: return warnColor
        case .success: return NodeStatus.success.color
        case .dragTarget: return TH.accent
        // Le micro est ouvert : rouge, comme le témoin du système.
        case .listening: return NSColor.systemRed
        default: return nil
        }
    }

    // ═════════════ L'icône ═════════════

    /// L'humeur de BUD, dans la barre des menus aussi.
    func mood(_ m: BudMood, _ seconds: TimeInterval) {
        sprite.flash(m, for: seconds)
        switch m {
        case .listening: dot = NSColor.systemRed
        case .thinking:  dot = NodeStatus.running.color
        case .speaking:  dot = nil
        default:         dot = nil
        }
        let live = m == .listening || m == .thinking || m == .speaking
        live ? startAnim(for: seconds) : redraw()
    }

    /// Les demandes à valider : une pastille chiffrée.
    func setBadge(_ n: Int) {
        guard n != badge else { return }
        badge = n
        redraw()
    }

    private func startAnim(for seconds: TimeInterval) {
        animTimer?.invalidate()
        let until = Date().addingTimeInterval(min(seconds, 20))
        let t = Timer(timeInterval: 1.0 / 6, repeats: true) { [weak self] tm in
            guard let s = self else { tm.invalidate(); return }
            for _ in 0..<5 { _ = s.sprite.step(follow: false, in: s.host, anchor: NSPoint(x: 9, y: 9)) }
            s.redraw()
            if Date() > until { tm.invalidate(); s.animTimer = nil; s.dot = nil; s.redraw() }
        }
        t.tolerance = 0.05
        RunLoop.main.add(t, forMode: .common)
        animTimer = t
    }

    private func redraw() {
        let size = NSSize(width: badge > 0 ? 30 : 22, height: 18)
        let img = NSImage(size: size)
        img.lockFocus()
        let iconRect = NSRect(x: 1, y: 0, width: 18, height: 18)
        if BudAvatarView.usable, let pose = BudPose(rawValue: avatarPose) {
            // La pose de l'état, réduite proprement à la taille de l'icône.
            let k = NSScreen.main?.backingScaleFactor ?? 2
            pose.image(forPixels: 18 * k)?.draw(in: iconRect, from: .zero, operation: .sourceOver, fraction: 1,
                                                 respectFlipped: true,
                                                 hints: [.interpolation: NSImageInterpolation.high.rawValue])
        } else {
            sprite.render(in: iconRect, detail: false, glowColor: badge > 0 ? warnColor : TH.accent)
        }
        // L'état : alerte, travail, fichier au-dessus, réussite.
        if dot == nil, let c = stateDot {
            let beat = pulseTimer != nil ? 0.55 + 0.45 * abs(sin(pulsePhase)) : 1
            let r = NSRect(x: 13, y: 0.5, width: 7, height: 7)
            if avatarState == .alert {
                c.withAlphaComponent(0.35 * beat).setStroke()
                let ring = NSBezierPath(ovalIn: r.insetBy(dx: -2, dy: -2))
                ring.lineWidth = 1.5
                ring.stroke()
            }
            NSColor.black.withAlphaComponent(0.55).setFill()
            NSBezierPath(ovalIn: r.insetBy(dx: -1, dy: -1)).fill()
            c.withAlphaComponent(beat).setFill()
            NSBezierPath(ovalIn: r).fill()
        }
        if let c = dot {
            let r = NSRect(x: 13, y: 0.5, width: 7, height: 7)
            NSColor.black.withAlphaComponent(0.55).setFill()
            NSBezierPath(ovalIn: r.insetBy(dx: -1, dy: -1)).fill()
            c.setFill()
            NSBezierPath(ovalIn: r).fill()
        }
        if badge > 0 {
            let txt = badge > 9 ? "9+" : "\(badge)"
            let w: CGFloat = badge > 9 ? 13 : 10
            let r = NSRect(x: size.width - w - 0.5, y: 9, width: w, height: 9)
            dangerColor.setFill()
            NSBezierPath(roundedRect: r, xRadius: 4.5, yRadius: 4.5).fill()
            let p = NSMutableParagraphStyle(); p.alignment = .center
            (txt as NSString).draw(in: NSRect(x: r.minX, y: r.minY - 0.5, width: r.width, height: 10),
                                   withAttributes: [.font: NSFont.systemFont(ofSize: 7.5, weight: .bold),
                                                    .foregroundColor: NSColor.white, .paragraphStyle: p])
        }
        img.unlockFocus()
        img.isTemplate = false
        item.button?.image = img
        item.button?.setAccessibilityLabel(badge > 0 ? "BUD, \(badge) demande(s) à valider" : "BUD, \(avatarState.label)")
    }

    // ═════════════ Le clic ═════════════

    @objc private func clicked(_ sender: NSStatusBarButton) {
        let e = NSApp.currentEvent
        let right = e?.type == .rightMouseUp || e?.modifierFlags.contains(.control) == true
        if right {
            popover.performClose(nil)
            // Le menu classique, le temps d'un clic.
            item.menu = menu
            item.button?.performClick(nil)
            item.menu = nil
            return
        }
        popover.isShown ? popover.performClose(nil) : show()
    }

    func show() {
        guard let b = item.button, b.window != nil else {
            // L'icône est masquée (encoche saturée d'icônes) : le tableau de
            // bord prend le relais plutôt qu'un popover sans ancre.
            context.openDashboard(nil); return
        }
        let vc = ProfilePanelController(context: context) { [weak self] in self?.popover.performClose(nil) }
        popover.contentViewController = vc
        popover.appearance = NSAppearance(named: TH.dark ? .darkAqua : .aqua)
        NSApp.activate(ignoringOtherApps: true)
        popover.show(relativeTo: b.bounds, of: b, preferredEdge: .minY)
        // Ouvrir BUD, c'est avoir vu l'alerte : il se calme.
        BudAvatarController.shared.acknowledgeAlert()
        sprite.poke()
        redraw()
    }

    func close() { popover.performClose(nil) }
}

// ═══════════════════════════════════════════════════════════
//  Le profil
// ═══════════════════════════════════════════════════════════

final class ProfilePanelController: NSViewController {

    private let ctx: MenuBarContext
    private let dismiss: () -> Void
    private let W: CGFloat = 360
    private let pad: CGFloat = 18

    init(context: MenuBarContext, dismiss: @escaping () -> Void) {
        ctx = context
        self.dismiss = dismiss
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        let doc = FlippedView(frame: NSRect(x: 0, y: 0, width: W, height: 100))
        var y: CGFloat = pad
        header(doc, &y)
        status(doc, &y)
        memories(doc, &y)
        now(doc, &y)
        quick(doc, &y)
        footer(doc, &y)
        doc.frame.size.height = y + pad - 6

        // Le verre : flou calibré sous une teinte sombre, pour un contraste
        // lisible quel que soit le fond.
        let glass = NSVisualEffectView(frame: doc.bounds)
        glass.material = .hudWindow
        glass.blendingMode = .behindWindow
        glass.state = .active
        glass.autoresizingMask = [.width, .height]
        let tint = NSView(frame: doc.bounds)
        tint.wantsLayer = true
        tint.layer?.backgroundColor = (TH.dark ? NSColor(calibratedWhite: 0.04, alpha: 0.45)
                                               : NSColor(calibratedWhite: 1, alpha: 0.35)).cgColor
        tint.autoresizingMask = [.width, .height]
        let root = NSView(frame: doc.bounds)
        root.addSubview(glass)
        root.addSubview(tint)
        root.addSubview(doc)
        view = root
        preferredContentSize = doc.frame.size
    }

    // ── Petits outils de mise en page (vue retournée : y descend) ──

    private func wrapped(_ text: String, size: CGFloat, weight: NSFont.Weight = .regular, width: CGFloat) -> CGFloat {
        let f = NSFont.systemFont(ofSize: size, weight: weight)
        let r = (text as NSString).boundingRect(with: NSSize(width: width, height: 400),
                                                options: [.usesLineFragmentOrigin, .usesFontLeading],
                                                attributes: [.font: f])
        return ceil(r.height) + 1
    }

    private func label(_ v: NSView, _ text: String, x: CGFloat, y: CGFloat, width: CGFloat, size: CGFloat,
                       weight: NSFont.Weight = .regular, alpha: CGFloat = 1, lines: Int = 0) -> CGFloat {
        let h = wrapped(text, size: size, weight: weight, width: width)
        let l = mkLabel(text, NSRect(x: x, y: y, width: width, height: h), size, weight, alpha: alpha)
        l.cell?.usesSingleLineMode = false
        l.cell?.wraps = true
        l.lineBreakMode = .byWordWrapping
        l.maximumNumberOfLines = lines
        v.addSubview(l)
        return h
    }

    private func section(_ v: NSView, _ title: String, _ y: inout CGFloat) {
        y += 6
        let line = NSView(frame: NSRect(x: pad, y: y, width: W - pad * 2, height: 1))
        line.wantsLayer = true
        line.layer?.backgroundColor = TH.fill(0.10).cgColor
        v.addSubview(line)
        y += 10
        v.addSubview(mkLabel(title.uppercased(), NSRect(x: pad, y: y, width: W - pad * 2, height: 13), 9.5, .bold, alpha: 0.45))
        y += 18
    }

    private func row(_ v: NSView, icon: String, text: String, _ y: inout CGFloat, tint: NSColor? = nil) {
        let iv = NSImageView(frame: NSRect(x: pad, y: y, width: 16, height: 16))
        iv.image = NSImage(systemSymbolName: icon, accessibilityDescription: nil)
        iv.symbolConfiguration = .init(pointSize: 11.5, weight: .semibold)
        iv.contentTintColor = tint ?? TH.accent
        v.addSubview(iv)
        let h = label(v, text, x: pad + 24, y: y, width: W - pad * 2 - 24, size: 12, alpha: 0.9)
        y += max(18, h) + 6
    }

    // ── Les sections ──

    private func header(_ v: NSView, _ y: inout CGFloat) {
        let p = BudPersona.shared.profile
        let face = CompanionView(frame: NSRect(x: pad - 4, y: y - 2, width: 52, height: 52))
        face.alertCount = ctx.pending()
        // Un clic sur BUD : il réagit, puis ouvre la discussion — l'action
        // rapide principale.
        face.onTap = { [weak self] in
            guard let s = self else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { s.go { s.ctx.openChat(nil) } }
        }
        v.addSubview(face)
        let x = pad + 56, w = W - x - pad
        let name = p.name.isEmpty ? "Bonjour !" : p.name
        _ = label(v, name, x: x, y: y + 2, width: w, size: 17, weight: .bold, lines: 1)
        let days = Calendar.current.dateComponents([.day], from: p.firstMet, to: Date()).day ?? 0
        let since = days < 1 ? "On se connaît depuis aujourd'hui" : "On se connaît depuis \(days) jour\(days > 1 ? "s" : "")"
        let sub = "BUD \(budVersion) · " + since + (p.address == .tu ? " · on se tutoie" : "")
        let h = label(v, sub, x: x, y: y + 26, width: w, size: 11, weight: .medium, alpha: 0.55)
        y += max(54, 26 + h) + 6
    }

    private func status(_ v: NSView, _ y: inout CGFloat) {
        // L'état, en pastilles qui vont à la ligne au lieu de déborder.
        var chips: [(String, String, NSColor)] = []
        let voice = VoiceSynthesizerManager.shared.mode
        chips.append((voice.icon, voice == .off ? "Texte seul" : (voice == .auto ? "Voix auto" : "Voix"), TH.accent))
        if let f = ctx.focusLine() { chips.append(("timer", f, NodeStatus.running.color)) }
        let n = ctx.pending()
        if n > 0 { chips.append(("hand.raised.fill", "\(n) à valider", NodeStatus.needsApproval.color)) }
        let u = ctx.unread()
        if u > 0 { chips.append(("envelope.fill", "\(u) non lu\(u > 1 ? "s" : "")", warnColor)) }
        if BudAI.shared.settings.enabled { chips.append(("sparkles", "IA en renfort", TH.accent)) }
        chips.append((ctx.pillMode() ? "capsule.fill" : "macwindow", ctx.pillMode() ? "Pilule" : "Notch", TH.dim(0.6)))

        var x = pad
        for (icon, text, c) in chips {
            let w = textWidth(text, size: 10.5, weight: .semibold) + 30
            if x + w > W - pad { x = pad; y += 26 }
            let chip = StatusChipView(frame: NSRect(x: x, y: y, width: w, height: 22), icon: icon, text: text, tint: c)
            v.addSubview(chip)
            x += w + 6
        }
        y += 30
    }

    private func memories(_ v: NSView, _ y: inout CGFloat) {
        section(v, "Ce que BUD sait de vous", &y)
        let p = BudPersona.shared.profile
        var lines: [(String, String)] = []
        if !p.city.isEmpty { lines.append(("house.fill", "Habite à \(p.city)")) }
        if !p.birthday.isEmpty { lines.append(("gift.fill", "Anniversaire le \(p.birthday)")) }
        if !p.job.isEmpty { lines.append(("briefcase.fill", p.job.capitalizingFirst())) }
        if !p.likes.isEmpty { lines.append(("heart.fill", "Aime " + p.likes.suffix(5).joined(separator: ", "))) }
        if !p.dislikes.isEmpty { lines.append(("hand.thumbsdown.fill", "N'aime pas " + p.dislikes.suffix(4).joined(separator: ", "))) }
        for (k, val) in p.favorites.sorted(by: { $0.key < $1.key }).prefix(3) {
            lines.append(("star.fill", "\(k.capitalizingFirst()) préféré(e) : \(val)"))
        }
        for (k, val) in p.relations.sorted(by: { $0.key < $1.key }).prefix(3) {
            lines.append(("person.2.fill", "\(k.capitalizingFirst()) : \(val)"))
        }
        for n in p.notes.suffix(3) { lines.append(("quote.bubble.fill", "« \(n) »")) }

        if lines.isEmpty {
            let h = label(v, "Rien encore. Dites à BUD comment vous vous appelez, ce que vous aimez, où vous habitez : "
                            + "il s'en souviendra, ici, sur ce Mac.",
                          x: pad, y: y, width: W - pad * 2, size: 12, alpha: 0.6)
            y += h + 8
            let b = GlassButton(frame: NSRect(x: pad, y: y, width: 160, height: 28), title: "Me présenter",
                                icon: "hand.wave.fill", compact: true)
            b.frame.size.width = b.idealWidth()
            b.onClick = { [weak self] _ in self?.go { self?.ctx.openChat("Je m'appelle ") } }
            v.addSubview(b)
            y += 36
            return
        }
        // Au plus huit lignes : le reste est dans « Que sais-tu de moi ? ».
        for (icon, text) in lines.prefix(8) { row(v, icon: icon, text: text, &y) }
        if lines.count > 8 {
            _ = label(v, "+ \(lines.count - 8) autre(s)…", x: pad + 24, y: y - 2, width: 200, size: 11, alpha: 0.5)
            y += 16
        }
    }

    private func now(_ v: NSView, _ y: inout CGFloat) {
        section(v, "En ce moment", &y)
        let w = WeatherService.shared
        if w.report != nil && w.trouble.isEmpty {
            row(v, icon: "cloud.sun.fill", text: w.summary(), &y, tint: NodeStatus.running.color)
        }
        let open = ReminderStore.shared.items.filter { $0.status != .done }
        if let next = open.first(where: { $0.status == .doing }) ?? open.first {
            let more = open.count > 1 ? " (+\(open.count - 1))" : ""
            row(v, icon: "checklist", text: next.title + more, &y, tint: NodeStatus.success.color)
        } else {
            row(v, icon: "checklist", text: "Aucune tâche en attente", &y, tint: NodeStatus.success.color)
        }
        let rules = AutomationEngine.shared.rules.filter { $0.enabled }
        if !rules.isEmpty {
            let next = rules.compactMap { r in AutomationEngine.shared.nextFire(r).map { (r.name, $0) } }.min { $0.1 < $1.1 }
            if let n = next {
                let f = DateFormatter(); f.locale = Locale(identifier: "fr_FR")
                f.dateFormat = Calendar.current.isDateInToday(n.1) ? "HH:mm" : "EEE HH:mm"
                row(v, icon: "bolt.horizontal.fill", text: "\(n.0) à \(f.string(from: n.1))", &y,
                    tint: NodeStatus.needsApproval.color)
            }
        }
    }

    private func quick(_ v: NSView, _ y: inout CGFloat) {
        section(v, "Accès rapides", &y)
        let items: [(String, String, () -> Void)] = [
            ("Parler", "bubble.left.and.bubble.right.fill", { [weak self] in self?.ctx.openChat(nil) }),
            ("Courrier", "envelope.fill", { [weak self] in self?.ctx.openDashboard("mail") }),
            ("Tâches", "checklist", { [weak self] in self?.ctx.openDashboard("reminders") }),
            ("Flux", "point.3.connected.trianglepath.dotted", { [weak self] in self?.ctx.openDashboard("flux") }),
            ("Agents", "hand.raised.fill", { [weak self] in self?.ctx.openDashboard("agents") }),
            ("Réglages", "gearshape.fill", { [weak self] in self?.ctx.openDashboard("settings") })
        ]
        let cols = 3, gap: CGFloat = 8
        let cw = (W - pad * 2 - gap * CGFloat(cols - 1)) / CGFloat(cols)
        for (i, it) in items.enumerated() {
            let c = i % cols, r = i / cols
            let b = GlassButton(frame: NSRect(x: pad + CGFloat(c) * (cw + gap), y: y + CGFloat(r) * 38, width: cw, height: 32),
                                title: it.0, icon: it.1, compact: true)
            let act = it.2
            b.onClick = { [weak self] _ in self?.go(act) }
            v.addSubview(b)
        }
        y += CGFloat((items.count + cols - 1) / cols) * 38 + 4
    }

    private func footer(_ v: NSView, _ y: inout CGFloat) {
        y += 4
        let half = (W - pad * 2 - 8) / 2
        let dash = GlassButton(frame: NSRect(x: pad, y: y, width: half, height: 34),
                               title: "Tableau de bord", icon: "square.grid.2x2.fill", prominent: true)
        dash.onClick = { [weak self] _ in self?.go { self?.ctx.openDashboard(nil) } }
        v.addSubview(dash)
        let pill = GlassButton(frame: NSRect(x: pad + half + 8, y: y, width: half, height: 34),
                               title: ctx.pillMode() ? "Revenir au notch" : "Pilule flottante",
                               icon: ctx.pillMode() ? "macwindow" : "capsule")
        pill.onClick = { [weak self] _ in self?.go { self?.ctx.togglePill() } }
        v.addSubview(pill)
        y += 42
        let more = mkLabel("« Que sais-tu de moi ? » pour tout voir · « Oublie tout ce que tu sais de moi » pour effacer",
                           NSRect(x: pad, y: y, width: W - pad * 2, height: 28), 10, .medium, alpha: 0.42, .center)
        more.cell?.wraps = true
        more.cell?.usesSingleLineMode = false
        more.maximumNumberOfLines = 2
        v.addSubview(more)
        y += 30
    }

    /// Ferme le popover, puis agit (l'action ouvre souvent une autre fenêtre).
    private func go(_ f: @escaping () -> Void) {
        dismiss()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { f() }
    }
}

/// Une pastille d'état : icône, texte, teinte.
final class StatusChipView: NSView {
    let icon: String, text: String, tint: NSColor
    init(frame: NSRect, icon: String, text: String, tint: NSColor) {
        self.icon = icon; self.text = text; self.tint = tint
        super.init(frame: frame)
        toolTip = text
    }
    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirty: NSRect) {
        let r = bounds.insetBy(dx: 0.5, dy: 0.5)
        let p = NSBezierPath(roundedRect: r, xRadius: r.height / 2, yRadius: r.height / 2)
        tint.withAlphaComponent(0.14).setFill()
        p.fill()
        tint.withAlphaComponent(0.35).setStroke()
        p.stroke()
        drawSymbol(icon, center: NSPoint(x: 13, y: bounds.midY), size: 10, weight: .semibold, color: tint)
        drawString(text, in: NSRect(x: 23, y: (bounds.height - 13) / 2, width: bounds.width - 27, height: 13),
                   size: 10.5, weight: .semibold, color: TH.text.withAlphaComponent(0.88))
    }
}
