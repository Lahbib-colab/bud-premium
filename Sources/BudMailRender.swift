import Cocoa
import WebKit

// ═══════════════════════════════════════════════════════════
//  Lire un courriel comme il a été écrit
//
//  Jusqu'ici le lecteur montrait les 8 premiers kilo-octets de
//  la première section, débarrassés de leurs balises. D'où les
//  trois défauts qu'on voyait : des accents en « Ã© » (le
//  quoted-printable décodé caractère par caractère au lieu
//  d'octet par octet), des symboles au milieu du texte (le
//  texte brut d'une page faite pour être mise en page) et pas
//  une image.
//
//  Désormais le message entier est rapatrié, en octets, puis :
//    1. découpé selon sa structure MIME, partie par partie ;
//    2. chaque partie décodée (base64, quoted-printable) puis
//       lue dans SON jeu de caractères ;
//    3. la version HTML préférée, ses images intégrées
//       (cid:) remplacées par leurs données ;
//    4. affichée dans une vue web sans JavaScript, sans
//       cookies, sous une politique de sécurité stricte.
//
//  Un message suspect n'a pas droit aux images distantes : une
//  image distante est aussi un accusé de lecture.
// ═══════════════════════════════════════════════════════════

/// Ce qu'un message a à montrer.
struct MailContent {
    var html: String?
    var text: String?
    /// Les images intégrées, par Content-ID : (type, octets).
    var inline: [String: (String, Data)] = [:]
    /// Les images jointes sans référence dans le HTML : montrées en bas.
    var loose: [(String, Data)] = []
    /// Le message a été coupé au rapatriement (très gros).
    var truncated = false
}

enum MimeParser {

    // ── Jeux de caractères ──

    /// Des octets vers du texte, dans le jeu déclaré ; à défaut UTF-8, puis
    /// Windows-1252 — le « Latin-1 » réel de la plupart des messages qui se
    /// disent ISO-8859-1.
    static func string(_ d: Data, charset: String?) -> String {
        if let raw = charset?.trimmingCharacters(in: CharacterSet(charactersIn: "\"' ")).lowercased(),
           !raw.isEmpty {
            let name = raw == "iso-8859-1" || raw == "latin1" || raw == "us-ascii" ? "windows-1252" : raw
            let cf = CFStringConvertIANACharSetNameToEncoding(name as CFString)
            if cf != kCFStringEncodingInvalidId {
                let enc = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(cf))
                if let s = String(data: d, encoding: enc) { return s }
            }
        }
        if let s = String(data: d, encoding: .utf8) { return s }
        if let s = String(data: d, encoding: .windowsCP1252) { return s }
        return String(decoding: d, as: UTF8.self)
    }

    // ── Encodages de transfert ──

    private static func hex(_ c: UInt8) -> UInt8? {
        switch c {
        case 48...57:  return c - 48
        case 65...70:  return c - 55
        case 97...102: return c - 87
        default:       return nil
        }
    }

    /// Quoted-printable, octet par octet : « =C3=A9 » donne deux octets,
    /// qui ensemble font un « é ».
    static func quotedPrintable(_ d: Data) -> Data {
        let b = [UInt8](d)
        var out = Data(capacity: b.count)
        var i = 0
        while i < b.count {
            let x = b[i]
            if x == 61 {   // =
                // Coupure douce : « = » en fin de ligne, éventuellement
                // suivi d'espaces, disparaît avec son retour à la ligne.
                var j = i + 1
                while j < b.count, b[j] == 32 || b[j] == 9 { j += 1 }
                if j < b.count, b[j] == 13 || b[j] == 10 {
                    if b[j] == 13, j + 1 < b.count, b[j + 1] == 10 { j += 1 }
                    i = j + 1
                    continue
                }
                if j >= b.count { break }
                if i + 2 < b.count, let h = hex(b[i + 1]), let l = hex(b[i + 2]) {
                    out.append(h << 4 | l)
                    i += 3
                    continue
                }
            }
            out.append(x)
            i += 1
        }
        return out
    }

    private static func decode(_ d: Data, _ enc: String) -> Data {
        switch enc {
        case "base64":
            let s = String(decoding: d, as: UTF8.self)
            return Data(base64Encoded: s, options: .ignoreUnknownCharacters) ?? Data()
        case "quoted-printable":
            return quotedPrintable(d)
        default:
            return d
        }
    }

    // ── En-têtes ──

    private static func split(_ d: Data) -> ([String: String], Data) {
        let crlf = d.range(of: Data([13, 10, 13, 10]))
        let lf = d.range(of: Data([10, 10]))
        let cut: Range<Data.Index>?
        switch (crlf, lf) {
        case let (a?, b?): cut = a.lowerBound <= b.lowerBound ? a : b
        case let (a?, nil): cut = a
        case let (nil, b?): cut = b
        default: cut = nil
        }
        guard let c = cut else { return ([:], d) }
        let head = String(decoding: d.subdata(in: d.startIndex..<c.lowerBound), as: UTF8.self)
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\n[ \t]+", with: " ", options: .regularExpression)
        var h: [String: String] = [:]
        for line in head.split(separator: "\n") {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let k = line[line.startIndex..<colon].lowercased().trimmingCharacters(in: .whitespaces)
            let v = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            if h[k] == nil { h[k] = v }
        }
        return (h, d.subdata(in: c.upperBound..<d.endIndex))
    }

    /// « text/html; charset="utf-8" » → ("text/html", ["charset": "utf-8"]).
    private static func params(_ v: String) -> (String, [String: String]) {
        let parts = v.split(separator: ";", omittingEmptySubsequences: true)
        let main = parts.first.map { $0.trimmingCharacters(in: .whitespaces).lowercased() } ?? ""
        var p: [String: String] = [:]
        for raw in parts.dropFirst() {
            guard let eq = raw.firstIndex(of: "=") else { continue }
            var k = raw[raw.startIndex..<eq].trimmingCharacters(in: .whitespaces).lowercased()
            var val = raw[raw.index(after: eq)...].trimmingCharacters(in: .whitespaces)
            if val.hasPrefix("\"") && val.hasSuffix("\"") && val.count >= 2 { val = String(val.dropFirst().dropLast()) }
            // RFC 2231 : « filename*=utf-8''nom%20%C3%A9 ».
            if k.hasSuffix("*") {
                k.removeLast()
                if let q = val.range(of: "''") { val = String(val[q.upperBound...]) }
                val = val.removingPercentEncoding ?? val
            }
            p[k] = val
        }
        return (main, p)
    }

    // ── Structure ──

    /// Les parties d'un multipart, entre ses délimiteurs.
    private static func parts(_ body: Data, boundary: String) -> [Data] {
        let delim = Data(("--" + boundary).utf8)
        var out: [Data] = []
        var marks: [Range<Data.Index>] = []
        var from = body.startIndex
        while from < body.endIndex, let r = body.range(of: delim, in: from..<body.endIndex) {
            marks.append(r)
            from = r.upperBound
        }
        guard marks.count >= 1 else { return [] }
        for (i, m) in marks.enumerated() {
            // « --frontière-- » ferme le multipart.
            if m.upperBound + 1 < body.endIndex, body[m.upperBound] == 45, body[m.upperBound + 1] == 45 { break }
            // Le reste de la ligne du délimiteur.
            var start = m.upperBound
            while start < body.endIndex, body[start] != 10 { start += 1 }
            if start < body.endIndex { start += 1 }
            let end = i + 1 < marks.count ? marks[i + 1].lowerBound : body.endIndex
            guard start < end else { continue }
            var e = end
            // Le retour à la ligne qui précède le délimiteur suivant lui appartient.
            if e > start, body[e - 1] == 10 { e -= 1 }
            if e > start, body[e - 1] == 13 { e -= 1 }
            out.append(body.subdata(in: start..<e))
        }
        return out
    }

    static func parse(_ raw: Data) -> MailContent {
        var c = MailContent()
        walk(raw, &c, depth: 0)
        return c
    }

    private static func walk(_ d: Data, _ c: inout MailContent, depth: Int) {
        guard depth < 12 else { return }
        let (h, body) = split(d)
        let (type, p) = params(h["content-type"] ?? "text/plain; charset=us-ascii")
        let enc = (h["content-transfer-encoding"] ?? "").trimmingCharacters(in: .whitespaces).lowercased()

        if type.hasPrefix("multipart/"), let b = p["boundary"], !b.isEmpty {
            for part in parts(body, boundary: b) { walk(part, &c, depth: depth + 1) }
            return
        }
        if type == "message/rfc822" {
            walk(decode(body, enc), &c, depth: depth + 1)
            return
        }
        let data = decode(body, enc)
        let (disp, dp) = params(h["content-disposition"] ?? "")
        let attached = disp == "attachment"
        if type == "text/html" && !attached && c.html == nil {
            var cs = p["charset"]
            if cs == nil {
                // Sans jeu déclaré dans l'en-tête, le HTML le dit souvent lui-même.
                let peek = String(decoding: data.prefix(4096), as: UTF8.self)
                if let r = peek.range(of: "charset=[\"']?([A-Za-z0-9_\\-]+)", options: [.regularExpression, .caseInsensitive]) {
                    cs = String(peek[r]).components(separatedBy: "=").last?
                        .trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
                }
            }
            c.html = string(data, charset: cs)
        } else if type == "text/plain" && !attached && c.text == nil {
            c.text = string(data, charset: p["charset"])
        } else if type.hasPrefix("image/"), !data.isEmpty, data.count < 6_000_000 {
            if let id = h["content-id"]?.trimmingCharacters(in: CharacterSet(charactersIn: "<> ")), !id.isEmpty {
                c.inline[id] = (type, data)
            } else if c.loose.count < 8 {
                _ = dp
                c.loose.append((type, data))
            }
        }
    }
}

// ═══════════════════════════════════════════════════════════
//  Rapatriement : le message entier, en octets
// ═══════════════════════════════════════════════════════════

extension GmailClient {
    /// Plusieurs messages complets sur une seule connexion : ouvrir une
    /// session TLS et s'authentifier coûte plus cher que lire un message.
    /// Chaque message est plafonné : au-delà, ce sont des pièces jointes,
    /// que le lecteur va chercher à part.
    static func rawMessages(user: String, auth: GmailAuthMode, uids: [String],
                            maxBytes: Int = 6_000_000) -> [String: Data] {
        let wanted = uids.filter { !$0.isEmpty && $0.allSatisfy { $0.isNumber } }
        guard !wanted.isEmpty, let s = TLSLineSocket(host: imapHost, port: 993) else { return [:] }
        defer { s.close() }
        _ = s.readLine()
        switch auth {
        case .appPassword(let p): s.write("m1 LOGIN \"\(user)\" \"\(normalizedPassword(p))\"")
        case .oauth(let token):   s.write("m1 AUTHENTICATE XOAUTH2 \(token)")
        }
        var logged = false
        while let l = s.readLine() {
            if l.hasPrefix("m1 OK") { logged = true; break }
            if l.hasPrefix("m1 NO") || l.hasPrefix("m1 BAD") { break }
            if l.hasPrefix("+ ") { s.write("") }
        }
        guard logged else { return [:] }
        // EXAMINE : lire ici ne marque rien comme lu.
        s.write("m2 EXAMINE INBOX")
        while let l = s.readLine() { if l.hasPrefix("m2 ") { break } }

        var out: [String: Data] = [:]
        for (i, uid) in wanted.enumerated() {
            let tag = "f\(i)"
            s.write("\(tag) UID FETCH \(uid) (BODY.PEEK[]<0.\(maxBytes)>)")
            var got: Data?
            while let l = s.readLine(timeout: 30) {
                if l.hasPrefix("\(tag) ") { break }
                if got == nil, l.hasPrefix("*"),
                   let r = l.range(of: "\\{[0-9]+\\}$", options: .regularExpression),
                   let n = Int(l[r].dropFirst().dropLast()), n > 0 {
                    got = s.readBytes(n)
                    if got == nil { break }
                }
            }
            if let d = got { out[uid] = d }
        }
        s.write("m9 LOGOUT")
        return out
    }
}

/// Les messages déjà lus et analysés, en mémoire : rouvrir un message est
/// instantané, et ceux du haut de la boîte sont préparés d'avance.
final class MailContentCache {
    static let shared = MailContentCache()
    private var store: [String: MailContent] = [:]
    private var order: [String] = []
    private var inflight: Set<String> = []
    private let lock = NSLock()
    private let queue = DispatchQueue(label: "fr.lahbib.bud.mailcontent", qos: .userInitiated)

    func get(_ uid: String) -> MailContent? {
        lock.lock(); defer { lock.unlock() }
        return store[uid]
    }

    private func put(_ uid: String, _ c: MailContent) {
        lock.lock(); defer { lock.unlock() }
        store[uid] = c
        order.removeAll { $0 == uid }
        order.append(uid)
        // Une cinquantaine de messages : la mémoire reste raisonnable même
        // avec des images intégrées.
        while order.count > 50 { store[order.removeFirst()] = nil }
    }

    /// Charge un message (ou le rend s'il est déjà là), sur le fil principal.
    func load(_ uid: String, done: @escaping (MailContent?) -> Void) {
        if let c = get(uid) { done(c); return }
        queue.async { [weak self] in
            guard let s = self else { return }
            if let c = s.get(uid) { DispatchQueue.main.async { done(c) }; return }
            let c = s.fetch([uid])[uid]
            DispatchQueue.main.async { done(c) }
        }
    }

    /// Prépare en fond les premiers messages de la boîte, sur une connexion.
    func prefetch(_ uids: [String]) {
        lock.lock()
        let todo = uids.filter { store[$0] == nil && !inflight.contains($0) }.prefix(8)
        todo.forEach { inflight.insert($0) }
        lock.unlock()
        guard !todo.isEmpty else { return }
        DispatchQueue.global(qos: .utility).async { [weak self] in
            _ = self?.fetch(Array(todo))
        }
    }

    private func fetch(_ uids: [String]) -> [String: MailContent] {
        defer {
            lock.lock(); uids.forEach { inflight.remove($0) }; lock.unlock()
        }
        guard let (user, auth) = MailRouter.mode() else { return [:] }
        let cap = 6_000_000
        var out: [String: MailContent] = [:]
        for (uid, raw) in GmailClient.rawMessages(user: user, auth: auth, uids: uids, maxBytes: cap) {
            var c = MimeParser.parse(raw)
            c.truncated = raw.count >= cap
            if c.html == nil && c.text == nil && c.loose.isEmpty { continue }
            put(uid, c)
            out[uid] = c
        }
        return out
    }
}

// ═══════════════════════════════════════════════════════════
//  Mise en page
// ═══════════════════════════════════════════════════════════

enum MailRenderer {

    private static func esc(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }

    private static func rx(_ s: String, _ p: String, _ t: String) -> String {
        s.replacingOccurrences(of: p, with: t, options: [.regularExpression, .caseInsensitive])
    }

    /// Retire ce qui pourrait agir : scripts, cadres, objets, formulaires,
    /// gestionnaires d'événements, liens `javascript:`. Le JavaScript est de
    /// toute façon coupé dans la vue ; ceci retire aussi ce qu'il resterait
    /// de visible et d'inutile.
    static func sanitize(_ html: String) -> String {
        var s = html
        s = rx(s, "<script\\b[\\s\\S]*?</script\\s*>", "")
        s = rx(s, "<(iframe|object|embed|applet|frameset|noscript)\\b[\\s\\S]*?</\\1\\s*>", "")
        s = rx(s, "<(script|iframe|object|embed|applet|frame|frameset|base|link\\b(?![^>]*stylesheet))\\b[^>]*>", "")
        s = rx(s, "<meta\\b[^>]*(http-equiv|charset)[^>]*>", "")
        s = rx(s, "</?form\\b[^>]*>", "")
        s = rx(s, "\\son[a-z]+\\s*=\\s*(\"[^\"]*\"|'[^']*'|[^\\s>]+)", "")
        s = rx(s, "(href|src|action)\\s*=\\s*([\"'])\\s*(javascript|vbscript|data:text/html)[^\"']*\\2", "$1=$2#$2")
        return s
    }

    private static func dataURI(_ mime: String, _ d: Data) -> String {
        "data:\(mime);base64," + d.base64EncodedString()
    }

    private static func gallery(_ c: MailContent) -> String {
        guard !c.loose.isEmpty else { return "" }
        return "<div class=\"bud-gallery\">" + c.loose.map { "<img src=\"\(dataURI($0.0, $0.1))\" alt=\"\">" }.joined() + "</div>"
    }

    /// La page à afficher. `remote` autorise les images distantes.
    /// Rend aussi vrai si le message contenait des images distantes.
    static func page(_ c: MailContent, dark: Bool, remote: Bool) -> (html: String, hasRemote: Bool, isHTML: Bool) {
        let img = remote ? "data: https: http:" : "data:"
        let csp = "default-src 'none'; img-src \(img); style-src 'unsafe-inline' https: http:; font-src data: https: http:; media-src 'none'; form-action 'none'"
        let head = """
        <meta http-equiv="Content-Security-Policy" content="\(csp)">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <meta name="color-scheme" content="light">
        """
        if var h = c.html, !h.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            h = sanitize(h)
            // Les images intégrées : cid:… → leurs octets.
            for (id, v) in c.inline {
                let uri = dataURI(v.0, v.1)
                h = h.replacingOccurrences(of: "cid:" + id, with: uri, options: .caseInsensitive)
                if let enc = id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed), enc != id {
                    h = h.replacingOccurrences(of: "cid:" + enc, with: uri, options: .caseInsensitive)
                }
            }
            let hasRemote = h.range(of: "(src|background)\\s*=\\s*[\"']?\\s*https?:|url\\(\\s*[\"']?https?:",
                                    options: [.regularExpression, .caseInsensitive]) != nil
            // Une feuille de papier blanche : les courriels HTML sont dessinés
            // pour elle, et les repeindre en sombre casserait leurs couleurs.
            let style = """
            <style>
            html{background:#ffffff}
            body{margin:0;padding:18px 20px;font:14px/1.45 -apple-system,"Helvetica Neue",Helvetica,Arial,sans-serif;color:#1d1d1f;overflow-wrap:break-word;-webkit-text-size-adjust:100%}
            img{max-width:100%;height:auto}
            table{border-collapse:collapse}
            pre{white-space:pre-wrap}
            a{color:#0a64d8}
            .bud-gallery img{display:block;margin:14px auto 0;border-radius:10px}
            </style>
            """
            let extra = gallery(c) + (c.truncated ? "<p style=\"color:#888;font-size:12px\">Message tronqué : il dépasse 6 Mo.</p>" : "")
            var doc: String
            if let r = h.range(of: "<head[^>]*>", options: [.regularExpression, .caseInsensitive]) {
                doc = h
                doc.insert(contentsOf: head + style, at: r.upperBound)
            } else {
                doc = "<!doctype html><html><head>" + head + style + "</head><body>" + h + "</body></html>"
            }
            if let r = doc.range(of: "</body>", options: [.caseInsensitive, .backwards]) {
                doc.insert(contentsOf: extra, at: r.lowerBound)
            } else {
                doc += extra
            }
            return (doc, hasRemote, true)
        }
        return (plain(c.text ?? "", dark: dark, extra: gallery(c)), false, false)
    }

    /// Le texte brut, mis en page aux couleurs de BUD, liens cliquables.
    static func plain(_ text: String, dark: Bool, extra: String = "") -> String {
        var t = esc(text.replacingOccurrences(of: "\r\n", with: "\n"))
        t = t.replacingOccurrences(of: "\n{3,}", with: "\n\n", options: .regularExpression)
        t = t.replacingOccurrences(of: "(https?://[^\\s<>\"']+[^\\s<>\"'.,;:!?)\\]])",
                                   with: "<a href=\"$1\">$1</a>", options: .regularExpression)
        let fg = dark ? "rgba(255,255,255,.88)" : "rgba(0,0,0,.84)"
        let link = dark ? "#6cb2ff" : "#0a64d8"
        return """
        <!doctype html><html><head>
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; img-src data:; style-src 'unsafe-inline'">
        <style>
        html,body{background:transparent}
        body{margin:0;padding:14px 18px;font:13.5px/1.55 -apple-system,"Helvetica Neue",sans-serif;color:\(fg);white-space:pre-wrap;overflow-wrap:anywhere}
        a{color:\(link);text-decoration:none}
        img{max-width:100%;height:auto;display:block;margin:14px auto 0;border-radius:10px}
        </style></head><body>\(t)\(extra)</body></html>
        """
    }
}

// ═══════════════════════════════════════════════════════════
//  La vue
// ═══════════════════════════════════════════════════════════

/// Une vue web de lecture : pas de JavaScript, pas de cookies, pas de
/// navigation. Un lien ouvre le navigateur ; la page s'ajuste à la largeur.
final class MailBodyView: NSView, WKNavigationDelegate {
    private let web: WKWebView
    private let paper = NSView()
    /// Consulté avant d'ouvrir un lien : un message suspect demande confirmation.
    var confirmLink: ((URL) -> Bool)?
    private var isHTML = false

    override init(frame: NSRect) {
        let cfg = WKWebViewConfiguration()
        cfg.defaultWebpagePreferences.allowsContentJavaScript = false
        cfg.websiteDataStore = .nonPersistent()
        cfg.suppressesIncrementalRendering = true
        web = WKWebView(frame: NSRect(origin: .zero, size: frame.size), configuration: cfg)
        super.init(frame: frame)
        wantsLayer = true
        paper.frame = bounds
        paper.autoresizingMask = [.width, .height]
        paper.wantsLayer = true
        paper.layer?.cornerRadius = 12
        paper.layer?.masksToBounds = true
        addSubview(paper)
        web.frame = paper.bounds
        web.autoresizingMask = [.width, .height]
        web.navigationDelegate = self
        web.setValue(false, forKey: "drawsBackground")
        web.allowsMagnification = true
        paper.addSubview(web)
    }
    required init?(coder: NSCoder) { fatalError() }

    func show(html: String, paperWhite: Bool) {
        isHTML = paperWhite
        paper.layer?.backgroundColor = paperWhite ? NSColor.white.cgColor : NSColor.clear.cgColor
        web.pageZoom = 1
        web.loadHTMLString(html, baseURL: nil)
    }

    func showText(_ text: String) {
        show(html: MailRenderer.plain(text, dark: TH.dark), paperWhite: false)
    }

    /// Un courriel dessiné pour 640 points dans une vue de 600 : on réduit
    /// d'autant plutôt que de faire défiler de côté.
    private func fit() {
        guard isHTML else { return }
        web.evaluateJavaScript("Math.max(document.documentElement.scrollWidth, document.body ? document.body.scrollWidth : 0)") { [weak self] v, _ in
            guard let s = self, let w = (v as? NSNumber).map({ CGFloat($0.doubleValue) }), w > 0 else { return }
            let avail = s.web.bounds.width
            if w > avail + 4 { s.web.pageZoom = max(0.55, (avail / w * 100).rounded(.down) / 100) }
        }
    }

    func webView(_ w: WKWebView, didFinish n: WKNavigation!) { fit() }

    override func setFrameSize(_ s: NSSize) {
        let changed = abs(s.width - frame.width) > 1
        super.setFrameSize(s)
        if changed && isHTML {
            web.pageZoom = 1
            fit()
        }
    }

    func webView(_ w: WKWebView, decidePolicyFor a: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        // Seul le document qu'on a chargé s'affiche ici ; tout le reste est
        // un clic, qui part dans le navigateur.
        if a.navigationType == .other, a.request.url?.scheme == "about" || a.request.url == nil {
            decisionHandler(.allow); return
        }
        if a.targetFrame?.isMainFrame == true, a.navigationType == .other,
           a.request.url?.absoluteString == "about:blank" {
            decisionHandler(.allow); return
        }
        decisionHandler(.cancel)
        guard a.navigationType == .linkActivated, let u = a.request.url,
              ["http", "https", "mailto"].contains(u.scheme?.lowercased() ?? "") else { return }
        if confirmLink?(u) ?? true { NSWorkspace.shared.open(u) }
    }
}
