import Cocoa

// ═══════════════════════════════════════════════════════════
//  La lecture dans l'onglet Courrier
//
//  Le message s'ouvre à la place de la liste, dans le même
//  panneau : pas de fenêtre à part qui se perd derrière BUD.
//  Trois états :
//
//    • déplié    il prend la place de la liste et de la carte
//                d'analyse ;
//    • replié    il ne garde que son en-tête, à la place de la
//                carte d'analyse, et la liste revient au-dessus ;
//    • fermé     la boîte comme avant.
//
//  Échap ferme, le chevron replie. Tout ce qu'il montre est le
//  message réel : sa version complète vient du cache ou du
//  serveur, et faute de mieux, le texte déjà connu.
// ═══════════════════════════════════════════════════════════

final class MailInlineReader: NSView {

    static let headerHeight: CGFloat = 58

    private(set) var message: MailMessage?
    private(set) var collapsed = false

    var onClose: (() -> Void)?
    var onCollapse: ((Bool) -> Void)?
    var onIsolate: ((MailMessage) -> Void)?
    var onStatus: ((String) -> Void)?

    private let disc = InitialsDisc(frame: NSRect(x: 0, y: 0, width: 36, height: 36))
    private let sender = NSTextField(labelWithString: "")
    private let meta = NSTextField(labelWithString: "")
    private let body = MailBodyView(frame: NSRect(x: 0, y: 0, width: 400, height: 200))
    private let attach = NSView()
    private var buttons: [GlassButton] = []
    private var imagesBtn: GlassButton!
    private var unsubBtn: GlassButton!
    private var isolateBtn: GlassButton!
    private var foldBtn: GlassButton!
    private var closeBtn: GlassButton!

    private var shown: MailContent?
    private var imagesBlocked = false

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = Radius.l
        layer?.masksToBounds = true
        layer?.borderWidth = 0.8

        addSubview(disc)
        sender.font = NSFont.systemFont(ofSize: 13.5, weight: .bold)
        sender.lineBreakMode = .byTruncatingTail
        meta.font = NSFont.systemFont(ofSize: 11, weight: .medium)
        meta.lineBreakMode = .byTruncatingTail
        addSubview(sender)
        addSubview(meta)

        func pill(_ title: String, _ icon: String, tip: String) -> GlassButton {
            let b = GlassButton(frame: NSRect(x: 0, y: 0, width: 30, height: 28), title: title, icon: icon, compact: true)
            b.frame.size.width = title.isEmpty ? 30 : b.idealWidth()
            b.toolTip = tip
            addSubview(b)
            return b
        }
        imagesBtn = pill("Images", "photo", tip: "Charger les images distantes de ce message signalé — l'expéditeur saura que vous l'avez ouvert.")
        imagesBtn.onClick = { [weak self] _ in self?.render(remote: true) }
        unsubBtn = pill("Se désabonner", "bell.slash", tip: "Ouvre la page de désabonnement déclarée par l'expéditeur.")
        isolateBtn = pill("Isoler", "shield.lefthalf.filled", tip: "Déplacer ce message dans les indésirables.")
        isolateBtn.destructive = true
        isolateBtn.onClick = { [weak self] _ in
            guard let s = self, let m = s.message else { return }
            s.onIsolate?(m)
        }
        foldBtn = pill("", "chevron.down", tip: "Replier / déplier le message")
        foldBtn.onClick = { [weak self] _ in self?.setCollapsed(!(self?.collapsed ?? false)) }
        closeBtn = pill("", "xmark", tip: "Fermer (Échap)")
        closeBtn.onClick = { [weak self] _ in self?.onClose?() }

        addSubview(attach)
        body.confirmLink = { [weak self] u in self?.confirmOpen(u) ?? false }
        addSubview(body)
        applyTheme()
    }
    required init?(coder: NSCoder) { fatalError() }

    // ── Clavier ──

    override var acceptsFirstResponder: Bool { true }
    override func keyDown(with e: NSEvent) {
        if e.keyCode == 53 { onClose?(); return }   // Échap
        super.keyDown(with: e)
    }

    // ── Apparence ──

    func applyTheme() {
        layer?.backgroundColor = TH.fill(0.07).cgColor
        layer?.borderColor = TH.fill(0.12).cgColor
        sender.textColor = TH.text
        meta.textColor = TH.dim(0.55)
    }

    override func layout() {
        super.layout()
        let W = bounds.width, H = bounds.height
        let hh = MailInlineReader.headerHeight
        disc.frame = NSRect(x: 12, y: H - hh / 2 - 18, width: 36, height: 36)

        // Les boutons de droite, de droite à gauche ; les absents ne prennent
        // pas de place.
        var x = W - 10
        for b in [closeBtn!, foldBtn!, isolateBtn!, unsubBtn!, imagesBtn!] where !b.isHidden {
            x -= b.frame.width
            b.frame.origin = NSPoint(x: x, y: H - hh / 2 - 14)
            x -= 6
        }
        let textW = max(80, x - 58 - 6)
        sender.frame = NSRect(x: 58, y: H - 29, width: textW, height: 18)
        meta.frame = NSRect(x: 58, y: H - 47, width: textW, height: 15)

        let hasAttach = !attach.subviews.isEmpty && !collapsed
        attach.isHidden = !hasAttach
        attach.frame = NSRect(x: 12, y: H - hh - 32, width: W - 24, height: 28)
        let top = H - hh - (hasAttach ? 36 : 2)
        body.isHidden = collapsed
        body.frame = NSRect(x: 8, y: 8, width: W - 16, height: max(40, top - 8))
    }

    // ── Contenu ──

    func show(_ m: MailMessage) {
        message = m
        disc.message = m
        sender.stringValue = m.shortSender.isEmpty ? "(expéditeur inconnu)" : m.shortSender
        var line = m.subject.isEmpty ? "(sans objet)" : m.subject
        line += "  ·  " + m.shortDate
        let lvl = m.threat.level
        if lvl != .clean { line += "  ·  " + lvl.label }
        meta.stringValue = line
        meta.textColor = lvl == .clean ? TH.dim(0.55) : lvl.color
        toolTip = "\(m.shortSender) <\(m.address)>\n\(m.subject)"

        let link = unsubscribeLink(m)
        unsubBtn.isHidden = link == nil || lvl != .clean
        unsubBtn.onClick = { [weak self] _ in
            guard let u = link else { return }
            NSWorkspace.shared.open(u)
            self?.onStatus?("Page de désabonnement ouverte dans le navigateur.")
        }
        isolateBtn.isHidden = m.uid.isEmpty || !MailRouter.gmailReady
        buildAttachments(m)
        applyTheme()

        if let c = MailContentCache.shared.get(m.uid) {
            setContent(c)
        } else {
            shown = nil
            imagesBlocked = false
            imagesBtn.isHidden = true
            setText(m.readableBody.isEmpty ? "Chargement du message…" : m.readableBody)
        }
        needsLayout = true
    }

    func setText(_ s: String) { body.showText(s) }

    /// Oublie le message affiché (le panneau a été fermé).
    func forgetMessage() {
        message = nil
        shown = nil
        body.showText("")
    }

    func setContent(_ c: MailContent) {
        shown = c
        render(remote: (message?.threat.level ?? .clean) == .clean)
    }

    private func render(remote: Bool) {
        guard let c = shown else { return }
        let p = MailRenderer.page(c, dark: TH.dark, remote: remote)
        body.show(html: p.html, paperWhite: p.isHTML)
        imagesBlocked = p.hasRemote && !remote
        imagesBtn.isHidden = !imagesBlocked
        if imagesBlocked { onStatus?("Images distantes bloquées : message signalé.") }
        needsLayout = true
    }

    func setCollapsed(_ c: Bool) {
        guard collapsed != c else { return }
        collapsed = c
        foldBtn.iconName = c ? "chevron.up" : "chevron.down"
        onCollapse?(c)
        needsLayout = true
    }

    // ── Pièces jointes ──

    private func buildAttachments(_ m: MailMessage) {
        attach.subviews.forEach { $0.removeFromSuperview() }
        var x: CGFloat = 0
        for p in m.parts.filter({ $0.isAttachment }).prefix(6) {
            let label = p.readableSize.isEmpty ? p.name : "\(p.name)  ·  \(p.readableSize)"
            let b = GlassButton(frame: NSRect(x: x, y: 0, width: 100, height: 28), title: label, icon: p.icon, compact: true)
            b.frame.size.width = min(240, b.idealWidth())
            guard x + b.frame.width <= max(200, bounds.width - 24) else { break }
            let part = p, uid = m.uid
            b.onClick = { [weak self] _ in self?.openAttachment(part, uid: uid) }
            attach.addSubview(b)
            x += b.frame.width + 8
        }
    }

    /// Rapatrie la pièce jointe dans un dossier temporaire à nous et l'ouvre
    /// avec l'application du système.
    private func openAttachment(_ part: MailPart, uid: String) {
        guard MailRouter.gmailReady else {
            onStatus?("L'ouverture des pièces jointes demande un compte relié.")
            return
        }
        onStatus?("Téléchargement de « \(part.name) »…")
        DispatchQueue.global(qos: .userInitiated).async {
            let data = MailRouter.attachment(uid: uid, part: part)
            DispatchQueue.main.async { [weak self] in
                guard let s = self else { return }
                guard let d = data, !d.isEmpty else {
                    s.onStatus?("✕ « \(part.name) » n'a pas pu être rapatriée.")
                    return
                }
                let dir = FileManager.default.temporaryDirectory
                    .appendingPathComponent("BUD-pieces-jointes", isDirectory: true)
                try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                // Seulement le dernier composant du nom : il vient du message.
                let safe = (part.name as NSString).lastPathComponent
                let url = dir.appendingPathComponent(safe.isEmpty ? "piece-jointe" : safe)
                do {
                    try d.write(to: url, options: .atomic)
                    s.onStatus?("\(formatBytes(Int64(d.count))) · ouverte dans l'application du système.")
                    NSWorkspace.shared.open(url)
                } catch {
                    s.onStatus?("✕ Écriture impossible : \(error.localizedDescription)")
                }
            }
        }
    }

    // ── Liens ──

    /// Seulement `https` : un `mailto:` écrirait au nom de l'utilisateur.
    private func unsubscribeLink(_ m: MailMessage) -> URL? {
        guard !m.bulkHeaders.isEmpty,
              let re = try? NSRegularExpression(pattern: "<(https://[^>]+)>") else { return nil }
        let r = NSRange(m.bulkHeaders.startIndex..., in: m.bulkHeaders)
        guard let match = re.firstMatch(in: m.bulkHeaders, range: r),
              let rr = Range(match.range(at: 1), in: m.bulkHeaders) else { return nil }
        return URL(string: String(m.bulkHeaders[rr]))
    }

    private func confirmOpen(_ u: URL) -> Bool {
        guard let m = message, m.threat.level != .clean else { return true }
        let a = NSAlert()
        a.messageText = "Ouvrir ce lien d'un message signalé ?"
        a.informativeText = "\(u.host ?? u.absoluteString)\n\nCe message est classé « \(m.threat.level.label) ». N'y saisissez ni mot de passe ni coordonnées bancaires."
        a.alertStyle = .warning
        a.addButton(withTitle: "Annuler")
        a.addButton(withTitle: "Ouvrir")
        return a.runModal() == .alertSecondButtonReturn
    }
}

// ═══════════════════════════════════════════════════════════
//  Champ en pilule
// ═══════════════════════════════════════════════════════════

/// Un champ de saisie en capsule, icône à gauche, sans le cadre gris
/// d'AppKit. Le champ lui-même reste un NSTextField ordinaire : copier,
/// coller, remplissage automatique et tabulation se comportent comme partout.
final class PillField: NSView {
    let field = NSTextField(frame: .zero)
    private let icon = NSImageView(frame: .zero)

    init(frame: NSRect, placeholder: String, symbol: String) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = frame.height / 2
        layer?.borderWidth = 0.8
        icon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        icon.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 12, weight: .semibold)
        icon.frame = NSRect(x: 14, y: (frame.height - 16) / 2, width: 16, height: 16)
        addSubview(icon)
        field.frame = NSRect(x: 38, y: (frame.height - 20) / 2, width: frame.width - 52, height: 20)
        field.autoresizingMask = [.width]
        field.isBordered = false
        field.isBezeled = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = NSFont.systemFont(ofSize: 13)
        field.placeholderString = placeholder
        field.cell?.usesSingleLineMode = true
        field.cell?.isScrollable = true
        addSubview(field)
        applyTheme()
    }
    required init?(coder: NSCoder) { fatalError() }

    func applyTheme() {
        layer?.backgroundColor = TH.fill(0.07).cgColor
        layer?.borderColor = TH.fill(0.14).cgColor
        icon.contentTintColor = TH.dim(0.5)
        field.textColor = TH.text
    }

    override func mouseDown(with e: NSEvent) { window?.makeFirstResponder(field) }
}
