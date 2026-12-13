import Cocoa
import Vision
import PDFKit
import Quartz
import ImageIO
import UniformTypeIdentifiers

// ═══════════════════════════════════════════════════════════
//  Fichiers, PDF & OCR
//
//  Trois opérations, toutes sur la machine, aucune ne quitte
//  le Mac :
//
//    • Texte (OCR)  Vision lit les images ; pour un PDF, BUD
//                   prend d'abord le texte que la page porte
//                   déjà, et ne passe à la reconnaissance que
//                   pour les pages scannées. Le texte va au
//                   presse-papiers et dans un .txt.
//    • Fusionner    PDFKit assemble les PDF dans l'ordre reçu.
//    • Compresser   PDF réécrits avec réduction des images,
//                   images réencodées par ImageIO. Le gain est
//                   mesuré en octets ; un fichier qui ne gagne
//                   rien est supprimé plutôt que livré.
//
//  Jamais d'écrasement : chaque résultat est un nouveau
//  fichier, à côté de l'original, sous un nom qui le dit
//  — « rapport (fusion).pdf ». Si le dossier est en lecture
//  seule, le résultat va dans Téléchargements.
//
//  Les fichiers arrivent par glisser-déposer sur le Flux ou
//  le chat, ou par « Choisir des fichiers… ».
// ═══════════════════════════════════════════════════════════

enum FileOp: String {
    case ocr, merge, compress

    var title: String {
        switch self {
        case .ocr:      return "Texte (OCR)"
        case .merge:    return "Fusionner en un PDF"
        case .compress: return "Compresser"
        }
    }
    var icon: String {
        switch self {
        case .ocr:      return "text.viewfinder"
        case .merge:    return "doc.on.doc.fill"
        case .compress: return "arrow.down.right.and.arrow.up.left"
        }
    }
}

extension FlowSource {
    /// Les fichiers glissés sur BUD : une seule zone de dépôt, qui alimente
    /// le rangement comme les outils PDF.
    static let dropped = FlowSource(id: "dropped", title: "Fichiers déposés", icon: "tray.and.arrow.down.fill",
                                    tint: NSColor(calibratedRed: 0.98, green: 0.62, blue: 0.30, alpha: 1),
                                    note: "Les fichiers glissés sur BUD, ou choisis. Lus et traités sur place, jamais envoyés.")
}

final class FileToolkitAgent: BudAgent {
    static let shared = FileToolkitAgent()

    let id = "files"
    let name = "Fichiers, PDF & OCR"
    let summary = "Texte des images et des scans, fusion et compression de PDF, compression d'images. Tout en local."
    let icon = "doc.text.magnifyingglass"
    var tint: NSColor { NSColor(calibratedRed: 0.98, green: 0.62, blue: 0.30, alpha: 1) }
    let sources = [FlowSource.dropped]

    /// Les fichiers reçus, dans l'ordre — l'ordre d'une fusion.
    private(set) var files: [URL] = []
    /// L'opération à faire au prochain passage.
    var op: FileOp = .ocr

    static let pdfExt: Set<String> = ["pdf"]
    static let imageExt: Set<String> = ["png", "jpg", "jpeg", "heic", "heif", "tif", "tiff", "gif", "bmp", "webp"]

    static func usable(_ u: URL) -> Bool {
        let e = u.pathExtension.lowercased()
        return pdfExt.contains(e) || imageExt.contains(e)
    }

    func accept(files new: [URL]) -> Bool {
        let ok = new.filter { FileToolkitAgent.usable($0) }
        guard !ok.isEmpty else { return false }
        files = ok
        BudAgentManager.shared.touch(id)
        return true
    }

    var inputSummary: String? {
        guard !files.isEmpty else { return "Aucun fichier : glissez-en sur BUD, ou choisissez-les." }
        let names = files.prefix(3).map { $0.lastPathComponent }.joined(separator: ", ")
        return "\(files.count) fichier\(files.count > 1 ? "s" : "") : \(names)\(files.count > 3 ? "…" : "")"
    }

    var actions: [AgentAction] {
        var a = [AgentAction(title: "Choisir…", icon: "folder", perform: { [weak self] in _ = self?.choose() })]
        for o in [FileOp.ocr, .merge, .compress] {
            a.append(AgentAction(title: o.title, icon: o.icon, prominent: o == .ocr && !files.isEmpty,
                                 perform: { [weak self] in self?.start(o) }))
        }
        return a
    }

    func start(_ o: FileOp) {
        op = o
        BudAgentManager.shared.run(id)
    }

    /// Le sélecteur du système. Vrai si des fichiers ont été choisis.
    @discardableResult
    func choose(only: FileOp? = nil) -> Bool {
        let p = NSOpenPanel()
        p.allowsMultipleSelection = true
        p.canChooseDirectories = false
        p.message = only == .merge ? "Choisissez les PDF ou images à fusionner, dans l'ordre voulu."
                                   : "Choisissez des PDF ou des images."
        let types: [UTType] = [.pdf, .image]
        p.allowedContentTypes = types
        NSApp.activate(ignoringOtherApps: true)
        guard p.runModal() == .OK, !p.urls.isEmpty else { return false }
        return accept(files: p.urls)
    }

    // ═════════════ Exécution ═════════════

    func run(_ ctx: AgentContext, done: @escaping (AgentResult) -> Void) {
        let list = files, op = self.op
        guard !list.isEmpty else {
            return done(AgentResult(status: .idle, expression: .neutral,
                                    headline: "En attente de fichiers : glissez-en ici ou choisissez-les."))
        }
        DispatchQueue.global(qos: .userInitiated).async {
            // Un fichier déplacé ou effacé depuis le dépôt : on le dit.
            let fm = FileManager.default
            let missing = list.filter { !fm.isReadableFile(atPath: $0.path) }
            guard missing.isEmpty else {
                return done(AgentResult(status: .failure, expression: .sad,
                                        headline: "Fichier introuvable ou illisible : \(missing[0].lastPathComponent)."))
            }
            switch op {
            case .ocr:      done(FileToolkitAgent.ocr(list, ctx))
            case .merge:    done(FileToolkitAgent.merge(list, ctx))
            case .compress: done(FileToolkitAgent.compress(list, ctx))
            }
        }
    }

    // ─────────────────────────────────────────────────────────
    //  Où écrire
    // ─────────────────────────────────────────────────────────

    /// À côté de l'original si possible, sinon dans Téléchargements ; et
    /// sous un nom libre.
    static func output(for src: URL, suffix: String, ext: String) -> URL {
        let fm = FileManager.default
        var dir = src.deletingLastPathComponent()
        if !fm.isWritableFile(atPath: dir.path) {
            dir = fm.urls(for: .downloadsDirectory, in: .userDomainMask).first ?? fm.temporaryDirectory
        }
        let base = src.deletingPathExtension().lastPathComponent
        return CleanupScan.freeName("\(base) (\(suffix)).\(ext)", in: dir)
    }

    static func fileSize(_ u: URL) -> Int64 {
        Int64((try? u.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)
    }

    // ─────────────────────────────────────────────────────────
    //  Texte (OCR)
    // ─────────────────────────────────────────────────────────

    /// Vision, en mode précis, français puis anglais.
    static func recognize(_ cg: CGImage) throws -> String {
        let req = VNRecognizeTextRequest()
        req.recognitionLevel = .accurate
        req.usesLanguageCorrection = true
        req.recognitionLanguages = ["fr-FR", "en-US"]
        try VNImageRequestHandler(cgImage: cg, options: [:]).perform([req])
        let obs = (req.results as? [VNRecognizedTextObservation]) ?? []
        return obs.compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
    }

    /// L'image telle qu'on la voit : l'orientation EXIF appliquée, et
    /// plafonnée à 4 000 pixels — au-delà, Vision ne lit pas mieux.
    static func loadImage(_ u: URL) -> CGImage? {
        guard let src = CGImageSourceCreateWithURL(u as CFURL, nil) else { return nil }
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: 4000,
            kCGImageSourceCreateThumbnailWithTransform: true
        ]
        return CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary)
    }

    /// Une page de PDF rendue à deux fois sa taille, fond blanc.
    static func render(_ page: PDFPage) -> CGImage? {
        let box = page.bounds(for: .mediaBox)
        let scale = min(2.0, 3000 / max(box.width, box.height))
        let size = NSSize(width: box.width * scale, height: box.height * scale)
        let img = page.thumbnail(of: size, for: .mediaBox)
        var r = NSRect(origin: .zero, size: img.size)
        return img.cgImage(forProposedRect: &r, context: nil, hints: nil)
    }

    static func ocr(_ files: [URL], _ ctx: AgentContext) -> AgentResult {
        var chunks: [String] = []
        var pages = 0, scanned = 0
        var failures: [String] = []
        for (i, u) in files.enumerated() {
            if ctx.cancelled { break }
            let name = u.lastPathComponent
            if pdfExt.contains(u.pathExtension.lowercased()) {
                guard let doc = PDFDocument(url: u) else { failures.append("\(name) : PDF illisible"); continue }
                if doc.isLocked { failures.append("\(name) : PDF protégé par mot de passe"); continue }
                let n = min(doc.pageCount, 60)
                var text: [String] = []
                for p in 0..<n {
                    if ctx.cancelled { break }
                    ctx.progress("\(name) · page \(p + 1)/\(n)")
                    guard let page = doc.page(at: p) else { continue }
                    // Le texte que la page porte déjà : exact et immédiat.
                    let embedded = (page.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    if embedded.count > 20 { text.append(embedded); pages += 1; continue }
                    // Sinon c'est un scan : on lit l'image de la page.
                    guard let cg = render(page) else { continue }
                    do { text.append(try recognize(cg)); pages += 1; scanned += 1 }
                    catch { failures.append("\(name) p.\(p + 1) : \(error.localizedDescription)") }
                }
                if doc.pageCount > n { failures.append("\(name) : seules les \(n) premières pages ont été lues") }
                chunks.append(files.count > 1 ? "── \(name) ──\n" + text.joined(separator: "\n\n") : text.joined(separator: "\n\n"))
            } else {
                ctx.progress("Lecture de \(name) (\(i + 1)/\(files.count))…")
                guard let cg = loadImage(u) else { failures.append("\(name) : image illisible"); continue }
                do {
                    let t = try recognize(cg)
                    chunks.append(files.count > 1 ? "── \(name) ──\n" + t : t)
                    pages += 1; scanned += 1
                } catch { failures.append("\(name) : \(error.localizedDescription)") }
            }
        }

        let text = chunks.joined(separator: "\n\n").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else {
            return AgentResult(status: .failure, expression: .sad,
                               headline: failures.first.map { "Aucun texte : \($0)" } ?? "Aucun texte reconnu dans ces fichiers.",
                               cards: [BudCard(icon: "text.viewfinder", title: "TEXTE", value: "0",
                                               detail: "Rien de lisible", tint: dangerColor)])
        }

        // Le presse-papiers, et un fichier pour garder le texte.
        DispatchQueue.main.sync {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
        }
        let out = output(for: files[0], suffix: "texte", ext: "txt")
        var saved = true
        do { try text.write(to: out, atomically: true, encoding: .utf8) } catch { saved = false }

        let words = text.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).count
        var cards = [
            BudCard(icon: "text.viewfinder", title: "TEXTE", value: "\(words) mots",
                    detail: "\(pages) page\(pages > 1 ? "s" : "") · \(scanned) lue\(scanned > 1 ? "s" : "") par Vision",
                    tint: NSColor(calibratedRed: 0.98, green: 0.62, blue: 0.30, alpha: 1)),
            BudCard(icon: "doc.on.clipboard.fill", title: "PRESSE-PAPIERS", value: "Copié",
                    detail: String(text.prefix(60)).replacingOccurrences(of: "\n", with: " "), tint: TH.accent)
        ]
        if saved {
            cards.append(BudCard(style: .control, icon: "doc.text.fill", title: "FICHIER", value: out.lastPathComponent,
                                 detail: "Afficher dans le Finder", tint: NSColor(calibratedWhite: 0.6, alpha: 1),
                                 action: { finish in
                                     NSWorkspace.shared.activateFileViewerSelecting([out])
                                     finish(true, "Affiché.")
                                 }))
        }
        if let f = failures.first {
            cards.append(BudCard(icon: "exclamationmark.triangle.fill", title: "À NOTER", value: "\(failures.count)",
                                 detail: f, tint: warnColor))
        }
        return AgentResult(status: failures.isEmpty ? .success : .warning,
                           expression: failures.isEmpty ? .happy : .reflection,
                           headline: "\(words) mots copiés dans le presse-papiers" + (saved ? " et enregistrés." : " (fichier .txt non écrit)."),
                           cards: cards, outputText: text, outputURL: saved ? out : nil)
    }

    // ─────────────────────────────────────────────────────────
    //  Fusion
    // ─────────────────────────────────────────────────────────

    static func merge(_ files: [URL], _ ctx: AgentContext) -> AgentResult {
        // PDF et images, dans l'ordre du dépôt : chaque image devient une
        // page (orientation appliquée, au format d'une page A4).
        let pdfs = files.filter { usable($0) }
        guard pdfs.count >= 2 else {
            return AgentResult(status: .failure, expression: .annoyed,
                               headline: "Il faut au moins deux PDF ou images pour une fusion (\(pdfs.count) reçu\(pdfs.count > 1 ? "s" : "")).")
        }
        let merged = PDFDocument()
        var before: Int64 = 0
        for (i, u) in pdfs.enumerated() {
            if ctx.cancelled { break }
            ctx.progress("Assemblage \(i + 1)/\(pdfs.count) : \(u.lastPathComponent)")
            if !pdfExt.contains(u.pathExtension.lowercased()) {
                guard let cg = loadImage(u) else {
                    return AgentResult(status: .failure, expression: .sad, headline: "\(u.lastPathComponent) : image illisible.")
                }
                let w = CGFloat(cg.width), h = CGFloat(cg.height)
                let k = 842 / max(w, h, 1)          // le grand côté d'une page A4, en points
                let img = NSImage(cgImage: cg, size: NSSize(width: w * k, height: h * k))
                guard let page = PDFPage(image: img) else {
                    return AgentResult(status: .failure, expression: .sad, headline: "\(u.lastPathComponent) : conversion en page impossible.")
                }
                before += fileSize(u)
                merged.insert(page, at: merged.pageCount)
                continue
            }
            guard let doc = PDFDocument(url: u) else {
                return AgentResult(status: .failure, expression: .sad, headline: "\(u.lastPathComponent) : PDF illisible.")
            }
            if doc.isLocked {
                return AgentResult(status: .failure, expression: .sad,
                                   headline: "\(u.lastPathComponent) est protégé par mot de passe : fusion impossible.")
            }
            before += fileSize(u)
            for p in 0..<doc.pageCount {
                if let page = doc.page(at: p)?.copy() as? PDFPage { merged.insert(page, at: merged.pageCount) }
            }
        }
        if ctx.cancelled {
            return AgentResult(status: .failure, expression: .neutral, headline: "Fusion annulée : aucun fichier écrit.")
        }
        guard merged.pageCount > 0 else {
            return AgentResult(status: .failure, expression: .sad, headline: "Aucune page à assembler.")
        }
        let out = output(for: pdfs[0], suffix: "fusion", ext: "pdf")
        guard merged.write(to: out) else {
            return AgentResult(status: .failure, expression: .sad, headline: "Écriture impossible dans \(out.deletingLastPathComponent().path).")
        }
        let after = fileSize(out)
        return AgentResult(status: .success, expression: .happy,
                           headline: "\(pdfs.count) fichiers fusionnés en un PDF : \(merged.pageCount) pages, \(formatBytes(after)).",
                           cards: [BudCard(style: .control, icon: "doc.on.doc.fill", title: "FUSION",
                                           value: "\(merged.pageCount) pages",
                                           detail: out.lastPathComponent,
                                           tint: NSColor(calibratedRed: 0.98, green: 0.62, blue: 0.30, alpha: 1),
                                           action: { finish in
                                               NSWorkspace.shared.activateFileViewerSelecting([out])
                                               finish(true, "Affiché.")
                                           }),
                                   BudCard(icon: "scalemass.fill", title: "TAILLE", value: formatBytes(after),
                                           detail: "Sources : \(formatBytes(before))", tint: TH.accent)],
                           outputURL: out)
    }

    // ─────────────────────────────────────────────────────────
    //  Compression
    // ─────────────────────────────────────────────────────────

    static func compressPDF(_ u: URL, to out: URL) -> Bool {
        guard let doc = PDFDocument(url: u), !doc.isLocked else { return false }
        if #available(macOS 13.4, *) {
            return doc.write(to: out, withOptions: [.saveImagesAsJPEGOption: true,
                                                    .optimizeImagesForScreenOption: true])
        }
        // Avant 13.4 — Monterey compris : le filtre Quartz « Réduire la taille du fichier », celui
        // d'Aperçu.
        let path = "/System/Library/Filters/Reduce File Size.qfilter"
        let qf: QuartzFilter? = QuartzFilter(url: URL(fileURLWithPath: path))
        guard let filter = qf else { return doc.write(to: out) }
        return doc.write(to: out, withOptions: [PDFDocumentWriteOption(rawValue: "QuartzFilter"): filter])
    }

    /// Réencode une image en gardant sa résolution et ses métadonnées —
    /// orientation comprise. JPEG à 72 %, sauf transparence : HEIC, qui la
    /// garde. Faux si le Mac ne sait pas encoder le format.
    static func compressImage(_ u: URL, alpha: inout Bool) -> URL? {
        guard let src = CGImageSourceCreateWithURL(u as CFURL, nil) else { return nil }
        let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any]
        alpha = (props?[kCGImagePropertyHasAlpha] as? Bool) ?? false
        let type: UTType = alpha ? .heic : .jpeg
        let out = output(for: u, suffix: "compressé", ext: alpha ? "heic" : "jpg")
        guard let dest = CGImageDestinationCreateWithURL(out as CFURL, type.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImageFromSource(dest, src, 0,
                                             [kCGImageDestinationLossyCompressionQuality: 0.72] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else {
            try? FileManager.default.removeItem(at: out)
            return nil
        }
        return out
    }

    static func compress(_ files: [URL], _ ctx: AgentContext) -> AgentResult {
        var before: Int64 = 0, after: Int64 = 0
        var made: [URL] = [], kept: [String] = [], failures: [String] = []
        for (i, u) in files.enumerated() {
            if ctx.cancelled { break }
            let name = u.lastPathComponent
            ctx.progress("Compression \(i + 1)/\(files.count) : \(name)")
            let size = fileSize(u)
            var out: URL?
            if pdfExt.contains(u.pathExtension.lowercased()) {
                let target = output(for: u, suffix: "compressé", ext: "pdf")
                if compressPDF(u, to: target) { out = target }
                else { failures.append("\(name) : réécriture impossible (protégé ?)"); continue }
            } else {
                // Une image animée réencodée en JPEG perdrait son animation.
                if let src = CGImageSourceCreateWithURL(u as CFURL, nil), CGImageSourceGetCount(src) > 1 {
                    failures.append("\(name) : image animée, laissée telle quelle")
                    continue
                }
                var alpha = false
                out = compressImage(u, alpha: &alpha)
                if out == nil {
                    failures.append(alpha ? "\(name) : transparence, et ce Mac n'encode pas le HEIC"
                                          : "\(name) : réencodage impossible")
                    continue
                }
            }
            guard let o = out else { continue }
            let newSize = fileSize(o)
            // Un résultat plus gros que l'original n'est pas une compression :
            // on le retire et on le dit.
            if newSize >= size {
                try? FileManager.default.removeItem(at: o)
                kept.append(name)
                continue
            }
            before += size; after += newSize; made.append(o)
        }

        let saved = before - after
        guard !made.isEmpty else {
            if !kept.isEmpty && failures.isEmpty {
                return AgentResult(status: .success, expression: .neutral,
                                   headline: "Déjà optimisé : rien à gagner sur \(kept.count) fichier\(kept.count > 1 ? "s" : "").")
            }
            return AgentResult(status: .failure, expression: .sad,
                               headline: failures.first ?? "Aucun fichier compressé.")
        }
        let pct = before > 0 ? Int((Double(saved) / Double(before) * 100).rounded()) : 0
        var cards = [
            BudCard(icon: "arrow.down.right.and.arrow.up.left", title: "GAIN", value: formatBytes(saved),
                    detail: "−\(pct) % · \(formatBytes(before)) → \(formatBytes(after))",
                    tint: NSColor(calibratedRed: 0.98, green: 0.62, blue: 0.30, alpha: 1)),
            BudCard(style: .control, icon: "folder.fill", title: "NOUVEAUX FICHIERS", value: "\(made.count)",
                    detail: "Afficher dans le Finder", tint: TH.accent,
                    action: { finish in
                        NSWorkspace.shared.activateFileViewerSelecting(made)
                        finish(true, "Affichés.")
                    })
        ]
        if !kept.isEmpty {
            cards.append(BudCard(icon: "checkmark.seal", title: "DÉJÀ OPTIMISÉS", value: "\(kept.count)",
                                 detail: kept[0], tint: NSColor(calibratedWhite: 0.6, alpha: 1)))
        }
        if let f = failures.first {
            cards.append(BudCard(icon: "exclamationmark.triangle.fill", title: "ÉCHECS", value: "\(failures.count)",
                                 detail: f, tint: warnColor))
        }
        return AgentResult(status: failures.isEmpty ? .success : .warning,
                           expression: failures.isEmpty ? (pct >= 30 ? .cool : .happy) : .reflection,
                           headline: "\(made.count) fichier\(made.count > 1 ? "s" : "") compressé\(made.count > 1 ? "s" : "") : \(formatBytes(saved)) gagnés (−\(pct) %). Originaux intacts.",
                           cards: cards, outputURL: made.count == 1 ? made[0] : nil)
    }
}
