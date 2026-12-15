import Cocoa
import QuartzCore

// ═══════════════════════════════════════════════════════════
//  L'avatar de BUD — Core Animation
//
//  BudAvatarController : l'état unique de BUD, partagé par tous
//  ses avatars (notch, panneau, popover, pilule) et par l'icône
//  de la barre des menus. Les modules (Flux, Courrier, Musique,
//  dépôt de fichiers) n'y écrivent que des faits : « un agent
//  travaille », « un fichier est au-dessus », « c'est réussi ».
//
//  BudAvatarView : le corps 3D dans un arbre de calques, et des
//  yeux vectoriels par-dessus. Chaque mouvement a son calque,
//  pour que les animations se composent au lieu de s'écraser :
//
//    halo ─ ombre ─ saut (position)
//                     └ inclinaison (rotation : regard, balancement)
//                         └ écrasement (ressorts : entrée d'état, clic)
//                             └ respiration (échelle continue)
//                                 ├ corps (la pose 3D)
//                                 └ toile 240 × 240, Y vers le bas
//                                     ├ sourcils (alerte)
//                                     └ yeux : fondu de peau, globe,
//                                        pupille, reflets, paupière,
//                                        trait de l'œil clos
//
//  Tout ce qui boucle (respiration, balancement, halo qui bat,
//  regard pensif) est une animation Core Animation, jouée par le
//  serveur de rendu : le processus de BUD ne dessine rien à
//  chaque image. Seul le regard est recalculé, 20 fois par
//  seconde au plus, et seulement quand l'avatar est visible.
//
//  « Réduire les animations » (Accessibilité) est respecté : ni
//  respiration, ni balancement, ni secousse, ni saut ; les
//  changements d'état se font en fondu, le regard sans inertie.
// ═══════════════════════════════════════════════════════════

final class BudAvatarController {
    static let shared = BudAvatarController()

    private var machine = BudAvatarMachine()
    private var observers: [UUID: (BudAvatarController) -> Void] = [:]
    private var expiry: Timer?
    /// Un fichier glissé au-dessus de BUD : sa position à l'écran.
    private(set) var dragPoint: NSPoint?
    /// Réglage « Accessibilité → Réduire les animations ».
    private(set) var reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion

    private init() {
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            guard let s = self else { return }
            s.reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            s.notify()
        }
    }

    var state: BudAvatarState { current.state }
    var pose: String { current.pose }
    /// L'état et la pose ; en musique, la pose du style dansé.
    var current: (state: BudAvatarState, pose: String) {
        let c = machine.current()
        if c.state == .music, c.pose == BudAvatarState.music.pose, let d = dance {
            return (c.state, d.style.pose)
        }
        return c
    }

    @discardableResult
    func observe(_ f: @escaping (BudAvatarController) -> Void) -> UUID {
        let id = UUID()
        observers[id] = f
        return id
    }

    func remove(_ id: UUID) { observers[id] = nil }

    /// Un état tenu par une source, jusqu'à ce qu'elle le retire (nil).
    func hold(_ s: BudAvatarState?, source: String) {
        machine.hold(s, source: source)
        changed()
    }

    /// Un état passager, qui s'efface seul.
    func pulse(_ s: BudAvatarState, pose: String? = nil, for seconds: TimeInterval) {
        machine.pulse(s, pose: pose, for: seconds)
        changed()
    }

    func setMusic(_ on: Bool) {
        guard machine.music != on else { return }
        machine.music = on
        changed()
    }

    /// La danse en cours : style, tempo, et l'instant du premier temps
    /// (temps média Core Animation), calé sur la position de lecture.
    struct Dance: Equatable {
        var style: BudDanceStyle
        var bpm: Double
        var fromTag: Bool
        var anchor: CFTimeInterval
        var track: String
    }
    private(set) var dance: Dance?
    /// Change à chaque nouvelle danse : les avatars la rejouent.
    private(set) var danceVersion = 0

    /// Ce que joue Musique : BUD en tire le style et le tempo, et cale ses
    /// temps sur la position de lecture (le premier temps au début du
    /// morceau). Appelé à chaque relevé : on ne recale que si le morceau,
    /// le style ou le tempo changent, ou si l'écart dépasse 80 ms.
    func setMusic(_ on: Bool, genre: String, bpmTag: Int, position: Double?, track: String) {
        let style = BudDanceStyle.from(genre: genre)
        var tempo = BudTempo.resolve(tag: bpmTag, style: style)
        let now = CACurrentMediaTime()
        // La lecture de la position arrive un peu après coup.
        let latency = 0.08
        var anchor: CFTimeInterval
        // Une position de lecture invalide (infinie, NaN, négative, absurde)
        // donnerait un instant de départ invalide aux animations de danse.
        if let p = position, p.isFinite, p >= 0, p < 86_400 {
            anchor = now - (p + latency)
        } else if let d = dance, d.track == track {
            anchor = d.anchor
        } else {
            anchor = now
        }
        var fresh = true
        if !(tempo.bpm.isFinite && tempo.bpm > 0) { tempo.bpm = style.typicalBPM }
        if let d = dance, d.track == track, d.style == style, abs(d.bpm - tempo.bpm) < 0.5 {
            let period = 60 / tempo.bpm
            var drift = (anchor - d.anchor).truncatingRemainder(dividingBy: period)
            if drift > period / 2 { drift -= period }
            if drift < -period / 2 { drift += period }
            if abs(drift) < 0.08 { anchor = d.anchor; fresh = false }
        }
        if on && fresh {
            dance = Dance(style: style, bpm: tempo.bpm, fromTag: tempo.fromTag, anchor: anchor, track: track)
            danceVersion += 1
        }
        if machine.music != on {
            machine.music = on
            changed()
        } else if on && fresh {
            notify()
        }
    }

    func setSleep(_ on: Bool) {
        guard machine.sleep != on else { return }
        machine.sleep = on
        changed()
    }

    func setDragPoint(_ p: NSPoint?) {
        dragPoint = p
        notify()
    }

    /// L'alerte a été vue (clic sur BUD, popover ouvert) : BUD se calme.
    /// La source de l'alerte la remettra si le problème est toujours là.
    func acknowledgeAlert() {
        var any = false
        for (src, s) in machine.holds where s == .alert {
            machine.hold(nil, source: src)
            any = true
        }
        if let p = machine.active, p.state == .alert { machine.clearPulse(); any = true }
        if any { changed() }
    }

    /// Les humeurs que les modules envoyaient déjà à BUD (chat, Courrier,
    /// Flux, dépôt…) deviennent des états de l'avatar.
    func express(_ m: BudMood, for seconds: TimeInterval) {
        let s = max(0.8, seconds)
        switch m {
        case .thinking:  machine.pulse(.thinking, for: s)
        case .working:   machine.pulse(.thinking, pose: "determine", for: s)
        case .alert:     machine.pulse(.alert, for: s)
        case .angry:     machine.pulse(.alert, pose: "fache", for: s)
        case .happy:     machine.pulse(.success, for: min(s, 2.4))
        case .proud:     machine.pulse(.success, pose: "enthousiaste", for: min(s, 2.4))
        case .wink:      machine.pulse(.success, pose: "clin-oeil", for: min(s, 1.6))
        case .listening: machine.pulse(.curious, pose: "salut", for: s)
        case .confused:  machine.pulse(.curious, pose: "gene", for: s)
        case .sad:       machine.pulse(.idle, pose: "triste", for: s)
        case .dizzy:     machine.pulse(.thinking, pose: "etourdi", for: s)
        case .sleepy:    machine.pulse(.sleep, for: s)
        case .calm:
            // Le travail est fini : on n'attend pas l'échéance pour le dire.
            if let p = machine.active, p.state == .thinking { machine.clearPulse() }
        case .speaking:  return
        }
        changed()
    }

    private func changed() {
        expiry?.invalidate()
        if let when = machine.nextExpiry() {
            let t = Timer(fire: when.addingTimeInterval(0.02), interval: 0, repeats: false) { [weak self] _ in
                self?.changed()
            }
            RunLoop.main.add(t, forMode: .common)
            expiry = t
        }
        notify()
    }

    private func notify() {
        for f in observers.values { f(self) }
    }
}

// ─────────────────────────────────────────────────────────
//  Un œil vectoriel
// ─────────────────────────────────────────────────────────

private final class BudEyeRig {
    let eye: BudEye
    let root = CALayer()
    let ball = CALayer()
    let pupil = CAShapeLayer()
    let glints = CALayer()
    let lid = CALayer()
    let lash = CAShapeLayer()
    private(set) var lidClosed: CGFloat = 0

    init(_ e: BudEye, covered: Bool) {
        eye = e
        let R = max(e.rx * 2, e.ry * 1.6)
        let local = CGRect(x: -R, y: -R, width: 2 * R, height: 2 * R)
        func center(_ l: CALayer) { l.bounds = local; l.position = .zero }
        root.bounds = local
        root.position = CGPoint(x: e.x, y: e.y)
        let s = e.skin
        let skin = NSColor(srgbRed: s.first ?? 0.84, green: s.count > 1 ? s[1] : 0.84, blue: s.count > 2 ? s[2] : 0.86, alpha: 1)
        let skinLight = skin.blended(withFraction: 0.18, of: .white) ?? skin

        // Le fondu de peau, pour les poses dont les yeux peints sont
        // fermés : opaque au centre, transparent au bord.
        if covered {
            let pr = BudAvatarEyes.patchRadii(e)
            let patch = CAGradientLayer()
            patch.type = .radial
            patch.frame = CGRect(x: -pr.width, y: -pr.height, width: pr.width * 2, height: pr.height * 2)
            patch.startPoint = CGPoint(x: 0.5, y: 0.5)
            patch.endPoint = CGPoint(x: 1, y: 1)
            let c = (skin.blended(withFraction: 0.06, of: .white) ?? skin).cgColor
            patch.colors = [c, c, (skin.withAlphaComponent(0)).cgColor]
            patch.locations = [0, 0.84, 1]
            root.addSublayer(patch)
        }

        // Le globe, masqué par l'ellipse de l'œil.
        center(ball)
        let mask = CAShapeLayer()
        mask.path = CGPath(ellipseIn: BudAvatarEyes.ball(e), transform: nil)
        ball.mask = mask
        root.addSublayer(ball)

        // L'iris : du gris bleuté au noir, lumière en haut à gauche,
        // comme les yeux peints des poses.
        let iris = CAGradientLayer()
        iris.type = .radial
        iris.frame = BudAvatarEyes.ball(e)
        iris.startPoint = CGPoint(x: 0.36, y: 0.30)
        iris.endPoint = CGPoint(x: 1.02, y: 1.02)
        iris.colors = [NSColor(srgbRed: 0.24, green: 0.25, blue: 0.33, alpha: 1).cgColor,
                       NSColor(srgbRed: 0.07, green: 0.07, blue: 0.09, alpha: 1).cgColor,
                       NSColor(srgbRed: 0.01, green: 0.01, blue: 0.015, alpha: 1).cgColor]
        iris.locations = [0, 0.6, 1]
        ball.addSublayer(iris)

        // La pupille : elle suit le regard et se dilate.
        center(pupil)
        pupil.path = CGPath(ellipseIn: BudAvatarEyes.pupil(e), transform: nil)
        pupil.fillColor = NSColor(srgbRed: 0, green: 0, blue: 0.01, alpha: 0.92).cgColor
        ball.addSublayer(pupil)

        // Les reflets, avec un peu de parallaxe.
        center(glints)
        let (big, small) = BudAvatarEyes.glints(e)
        let g1 = CAShapeLayer()
        g1.path = CGPath(ellipseIn: big, transform: nil)
        g1.fillColor = NSColor(white: 1, alpha: 0.95).cgColor
        let g2 = CAShapeLayer()
        g2.path = CGPath(ellipseIn: small, transform: nil)
        g2.fillColor = NSColor(white: 1, alpha: 0.78).cgColor
        glints.addSublayer(g1)
        glints.addSublayer(g2)
        ball.addSublayer(glints)

        // La paupière : la peau, plus claire en haut, découpée par une
        // lisière courbe ; elle descend pour cligner.
        center(lid)
        let w = e.rx * 1.6, h = e.ry * 3
        let fill = CAGradientLayer()
        fill.frame = CGRect(x: -w, y: -h, width: 2 * w, height: h + e.ry * 0.45)
        fill.colors = [skinLight.cgColor, skin.cgColor]
        fill.startPoint = CGPoint(x: 0.5, y: 0)
        fill.endPoint = CGPoint(x: 0.5, y: 1)
        let lidMask = CAShapeLayer()
        var tr = CGAffineTransform(translationX: w, y: h)
        lidMask.path = BudAvatarEyes.lidPath(e).copy(using: &tr)
        fill.mask = lidMask
        lid.addSublayer(fill)
        ball.addSublayer(lid)

        // Le trait de l'œil clos, visible seulement paupière baissée.
        center(lash)
        lash.path = BudAvatarEyes.lashPath(e)
        lash.strokeColor = NSColor(srgbRed: 0.16, green: 0.16, blue: 0.20, alpha: 0.9).cgColor
        lash.fillColor = nil
        lash.lineWidth = max(1.4, e.rx * 0.22)
        lash.lineCap = .round
        lash.opacity = 0
        ball.addSublayer(lash)

        setLid(0, animated: false)
    }

    func setLid(_ closed: CGFloat, animated: Bool) {
        lidClosed = closed
        CATransaction.begin()
        CATransaction.setDisableActions(!animated)
        CATransaction.setAnimationDuration(0.25)
        lid.position = CGPoint(x: 0, y: BudAvatarEyes.lidY(eye, closed: closed))
        lash.opacity = closed > 0.85 ? 1 : 0
        CATransaction.commit()
    }

    /// Un clignement : fermeture rapide, réouverture plus lente.
    func blink(delay: CFTimeInterval = 0) {
        let rest = BudAvatarEyes.lidY(eye, closed: lidClosed)
        let shut = BudAvatarEyes.lidY(eye, closed: 1)
        let a = CAKeyframeAnimation(keyPath: "position.y")
        a.values = [rest, shut, shut, rest]
        a.keyTimes = [0, 0.36, 0.5, 1]
        a.timingFunctions = [CAMediaTimingFunction(name: .easeIn), CAMediaTimingFunction(name: .linear),
                             CAMediaTimingFunction(name: .easeOut)]
        a.duration = 0.24
        a.beginTime = CACurrentMediaTime() + delay
        a.fillMode = .backwards
        lid.add(a, forKey: "blink")
        let l = CAKeyframeAnimation(keyPath: "opacity")
        l.values = [lash.opacity, 1, 1, lash.opacity]
        l.keyTimes = [0, 0.34, 0.55, 1]
        l.duration = 0.24
        l.beginTime = a.beginTime
        l.fillMode = .backwards
        lash.add(l, forKey: "blink")
    }

    /// Clin d'œil : la paupière reste fermée un instant.
    func wink() {
        let rest = BudAvatarEyes.lidY(eye, closed: lidClosed)
        let shut = BudAvatarEyes.lidY(eye, closed: 1)
        let a = CAKeyframeAnimation(keyPath: "position.y")
        a.values = [rest, shut, shut, rest]
        a.keyTimes = [0, 0.18, 0.7, 1]
        a.duration = 0.55
        lid.add(a, forKey: "wink")
        let l = CAKeyframeAnimation(keyPath: "opacity")
        l.values = [0, 1, 1, 0]
        l.keyTimes = [0, 0.16, 0.72, 1]
        l.duration = 0.55
        lash.add(l, forKey: "wink")
    }

    func setGaze(_ g: CGPoint) {
        let o = BudAvatarEyes.gazeOffset(eye, gx: g.x, gy: g.y)
        pupil.position = o.pupil
        glints.position = o.glint
    }

    func setPupil(_ k: CGFloat, open: CGFloat) {
        pupil.transform = CATransform3DMakeScale(k, k, 1)
        ball.transform = CATransform3DMakeScale(1, open, 1)
    }
}

// ─────────────────────────────────────────────────────────
//  La vue
// ─────────────────────────────────────────────────────────

final class BudAvatarView: NSView {
    /// L'avatar Core Animation sert quand l'habillage « BUDs » est choisi
    /// et que ses poses sont là ; sinon les anciens habillages dessinés.
    static var usable: Bool { BudSprite.style == .animated && BudPose.available }

    /// Réglage « BUD suit la souris » : le regard suit le curseur partout
    /// à l'écran ; sinon seulement quand il passe sur une fenêtre de BUD.
    static var followsGlobalCursor = true

    /// Pour placer un avatar là où l'ancien BUD occupait `r` : le corps
    /// garde la même taille, la vue s'agrandit autour pour le halo et
    /// les sauts.
    static func frame(forBody r: NSRect) -> NSRect {
        guard r.width >= 40 else { return r }
        let side = r.width / bodyFraction
        return NSRect(x: r.midX - side / 2, y: r.minY - side * footMargin, width: side, height: side)
    }
    private static let bodyFraction: CGFloat = 0.80
    private static let footMargin: CGFloat = 0.04
    /// Les pieds, en fraction de la hauteur de l'image (Y vers le haut).
    private static let footAnchor: CGFloat = 0.12

    var onClick: (() -> Void)?
    /// Pastille chiffrée (demandes à valider), en haut à droite.
    var badge = 0 { didSet { if badge != oldValue { layoutBadge() } } }
    /// Un halo autour de BUD ; coupé d'office aux petites tailles.
    var showsHalo = true { didSet { needsLayout = true } }

    private let root = CALayer()
    private let halo = CAGradientLayer()
    private let footShadow = CAShapeLayer()
    private let jump = CALayer()
    private let tilt = CALayer()
    private let squash = CALayer()
    private let breath = CALayer()
    private let body = CALayer()
    private let canvas = CALayer()
    private let brows = CAShapeLayer()
    private let badgeDot = CAShapeLayer()
    private let badgeText = CATextLayer()
    private var rigs: [BudEyeRig] = []

    private var shownState: BudAvatarState?
    private var shownPose = ""
    private var shownDance = -1
    private var shownPixels: CGFloat = 0
    private var hovering = false
    private var gaze = CGPoint.zero
    /// Une pose locale passagère (salut), propre à cet avatar.
    private var localPose: (pose: String, until: Date)?
    private var token: UUID?
    private var blinkTimer: Timer?
    private var gazeTimer: Timer?
    private var monitor: Any?

    private var compact: Bool { min(bounds.width, bounds.height) < 40 }
    private var controller: BudAvatarController { .shared }
    private var reduce: Bool { controller.reduceMotion }

    override init(frame: NSRect) {
        super.init(frame: frame)
        root.masksToBounds = false
        layer = root
        wantsLayer = true
        root.addSublayer(halo)
        root.addSublayer(footShadow)
        root.addSublayer(jump)
        jump.addSublayer(tilt)
        tilt.addSublayer(squash)
        squash.addSublayer(breath)
        breath.addSublayer(body)
        breath.addSublayer(canvas)
        canvas.addSublayer(brows)
        root.addSublayer(badgeDot)
        root.addSublayer(badgeText)

        halo.type = .radial
        halo.startPoint = CGPoint(x: 0.5, y: 0.5)
        halo.endPoint = CGPoint(x: 1, y: 1)
        halo.opacity = 0
        footShadow.fillColor = NSColor(white: 0, alpha: 0.22).cgColor
        body.contentsGravity = .resizeAspect
        body.minificationFilter = .trilinear
        canvas.isGeometryFlipped = true
        canvas.anchorPoint = .zero
        brows.fillColor = nil
        brows.strokeColor = NSColor(srgbRed: 0.17, green: 0.17, blue: 0.21, alpha: 1).cgColor
        brows.lineCap = .round
        brows.opacity = 0
        badgeDot.fillColor = dangerColor.cgColor
        badgeText.alignmentMode = .center
        badgeText.foregroundColor = NSColor.white.cgColor
        badgeText.font = NSFont.systemFont(ofSize: 9.5, weight: .bold)
        badgeText.fontSize = 9.5

        setAccessibilityElement(true)
        setAccessibilityRole(.button)

        token = controller.observe { [weak self] _ in self?.refresh(animated: true) }
    }
    required init?(coder: NSCoder) { fatalError() }

    deinit {
        if let t = token { BudAvatarController.shared.remove(t) }
        blinkTimer?.invalidate()
        gazeTimer?.invalidate()
        if let m = monitor { NSEvent.removeMonitor(m) }
    }

    // ═════════ Cycle de vie ═════════

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil {
            window?.acceptsMouseMovedEvents = true
            startTimers()
            applyScale()
            refresh(animated: false)
        } else {
            stopTimers()
        }
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        applyScale()
        shownPixels = 0
        needsLayout = true
    }

    /// Tous les calques, masques compris, à la densité de l'écran :
    /// sinon formes et dégradés seraient rendus en 1× puis agrandis.
    private func applyScale() {
        let k = window?.backingScaleFactor ?? 2
        func walk(_ l: CALayer) {
            l.contentsScale = k
            if let m = l.mask { walk(m) }
            l.sublayers?.forEach(walk)
        }
        walk(root)
    }

    private func startTimers() {
        scheduleBlink()
        if gazeTimer == nil {
            let t = Timer(timeInterval: 1.0 / 20.0, repeats: true) { [weak self] _ in self?.trackCursor() }
            t.tolerance = 0.02
            RunLoop.main.add(t, forMode: .common)
            gazeTimer = t
        }
        // Le regard réagit tout de suite dans les fenêtres de BUD
        // (popover compris), sans attendre l'échantillonnage.
        if monitor == nil {
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged]) { [weak self] e in
                if let s = self, e.window != nil { s.trackCursor() }
                return e
            }
        }
    }

    private func stopTimers() {
        blinkTimer?.invalidate(); blinkTimer = nil
        gazeTimer?.invalidate(); gazeTimer = nil
        if let m = monitor { NSEvent.removeMonitor(m); monitor = nil }
    }

    // ═════════ Mise en page ═════════

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let b = bounds
        let S = min(b.width, b.height)
        let side = compact ? S * 0.98 : S * Self.bodyFraction
        let bottom = compact ? b.midY - side / 2 : b.midY - S / 2 + S * Self.footMargin
        let foot = Self.footAnchor
        let bodyBounds = CGRect(x: 0, y: 0, width: side, height: side)
        let pivot = CGPoint(x: 0.5, y: foot)
        jump.bounds = bodyBounds
        jump.anchorPoint = pivot
        jump.position = CGPoint(x: b.midX, y: bottom + side * foot)
        for l in [tilt, squash, breath] {
            l.bounds = bodyBounds
            l.anchorPoint = pivot
            l.position = CGPoint(x: side / 2, y: side * foot)
        }
        body.frame = bodyBounds
        // La toile 240 × 240 de la pose, à l'échelle du corps.
        canvas.bounds = CGRect(x: 0, y: 0, width: 240, height: 240)
        canvas.position = .zero
        canvas.transform = CATransform3DMakeScale(side / 240, side / 240, 1)
        brows.lineWidth = 3.4

        // Le halo, derrière le corps ; l'ombre, sous les pieds.
        let hs = S * 1.0
        halo.frame = CGRect(x: b.midX - hs / 2, y: bottom + side * 0.5 - hs / 2, width: hs, height: hs)
        halo.isHidden = compact || !showsHalo
        let sw = side * 0.46, sh = max(2, side * 0.07)
        footShadow.path = CGPath(ellipseIn: CGRect(x: b.midX - sw / 2, y: bottom + side * 0.035 - sh / 2, width: sw, height: sh),
                             transform: nil)
        footShadow.isHidden = compact
        CATransaction.commit()

        // Assez de pixels pour la taille réelle : la pose est réduite
        // proprement à cette taille (voir BudPose.image(forPixels:)).
        let px = side * (window?.backingScaleFactor ?? 2)
        if abs(px - shownPixels) > 6 { loadPose(shownPose, transition: false) }
        layoutBadge()
    }

    private func layoutBadge() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let show = badge > 0
        badgeDot.isHidden = !show
        badgeText.isHidden = !show
        if show {
            let d: CGFloat = compact ? 12 : 18
            let r = CGRect(x: bounds.maxX - d - (compact ? 0 : bounds.width * 0.06), y: bounds.maxY - d - 2, width: d, height: d)
            badgeDot.path = CGPath(ellipseIn: r, transform: nil)
            badgeText.string = badge > 9 ? "9+" : "\(badge)"
            badgeText.fontSize = compact ? 7.5 : 9.5
            badgeText.frame = CGRect(x: r.minX, y: r.minY + (compact ? 1 : 2.5), width: d, height: d - 3)
        }
        CATransaction.commit()
    }

    // ═════════ État ═════════

    /// L'état de cet avatar : celui de BUD, avec le survol local en plus.
    private var effective: (state: BudAvatarState, pose: String) {
        if let lp = localPose, lp.until > Date() { return (.hover, lp.pose) }
        let c = controller.current
        if hovering && (c.state == .idle || c.state == .sleep) && c.pose == c.state.pose {
            return (.hover, BudAvatarState.hover.pose)
        }
        return c
    }

    private func refresh(animated: Bool) {
        let (s, pose) = effective
        if s == .music, let d = controller.dance {
            setAccessibilityLabel("BUD, danse sur du \(d.style.label)")
        } else {
            setAccessibilityLabel("BUD, \(s.label)")
        }
        let danceChanged = s == .music && controller.danceVersion != shownDance
        if s == shownState && pose == shownPose && !danceChanged {
            if s == .dragTarget { trackCursor() }
            return
        }
        let old = shownState
        let poseChanged = pose != shownPose
        shownState = s
        if poseChanged { loadPose(pose, transition: animated && old != nil) }
        apply(s, from: old, animated: animated && old != nil)
    }

    private func loadPose(_ pose: String, transition: Bool) {
        guard !pose.isEmpty else { return }
        let side = min(bounds.width, bounds.height) * (compact ? 0.98 : Self.bodyFraction)
        let px = max(32, side * (window?.backingScaleFactor ?? 2))
        let img = BudPose(rawValue: pose)?.image(forPixels: px)
        let cg = img?.cgImage(forProposedRect: nil, context: nil, hints: nil)
        if transition && !reduce {
            let t = CATransition()
            t.type = .fade
            t.duration = 0.18
            body.add(t, forKey: "pose")
            canvas.add(t, forKey: "pose")
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        body.contents = cg
        if pose != shownPose || rigs.isEmpty != (BudAvatarEyes.eyes(for: pose, table: BudPose.eyeData) == nil) {
            rebuildEyes(for: pose)
        }
        CATransaction.commit()
        shownPose = pose
        shownPixels = px
    }

    private func rebuildEyes(for pose: String) {
        rigs.forEach { $0.root.removeFromSuperlayer() }
        rigs.removeAll()
        // Aux toutes petites tailles (aile du notch), les yeux peints
        // suffisent : un œil de deux pixels ne suit personne.
        guard !compact || min(bounds.width, bounds.height) >= 24,
              let eyes = BudAvatarEyes.eyes(for: pose, table: BudPose.eyeData) else {
            brows.path = nil
            return
        }
        let covered = BudAvatarEyes.covered.contains(pose)
        for e in eyes {
            let r = BudEyeRig(e, covered: covered)
            canvas.addSublayer(r.root)
            rigs.append(r)
        }
        brows.path = BudAvatarEyes.browsPath(eyes)
        brows.lineWidth = (eyes.first?.rx ?? 9) * 0.36
        applyScale()
        if let s = shownState {
            rigs.forEach {
                $0.setLid(lidRest(s), animated: false)
                $0.setPupil(s.pupil, open: s.eyeOpen)
                $0.setGaze(gaze)
            }
        }
    }

    /// Passe à un état : ressort d'entrée, puis les animations qui lui
    /// sont propres. Chaque état retire celles du précédent.
    private func apply(_ s: BudAvatarState, from old: BudAvatarState?, animated: Bool) {
        let motion = animated && !reduce
        for (l, keys) in [(jump, ["shake", "jump", "bob", "dance-bob", "dance-slide"]),
                          (tilt, ["sway", "nod", "dance-sway"]),
                          (breath, ["breath", "dance-squashY", "dance-squashX"]),
                          (halo, ["pulse", "dance-halo"])] as [(CALayer, [String])] {
            keys.forEach { l.removeAnimation(forKey: $0) }
        }
        rigs.forEach { $0.pupil.removeAnimation(forKey: "think"); $0.glints.removeAnimation(forKey: "think") }
        stopRipples()

        // Le regard s'ouvre, les pupilles se dilatent, les paupières se
        // posent — sur un ressort.
        CATransaction.begin()
        CATransaction.setAnimationDuration(motion ? 0.35 : 0)
        CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(controlPoints: 0.34, 1.4, 0.5, 1))
        for r in rigs {
            r.setPupil(s.pupil, open: s.eyeOpen)
        }
        brows.opacity = s == .alert ? 1 : 0
        // Tête penchée de la curiosité ; sinon droite (le regard ajoute
        // ensuite sa légère inclinaison).
        // À l'écoute, il tend l'oreille de l'autre côté.
        tilt.setValue(s == .curious ? 0.09 : (s == .listening ? -0.08 : 0), forKeyPath: "transform.rotation.z")
        CATransaction.commit()
        rigs.forEach { $0.setLid(lidRest(s), animated: animated) }

        // Le halo.
        CATransaction.begin()
        CATransaction.setAnimationDuration(animated ? 0.4 : 0)
        let danceHalo = s == .music ? controller.dance.map { $0.style.halo } : nil
        if let h = danceHalo ?? s.halo {
            let c = NSColor(srgbRed: h.0, green: h.1, blue: h.2, alpha: 1)
            let edge = s == .alert ? NSColor(srgbRed: 1, green: 0.27, blue: 0.23, alpha: 1) : c
            halo.colors = [c.withAlphaComponent(0.55).cgColor, edge.withAlphaComponent(0.2).cgColor,
                           edge.withAlphaComponent(0).cgColor]
            halo.locations = [0, 0.48, 1]
            halo.opacity = s == .curious ? 0.55 : 1
        } else {
            halo.opacity = 0
        }
        CATransaction.commit()

        // Respiration : continue, plus lente la nuit. Désynchronisée
        // d'un avatar à l'autre, pour ne pas respirer en chœur.
        let dancing = s == .music && controller.dance != nil
        if dancing { shownDance = controller.danceVersion }
        if !reduce && !dancing {
            let (period, amp) = s.breath
            let y = CABasicAnimation(keyPath: "transform.scale.y")
            y.fromValue = 1 - amp
            y.toValue = 1 + amp
            let x = CABasicAnimation(keyPath: "transform.scale.x")
            x.fromValue = 1 + amp * 0.45
            x.toValue = 1 - amp * 0.45
            let g = CAAnimationGroup()
            g.animations = [y, x]
            g.duration = period / 2
            g.autoreverses = true
            g.repeatCount = .infinity
            g.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            g.beginTime = CACurrentMediaTime() - Double.random(in: 0...period)
            breath.add(g, forKey: "breath")
        }

        if motion {
            enterSpring(strength: s == .alert || s == .dragTarget ? 1.4 : 1)
        }

        switch s {
        case .thinking:
            if !reduce {
                tilt.add(loop("transform.rotation.z", [-0.045, 0.045], 1.3), forKey: "sway")
                pulseHalo(period: 1.6, low: 0.45)
                // Le regard pensif : en haut à gauche, en haut à droite.
                for r in rigs {
                    let a = BudAvatarEyes.gazeOffset(r.eye, gx: -0.7, gy: 0.65)
                    let b = BudAvatarEyes.gazeOffset(r.eye, gx: 0.7, gy: 0.65)
                    let k = CAKeyframeAnimation(keyPath: "position")
                    k.values = [NSValue(point: a.pupil), NSValue(point: a.pupil), NSValue(point: b.pupil),
                                NSValue(point: b.pupil), NSValue(point: a.pupil)]
                    k.keyTimes = [0, 0.3, 0.45, 0.8, 0.95]
                    k.duration = 3.2
                    k.repeatCount = .infinity
                    k.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                    r.pupil.add(k, forKey: "think")
                }
            }
        case .alert:
            if !reduce {
                // Micro-secousse amortie, répétée toutes les 3 s tant que
                // l'alerte n'a pas été vue.
                let a = min(bounds.width, bounds.height) * 0.05
                let shake = CAKeyframeAnimation(keyPath: "position.x")
                shake.values = [0, -a, a, -0.7 * a, 0.7 * a, -0.4 * a, 0.4 * a, -0.15 * a, 0]
                shake.duration = 0.55
                shake.isAdditive = true
                let g = CAAnimationGroup()
                g.animations = [shake]
                g.duration = 3
                g.repeatCount = .infinity
                jump.add(g, forKey: "shake")
                pulseHalo(period: 0.9, low: 0.5)
            }
        case .success:
            if motion { hop(height: 0.20) }
        case .music:
            if !reduce {
                if let d = controller.dance {
                    startDance(d)
                } else {
                    // Sans rien savoir du morceau : un pas à deux temps.
                    tilt.add(loop("transform.rotation.z", [-0.07, 0.07], 0.5), forKey: "sway")
                    let bob = loop("position.y", [0, min(bounds.width, bounds.height) * 0.025], 0.25)
                    bob.isAdditive = true
                    jump.add(bob, forKey: "bob")
                    pulseHalo(period: 1.0, low: 0.4)
                }
            }
        case .dragTarget:
            if !reduce { pulseHalo(period: 0.55, low: 0.55, grow: true) }
        case .listening:
            // Le regard fixé de côté, vers ce qu'il écoute, et des ondes
            // qui partent de lui.
            CATransaction.begin()
            CATransaction.setAnimationDuration(0.3)
            rigs.forEach { $0.setGaze(CGPoint(x: 0.6, y: 0.3)) }
            CATransaction.commit()
            if !reduce {
                pulseHalo(period: 1.4, low: 0.5)
                startRipples()
            }
        case .curious, .hover, .idle, .sleep:
            break
        }
        scheduleBlink()
    }

    // ═════════ Ondes (écoute) ═════════

    private var ripples: [CAShapeLayer] = []

    /// Trois cercles qui s'élargissent et s'effacent, décalés d'un tiers
    /// de cycle : le son qui arrive.
    private func startRipples() {
        guard !compact else { return }
        if ripples.isEmpty {
            for _ in 0..<3 {
                let r = CAShapeLayer()
                r.fillColor = nil
                r.lineWidth = 1.6
                r.opacity = 0
                root.insertSublayer(r, above: halo)
                ripples.append(r)
            }
        }
        let f = halo.frame
        let c = NSColor(srgbRed: 0.36, green: 0.76, blue: 1, alpha: 0.75).cgColor
        let now = CACurrentMediaTime()
        for (i, r) in ripples.enumerated() {
            r.contentsScale = window?.backingScaleFactor ?? 2
            r.frame = f
            r.path = CGPath(ellipseIn: CGRect(x: 0, y: 0, width: f.width, height: f.height).insetBy(dx: f.width * 0.12, dy: f.height * 0.12),
                            transform: nil)
            r.strokeColor = c
            let sc = CABasicAnimation(keyPath: "transform.scale")
            sc.fromValue = 0.55
            sc.toValue = 1.05
            let op = CABasicAnimation(keyPath: "opacity")
            op.fromValue = 0.85
            op.toValue = 0
            let g = CAAnimationGroup()
            g.animations = [sc, op]
            g.duration = 1.8
            g.repeatCount = .infinity
            g.timingFunction = CAMediaTimingFunction(name: .easeOut)
            g.beginTime = r.convertTime(now + Double(i) * 0.6, from: nil)
            g.fillMode = .backwards
            r.add(g, forKey: "ripple")
        }
    }

    private func stopRipples() {
        ripples.forEach { $0.removeAnimation(forKey: "ripple"); $0.opacity = 0 }
    }

    /// Les paupières au repos ; en musique, fermées pour qui se laisse
    /// porter (reggae, classique, chill).
    private func lidRest(_ s: BudAvatarState) -> CGFloat {
        if s == .music, let d = controller.dance, d.style.eyesClosed { return 1 }
        return s.lidRest
    }

    /// La chorégraphie du style, au tempo du morceau. Chaque canal boucle
    /// sur son propre cycle ; tous partent de l'instant du premier temps,
    /// si bien qu'ils retombent ensemble sur les temps forts.
    private func startDance(_ d: BudAvatarController.Dance) {
        let S = min(bounds.width, bounds.height)
        for c in d.style.moves {
            let n = c.values.count
            guard n >= 2 else { continue }
            let times = (0..<n).map { NSNumber(value: Double($0) / Double(n - 1)) }
            func make(_ key: String, _ values: [Any], additive: Bool, on layer: CALayer) -> CAKeyframeAnimation {
                let a = CAKeyframeAnimation(keyPath: key)
                a.values = values
                a.keyTimes = times
                a.duration = c.duration(bpm: d.bpm)
                a.repeatCount = .infinity
                a.isAdditive = additive
                if c.sharp {
                    // Frappé : on part vite du temps, on y retombe net.
                    a.calculationMode = .linear
                    a.timingFunctions = (0..<(n - 1)).map { _ in CAMediaTimingFunction(controlPoints: 0.2, 0.7, 0.4, 1) }
                } else {
                    a.calculationMode = .cubic
                }
                a.beginTime = layer.convertTime(d.anchor, from: nil)
                return a
            }
            switch c.kind {
            case .sway:
                tilt.add(make("transform.rotation.z", c.values, additive: true, on: tilt), forKey: "dance-sway")
            case .bob:
                jump.add(make("position.y", c.values.map { $0 * S }, additive: true, on: jump), forKey: "dance-bob")
            case .slide:
                jump.add(make("position.x", c.values.map { $0 * S }, additive: true, on: jump), forKey: "dance-slide")
            case .squash:
                // Volume conservé : plus tassé, plus large.
                breath.add(make("transform.scale.y", c.values, additive: false, on: breath), forKey: "dance-squashY")
                breath.add(make("transform.scale.x", c.values.map { 1 + (1 - $0) * 0.6 }, additive: false, on: breath),
                           forKey: "dance-squashX")
            case .halo:
                halo.add(make("opacity", c.values.map { Float($0) }, additive: false, on: halo), forKey: "dance-halo")
            }
        }
    }

    private func loop(_ key: String, _ values: [CGFloat], _ half: CFTimeInterval) -> CABasicAnimation {
        let a = CABasicAnimation(keyPath: key)
        a.fromValue = values[0]
        a.toValue = values[1]
        a.duration = half
        a.autoreverses = true
        a.repeatCount = .infinity
        a.isAdditive = key.hasPrefix("transform.rotation")
        a.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        return a
    }

    private func pulseHalo(period: CFTimeInterval, low: Float, grow: Bool = false) {
        let o = CABasicAnimation(keyPath: "opacity")
        o.fromValue = low
        o.toValue = 1
        var anims: [CAAnimation] = [o]
        if grow {
            let s = CABasicAnimation(keyPath: "transform.scale")
            s.fromValue = 0.92
            s.toValue = 1.08
            anims.append(s)
        }
        let g = CAAnimationGroup()
        g.animations = anims
        g.duration = period / 2
        g.autoreverses = true
        g.repeatCount = .infinity
        g.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        halo.add(g, forKey: "pulse")
    }

    /// Le ressort d'entrée : un petit écrasement qui se détend, en
    /// conservant le volume (plus bas = plus large).
    private func enterSpring(strength: CGFloat) {
        let k = 0.07 * strength
        for (key, from) in [("transform.scale.y", 1 - k), ("transform.scale.x", 1 + k * 0.8)] {
            let a = CASpringAnimation(keyPath: key)
            a.fromValue = from
            a.toValue = 1
            a.mass = 1
            a.stiffness = 300
            a.damping = 11
            a.initialVelocity = 0
            a.duration = a.settlingDuration
            squash.add(a, forKey: key)
        }
    }

    /// Un saut joyeux : accroupi, envolé étiré, retombée écrasée, petit
    /// second rebond.
    private func hop(height: CGFloat) {
        let h = min(bounds.width, bounds.height) * height
        let y = CAKeyframeAnimation(keyPath: "position.y")
        y.values = [0, 0, h, 0, h * 0.28, 0]
        y.keyTimes = [0, 0.1, 0.36, 0.6, 0.76, 0.9]
        y.timingFunctions = [CAMediaTimingFunction(name: .linear), CAMediaTimingFunction(name: .easeOut),
                             CAMediaTimingFunction(name: .easeIn), CAMediaTimingFunction(name: .easeOut),
                             CAMediaTimingFunction(name: .easeIn)]
        y.isAdditive = true
        y.duration = 1.0
        jump.add(y, forKey: "jump")
        let sy = CAKeyframeAnimation(keyPath: "transform.scale.y")
        sy.values = [1, 0.86, 1.10, 1, 0.88, 1.04, 0.96, 1]
        sy.keyTimes = [0, 0.1, 0.2, 0.5, 0.6, 0.7, 0.8, 1]
        sy.duration = 1.0
        let sx = CAKeyframeAnimation(keyPath: "transform.scale.x")
        sx.values = [1, 1.1, 0.93, 1, 1.09, 0.97, 1.02, 1]
        sx.keyTimes = sy.keyTimes
        sx.duration = 1.0
        squash.add(sy, forKey: "hopY")
        squash.add(sx, forKey: "hopX")
        // L'ombre rétrécit quand BUD est en l'air.
        let sh = CAKeyframeAnimation(keyPath: "opacity")
        sh.values = [1, 1, 0.35, 1, 0.75, 1]
        sh.keyTimes = y.keyTimes
        sh.duration = 1.0
        footShadow.add(sh, forKey: "jump")
    }

    // ═════════ Clignements ═════════

    private func scheduleBlink() {
        blinkTimer?.invalidate()
        guard window != nil else { return }
        let t = Timer(timeInterval: Double.random(in: 3...6), repeats: false) { [weak self] _ in
            guard let s = self else { return }
            if let st = s.shownState, st.blinks, !s.rigs.isEmpty {
                s.rigs.forEach { $0.blink() }
                // Une fois sur cinq, deux clignements de suite.
                if Double.random(in: 0...1) < 0.2 { s.rigs.forEach { $0.blink(delay: 0.32) } }
            }
            s.scheduleBlink()
        }
        t.tolerance = 0.3
        RunLoop.main.add(t, forMode: .common)
        blinkTimer = t
    }

    // ═════════ Regard ═════════

    /// Le regard vise le fichier glissé, sinon le curseur ; borné, et
    /// adouci pour ne pas loucher quand le curseur passe tout près.
    private func trackCursor() {
        guard let w = window, w.isVisible, !isHiddenOrHasHiddenAncestor,
              w.occlusionState.contains(.visible), let s = shownState else { return }
        let target: NSPoint
        if s == .dragTarget, let p = controller.dragPoint {
            target = p
        } else {
            guard s.followsCursor else { return }
            let mouse = NSEvent.mouseLocation
            if !Self.followsGlobalCursor && !w.frame.contains(mouse) && !hovering {
                setGaze(.zero)
                return
            }
            target = mouse
        }
        let c = w.convertToScreen(convert(NSRect(x: bounds.midX, y: bounds.midY, width: 0, height: 0), to: nil)).origin
        let reach = max(140, min(bounds.width, bounds.height) * 5)
        let dx = (target.x - c.x) / reach, dy = (target.y - c.y) / reach
        setGaze(CGPoint(x: tanh(dx * 1.4), y: tanh(dy * 1.4)))
    }

    private func setGaze(_ g: CGPoint) {
        guard abs(g.x - gaze.x) > 0.01 || abs(g.y - gaze.y) > 0.01 else { return }
        gaze = g
        CATransaction.begin()
        CATransaction.setDisableActions(reduce)
        CATransaction.setAnimationDuration(0.14)
        if shownState != .thinking { rigs.forEach { $0.setGaze(g) } }
        // Le corps se penche un peu vers ce qu'il regarde.
        if let s = shownState, [.idle, .hover, .dragTarget, .music].contains(s), !reduce {
            let lean = -g.x * (s == .dragTarget ? 0.08 : 0.045)
            jump.setValue(lean, forKeyPath: "transform.rotation.z")
        }
        CATransaction.commit()
    }

    // ═════════ Souris ═════════

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach { removeTrackingArea($0) }
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .mouseMoved,
                                                               .activeAlways, .inVisibleRect],
                                       owner: self, userInfo: nil))
    }

    override func mouseEntered(with e: NSEvent) {
        hovering = true
        refresh(animated: true)
    }

    override func mouseExited(with e: NSEvent) {
        hovering = false
        refresh(animated: true)
    }

    override func mouseMoved(with e: NSEvent) { trackCursor() }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with e: NSEvent) {
        guard !reduce else { return }
        // On appuie : BUD se tasse sous le doigt.
        let a = CABasicAnimation(keyPath: "transform.scale")
        a.toValue = 0.9
        a.duration = 0.08
        a.fillMode = .forwards
        a.isRemovedOnCompletion = false
        squash.add(a, forKey: "press")
    }

    override func mouseUp(with e: NSEvent) {
        squash.removeAnimation(forKey: "press")
        react()
        // Une alerte cliquée est une alerte vue.
        if shownState == .alert { controller.acknowledgeAlert() }
        onClick?()
    }

    override func accessibilityPerformPress() -> Bool {
        react()
        onClick?()
        return true
    }

    // ═════════ Réactions ═════════

    /// Le rebond élastique du clic, et un clin d'œil.
    func react() {
        if !reduce {
            let a = CASpringAnimation(keyPath: "transform.scale")
            a.fromValue = 0.86
            a.toValue = 1
            a.mass = 0.8
            a.stiffness = 340
            a.damping = 9
            a.initialVelocity = 6
            a.duration = a.settlingDuration
            squash.add(a, forKey: "tap")
        }
        if let first = rigs.first {
            first.wink()
        } else if !reduce {
            hop(height: 0.10)
        }
    }

    /// Le salut : la pose « salut » un instant et un balancement.
    func wave() {
        localPose = ("salut", Date().addingTimeInterval(1.8))
        refresh(animated: true)
        if !reduce {
            let a = CAKeyframeAnimation(keyPath: "transform.rotation.z")
            a.values = [0, 0.08, -0.06, 0.06, -0.03, 0]
            a.duration = 1.2
            a.isAdditive = true
            tilt.add(a, forKey: "nod")
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.85) { [weak self] in
            self?.localPose = nil
            self?.refresh(animated: true)
        }
    }
}

extension BudPose {
    /// La table des yeux, pour l'avatar (lue une fois).
    static let eyeData: [String: [BudEye]] = {
        var t: [String: [BudEye]] = [:]
        for p in allCases { if let e = p.eyes { t[p.rawValue] = e } }
        return t
    }()
}
