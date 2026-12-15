import Cocoa
import QuartzCore
import ObjectiveC

// ═══════════════════════════════════════════════════════════
//  Plantage « signal 4 » pendant l'affichage : la parade
//
//  Le rapport de macOS (BUD 26.56, macOS 12.7.6) :
//
//      -[NSApplication _crashOnException:]
//      +[CATransaction(NSCATransaction) NS_setFlushesWithDisplayLink]
//      __CFRunLoopDoObservers …
//
//  Une exception Objective-C est levée pendant que macOS envoie les
//  calques de BUD à l'écran, et AppKit la change en plantage
//  volontaire (SIGILL). À ce moment-là, la cause classique est un
//  calque à la géométrie invalide : position, taille ou transformation
//  contenant NaN ou l'infini (« CALayerInvalidGeometry »), née d'une
//  division par zéro quelque part dans une animation.
//
//  Deux mesures :
//
//  1. Les setters de géométrie de CALayer (position, bounds, frame,
//     anchorPoint, transform) sont doublés : une valeur non finie est
//     remplacée par une valeur sûre (0, ou l'identité) avant d'atteindre
//     Core Animation. L'exception ne peut plus naître. Chaque calque
//     fautif est noté une fois — sa vue, sa propriété, la pile
//     d'appels — dans « crashes/geometrie.log », pour corriger la
//     division à la source.
//
//  2. Toute exception Objective-C levée est retenue au vol (nom,
//     motif, pile) : si elle tue BUD malgré tout, le gestionnaire de
//     signal l'écrit dans le journal. Le prochain « Dernier
//     plantage.txt » dira exactement laquelle, et où.
// ═══════════════════════════════════════════════════════════

// Dernière exception levée, prête à être écrite par le gestionnaire de
// signal sans allocation.
let budLastExceptionCapacity = 16 * 1024
let budLastException = UnsafeMutablePointer<UInt8>.allocate(capacity: budLastExceptionCapacity)
var budLastExceptionLength = 0

enum BudGeometryGuard {
    private static var installed = false
    private static var reported = Set<String>()
    // Les calques se modifient aussi hors du fil principal.
    private static let lock = NSLock()
    private static let logURL = BudCrashGuard.dir.appendingPathComponent("geometrie.log")

    static func install() {
        guard !installed else { return }
        installed = true
        swap(#selector(setter: CALayer.position), #selector(CALayer.bud_setPosition(_:)))
        swap(#selector(setter: CALayer.bounds), #selector(CALayer.bud_setBounds(_:)))
        swap(#selector(setter: CALayer.frame), #selector(CALayer.bud_setFrame(_:)))
        swap(#selector(setter: CALayer.anchorPoint), #selector(CALayer.bud_setAnchorPoint(_:)))
        swap(#selector(setter: CALayer.transform), #selector(CALayer.bud_setTransform(_:)))
        installExceptionWatch()
    }

    private static func swap(_ original: Selector, _ replacement: Selector) {
        guard let a = class_getInstanceMethod(CALayer.self, original),
              let b = class_getInstanceMethod(CALayer.self, replacement) else { return }
        method_exchangeImplementations(a, b)
    }

    /// Note un calque fautif, une fois par vue et par propriété.
    static func report(_ layer: CALayer, _ what: String, _ value: String) {
        let owner: String
        if let d = layer.delegate { owner = String(describing: type(of: d)) } else { owner = String(describing: type(of: layer)) }
        let key = owner + "." + what
        lock.lock()
        let fresh = reported.count < 50 && reported.insert(key).inserted
        lock.unlock()
        guard fresh else { return }
        let stack = Thread.callStackSymbols.dropFirst(2).prefix(14).joined(separator: "\n")
        let line = "\(ISO8601DateFormatter().string(from: Date())) · BUD \(budVersion) · \(owner) (\(layer.name ?? "sans nom")) · \(what) = \(value)\n\(stack)\n\n"
        let url = logURL
        DispatchQueue.global(qos: .utility).async {
            if let h = try? FileHandle(forWritingTo: url) {
                h.seekToEndOfFile()
                h.write(Data(line.utf8))
                h.closeFile()
            } else {
                try? line.write(to: url, atomically: true, encoding: .utf8)
            }
        }
    }

    static var log: String? { try? String(contentsOf: logURL, encoding: .utf8) }

    // ── Les exceptions, retenues au vol ──

    private typealias Preprocessor = @convention(c) (UnsafeMutableRawPointer?) -> UnsafeMutableRawPointer?
    private typealias SetPreprocessor = @convention(c) (Preprocessor?) -> Preprocessor?
    private static var previous: Preprocessor?

    private static func installExceptionWatch() {
        // objc_setExceptionPreprocessor : appelé à chaque @throw, avant
        // que l'exception ne soit rattrapée (ou pas). Résolu à l'exécution.
        guard let sym = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "objc_setExceptionPreprocessor") else { return }
        let set = unsafeBitCast(sym, to: SetPreprocessor.self)
        previous = set(budExceptionPreprocessor)
    }

    fileprivate static func remember(_ raw: UnsafeMutableRawPointer?) -> UnsafeMutableRawPointer? {
        if let raw = raw {
            let obj = Unmanaged<AnyObject>.fromOpaque(raw).takeUnretainedValue()
            if let e = obj as? NSException {
                var text = "dernière exception levée : \(e.name.rawValue)\nmotif : \(e.reason ?? "—")\n--- pile au moment de la levée ---\n"
                text += Thread.callStackSymbols.dropFirst(2).prefix(30).joined(separator: "\n") + "\n"
                let bytes = Array(text.utf8.prefix(budLastExceptionCapacity))
                bytes.withUnsafeBufferPointer { b in
                    if let base = b.baseAddress { memcpy(budLastException, base, b.count) }
                }
                budLastExceptionLength = bytes.count
            }
        }
        return previous.map { $0(raw) } ?? raw
    }
}

private func budExceptionPreprocessor(_ raw: UnsafeMutableRawPointer?) -> UnsafeMutableRawPointer? {
    BudGeometryGuard.remember(raw)
}

// ── Les setters doublés ──
// Après l'échange, appeler bud_setX appelle l'implémentation d'origine.

private func finite(_ p: CGPoint) -> Bool { p.x.isFinite && p.y.isFinite }
private func finite(_ r: CGRect) -> Bool {
    r.origin.x.isFinite && r.origin.y.isFinite && r.size.width.isFinite && r.size.height.isFinite
}
private func fix(_ v: CGFloat) -> CGFloat { v.isFinite ? v : 0 }

extension CALayer {
    @objc func bud_setPosition(_ p: CGPoint) {
        guard finite(p) else {
            BudGeometryGuard.report(self, "position", "\(p)")
            bud_setPosition(CGPoint(x: fix(p.x), y: fix(p.y)))
            return
        }
        bud_setPosition(p)
    }

    @objc func bud_setAnchorPoint(_ p: CGPoint) {
        guard finite(p) else {
            BudGeometryGuard.report(self, "anchorPoint", "\(p)")
            bud_setAnchorPoint(CGPoint(x: p.x.isFinite ? p.x : 0.5, y: p.y.isFinite ? p.y : 0.5))
            return
        }
        bud_setAnchorPoint(p)
    }

    @objc func bud_setBounds(_ r: CGRect) {
        guard finite(r) else {
            BudGeometryGuard.report(self, "bounds", "\(r)")
            bud_setBounds(CGRect(x: fix(r.origin.x), y: fix(r.origin.y), width: fix(r.width), height: fix(r.height)))
            return
        }
        bud_setBounds(r)
    }

    @objc func bud_setFrame(_ r: CGRect) {
        guard finite(r) else {
            BudGeometryGuard.report(self, "frame", "\(r)")
            bud_setFrame(CGRect(x: fix(r.origin.x), y: fix(r.origin.y), width: fix(r.width), height: fix(r.height)))
            return
        }
        bud_setFrame(r)
    }

    @objc func bud_setTransform(_ t: CATransform3D) {
        let m = [t.m11, t.m12, t.m13, t.m14, t.m21, t.m22, t.m23, t.m24,
                 t.m31, t.m32, t.m33, t.m34, t.m41, t.m42, t.m43, t.m44]
        guard m.allSatisfy({ $0.isFinite }) else {
            BudGeometryGuard.report(self, "transform", "\(m)")
            bud_setTransform(CATransform3DIdentity)
            return
        }
        bud_setTransform(t)
    }
}
