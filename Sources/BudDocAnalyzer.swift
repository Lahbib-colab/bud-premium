import Cocoa
import PDFKit
import Vision
import UniformTypeIdentifiers

// ═══════════════════════════════════════════════════════════
//  Analyser un document : d'où il vient, à quoi il sert
//
//  D'où il vient — ce que le Mac a retenu, sans deviner :
//    • l'adresse de téléchargement et la page d'origine
//      (kMDItemWhereFroms), ou l'expéditeur et le sujet pour une
//      pièce jointe de Mail ;
//    • l'application qui l'a téléchargé et quand (attribut de
//      quarantaine com.apple.quarantine) ;
//    • l'application ou la bibliothèque qui l'a produit (PDF :
//      Créateur, Producteur), l'auteur, l'appareil photo ;
//    • les indices du chemin : Téléchargements, pièces jointes
//      de Mail ou de Messages, AirDrop, capture d'écran, photo
//      d'iPhone, WhatsApp…
//
//  À quoi il sert — d'après son contenu :
//    • le texte est lu (PDF, Word, RTF, HTML, texte ; un PDF
//      scanné ou une image passent par l'OCR de Vision, sur le
//      Mac) ;
//    • des indices pondérés classent le document : facture,
//      devis, relevé bancaire, bulletin de paie, avis d'impôt,
//      contrat, attestation, ordonnance, billet ou réservation,
//      commande, CV, courrier, notice, certificat d'étalonnage,
//      ticket… et sinon, son type (image, vidéo, installeur…) ;
//    • les champs clés sont relevés : émetteur, montant, date,
//      échéance, numéro ;
//    • les points d'attention : IBAN ou numéro de sécurité
//      sociale (document sensible — jamais recopiés), fichier
//      exécutable téléchargé, téléchargement non chiffré.
//
//  Tout se passe sur le Mac. Le texte n'est envoyé à l'IA que
//  si vous cliquez « Résumer avec l'IA » (et qu'elle est
//  activée).
// ═══════════════════════════════════════════════════════════

struct DocReport {
    let url: URL
    var kind = ""
    var purpose = ""
    var purposeWhy = ""
    var usage = ""
    var facts: [String] = []
    var origin: [String] = []
    var flags: [String] = []
    var text = ""
    var ocr = false

    /// Le compte rendu, pour la bulle du chat.
    var summary: String {
        var s = "\(url.lastPathComponent) — \(kind)"
        s += "\n\nÀ quoi il sert : \(purpose)"
        if !purposeWhy.isEmpty { s += " (\(purposeWhy))" }
        if !usage.isEmpty { s += "\n\(usage)" }
        if !facts.isEmpty { s += "\n" + facts.map { "• " + $0 }.joined(separator: "\n") }
        s += "\n\nD'où il vient :"
        s += origin.isEmpty ? "\n• Aucune trace d'origine conservée par le Mac (créé ici, copié ou extrait d'une archive)."
                            : "\n" + origin.map { "• " + $0 }.joined(separator: "\n")
        if !flags.isEmpty { s += "\n\nPoints d'attention :\n" + flags.map { "⚠︎ " + $0 }.joined(separator: "\n") }
        if ocr { s += "\n\n(texte lu par OCR)" }
        return s
    }
}

enum DocAnalyzer {

    /// Analyse hors du fil principal ; le rapport arrive sur le fil principal.
    static func analyze(_ url: URL, done: @escaping (DocReport) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            let r = build(url)
            DispatchQueue.main.async { done(r) }
        }
    }

    private static func build(_ url: URL) -> DocReport {
        var r = DocReport(url: url)
        let ext = url.pathExtension.lowercased()
        let md = NSMetadataItem(url: url)
        func attr<T>(_ k: String) -> T? { md?.value(forAttribute: k) as? T }

        // ── Le type ──
        let rv = try? url.resourceValues(forKeys: [.fileSizeKey, .contentTypeKey, .creationDateKey,
                                                    .contentModificationDateKey, .isDirectoryKey, .localizedTypeDescriptionKey])
        var kindBits: [String] = [rv?.localizedTypeDescription ?? (ext.isEmpty ? "Fichier" : ext.uppercased())]
        if let pages: Int = attr("kMDItemNumberOfPages") { kindBits.append("\(pages) page\(pages > 1 ? "s" : "")") }
        if let w: Int = attr("kMDItemPixelWidth"), let h: Int = attr("kMDItemPixelHeight") { kindBits.append("\(w) × \(h)") }
        if let d: Double = attr("kMDItemDurationSeconds") { kindBits.append(String(format: "%d min %02d s", Int(d) / 60, Int(d) % 60)) }
        if let s = rv?.fileSize { kindBits.append(ByteCountFormatter.string(fromByteCount: Int64(s), countStyle: .file)) }
        r.kind = kindBits.joined(separator: ", ")

        // ── D'où il vient ──
        r.origin = origin(url, md: md, rv: rv)

        // ── Le texte ──
        let (text, ocr) = readText(url, ext: ext)
        r.text = text
        r.ocr = ocr

        // ── À quoi il sert ──
        classify(&r, ext: ext, md: md)
        r.facts += facts(text, md: md, purpose: r.purpose)
        r.flags += flags(text, url: url, ext: ext, origin: r.origin)
        return r
    }

    // ─────────────────────────────────────────────────────────
    //  La provenance
    // ─────────────────────────────────────────────────────────

    private static let fr: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "fr_FR")
        f.dateStyle = .long
        f.timeStyle = .short
        return f
    }()

    private static func origin(_ url: URL, md: NSMetadataItem?, rv: URLResourceValues?) -> [String] {
        var out: [String] = []
        let path = url.path
        let lower = path.lowercased()

        // Les adresses d'origine : téléchargement, ou message de Mail.
        let froms = (md?.value(forAttribute: "kMDItemWhereFroms") as? [String]) ?? []
        var webShown = false
        for f in froms where !f.isEmpty {
            if f.hasPrefix("http"), let u = URL(string: f), let host = u.host {
                let site = host.replacingOccurrences(of: "www.", with: "")
                if !webShown {
                    out.append("Téléchargé depuis \(site)" + (u.scheme == "http" ? " (connexion non chiffrée)" : ""))
                    webShown = true
                } else {
                    out.append("Page d'origine : \(site)")
                }
            } else if f.contains("@") {
                out.append("Pièce jointe d'un message de \(f)")
            } else if f.hasPrefix("message:") {
                continue
            } else if !f.hasPrefix("/") && f.count < 160 {
                out.append("Message : « \(f) »")
            }
        }

        // La quarantaine : quelle application l'a fait entrer, et quand.
        if let q = quarantine(path) {
            var line = "Arrivé sur ce Mac"
            if !q.agent.isEmpty { line += " par \(q.agent)" }
            if let d = q.date { line += ", le \(fr.string(from: d))" }
            out.append(line)
        } else if let dl = (md?.value(forAttribute: "kMDItemDownloadedDate") as? [Date])?.first {
            out.append("Téléchargé le \(fr.string(from: dl))")
        }

        // Les indices du chemin et du nom.
        let name = url.lastPathComponent.lowercased()
        if lower.contains("/library/mail") || lower.contains("mail downloads") { out.append("Enregistré depuis Mail") }
        if lower.contains("/library/messages/attachments") { out.append("Reçu dans Messages") }
        if lower.contains("/downloads/") && froms.isEmpty { out.append("Rangé dans Téléchargements") }
        if name.hasPrefix("capture d’écran") || name.hasPrefix("capture d'écran") || name.hasPrefix("screenshot") {
            out.append("Capture d'écran faite sur un Mac")
        }
        if name.range(of: "^img_\\d{4}", options: .regularExpression) != nil { out.append("Nom typique d'une photo d'iPhone ou d'iPad (AirDrop, Photos)") }
        if name.contains("whatsapp") { out.append("Reçu par WhatsApp") }
        if name.hasPrefix("scan") || name.contains("numérisation") || name.contains("numerisation") { out.append("Nom typique d'un document numérisé (scanner)") }

        // Qui l'a produit.
        var makers: [String] = []
        if let c = md?.value(forAttribute: "kMDItemCreator") as? String, !c.isEmpty { makers.append(c) }
        if let apps = md?.value(forAttribute: "kMDItemEncodingApplications") as? [String] {
            makers += apps.filter { !$0.isEmpty && !makers.contains($0) }
        }
        if !makers.isEmpty { out.append("Produit avec : " + makers.prefix(2).joined(separator: ", ")) }
        if let a = md?.value(forAttribute: "kMDItemAuthors") as? [String], !a.isEmpty {
            out.append("Auteur : " + a.prefix(2).joined(separator: ", "))
        }
        let make = md?.value(forAttribute: "kMDItemAcquisitionMake") as? String
        let model = md?.value(forAttribute: "kMDItemAcquisitionModel") as? String
        if make != nil || model != nil {
            let mk = make ?? ""
            let mo = model ?? ""
            let cam = mo.lowercased().hasPrefix(mk.lowercased()) || mk.isEmpty ? mo : (mo.isEmpty ? mk : mk + " " + mo)
            if !cam.isEmpty { out.append("Pris avec : \(cam)") }
        }

        // Les dates.
        if let c = rv?.creationDate { out.append("Créé le \(fr.string(from: c))") }
        if let m = rv?.contentModificationDate, let c = rv?.creationDate, m.timeIntervalSince(c) > 60 {
            out.append("Modifié le \(fr.string(from: m))")
        }
        return out
    }

    /// L'attribut de quarantaine : « 0083;5f1b2c3d;Safari;UUID ».
    private static func quarantine(_ path: String) -> (agent: String, date: Date?)? {
        let name = "com.apple.quarantine"
        let n = getxattr(path, name, nil, 0, 0, 0)
        guard n > 0 else { return nil }
        var buf = [UInt8](repeating: 0, count: n)
        guard getxattr(path, name, &buf, n, 0, 0) == n,
              let s = String(bytes: buf, encoding: .utf8) else { return nil }
        let parts = s.split(separator: ";", omittingEmptySubsequences: false).map(String.init)
        guard parts.count >= 3 else { return nil }
        let date = UInt64(parts[1], radix: 16).map { Date(timeIntervalSince1970: TimeInterval($0)) }
        return (parts[2], date)
    }

    // ─────────────────────────────────────────────────────────
    //  Le texte
    // ─────────────────────────────────────────────────────────

    private static let imageExts: Set<String> = ["jpg", "jpeg", "png", "heic", "tiff", "tif", "gif", "bmp", "webp"]

    /// Le texte du document (20 000 caractères au plus), et s'il vient de l'OCR.
    private static func readText(_ url: URL, ext: String) -> (String, Bool) {
        let cap = 20_000
        if ext == "pdf", let doc = PDFDocument(url: url) {
            var t = ""
            for i in 0..<min(doc.pageCount, 5) {
                t += (doc.page(at: i)?.string ?? "") + "\n"
                if t.count > cap { break }
            }
            if t.trimmingCharacters(in: .whitespacesAndNewlines).count > 40 { return (String(t.prefix(cap)), false) }
            // Un PDF scanné : l'OCR sur les deux premières pages.
            var o = ""
            for i in 0..<min(doc.pageCount, 2) {
                if let p = doc.page(at: i), let cg = FileToolkitAgent.render(p),
                   let s = try? FileToolkitAgent.recognize(cg) { o += s + "\n" }
            }
            return (String(o.prefix(cap)), !o.isEmpty)
        }
        if imageExts.contains(ext), let cg = FileToolkitAgent.loadImage(url),
           let s = try? FileToolkitAgent.recognize(cg) {
            return (String(s.prefix(cap)), !s.isEmpty)
        }
        if ["txt", "md", "csv", "json", "xml", "log", "swift", "py", "js", "html", "htm", "ics", "vcf", "eml"].contains(ext),
           let d = try? Data(contentsOf: url, options: .mappedIfSafe) {
            let s = String(decoding: d.prefix(cap * 2), as: UTF8.self)
            if ext == "html" || ext == "htm",
               let a = try? NSAttributedString(data: Data(s.utf8), options: [.documentType: NSAttributedString.DocumentType.html,
                                                                          .characterEncoding: String.Encoding.utf8.rawValue],
                                               documentAttributes: nil) {
                return (String(a.string.prefix(cap)), false)
            }
            return (String(s.prefix(cap)), false)
        }
        if ["doc", "docx", "rtf", "rtfd", "odt", "webarchive"].contains(ext),
           let a = try? NSAttributedString(url: url, options: [:], documentAttributes: nil) {
            return (String(a.string.prefix(cap)), false)
        }
        return ("", false)
    }

    // ─────────────────────────────────────────────────────────
    //  Le classement
    // ─────────────────────────────────────────────────────────

    private struct Kind {
        let name: String
        let usage: String
        let strong: [String]
        let weak: [String]
    }

    private static let kinds: [Kind] = [
        Kind(name: "Facture", usage: "Justificatif d'achat ou de service : à payer s'il reste un montant dû, puis à conserver (garantie, comptabilité, impôts).",
             strong: ["facture", "invoice", "net a payer", "total ttc", "montant ttc"], weak: ["tva", "ht", "echeance", "reglement", "client", "prelevement"]),
        Kind(name: "Devis", usage: "Proposition de prix à accepter ou refuser avant travaux ou achat ; vérifiez la durée de validité.",
             strong: ["devis", "bon pour accord", "validite de l offre", "proposition commerciale"], weak: ["ttc", "ht", "tva", "signature"]),
        Kind(name: "Relevé bancaire", usage: "Liste des opérations d'un compte sur une période : à vérifier, puis à archiver.",
             strong: ["releve de compte", "releve bancaire", "solde crediteur", "solde debiteur", "ancien solde", "nouveau solde"],
             weak: ["iban", "bic", "operations", "debit", "credit"]),
        Kind(name: "Bulletin de paie", usage: "Fiche de salaire : à conserver sans limite de durée (retraite, droits sociaux).",
             strong: ["bulletin de paie", "bulletin de salaire", "salaire brut", "net a payer avant impot", "net imposable"],
             weak: ["cotisations", "urssaf", "conges payes", "employeur"]),
        Kind(name: "Document fiscal", usage: "Avis ou déclaration d'impôt : à conserver au moins trois ans, utile pour les démarches.",
             strong: ["avis d impot", "revenu fiscal de reference", "finances publiques", "impots gouv", "declaration des revenus", "taxe fonciere", "taxe d habitation"],
             weak: ["impot", "fiscal", "contribuable"]),
        Kind(name: "Contrat", usage: "Engagement entre parties : relisez durée, résiliation et obligations ; à conserver signé.",
             strong: ["contrat", "entre les soussignes", "conditions generales", "conditions particulieres", "le present contrat"],
             weak: ["article", "signature", "resiliation", "duree", "parties"]),
        Kind(name: "Attestation", usage: "Preuve officielle d'une situation (assurance, domicile, droits…) à fournir à un organisme.",
             strong: ["attestation", "certifie que", "atteste que", "fait pour servir et valoir"], weak: ["assure", "beneficiaire", "periode"]),
        Kind(name: "Document médical", usage: "Ordonnance ou document de santé : pour la pharmacie, la mutuelle ou le suivi médical.",
             strong: ["ordonnance", "posologie", "feuille de soins", "compte rendu", "mutuelle", "assurance maladie"],
             weak: ["docteur", "dr", "patient", "traitement", "comprime"]),
        Kind(name: "Billet ou réservation", usage: "Titre de voyage ou réservation : à présenter le jour J (gardez-le accessible hors ligne).",
             strong: ["carte d embarquement", "boarding pass", "e billet", "billet", "reservation", "numero de dossier", "check in"],
             weak: ["depart", "arrivee", "vol", "train", "hotel", "passager", "sncf", "voiture"]),
        Kind(name: "Commande", usage: "Confirmation d'achat en ligne : utile pour le suivi de livraison, un retour ou la garantie.",
             strong: ["confirmation de commande", "votre commande", "numero de commande", "order confirmation", "bon de commande"],
             weak: ["livraison", "expedition", "article", "quantite"]),
        Kind(name: "Curriculum vitæ", usage: "Présentation d'un parcours professionnel, pour une candidature.",
             strong: ["curriculum", "experience professionnelle", "experiences professionnelles", "competences"],
             weak: ["formation", "langues", "centres d interet", "diplome"]),
        Kind(name: "Courrier", usage: "Lettre adressée à une personne ou un organisme : lisez l'objet et la suite demandée.",
             strong: ["veuillez agreer", "madame monsieur", "objet", "nous vous prions"], weak: ["cordialement", "salutations", "reference"]),
        Kind(name: "Notice ou manuel", usage: "Mode d'emploi d'un appareil ou d'un logiciel : à garder avec le produit.",
             strong: ["mode d emploi", "notice", "manuel", "user guide", "instructions de securite", "guide d installation"],
             weak: ["installation", "garantie", "consignes", "avertissement"]),
        Kind(name: "Certificat d'étalonnage", usage: "Preuve métrologique d'un instrument (écarts et incertitudes) : à archiver avec l'équipement.",
             strong: ["certificat d etalonnage", "etalonnage", "incertitude", "constat de verification"],
             weak: ["mesure", "tolerance", "mbar", "instrument", "ecart"]),
        Kind(name: "Ticket ou garantie", usage: "Preuve d'achat en magasin : nécessaire pour un échange ou une garantie.",
             strong: ["ticket de caisse", "garantie", "carte bancaire", "merci de votre visite"], weak: ["total", "caisse", "magasin"])
    ]

    private static func classify(_ r: inout DocReport, ext: String, md: NSMetadataItem?) {
        let hay = " " + BudToolManager.normalize(r.url.deletingPathExtension().lastPathComponent + " " + r.text.prefix(8000)) + " "
        let fname = " " + BudToolManager.normalize(r.url.deletingPathExtension().lastPathComponent) + " "
        var best: (Kind, Int, [String])?
        for k in kinds {
            var score = 0
            var hits: [String] = []
            for w in k.strong where hay.contains(" " + w + " ") {
                score += fname.contains(" " + w + " ") ? 4 : 3
                hits.append(w)
            }
            for w in k.weak where hay.contains(" " + w + " ") { score += 1 }
            if score >= 3 && score > (best?.1 ?? 0) { best = (k, score, hits) }
        }
        if let b = best {
            r.purpose = b.0.name
            r.purposeWhy = "indices : " + b.2.prefix(3).map { "« \($0) »" }.joined(separator: ", ")
            r.usage = b.0.usage
            return
        }
        // Pas de contenu reconnu : le type parle.
        let name = r.url.lastPathComponent.lowercased()
        switch ext {
        case _ where name.contains("capture") || name.hasPrefix("screenshot"):
            r.purpose = "Capture d'écran"
            r.usage = "Image d'un écran : souvent temporaire, à supprimer une fois utilisée."
        case "jpg", "jpeg", "heic", "png", "tiff", "tif", "gif", "webp", "bmp":
            let camera = md?.value(forAttribute: "kMDItemAcquisitionModel") != nil
            r.purpose = camera ? "Photo" : "Image"
            r.usage = camera ? "Photo prise avec un appareil : souvenir ou document photographié." : "Image ou illustration."
        case "mov", "mp4", "m4v", "avi", "mkv": r.purpose = "Vidéo"; r.usage = "Fichier vidéo."
        case "mp3", "m4a", "wav", "aac", "flac", "aiff": r.purpose = "Audio"; r.usage = "Musique, enregistrement ou mémo vocal."
        case "dmg", "pkg", "mpkg":
            r.purpose = "Installeur d'application"
            r.usage = "Sert à installer un logiciel ; une fois installé, il peut être supprimé. N'ouvrez que s'il vient d'un éditeur de confiance."
        case "app": r.purpose = "Application"; r.usage = "Un programme à lancer."
        case "zip", "rar", "7z", "tar", "gz", "tgz": r.purpose = "Archive"; r.usage = "Plusieurs fichiers compressés en un : à décompresser pour les utiliser."
        case "ics": r.purpose = "Invitation de calendrier"; r.usage = "Événement à ajouter à votre agenda."
        case "vcf": r.purpose = "Fiche contact"; r.usage = "Coordonnées à ajouter à Contacts."
        case "xls", "xlsx", "csv", "numbers": r.purpose = "Tableur"; r.usage = "Données en tableau (calculs, listes, suivi)."
        case "ppt", "pptx", "key": r.purpose = "Présentation"; r.usage = "Diaporama à projeter ou partager."
        case "swift", "py", "js", "ts", "sh", "command", "html", "css", "json":
            r.purpose = "Code ou données techniques"; r.usage = "Fichier de programme ou de configuration."
        case "torrent": r.purpose = "Fichier torrent"; r.usage = "Lien de téléchargement pair-à-pair."
        default:
            r.purpose = r.text.isEmpty ? "Indéterminé" : "Document"
            r.usage = r.text.isEmpty ? "Le contenu n'est pas lisible directement par BUD ; la provenance ci-dessous aide à le situer."
                                     : "Aucun type de document courant reconnu dans le texte."
        }
    }

    // ─────────────────────────────────────────────────────────
    //  Les champs clés
    // ─────────────────────────────────────────────────────────

    private static func facts(_ text: String, md: NSMetadataItem?, purpose: String) -> [String] {
        guard !text.isEmpty else {
            if let t = md?.value(forAttribute: "kMDItemTitle") as? String, !t.isEmpty { return ["Titre : \(t)"] }
            return []
        }
        var out: [String] = []
        let ns = text as NSString
        func first(_ pattern: String, group: Int = 1) -> String? {
            guard let rx = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
                  let m = rx.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)),
                  m.range(at: group).location != NSNotFound else { return nil }
            return ns.substring(with: m.range(at: group)).trimmingCharacters(in: .whitespacesAndNewlines)
        }

        // L'émetteur : la première ligne parlante.
        let lines = text.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { $0.count >= 3 && $0.count <= 60 && $0.rangeOfCharacter(from: .letters) != nil }
        if let first = lines.first { out.append("En-tête : \(first)") }
        if let t = md?.value(forAttribute: "kMDItemTitle") as? String, !t.isEmpty, t != lines.first { out.append("Titre : \(t)") }

        // Le montant : après « total », « net à payer », sinon le plus grand.
        let money = "(\\d{1,3}(?:[ .\\u00a0\\u202f]\\d{3})*(?:[.,]\\d{2})?)\\s?(?:€|eur\\b|euros?)"
        if let m = first("(?:total\\s*(?:ttc|à payer|a payer|general|général)?|net\\s*à\\s*payer|net\\s*a\\s*payer|montant\\s*(?:ttc|total|dû|du)?)\\s*[:\\-]?\\s*" + money) {
            out.append("Montant : \(m) €")
        } else if let rx = try? NSRegularExpression(pattern: money, options: [.caseInsensitive]) {
            let values = rx.matches(in: text, range: NSRange(location: 0, length: ns.length)).compactMap { m -> (String, Double)? in
                let s = ns.substring(with: m.range(at: 1))
                let v = Double(s.replacingOccurrences(of: " ", with: "").replacingOccurrences(of: "\u{a0}", with: "")
                    .replacingOccurrences(of: "\u{202f}", with: "").replacingOccurrences(of: ".", with: "")
                    .replacingOccurrences(of: ",", with: ".")) ?? 0
                return (s, v)
            }
            if let m = values.max(by: { $0.1 < $1.1 }), m.1 > 0 { out.append("Montant le plus élevé : \(m.0) €") }
        }

        // Le numéro.
        if let n = first("(?:facture|invoice|devis|commande|order|dossier|contrat|référence|reference|réf\\.?)\\s*(?:n[°o]|num[ée]ro|#|no\\.?)?\\s*[:.]?\\s*([A-Z0-9][A-Z0-9\\-/]{3,24})") {
            if n.rangeOfCharacter(from: .decimalDigits) != nil { out.append("Numéro : \(n)") }
        }

        // Les dates.
        let date = "(\\d{1,2}[/.\\-]\\d{1,2}[/.\\-]\\d{2,4}|\\d{1,2}\\s+(?:janvier|février|fevrier|mars|avril|mai|juin|juillet|août|aout|septembre|octobre|novembre|décembre|decembre)\\s+\\d{4})"
        if let d = first("(?:échéance|echeance|à payer avant|a payer avant|date limite|avant le)\\s*[:\\-]?\\s*(?:le\\s*)?" + date) {
            out.append("Échéance : \(d)")
        }
        if let d = first(date) { out.append("Date : \(d)") }
        return out
    }

    // ─────────────────────────────────────────────────────────
    //  Les points d'attention
    // ─────────────────────────────────────────────────────────

    private static func flags(_ text: String, url: URL, ext: String, origin: [String]) -> [String] {
        var out: [String] = []
        let compact = text.replacingOccurrences(of: " ", with: "").uppercased()
        if compact.range(of: "FR\\d{2}\\d{10}[0-9A-Z]{11}\\d{2}", options: .regularExpression) != nil
            || compact.range(of: "\\bIBAN", options: .regularExpression) != nil {
            out.append("Contient des coordonnées bancaires (IBAN) : document sensible, à ne partager qu'avec des destinataires de confiance.")
        }
        if text.range(of: "\\b[12]\\s?\\d{2}\\s?(0[1-9]|1[0-2])\\s?(\\d{2}|2A|2B)\\s?\\d{3}\\s?\\d{3}\\s?\\d{2}\\b", options: .regularExpression) != nil {
            out.append("Semble contenir un numéro de sécurité sociale : document sensible.")
        }
        if ["dmg", "pkg", "mpkg", "app", "command", "sh", "exe"].contains(ext) && origin.contains(where: { $0.hasPrefix("Téléchargé") }) {
            out.append("Fichier exécutable venu d'Internet : ne l'ouvrez que si vous connaissez et faites confiance à son éditeur.")
        }
        if origin.contains(where: { $0.contains("non chiffrée") }) {
            out.append("Téléchargé sans chiffrement (http) : son contenu a pu être modifié en route.")
        }
        return out
    }
}
