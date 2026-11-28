import Cocoa
import QuartzCore

// ═══════════════════════════════════════════════════════════
//  Le panneau Météo, en bento
//
//      ┌──────────────────────────┬──────────────┐
//      │ ville · recherche        │ Vent         │
//      │                          ├──────────────┤
//      │   12°   (ciel animé)     │ Humidité     │
//      │ Éclaircies · 8° / 14°    ├──────────────┤
//      │                          │ UV · Pluie   │
//      ├──────────────────────────┴──────────────┤
//      │ courbe des 24 prochaines heures         │
//      ├─────────────────────────────────────────┤
//      │ 5 jours, barres de plage thermique      │
//      └─────────────────────────────────────────┘
//
//  Le ciel de la grande carte n'est plus redessiné image par
//  image : c'est un empilement de calques Core Animation —
//  dégradé, halo, émetteur de gouttes ou de flocons — que le
//  serveur de fenêtres anime seul. Le processeur de BUD ne
//  travaille qu'au changement de ciel.
//
//  La ville se choisit dans des suggestions Open-Meteo, avec
//  leurs coordonnées : une fois choisie, elle n'est plus
//  géocodée, et ne peut plus être « introuvable ».
// ═══════════════════════════════════════════════════════════

/// Une petite image blanche pour les particules de l'émetteur.
private func particle(_ w: CGFloat, _ h: CGFloat, round: Bool) -> CGImage? {
    let img = NSImage(size: NSSize(width: w, height: h))
    img.lockFocus()
    NSColor.white.setFill()
    let r = NSRect(x: 0, y: 0, width: w, height: h)
    if round { NSBezierPath(ovalIn: r).fill() }
    else { NSBezierPath(roundedRect: r, xRadius: w / 2, yRadius: w / 2).fill() }
    img.unlockFocus()
    var rect = r
    return img.cgImage(forProposedRect: &rect, context: nil, hints: nil)
}

// ─────────────────────────────────────────────────────────
//  Le ciel
// ─────────────────────────────────────────────────────────

final class AtmosphereView: NSView {
    private let gradient = CAGradientLayer()
    private let halo = CAGradientLayer()
    private let mist = CAGradientLayer()
    private let flash = CALayer()
    private let emitter = CAEmitterLayer()
    private var current: (WeatherScene, Bool)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        // Une vue qui héberge ses calques : AppKit ne les redessine pas.
        layer = CALayer()
        wantsLayer = true
        layer?.cornerRadius = 22
        layer?.masksToBounds = true
        for l in [gradient, halo, mist, emitter, flash] as [CALayer] { layer?.addSublayer(l) }
        halo.type = .radial
        mist.type = .radial
        flash.backgroundColor = NSColor.white.cgColor
        flash.opacity = 0
        layoutLayers()
    }
    required init?(coder: NSCoder) { fatalError() }

    // Une vue qui héberge ses calques ne reçoit pas toujours `layout()` :
    // on cale les calques à chaque changement de taille, explicitement.
    override func setFrameSize(_ s: NSSize) {
        super.setFrameSize(s)
        layoutLayers()
    }
    override func layout() {
        super.layout()
        layoutLayers()
    }

    private func layoutLayers() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        gradient.frame = bounds
        flash.frame = bounds
        emitter.frame = bounds
        let s = min(bounds.width, bounds.height) * 1.1
        halo.frame = NSRect(x: bounds.maxX - s * 0.75, y: bounds.maxY - s * 0.72, width: s, height: s)
        mist.frame = NSRect(x: -bounds.width * 0.3, y: 0, width: bounds.width * 1.6, height: bounds.height * 0.7)
        placeEmitter()
        CATransaction.commit()
    }

    /// Les étoiles naissent sur tout le ciel ; la pluie et la neige tombent
    /// d'une ligne au-dessus du bord haut.
    private func placeEmitter() {
        if emitter.emitterShape == .rectangle {
            emitter.emitterPosition = CGPoint(x: bounds.midX, y: bounds.midY + bounds.height * 0.2)
            emitter.emitterSize = CGSize(width: bounds.width, height: bounds.height * 0.6)
        } else {
            emitter.emitterPosition = CGPoint(x: bounds.midX, y: bounds.maxY + 8)
            emitter.emitterSize = CGSize(width: bounds.width * 1.2, height: 1)
        }
    }

    private func c(_ r: Int, _ g: Int, _ b: Int) -> CGColor {
        NSColor(srgbRed: CGFloat(r) / 255, green: CGFloat(g) / 255, blue: CGFloat(b) / 255, alpha: 1).cgColor
    }

    /// Ne refait les calques que si le ciel a changé.
    func show(_ cond: WeatherCondition) {
        let key = (cond.scene, cond.isDay)
        if let k = current, k.0 == key.0, k.1 == key.1 { return }
        current = key
        let day = cond.isDay
        CATransaction.begin()
        CATransaction.setAnimationDuration(0.8)

        // Les dégradés : le haut d'abord, puis le bas du ciel.
        let colors: [CGColor]
        switch cond.scene {
        case .clear:   colors = day ? [c(36, 110, 214), c(92, 166, 238), c(150, 200, 245)] : [c(6, 12, 34), c(18, 32, 72), c(40, 58, 104)]
        case .partly:  colors = day ? [c(56, 120, 200), c(118, 166, 220), c(170, 200, 232)] : [c(12, 20, 44), c(30, 44, 82), c(52, 66, 104)]
        case .cloudy:  colors = day ? [c(92, 112, 138), c(132, 150, 172), c(168, 182, 198)] : [c(24, 30, 44), c(44, 52, 68), c(64, 72, 90)]
        case .fog:     colors = day ? [c(140, 148, 160), c(170, 176, 184), c(196, 200, 206)] : [c(40, 44, 52), c(58, 62, 72), c(76, 80, 90)]
        case .drizzle, .rain:
                       colors = day ? [c(52, 70, 96), c(84, 104, 130), c(116, 134, 156)] : [c(14, 20, 32), c(30, 40, 56), c(48, 58, 76)]
        case .snow:    colors = day ? [c(110, 132, 164), c(160, 180, 206), c(210, 222, 236)] : [c(26, 34, 54), c(56, 68, 96), c(90, 104, 132)]
        case .storm:   colors = day ? [c(34, 36, 58), c(62, 64, 92), c(92, 94, 122)] : [c(10, 10, 22), c(28, 26, 48), c(46, 44, 68)]
        }
        gradient.colors = colors
        gradient.startPoint = CGPoint(x: 0.5, y: 1)
        gradient.endPoint = CGPoint(x: 0.5, y: 0)

        // Le halo : soleil chaud le jour, lune pâle la nuit, absent sous les
        // nuages épais.
        halo.removeAllAnimations()
        switch (cond.scene, day) {
        case (.clear, true), (.partly, true):
            halo.colors = [NSColor(srgbRed: 1, green: 0.88, blue: 0.55, alpha: 0.75).cgColor,
                           NSColor(srgbRed: 1, green: 0.80, blue: 0.40, alpha: 0).cgColor]
            halo.opacity = cond.scene == .clear ? 1 : 0.6
        case (.clear, false), (.partly, false):
            halo.colors = [NSColor(white: 1, alpha: 0.35).cgColor, NSColor(white: 1, alpha: 0).cgColor]
            halo.opacity = 0.7
        default:
            halo.opacity = 0
        }
        halo.startPoint = CGPoint(x: 0.5, y: 0.5)
        halo.endPoint = CGPoint(x: 1, y: 1)
        if halo.opacity > 0 {
            let breathe = CABasicAnimation(keyPath: "transform.scale")
            breathe.fromValue = 0.94
            breathe.toValue = 1.06
            breathe.duration = 4.5
            breathe.autoreverses = true
            breathe.repeatCount = .infinity
            breathe.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            halo.add(breathe, forKey: "breathe")
        }

        // La brume : un voile qui dérive lentement.
        mist.removeAllAnimations()
        mist.colors = [NSColor(white: 1, alpha: 0.30).cgColor, NSColor(white: 1, alpha: 0).cgColor]
        mist.startPoint = CGPoint(x: 0.5, y: 0.3)
        mist.endPoint = CGPoint(x: 1, y: 1)
        mist.opacity = cond.scene == .fog ? 1 : (cond.scene == .cloudy ? 0.45 : 0)
        if mist.opacity > 0 {
            let drift = CABasicAnimation(keyPath: "transform.translation.x")
            drift.fromValue = -30
            drift.toValue = 30
            drift.duration = 18
            drift.autoreverses = true
            drift.repeatCount = .infinity
            mist.add(drift, forKey: "drift")
        }

        // Les particules.
        emitter.emitterShape = .line
        emitter.emitterMode = .outline
        var cells: [CAEmitterCell] = []
        switch cond.scene {
        case .drizzle, .rain, .storm:
            let d = CAEmitterCell()
            d.contents = particle(2, 16, round: false)
            d.birthRate = Float(cond.scene == .drizzle ? 50 : 140 * cond.intensity)
            d.lifetime = 1.6
            d.velocity = cond.scene == .drizzle ? 260 : 380
            d.velocityRange = 60
            d.emissionLongitude = -.pi / 2 - 0.12
            d.scale = 0.6
            d.scaleRange = 0.3
            d.alphaRange = 0.3
            d.color = NSColor(srgbRed: 0.85, green: 0.92, blue: 1, alpha: 0.55).cgColor
            cells.append(d)
        case .snow:
            let f = CAEmitterCell()
            f.contents = particle(7, 7, round: true)
            f.birthRate = Float(30 * cond.intensity)
            f.lifetime = 9
            f.velocity = 32
            f.velocityRange = 12
            f.emissionLongitude = -.pi / 2
            f.emissionRange = 0.5
            f.xAcceleration = 4
            f.scale = 0.7
            f.scaleRange = 0.4
            f.alphaRange = 0.4
            f.color = NSColor(white: 1, alpha: 0.9).cgColor
            cells.append(f)
        case .clear where !day, .partly where !day:
            // Des étoiles qui naissent et s'éteignent, sur tout le ciel.
            emitter.emitterShape = .rectangle
            emitter.emitterMode = .surface
            let st = CAEmitterCell()
            st.contents = particle(3, 3, round: true)
            st.birthRate = 6
            st.lifetime = 5
            st.lifetimeRange = 2
            st.velocity = 0
            st.scale = 0.7
            st.scaleRange = 0.5
            st.alphaSpeed = -0.18
            st.color = NSColor(white: 1, alpha: 0.9).cgColor
            cells.append(st)
        default:
            break
        }
        emitter.emitterCells = cells
        placeEmitter()

        // L'orage : un éclair qui blanchit le ciel, deux fois en sept secondes.
        flash.removeAllAnimations()
        if cond.scene == .storm {
            let k = CAKeyframeAnimation(keyPath: "opacity")
            k.values = [0, 0, 0.55, 0, 0.3, 0, 0]
            k.keyTimes = [0, 0.55, 0.57, 0.60, 0.62, 0.66, 1]
            k.duration = 7
            k.repeatCount = .infinity
            flash.add(k, forKey: "bolt")
        }
        CATransaction.commit()
    }
}

// ─────────────────────────────────────────────────────────
//  La courbe des 24 heures
// ─────────────────────────────────────────────────────────

final class TemperatureCurveView: NSView {
    var hours: [WeatherHour] = [] { didSet { needsDisplay = true } }
    private var hoverX: CGFloat?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach { removeTrackingArea($0) }
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                       owner: self, userInfo: nil))
    }
    override func mouseMoved(with e: NSEvent) { hoverX = convert(e.locationInWindow, from: nil).x; needsDisplay = true }
    override func mouseExited(with e: NSEvent) { hoverX = nil; needsDisplay = true }

    override func draw(_ dirty: NSRect) {
        let b = bounds
        glassCard(b)
        drawString("24 PROCHAINES HEURES", in: NSRect(x: 16, y: b.maxY - 24, width: 220, height: 14),
                   size: 9.5, weight: .bold, color: TH.dim(0.5))
        let h = Array(hours.prefix(25))
        guard h.count >= 2 else {
            drawString("Pas de prévision horaire.", in: NSRect(x: 0, y: b.midY - 8, width: b.width, height: 16),
                       size: 12, weight: .medium, color: TH.dim(0.45), align: .center)
            return
        }
        let plot = NSRect(x: 22, y: 38, width: b.width - 44, height: b.height - 92)
        let lo = h.map { $0.temp }.min()!, hi = h.map { $0.temp }.max()!
        let span = max(2, hi - lo)
        let step = plot.width / CGFloat(h.count - 1)
        let pts = h.enumerated().map { i, x in
            NSPoint(x: plot.minX + CGFloat(i) * step,
                    y: plot.minY + plot.height * CGFloat((x.temp - lo) / span))
        }

        // Catmull-Rom vers Bézier : une courbe qui passe par chaque heure
        // sans les angles d'une ligne brisée.
        let path = NSBezierPath()
        path.move(to: pts[0])
        for i in 0..<pts.count - 1 {
            let p0 = pts[max(0, i - 1)], p1 = pts[i], p2 = pts[i + 1], p3 = pts[min(pts.count - 1, i + 2)]
            let c1 = NSPoint(x: p1.x + (p2.x - p0.x) / 6, y: p1.y + (p2.y - p0.y) / 6)
            let c2 = NSPoint(x: p2.x - (p3.x - p1.x) / 6, y: p2.y - (p3.y - p1.y) / 6)
            path.curve(to: p2, controlPoint1: c1, controlPoint2: c2)
        }

        // Le dégradé sous la courbe, de la couleur de la chaleur du jour.
        let warm = weatherTempColor(hi), cool = weatherTempColor(lo)
        if let area = path.copy() as? NSBezierPath {
            area.line(to: NSPoint(x: pts.last!.x, y: plot.minY - 6))
            area.line(to: NSPoint(x: pts[0].x, y: plot.minY - 6))
            area.close()
            NSGradient(colors: [warm.withAlphaComponent(0.42), cool.withAlphaComponent(0.04)])?.draw(in: area, angle: -90)
        }
        // Le trait : la couleur de la moyenne, avec un liseré clair dessous
        // qui le détache du dégradé.
        path.lineWidth = 4
        path.lineCapStyle = .round
        NSColor.white.withAlphaComponent(TH.dark ? 0.10 : 0.5).setStroke()
        path.stroke()
        path.lineWidth = 2.4
        weatherTempColor((lo + hi) / 2).setStroke()
        path.stroke()

        // Les heures, une sur trois, avec leur ciel ; la pluie en petites
        // barres bleues quand elle est probable.
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "fr_FR")
        fmt.dateFormat = "HH"
        for (i, x) in h.enumerated() {
            if let r = x.rain, r >= 10 {
                let bh = CGFloat(r) / 100 * 14
                NSColor(srgbRed: 0.45, green: 0.72, blue: 1, alpha: 0.55).setFill()
                NSBezierPath(roundedRect: NSRect(x: pts[i].x - 2, y: 22, width: 4, height: bh), xRadius: 1.5, yRadius: 1.5).fill()
            }
            guard i % 3 == 0 else { continue }
            drawString(i == 0 ? "Maint." : fmt.string(from: x.time) + " h",
                       in: NSRect(x: pts[i].x - 22, y: 6, width: 44, height: 13),
                       size: 9.5, weight: .semibold, color: TH.dim(0.6), align: .center)
            drawWeatherSymbol(WeatherCondition(code: x.code, isDay: x.isDay).symbol,
                              center: NSPoint(x: pts[i].x, y: b.maxY - 44), size: 11)
        }
        // Le maximum et le minimum, écrits là où ils tombent.
        if let iMax = h.indices.max(by: { h[$0].temp < h[$1].temp }),
           let iMin = h.indices.min(by: { h[$0].temp < h[$1].temp }) {
            for (i, above) in [(iMax, true), (iMin, false)] {
                drawString("\(Int(h[i].temp.rounded()))°",
                           in: NSRect(x: pts[i].x - 16, y: pts[i].y + (above ? 6 : -19), width: 32, height: 13),
                           size: 10, weight: .bold, color: TH.text, align: .center)
            }
        }

        // Maintenant : un point lumineux, placé à la minute près.
        let now = Date()
        let offset = CGFloat(now.timeIntervalSince(h[0].time) / 3600)
        let fx = min(CGFloat(h.count - 1), max(0, offset))
        let i0 = Int(fx), i1 = min(h.count - 1, i0 + 1), f = fx - CGFloat(i0)
        let np = NSPoint(x: pts[i0].x + (pts[i1].x - pts[i0].x) * f, y: pts[i0].y + (pts[i1].y - pts[i0].y) * f)
        NSGradient(colors: [warm.withAlphaComponent(0.55), warm.withAlphaComponent(0)])?
            .draw(in: NSRect(x: np.x - 12, y: np.y - 12, width: 24, height: 24), relativeCenterPosition: .zero)
        NSColor.white.setFill()
        NSBezierPath(ovalIn: NSRect(x: np.x - 4, y: np.y - 4, width: 8, height: 8)).fill()

        // Au survol : l'heure et la température sous le pointeur.
        if let hx = hoverX, plot.insetBy(dx: -6, dy: 0).contains(NSPoint(x: hx, y: plot.midY)) {
            let i = max(0, min(h.count - 1, Int(((hx - plot.minX) / step).rounded())))
            TH.fill(0.25).setFill()
            NSRect(x: pts[i].x - 0.5, y: plot.minY - 6, width: 1, height: plot.height + 12).fill()
            let label = "\(fmt.string(from: h[i].time)) h · \(Int(h[i].temp.rounded()))°" + (h[i].rain.map { $0 >= 10 ? " · \($0) %" : "" } ?? "")
            let w = textWidth(label, size: 10.5, weight: .bold) + 16
            let bx = min(max(plot.minX, pts[i].x - w / 2), plot.maxX - w)
            let tip = NSRect(x: bx, y: b.maxY - 30, width: w, height: 18)
            TH.fill(0.16).setFill()
            capsule(tip).fill()
            drawString(label, in: tip.insetBy(dx: 8, dy: 2), size: 10.5, weight: .bold, color: TH.text, align: .center)
        }
    }
}

/// Le verre commun des cartes du bento.
func glassCard(_ r: NSRect, radius: CGFloat = 18) {
    let p = NSBezierPath(roundedRect: r.insetBy(dx: 0.5, dy: 0.5), xRadius: radius, yRadius: radius)
    TH.fill(TH.dark ? 0.06 : 0.05).setFill()
    p.fill()
    TH.fill(0.10).setStroke()
    p.lineWidth = 0.8
    p.stroke()
}

// ─────────────────────────────────────────────────────────
//  Les cinq jours
// ─────────────────────────────────────────────────────────

final class FiveDayView: NSView {
    var days: [WeatherDay] = [] { didSet { needsDisplay = true } }
    var now: Double?

    override func draw(_ dirty: NSRect) {
        let b = bounds
        glassCard(b)
        let d = Array(days.prefix(5))
        guard !d.isEmpty else { return }
        let lo = d.map { $0.tmin }.min()!, hi = d.map { $0.tmax }.max()!
        let span = max(1, hi - lo)
        let rowH = (b.height - 12) / CGFloat(d.count)
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "fr_FR")
        fmt.dateFormat = "EEE"
        let barX = b.minX + 196, barW = b.width - 196 - 66
        for (i, day) in d.enumerated() {
            let mid = b.maxY - 6 - rowH * (CGFloat(i) + 0.5)
            if i > 0 {
                TH.fill(0.07).setFill()
                NSRect(x: 16, y: mid + rowH / 2, width: b.width - 32, height: 0.5).fill()
            }
            drawString(i == 0 ? "Aujourd'hui" : fmt.string(from: day.date).capitalized,
                       in: NSRect(x: 16, y: mid - 8, width: 92, height: 16), size: 12.5, weight: .semibold, color: TH.text)
            drawWeatherSymbol(WeatherCondition(code: day.code, isDay: true).symbol,
                              center: NSPoint(x: 120, y: mid), size: 13)
            if day.rain >= 20 {
                drawString("\(day.rain) %", in: NSRect(x: 134, y: mid - 7, width: 38, height: 14), size: 10, weight: .bold,
                           color: NSColor(srgbRed: 0.40, green: 0.70, blue: 1, alpha: 1))
            }
            drawString("\(Int(day.tmin.rounded()))°", in: NSRect(x: barX - 40, y: mid - 8, width: 32, height: 16),
                       size: 12.5, weight: .medium, color: TH.dim(0.55), align: .right)
            drawString("\(Int(day.tmax.rounded()))°", in: NSRect(x: barX + barW + 8, y: mid - 8, width: 36, height: 16),
                       size: 12.5, weight: .bold, color: TH.text)
            let track = NSRect(x: barX, y: mid - 2.5, width: barW, height: 5)
            TH.fill(0.12).setFill()
            capsule(track).fill()
            let x0 = barX + barW * CGFloat((day.tmin - lo) / span)
            let x1 = barX + barW * CGFloat((day.tmax - lo) / span)
            NSGraphicsContext.current?.saveGraphicsState()
            capsule(NSRect(x: x0, y: track.minY, width: max(6, x1 - x0), height: 5)).addClip()
            // Le dégradé est celui des cinq jours : un jour froid est bleu.
            NSGradient(colors: [weatherTempColor(lo), weatherTempColor((lo + hi) / 2), weatherTempColor(hi)])?
                .draw(in: track, angle: 0)
            NSGraphicsContext.current?.restoreGraphicsState()
            if i == 0, let t = now {
                let xn = barX + barW * CGFloat(max(0, min(1, (t - lo) / span)))
                NSColor.black.withAlphaComponent(0.35).setFill()
                NSBezierPath(ovalIn: NSRect(x: xn - 4.5, y: mid - 4.5, width: 9, height: 9)).fill()
                NSColor.white.setFill()
                NSBezierPath(ovalIn: NSRect(x: xn - 3, y: mid - 3, width: 6, height: 6)).fill()
            }
        }
    }
}

// ─────────────────────────────────────────────────────────
//  Les micro-tuiles
// ─────────────────────────────────────────────────────────

final class WeatherTileView: NSView {
    var icon = "wind", title = "", value = "", detail = ""
    var tint: NSColor = TH.accent
    /// Une flèche orientée — la direction du vent —, en degrés d'où il vient.
    var arrow: Int?
    /// Une jauge 0…1 sous la valeur (humidité, UV).
    var gauge: CGFloat?

    override func draw(_ dirty: NSRect) {
        let b = bounds
        glassCard(b, radius: 16)
        drawSymbol(icon, center: NSPoint(x: 22, y: b.maxY - 20), size: 10, weight: .bold, color: tint)
        drawString(title, in: NSRect(x: 34, y: b.maxY - 27, width: b.width - 40, height: 13),
                   size: 9.5, weight: .bold, color: TH.dim(0.5))
        drawString(value, in: NSRect(x: 14, y: b.minY + 22, width: b.width - 60, height: 26),
                   size: 20, weight: .semibold, color: TH.text)
        drawString(detail, in: NSRect(x: 14, y: b.minY + 7, width: b.width - 22, height: 14),
                   size: 10, weight: .medium, color: TH.dim(0.55))
        if let a = arrow, let ctx = NSGraphicsContext.current?.cgContext {
            // Le vent « vient de » : la flèche pointe là où il va.
            let c = NSPoint(x: b.maxX - 28, y: b.minY + 32)
            TH.fill(0.10).setFill()
            NSBezierPath(ovalIn: NSRect(x: c.x - 15, y: c.y - 15, width: 30, height: 30)).fill()
            ctx.saveGState()
            ctx.translateBy(x: c.x, y: c.y)
            ctx.rotate(by: -CGFloat(a + 180) * .pi / 180)
            drawSymbol("location.north.fill", center: .zero, size: 11, weight: .bold, color: tint)
            ctx.restoreGState()
        }
        if let g = gauge {
            let track = NSRect(x: b.maxX - 50, y: b.minY + 30, width: 36, height: 4)
            TH.fill(0.12).setFill()
            capsule(track).fill()
            tint.setFill()
            capsule(NSRect(x: track.minX, y: track.minY, width: max(4, track.width * min(1, g)), height: 4)).fill()
        }
    }
}

// ─────────────────────────────────────────────────────────
//  Les suggestions de villes
// ─────────────────────────────────────────────────────────

final class PlaceSuggestionsView: NSView {
    var places: [WeatherPlace] = [] { didSet { highlighted = places.isEmpty ? -1 : 0; needsDisplay = true } }
    var highlighted = -1 { didSet { needsDisplay = true } }
    var onPick: ((WeatherPlace) -> Void)?
    static let rowH: CGFloat = 36

    override var isFlipped: Bool { true }
    override func mouseMoved(with e: NSEvent) {
        let p = convert(e.locationInWindow, from: nil)
        highlighted = max(0, min(places.count - 1, Int((p.y - 4) / PlaceSuggestionsView.rowH)))
    }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach { removeTrackingArea($0) }
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseMoved, .activeAlways, .inVisibleRect], owner: self, userInfo: nil))
    }
    override func mouseUp(with e: NSEvent) {
        let p = convert(e.locationInWindow, from: nil)
        let i = Int((p.y - 4) / PlaceSuggestionsView.rowH)
        if places.indices.contains(i) { onPick?(places[i]) }
    }

    override func draw(_ dirty: NSRect) {
        let r = bounds.insetBy(dx: 0.5, dy: 0.5)
        let p = NSBezierPath(roundedRect: r, xRadius: 14, yRadius: 14)
        (TH.dark ? NSColor(calibratedWhite: 0.12, alpha: 0.97) : NSColor(calibratedWhite: 0.99, alpha: 0.98)).setFill()
        p.fill()
        TH.fill(0.18).setStroke()
        p.stroke()
        for (i, pl) in places.enumerated() {
            let row = NSRect(x: 4, y: 4 + CGFloat(i) * PlaceSuggestionsView.rowH, width: bounds.width - 8, height: PlaceSuggestionsView.rowH)
            if i == highlighted {
                TH.accent.withAlphaComponent(0.18).setFill()
                NSBezierPath(roundedRect: row, xRadius: 10, yRadius: 10).fill()
            }
            drawSymbol("mappin.circle.fill", center: NSPoint(x: row.minX + 16, y: row.midY), size: 12, weight: .semibold, color: TH.accent)
            // Vue retournée : drawString travaille en coordonnées de la vue.
            drawString(pl.name, in: NSRect(x: row.minX + 32, y: row.minY + 3, width: row.width - 40, height: 16),
                       size: 12.5, weight: .semibold, color: TH.text)
            drawString(pl.subtitle, in: NSRect(x: row.minX + 32, y: row.minY + 18, width: row.width - 40, height: 14),
                       size: 10.5, weight: .medium, color: TH.dim(0.55))
        }
    }
}

// ═══════════════════════════════════════════════════════════
//  Le panneau
// ═══════════════════════════════════════════════════════════

final class WeatherPanelView: NSView, NSSearchFieldDelegate {
    private let hero = NSView()
    private let sky = AtmosphereView(frame: .zero)
    private let heroText = HeroText()
    private let search = NSSearchField()
    private let suggestions = PlaceSuggestionsView()
    private let curve = TemperatureCurveView()
    private let five = FiveDayView()
    private let wind = WeatherTileView(), humid = WeatherTileView(), uvRain = WeatherTileView()
    private let footer = NSTextField(labelWithString: "")
    private var debounce: DispatchWorkItem?
    private var searchSeq = 0

    /// Une ville choisie dans les suggestions, coordonnées comprises.
    var onPlace: ((WeatherPlace) -> Void)?
    var onRefresh: (() -> Void)?
    /// La température d'un capteur extérieur de la maison, s'il y en a un.
    var outdoorSensor: () -> (temp: Double, source: String)? = { nil }

    override init(frame: NSRect) {
        super.init(frame: frame)
        let W = frame.width, H = frame.height
        let gap: CGFloat = 10
        let heroW = (W - gap) * 0.64, heroH: CGFloat = 250

        hero.frame = NSRect(x: 0, y: H - heroH, width: heroW, height: heroH)
        sky.frame = hero.bounds
        sky.autoresizingMask = [.width, .height]
        hero.addSubview(sky)
        heroText.frame = hero.bounds
        heroText.autoresizingMask = [.width, .height]
        hero.addSubview(heroText)
        addSubview(hero)

        search.frame = NSRect(x: 14, y: heroH - 40, width: min(230, heroW - 70), height: 26)
        search.placeholderString = "Chercher une ville"
        search.delegate = self
        search.sendsSearchStringImmediately = false
        search.sendsWholeSearchString = false
        search.font = NSFont.systemFont(ofSize: 12)
        search.appearance = NSAppearance(named: .darkAqua)
        hero.addSubview(search)

        let refresh = GlassButton(frame: NSRect(x: heroW - 44, y: heroH - 42, width: 30, height: 28),
                                  title: "", icon: "arrow.clockwise", compact: true)
        refresh.toolTip = "Relever maintenant"
        refresh.onClick = { [weak self] _ in self?.onRefresh?() }
        hero.addSubview(refresh)

        let tx = heroW + gap, tw = W - tx
        let th = (heroH - 2 * gap) / 3
        for (i, t) in [wind, humid, uvRain].enumerated() {
            t.frame = NSRect(x: tx, y: H - th * CGFloat(i + 1) - gap * CGFloat(i), width: tw, height: th)
            addSubview(t)
        }
        curve.frame = NSRect(x: 0, y: H - heroH - gap - 136, width: W, height: 136)
        addSubview(curve)
        five.frame = NSRect(x: 0, y: 20, width: W, height: curve.frame.minY - gap - 20)
        addSubview(five)

        footer.frame = NSRect(x: 2, y: 0, width: W, height: 14)
        footer.font = NSFont.systemFont(ofSize: 9.5, weight: .medium)
        footer.textColor = TH.dim(0.45)
        addSubview(footer)

        suggestions.isHidden = true
        suggestions.onPick = { [weak self] p in self?.pick(p) }
        addSubview(suggestions)
    }
    required init?(coder: NSCoder) { fatalError() }

    // ── Données ──

    func apply(_ r: WeatherReport?, city: String, trouble: String) {
        if search.currentEditor() == nil { search.stringValue = "" }
        heroText.report = r
        heroText.trouble = trouble
        heroText.sensor = outdoorSensor()
        heroText.needsDisplay = true
        guard let r = r else {
            footer.stringValue = trouble.isEmpty ? "Relevé en cours…" : trouble
            return
        }
        sky.show(r.condition)
        curve.hours = r.hours
        five.days = r.days
        five.now = r.temp

        let dirs = ["N", "NE", "E", "SE", "S", "SO", "O", "NO"]
        wind.icon = "wind"; wind.title = "VENT"; wind.tint = NSColor(srgbRed: 0.45, green: 0.78, blue: 1, alpha: 1)
        wind.value = "\(Int(r.wind.rounded())) km/h"
        wind.detail = [r.windDir.map { "de " + dirs[Int((Double($0) / 45).rounded()) % 8] },
                       r.gusts.map { "rafales \(Int($0.rounded()))" }].compactMap { $0 }.joined(separator: " · ")
        wind.arrow = r.windDir

        humid.icon = "humidity.fill"; humid.title = "HUMIDITÉ"; humid.tint = NSColor(srgbRed: 0.38, green: 0.82, blue: 0.95, alpha: 1)
        humid.value = "\(r.humidity) %"
        humid.detail = "Ressenti \(Int(r.feels.rounded()))°"
        humid.gauge = CGFloat(r.humidity) / 100

        let uvNow = r.hours.first?.uv ?? r.days.first?.uv
        let rainNext = r.hours.prefix(3).compactMap { $0.rain }.max()
        uvRain.icon = "sun.max.fill"; uvRain.title = "UV · PLUIE"
        uvRain.tint = NSColor(srgbRed: 1, green: 0.75, blue: 0.3, alpha: 1)
        if let uv = uvNow {
            let level = uv < 3 ? "faible" : uv < 6 ? "modéré" : uv < 8 ? "élevé" : uv < 11 ? "très élevé" : "extrême"
            uvRain.value = "UV \(Int(uv.rounded()))"
            uvRain.gauge = CGFloat(min(11, uv) / 11)
            uvRain.detail = level + (rainNext.map { " · pluie \($0) % sous 3 h" } ?? "")
        } else {
            uvRain.value = rainNext.map { "\($0) %" } ?? "—"
            uvRain.gauge = nil
            uvRain.detail = "Pluie sous 3 h" + (r.precipitation.map { $0 > 0 ? " · \(String(format: "%.1f", $0)) mm" : "" } ?? "")
        }
        [wind, humid, uvRain].forEach { $0.needsDisplay = true }

        let ago = Int(Date().timeIntervalSince(r.fetchedAt) / 60)
        let when = ago < 1 ? "à l'instant" : (ago < 60 ? "il y a \(ago) min" : "il y a \(ago / 60) h")
        footer.stringValue = "Données Open-Meteo · CC BY 4.0 · relevé \(when)" + (trouble.isEmpty ? "" : " · \(trouble)")
        footer.textColor = trouble.isEmpty ? TH.dim(0.45) : dangerColor
    }

    // ── La recherche ──

    func controlTextDidChange(_ n: Notification) {
        debounce?.cancel()
        let q = search.stringValue
        guard q.trimmingCharacters(in: .whitespaces).count >= 2 else { hideSuggestions(); return }
        // On attend que la frappe se pose : une requête par mot, pas par lettre.
        let w = DispatchWorkItem { [weak self] in self?.lookup(q, pickFirst: false) }
        debounce = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: w)
    }

    private func lookup(_ q: String, pickFirst: Bool) {
        searchSeq += 1
        let seq = searchSeq
        WeatherService.shared.search(q) { [weak self] list, err in
            // Une réponse plus ancienne que la dernière frappe est ignorée.
            guard let s = self, seq == s.searchSeq else { return }
            if pickFirst, let first = list.first { s.pick(first); return }
            if list.isEmpty {
                s.hideSuggestions()
                s.footer.stringValue = err.map { "Recherche impossible : \($0)" } ?? "Aucune ville trouvée pour « \(q) »."
                s.footer.textColor = warnColor
                return
            }
            s.showSuggestions(list)
        }
    }

    private func showSuggestions(_ list: [WeatherPlace]) {
        let f = search.convert(search.bounds, to: self)
        let h = CGFloat(list.count) * PlaceSuggestionsView.rowH + 8
        suggestions.frame = NSRect(x: f.minX, y: f.minY - h - 4, width: max(f.width, 260), height: h)
        suggestions.places = list
        suggestions.isHidden = false
        // Toujours au-dessus des cartes.
        addSubview(suggestions, positioned: .above, relativeTo: nil)
    }

    private func hideSuggestions() { suggestions.isHidden = true; suggestions.places = [] }

    private func pick(_ p: WeatherPlace) {
        hideSuggestions()
        search.stringValue = ""
        window?.makeFirstResponder(nil)
        onPlace?(p)
    }

    /// Flèches, Entrée et Échap dans le champ : on navigue dans les
    /// suggestions sans quitter le clavier.
    func control(_ c: NSControl, textView: NSTextView, doCommandBy sel: Selector) -> Bool {
        switch sel {
        case #selector(NSResponder.moveDown(_:)) where !suggestions.isHidden:
            suggestions.highlighted = min(suggestions.places.count - 1, suggestions.highlighted + 1); return true
        case #selector(NSResponder.moveUp(_:)) where !suggestions.isHidden:
            suggestions.highlighted = max(0, suggestions.highlighted - 1); return true
        case #selector(NSResponder.insertNewline(_:)):
            if !suggestions.isHidden, suggestions.places.indices.contains(suggestions.highlighted) {
                pick(suggestions.places[suggestions.highlighted])
            } else {
                let q = search.stringValue
                if q.trimmingCharacters(in: .whitespaces).count >= 2 { lookup(q, pickFirst: true) }
            }
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            hideSuggestions(); search.stringValue = ""; return true
        default:
            return false
        }
    }
}

/// Le texte de la grande carte, posé sur le ciel. Il ne prend aucun clic,
/// pour laisser passer ceux du champ de recherche.
private final class HeroText: NSView {
    var report: WeatherReport?
    var trouble = ""
    var sensor: (temp: Double, source: String)?

    override func hitTest(_ p: NSPoint) -> NSView? { nil }

    override func draw(_ dirty: NSRect) {
        let b = bounds
        NSGraphicsContext.current?.saveGraphicsState()
        let sh = NSShadow()
        sh.shadowColor = NSColor.black.withAlphaComponent(0.28)
        sh.shadowBlurRadius = 6
        sh.shadowOffset = NSSize(width: 0, height: -1)
        sh.set()
        let white = NSColor.white
        guard let r = report else {
            drawString(trouble.isEmpty ? "Relevé en cours…" : trouble,
                       in: NSRect(x: 18, y: b.midY - 10, width: b.width - 36, height: 20),
                       size: 14, weight: .semibold, color: white.withAlphaComponent(0.9))
            NSGraphicsContext.current?.restoreGraphicsState()
            return
        }
        drawString(r.place.name, in: NSRect(x: 18, y: b.maxY - 72, width: b.width - 36, height: 24),
                   size: 20, weight: .semibold, color: white)
        drawString(r.place.subtitle, in: NSRect(x: 18, y: b.maxY - 88, width: b.width - 36, height: 15),
                   size: 11, weight: .medium, color: white.withAlphaComponent(0.75))
        let t = "\(Int(r.temp.rounded()))°"
        drawString(t, in: NSRect(x: 12, y: b.minY + 52, width: 200, height: 86),
                   size: 74, weight: .thin, color: white)
        drawString(r.condition.label, in: NSRect(x: 18, y: b.minY + 34, width: b.width - 36, height: 18),
                   size: 14, weight: .semibold, color: white.withAlphaComponent(0.95))
        if let d = r.days.first {
            drawString("Min. \(Int(d.tmin.rounded()))°   Max. \(Int(d.tmax.rounded()))°",
                       in: NSRect(x: 18, y: b.minY + 16, width: b.width - 36, height: 16),
                       size: 12, weight: .medium, color: white.withAlphaComponent(0.85))
        }
        NSGraphicsContext.current?.restoreGraphicsState()

        // Le symbole du ciel, en grand, en haut à droite de la température.
        drawWeatherSymbol(r.condition.symbol, center: NSPoint(x: b.maxX - 54, y: b.minY + 96), size: 34)

        // Le capteur de la maison, s'il y en a un dehors : la vraie mesure à
        // côté de celle du modèle.
        if let s = sensor {
            let label = "Capteur maison \(String(format: "%.1f", s.temp))°"
            let w = textWidth(label, size: 10, weight: .bold) + 30
            let pill = NSRect(x: 18 + textWidth(t, size: 74, weight: .thin) + 8, y: b.minY + 100, width: w, height: 20)
            NSColor.black.withAlphaComponent(0.28).setFill()
            capsule(pill).fill()
            drawSymbol("thermometer", center: NSPoint(x: pill.minX + 12, y: pill.midY), size: 9, weight: .bold, color: white)
            drawString(label, in: NSRect(x: pill.minX + 22, y: pill.minY + 3, width: w - 24, height: 14),
                       size: 10, weight: .bold, color: white)
        }
        if !trouble.isEmpty {
            let w = min(b.width - 36, textWidth(trouble, size: 10.5, weight: .bold) + 20)
            let pill = NSRect(x: 18, y: b.maxY - 112, width: w, height: 18)
            dangerColor.withAlphaComponent(0.85).setFill()
            capsule(pill).fill()
            drawString(trouble, in: pill.insetBy(dx: 10, dy: 2), size: 10.5, weight: .bold, color: white)
        }
    }
}
