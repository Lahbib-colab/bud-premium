import Cocoa

// ═══════════════════════════════════════════════════════════
//  Une seule zone de dépôt
//
//  Glisser des fichiers sur BUD — sur le notch replié, sur son
//  aperçu ou sur le panneau ouvert, quel que soit l'onglet —
//  fait apparaître six tuiles :
//
//      Ranger · Analyser · Texte (OCR) · Fusionner · Compresser · Flux
//
//  On lâche sur la tuile voulue : c'est le choix de l'action,
//  sans clic de plus. Lâcher ailleurs applique l'action par
//  défaut, qu'on règle dans l'onglet Rangement et qu'une étoile
//  signale sur sa tuile. Une tuile qui ne s'applique pas aux
//  fichiers tenus (« 2 PDF minimum ») est grisée et dit
//  pourquoi.
//
//  Tout est réel : le rangement déplace les fichiers, l'OCR, la
//  fusion et la compression passent par l'agent « Fichiers, PDF
//  & OCR ». Chaque traitement tourne sous le nœud de son agent
//  dans le Flux, BUDs au travail pendant, puis content ou déçu
//  selon le vrai résultat.
// ═══════════════════════════════════════════════════════════

enum DropAction: String, CaseIterable {
    case sort, analyze, ocr, merge, compress, flow

    var title: String {
        switch self {
        case .sort:     return "Ranger"
        case .analyze:  return "Analyser"
        case .ocr:      return "Texte (OCR)"
        case .merge:    return "Fusionner"
        case .compress: return "Compresser"
        case .flow:     return "Vers le Flux"
        }
    }

    var icon: String {
        switch self {
        case .sort:     return "folder.fill.badge.plus"
        case .analyze:  return "doc.text.magnifyingglass"
        case .ocr:      return FileOp.ocr.icon
        case .merge:    return FileOp.merge.icon
        case .compress: return FileOp.compress.icon
        case .flow:     return "point.3.connected.trianglepath.dotted"
        }
    }

    var tint: NSColor {
        switch self {
        case .sort:     return NSColor(calibratedRed: 0.36, green: 0.82, blue: 0.62, alpha: 1)
        case .analyze:  return NSColor(calibratedRed: 1.00, green: 0.78, blue: 0.30, alpha: 1)
        case .ocr:      return NSColor(calibratedRed: 0.42, green: 0.66, blue: 1.00, alpha: 1)
        case .merge:    return NSColor(calibratedRed: 0.98, green: 0.62, blue: 0.30, alpha: 1)
        case .compress: return NSColor(calibratedRed: 0.74, green: 0.52, blue: 1.00, alpha: 1)
        case .flow:     return NSColor(calibratedRed: 0.40, green: 0.80, blue: 0.85, alpha: 1)
        }
    }

    var fileOp: FileOp? {
        switch self {
        case .ocr: return .ocr
        case .merge: return .merge
        case .compress: return .compress
        default: return nil
        }
    }

    /// Pourquoi l'action ne s'applique pas à ces fichiers, ou nil.
    func unavailable(for files: [URL]) -> String? {
        let usable = files.filter { FileToolkitAgent.usable($0) }
        let pdfs = files.filter { FileToolkitAgent.pdfExt.contains($0.pathExtension.lowercased()) }
        switch self {
        case .sort:
            return files.isEmpty ? "Aucun fichier" : nil
        case .analyze:
            return files.isEmpty ? "Aucun fichier" : nil
        case .ocr, .compress, .flow:
            return usable.isEmpty ? "PDF ou images" : nil
        case .merge:
            // PDF et images mêlés : chaque image devient une page.
            return usable.count < 2 ? "2 PDF ou images minimum" : nil
        }
    }
}

/// Les fichiers d'un dépôt. Un dossier est parcouru (pour le rangement),
/// un paquet d'application reste entier.
func expandDropped(_ urls: [URL]) -> [URL] {
    var files: [URL] = []
    let fm = FileManager.default
    for u in urls {
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: u.path, isDirectory: &isDir) else { continue }
        if isDir.boolValue && u.pathExtension.lowercased() != "app" {
            if let e = fm.enumerator(at: u, includingPropertiesForKeys: nil,
                                     options: [.skipsHiddenFiles, .skipsPackageDescendants]) {
                for case let f as URL in e {
                    var d: ObjCBool = false
                    if fm.fileExists(atPath: f.path, isDirectory: &d), !d.boolValue { files.append(f) }
                }
            }
        } else {
            files.append(u)
        }
    }
    return files
}

/// Les tuiles d'action, posées sur BUD le temps du glisser. Elle ne reçoit
/// pas le glisser elle-même : c'est la vue racine qui le reçoit, partout
/// dans BUD, et qui lui demande quelle tuile est sous le pointeur.
final class DropTargetsView: NSView {
    var files: [URL] = [] { didSet { canvas.needsDisplay = true } }
    var defaultAction: DropAction = .sort { didSet { canvas.needsDisplay = true } }
    private(set) var hover: DropAction?
    private var rects: [(DropAction, NSRect)] = []

    /// Un flou franc sur ce qui est dessous (le graphe du Flux, le chat…),
    /// puis les tuiles, dessinées par-dessus : rien de l'interface ne doit
    /// plus se lire à travers.
    private let blur = NSVisualEffectView()
    private let canvas = DropCanvas()

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        blur.frame = bounds
        blur.autoresizingMask = [.width, .height]
        blur.blendingMode = .withinWindow
        blur.material = .hudWindow
        blur.state = .active
        blur.appearance = NSAppearance(named: .darkAqua)
        blur.wantsLayer = true
        blur.layer?.cornerRadius = 26
        blur.layer?.masksToBounds = true
        addSubview(blur)
        canvas.frame = bounds
        canvas.autoresizingMask = [.width, .height]
        canvas.owner = self
        addSubview(canvas)
    }
    required init?(coder: NSCoder) { fatalError() }

    /// Ne prend aucun clic : les événements passent à travers.
    override func hitTest(_ p: NSPoint) -> NSView? { nil }

    private var compact: Bool { bounds.height < 300 }

    private func layoutTiles() {
        let n = CGFloat(DropAction.allCases.count)
        let gap: CGFloat = compact ? 8 : 14
        let w = compact ? (bounds.width - 28 - gap * (n - 1)) / n : min(132, (bounds.width - 80 - gap * (n - 1)) / n)
        let h: CGFloat = compact ? min(98, bounds.height - 52) : 136
        let total = w * n + gap * (n - 1)
        var x = (bounds.width - total) / 2
        let y = compact ? 12 : (bounds.height - h) / 2 - 10
        rects = DropAction.allCases.map { a in
            defer { x += w + gap }
            return (a, NSRect(x: x, y: y, width: w, height: h))
        }
    }

    override func setFrameSize(_ s: NSSize) {
        super.setFrameSize(s)
        layoutTiles()
    }

    /// La tuile sous ce point (repère de la vue), si elle s'applique.
    func action(at p: NSPoint) -> DropAction? {
        layoutTiles()
        guard let hit = rects.first(where: { $0.1.insetBy(dx: -4, dy: -4).contains(p) })?.0,
              hit.unavailable(for: files) == nil else { return nil }
        return hit
    }

    /// La tuile sous ce point, applicable ou non.
    func tile(at p: NSPoint) -> DropAction? {
        layoutTiles()
        return rects.first(where: { $0.1.insetBy(dx: -4, dy: -4).contains(p) })?.0
    }

    func track(_ p: NSPoint) {
        let a = action(at: p)
        if a != hover { hover = a; canvas.needsDisplay = true }
    }

    fileprivate func paint() {
        layoutTiles()
        let b = bounds
        // Un voile sombre par-dessus le flou : contraste franc pour le texte.
        NSColor(calibratedWhite: 0.02, alpha: compact ? 0.78 : 0.70).setFill()
        notchShape(b, radius: compact ? 26 : 30).fill()

        let n = files.count
        let head = n == 0 ? "Déposez sur une action"
            : "\(n) fichier\(n > 1 ? "s" : "") — lâchez sur une action, ailleurs : \(defaultAction.title.lowercased())"
        let headY = compact ? b.maxY - 30 : (rects.first?.1.maxY ?? b.midY) + 26
        drawString(head, in: NSRect(x: 16, y: headY, width: b.width - 32, height: 17),
                   size: compact ? 11.5 : 13, weight: .semibold, color: NSColor(white: 1, alpha: 0.85), align: .center)

        for (a, r) in rects {
            let reason = a.unavailable(for: files)
            let on = hover == a
            let p = NSBezierPath(roundedRect: r, xRadius: 16, yRadius: 16)
            // Un fond opaque d'abord : la tuile ne laisse rien transparaître.
            NSColor(calibratedWhite: 0.11, alpha: 0.96).setFill()
            p.fill()
            if reason != nil {
                NSColor(white: 1, alpha: 0.03).setFill()
            } else {
                a.tint.withAlphaComponent(on ? 0.40 : 0.14).setFill()
            }
            p.fill()
            (on ? a.tint : NSColor(white: 1, alpha: reason == nil ? 0.16 : 0.08)).setStroke()
            p.lineWidth = on ? 2 : 0.8
            p.stroke()

            let alpha: CGFloat = reason == nil ? 1 : 0.35
            let disc = NSRect(x: r.midX - (compact ? 16 : 22), y: r.maxY - (compact ? 44 : 62),
                              width: compact ? 32 : 44, height: compact ? 32 : 44)
            a.tint.withAlphaComponent(alpha).setFill()
            NSBezierPath(ovalIn: disc).fill()
            drawSymbol(a.icon, center: NSPoint(x: disc.midX, y: disc.midY), size: compact ? 13 : 18,
                       weight: .semibold, color: .white, alpha: alpha)
            drawString(a.title, in: NSRect(x: r.minX + 4, y: disc.minY - (compact ? 20 : 26), width: r.width - 8, height: 15),
                       size: compact ? 10.5 : 12.5, weight: .bold, color: NSColor(white: 1, alpha: alpha), align: .center)
            let sub = reason ?? (a == defaultAction ? "★ par défaut" : (a == .analyze ? "Provenance, usage" : ""))
            if !sub.isEmpty {
                drawString(sub, in: NSRect(x: r.minX + 4, y: r.minY + (compact ? 6 : 12), width: r.width - 8, height: 13),
                           size: compact ? 9 : 10.5, weight: .semibold,
                           color: NSColor(white: 1, alpha: reason == nil ? 0.7 : 0.45), align: .center)
            }
        }
    }
}

/// La surface où les tuiles sont dessinées, au-dessus du flou.
private final class DropCanvas: NSView {
    weak var owner: DropTargetsView?
    override func hitTest(_ p: NSPoint) -> NSView? { nil }
    override func draw(_ dirty: NSRect) { owner?.paint() }
}
