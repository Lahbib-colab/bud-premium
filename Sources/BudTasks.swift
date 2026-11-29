import Cocoa

// ═══════════════════════════════════════════════════════════
//  Tâches & notes
//
//  Les rappels et les notes ne font plus qu'un onglet. Une
//  tâche peut porter une alarme (elle sonne alors dans le
//  notch, comme un rappel), une note, un statut — À faire, En
//  cours, Terminé — et une tâche parente. Cinq façons de la
//  voir :
//
//    • Liste         par échéance : en retard, aujourd'hui, à
//                    venir, sans date, terminées ;
//    • Grille        des cartes, note en aperçu ;
//    • Kanban        trois colonnes, on glisse une carte d'une
//                    colonne à l'autre ;
//    • Organigramme  l'arbre des tâches et sous-tâches, on
//                    glisse une tâche sur une autre pour l'y
//                    rattacher ;
//    • Notes         le bloc-notes libre d'avant, intact.
//
//  Tout est écrit dans reminders.json et dans les notes de
//  BUD, à chaque geste. Les rappels d'avant se relisent tels
//  quels.
// ═══════════════════════════════════════════════════════════

final class RemindersPanelView: NSView {

    enum Mode: Int, CaseIterable {
        case list, grid, kanban, tree, notes
        var title: String {
            switch self {
            case .list: return "Liste"
            case .grid: return "Grille"
            case .kanban: return "Kanban"
            case .tree: return "Organigramme"
            case .notes: return "Notes"
            }
        }
        var icon: String {
            switch self {
            case .list: return "list.bullet"
            case .grid: return "square.grid.2x2"
            case .kanban: return "rectangle.split.3x1"
            case .tree: return "point.3.connected.trianglepath.dotted"
            case .notes: return "note.text"
            }
        }
    }

    var onStatus: ((String) -> Void)?
    var onChanged: (() -> Void)?
    /// Copier, exporter ou effacer les notes : fait par l'application, qui
    /// tient le texte et sa sauvegarde.
    var onNotes: ((String) -> Void)?

    /// Le bloc-notes, que l'application branche sur `state.notes`.
    let notesText: NSTextView
    let notesCount = NSTextField(labelWithString: "")
    private let notesScroll = NSScrollView(frame: .zero)

    private let hero: HeroHeader
    private var nextTile: StatTile!, countTile: StatTile!
    private var modeBar: SegmentedBar!
    private var addBox: PillField!
    private var addRow: [NSView] = []
    private let stage = NSView()
    private let hint = NSTextField(labelWithString: "")
    private(set) var mode: Mode

    // Glisser une carte.
    private var ghost: NSImageView?
    private var dragID: String?
    /// Où l'on peut lâcher une carte : le rectangle (repère de `stage`),
    /// calculé au moment du dépôt — le défilement le déplace.
    private var dropZones: [(() -> NSRect, (String) -> Void)] = []
    private var editor: TaskEditorSheet?

    override init(frame: NSRect) {
        hero = HeroHeader(frame: NSRect(x: 0, y: frame.height - 92, width: frame.width, height: 92),
                          title: "Tâches & notes", subtitle: "Rappels, tâches et bloc-notes au même endroit.")
        let big: CGFloat = 1_000_000
        notesText = NSTextView(frame: NSRect(x: 0, y: 0, width: frame.width, height: 300))
        notesText.allowsUndo = true   // ⌘Z / ⇧⌘Z
        notesText.minSize = NSSize(width: 0, height: 200)
        notesText.maxSize = NSSize(width: big, height: big)
        notesText.isVerticallyResizable = true
        notesText.isHorizontallyResizable = false
        notesText.autoresizingMask = [.width]
        notesText.textContainer?.widthTracksTextView = true
        notesText.font = NSFont.systemFont(ofSize: 13.5)
        notesText.isRichText = false
        notesText.textContainerInset = NSSize(width: 14, height: 14)
        mode = Mode(rawValue: UserDefaults.standard.integer(forKey: "bud.tasks.mode")) ?? .list
        super.init(frame: frame)
        build()
    }
    required init?(coder: NSCoder) { fatalError() }

    // ═════════════ Construction ═════════════

    private func build() {
        let W = bounds.width, H = bounds.height
        addSubview(hero)
        nextTile = StatTile(frame: NSRect(x: W - 330, y: H - 86, width: 190, height: 78), caption: "Prochain rappel", hint: "—")
        countTile = StatTile(frame: NSRect(x: W - 130, y: H - 86, width: 120, height: 78), caption: "À faire", hint: "tâches ouvertes")
        [nextTile, countTile].forEach { addSubview($0) }

        modeBar = SegmentedBar(frame: NSRect(x: 0, y: H - 134, width: W, height: 34),
                               items: Mode.allCases.map { SegmentedBar.Item(title: $0.title, icon: $0.icon) },
                               selected: mode.rawValue)
        modeBar.onSelect = { [weak self] i in self?.setMode(Mode(rawValue: i) ?? .list) }
        addSubview(modeBar)

        addBox = PillField(frame: NSRect(x: 0, y: H - 178, width: W - 252, height: 34),
                           placeholder: "Nouvelle tâche · « Appeler le plombier demain 10h » pose une alarme",
                           symbol: "plus.circle.fill")
        addBox.field.target = self
        addBox.field.action = #selector(addFromField)
        let bAdd = GlassButton(frame: NSRect(x: W - 244, y: H - 178, width: 120, height: 34),
                               title: "Ajouter", icon: "plus", prominent: true)
        bAdd.onClick = { [weak self] _ in self?.addFromField() }
        let b15 = GlassButton(frame: NSRect(x: W - 116, y: H - 178, width: 116, height: 34),
                              title: "Dans 15 min", icon: "alarm", compact: true)
        b15.toolTip = "Une tâche avec alarme dans quinze minutes"
        b15.onClick = { [weak self] _ in
            guard let s = self else { return }
            let t = s.addBox.field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            let r = ReminderStore.shared.add(title: t.isEmpty ? "Rappel" : t, at: Date().addingTimeInterval(900))
            s.addBox.field.stringValue = ""
            s.changed("Rappel « \(r.title) » \(r.whenLabel)")
        }
        addRow = [addBox, bAdd, b15]
        addRow.forEach { addSubview($0) }

        stage.frame = NSRect(x: 0, y: 28, width: W, height: H - 216)
        addSubview(stage)
        hint.frame = NSRect(x: 0, y: 6, width: W, height: 16)
        hint.font = NSFont.systemFont(ofSize: 11)
        hint.alignment = .center
        addSubview(hint)

        notesScroll.hasVerticalScroller = true
        notesScroll.scrollerStyle = .overlay
        notesScroll.drawsBackground = false
        notesScroll.borderType = .noBorder
        notesScroll.wantsLayer = true
        notesScroll.layer?.cornerRadius = 14
        notesScroll.layer?.masksToBounds = true
        notesScroll.documentView = notesText
    }

    private func setMode(_ m: Mode) {
        mode = m
        modeBar.selected = m.rawValue
        UserDefaults.standard.set(m.rawValue, forKey: "bud.tasks.mode")
        refresh()
    }

    /// Ouvre directement le bloc-notes (ancien onglet Notes, raccourcis).
    func showNotes() { setMode(.notes) }

    // ═════════════ Données ═════════════

    private var items: [Reminder] { ReminderStore.shared.items }

    private func changed(_ status: String? = nil) {
        refresh()
        onChanged?()
        if let s = status { onStatus?(s) }
    }

    @objc private func addFromField() {
        let raw = addBox.field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { openEditor(nil); return }
        addBox.field.stringValue = ""
        // Une heure dans la phrase : c'est un rappel. Sinon, une tâche.
        if let p = ReminderParser.parse(raw) {
            let r = ReminderStore.shared.add(title: p.title, at: p.date)
            changed("Tâche « \(r.title) » avec alarme \(r.whenLabel)")
        } else {
            let r = ReminderStore.shared.addTask(title: raw)
            changed("Tâche « \(r.title) » ajoutée")
        }
    }

    // ═════════════ Rendu ═════════════

    func refresh() {
        let all = items
        let open = all.filter { $0.status != .done }
        countTile.set("\(open.count)", hint: open.isEmpty ? "rien à faire" : "tâches ouvertes")
        if let n = ReminderStore.shared.next() {
            let f = DateFormatter()
            f.locale = Locale(identifier: "fr_FR")
            f.dateFormat = Calendar.current.isDateInToday(n.date) ? "HH'h'mm" : "d MMM"
            nextTile.set(f.string(from: n.date), hint: n.title)
        } else {
            nextTile.set("—", hint: "aucune alarme")
        }
        let late = ReminderStore.shared.alarms.filter { $0.fireAt <= Date().timeIntervalSince1970 }.count
        hero.set(subtitle: late > 0 ? "\(late) rappel\(late > 1 ? "s" : "") en retard · \(open.count) tâche\(open.count > 1 ? "s" : "") ouvertes"
                                    : "\(open.count) tâche\(open.count > 1 ? "s" : "") ouvertes · \(all.count - open.count) terminée\(all.count - open.count > 1 ? "s" : "")",
                 trailing: open.isEmpty ? "" : "\(open.count)")
        addBox.applyTheme()
        addRow.forEach { $0.isHidden = mode == .notes }

        stage.subviews.forEach { $0.removeFromSuperview() }
        dropZones = []
        ThemeRegistry.shared.prune()
        switch mode {
        case .list:   buildList(all)
        case .grid:   buildGrid(all)
        case .kanban: buildKanban(all)
        case .tree:   buildTree(all)
        case .notes:  buildNotes()
        }
        hint.textColor = TH.dim(0.35)
        hint.stringValue = {
            switch mode {
            case .list: return "Un clic ouvre la tâche ; le rond la termine. Une heure dans la phrase pose une alarme."
            case .grid: return "Un clic ouvre la tâche ; la note s'affiche en aperçu."
            case .kanban: return "Glissez une carte d'une colonne à l'autre pour changer son statut."
            case .tree: return "Glissez une tâche sur une autre pour l'y rattacher ; sur le fond pour la remettre à la racine."
            case .notes: return "Un bloc qui se sauvegarde à chaque frappe."
            }
        }()
    }

    private func scrollStage(docHeight: CGFloat, docWidth: CGFloat? = nil, horizontal: Bool = false) -> (NSScrollView, FlippedView) {
        let sc = NSScrollView(frame: stage.bounds)
        sc.drawsBackground = false
        sc.hasVerticalScroller = true
        sc.hasHorizontalScroller = horizontal
        sc.scrollerStyle = .overlay
        sc.autohidesScrollers = true
        let doc = FlippedView(frame: NSRect(x: 0, y: 0, width: max(stage.bounds.width - 4, docWidth ?? 0),
                                            height: max(stage.bounds.height, docHeight)))
        sc.documentView = doc
        stage.addSubview(sc)
        return (sc, doc)
    }

    private func empty(_ text: String) {
        stage.addSubview(mkLabel(text, NSRect(x: 0, y: stage.bounds.midY - 10, width: stage.bounds.width, height: 20),
                                 12.5, .medium, alpha: 0.4, .center))
    }

    // ── Liste ──

    private func buildList(_ all: [Reminder]) {
        let now = Date().timeIntervalSince1970
        let cal = Calendar.current
        let alarms = all.filter { $0.isAlarm }.sorted { $0.fireAt < $1.fireAt }
        let groups: [(String, [Reminder])] = [
            ("En retard", alarms.filter { $0.fireAt <= now }),
            ("Aujourd'hui", alarms.filter { $0.fireAt > now && cal.isDateInToday($0.date) }),
            ("À venir", alarms.filter { $0.fireAt > now && !cal.isDateInToday($0.date) }),
            ("Sans échéance", all.filter { !$0.isAlarm && $0.status != .done }),
            ("Terminées", all.filter { $0.status == .done })
        ].filter { !$0.1.isEmpty }
        guard !groups.isEmpty else { return empty("Aucune tâche. Écrivez-en une ci-dessus.") }
        let rowH: CGFloat = 50, headH: CGFloat = 26
        let h = groups.reduce(CGFloat(0)) { $0 + headH + CGFloat($1.1.count) * rowH }
        let (_, doc) = scrollStage(docHeight: h + 6)
        var y: CGFloat = 0
        for (title, list) in groups {
            doc.addSubview(mkLabel("\(title.uppercased())  ·  \(list.count)", NSRect(x: 4, y: y + 6, width: 300, height: 14),
                                   Typo.micro.size, Typo.micro.weight, alpha: title == "En retard" ? 0.9 : Typo.Ink.ghost))
            y += headH
            for r in list {
                let row = TaskCardView(frame: NSRect(x: 0, y: y, width: doc.bounds.width - 6, height: rowH - 6),
                                       task: r, style: .row, late: r.isAlarm && r.fireAt <= now)
                wire(row)
                doc.addSubview(row)
                y += rowH
            }
        }
    }

    // ── Grille ──

    private func buildGrid(_ all: [Reminder]) {
        let list = all.filter { $0.status != .done } + all.filter { $0.status == .done }
        guard !list.isEmpty else { return empty("Aucune tâche. Écrivez-en une ci-dessus.") }
        let gap: CGFloat = 10
        let W = stage.bounds.width - 6
        let cols = max(2, Int((W + gap) / (180 + gap)))
        let cw = (W - CGFloat(cols - 1) * gap) / CGFloat(cols), ch: CGFloat = 124
        let rows = (list.count + cols - 1) / cols
        let (_, doc) = scrollStage(docHeight: CGFloat(rows) * (ch + gap))
        let now = Date().timeIntervalSince1970
        for (i, r) in list.enumerated() {
            let f = NSRect(x: CGFloat(i % cols) * (cw + gap), y: CGFloat(i / cols) * (ch + gap), width: cw, height: ch)
            let c = TaskCardView(frame: f, task: r, style: .tile, late: r.isAlarm && r.fireAt <= now)
            wire(c)
            doc.addSubview(c)
        }
    }

    // ── Kanban ──

    private func buildKanban(_ all: [Reminder]) {
        let gap: CGFloat = 10
        let cw = (stage.bounds.width - gap * 2) / 3
        let now = Date().timeIntervalSince1970
        for (ci, st) in Reminder.Status.allCases.enumerated() {
            let colFrame = NSRect(x: CGFloat(ci) * (cw + gap), y: 0, width: cw, height: stage.bounds.height)
            let col = mkCard(stage, colFrame, radius: Radius.l, alpha: 0.05)
            let list = all.filter { $0.status == st }
            let dot = NSView(frame: NSRect(x: 12, y: colFrame.height - 22, width: 8, height: 8))
            dot.wantsLayer = true
            dot.layer?.cornerRadius = 4
            dot.layer?.backgroundColor = st.color.cgColor
            col.addSubview(dot)
            col.addSubview(mkLabel("\(st.title)  ·  \(list.count)", NSRect(x: 26, y: colFrame.height - 27, width: cw - 70, height: 17),
                                   12, .bold))
            let plus = GlassButton(frame: NSRect(x: cw - 38, y: colFrame.height - 33, width: 28, height: 26), title: "", icon: "plus", compact: true)
            plus.toolTip = "Nouvelle tâche « \(st.title) »"
            plus.onClick = { [weak self] _ in self?.quickAdd(status: st) }
            col.addSubview(plus)

            let sc = NSScrollView(frame: NSRect(x: 6, y: 6, width: cw - 12, height: colFrame.height - 46))
            sc.drawsBackground = false
            sc.hasVerticalScroller = true
            sc.scrollerStyle = .overlay
            sc.autohidesScrollers = true
            let cardH: CGFloat = 80
            let doc = FlippedView(frame: NSRect(x: 0, y: 0, width: cw - 14, height: max(sc.bounds.height, CGFloat(list.count) * (cardH + 8))))
            for (i, r) in list.enumerated() {
                let c = TaskCardView(frame: NSRect(x: 0, y: CGFloat(i) * (cardH + 8), width: doc.bounds.width, height: cardH),
                                     task: r, style: .kanban, late: r.isAlarm && r.fireAt <= now)
                wire(c, draggable: true)
                doc.addSubview(c)
            }
            sc.documentView = doc
            col.addSubview(sc)
            if list.isEmpty {
                col.addSubview(mkLabel("Déposez une carte ici", NSRect(x: 0, y: colFrame.height / 2 - 8, width: cw, height: 16),
                                       11, .medium, alpha: 0.3, .center))
            }
            dropZones.append(({ colFrame }, { [weak self] id in
                guard let s = self, s.items.first(where: { $0.id == id })?.status != st else { return }
                ReminderStore.shared.setStatus(id: id, st)
                s.changed("« \(s.items.first { $0.id == id }?.title ?? "") » → \(st.title)")
            }))
        }
    }

    private func quickAdd(status: Reminder.Status, parent: String? = nil) {
        let raw = addBox.field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if raw.isEmpty { openEditor(nil, status: status, parent: parent); return }
        addBox.field.stringValue = ""
        let r = ReminderStore.shared.addTask(title: raw, status: status, parent: parent)
        changed("Tâche « \(r.title) » ajoutée")
    }

    // ── Organigramme ──

    private func buildTree(_ all: [Reminder]) {
        guard !all.isEmpty else { return empty("Aucune tâche. Écrivez-en une ci-dessus.") }
        let ids = Set(all.map { $0.id })
        var kids: [String: [Reminder]] = [:]
        var roots: [Reminder] = []
        for r in all {
            if let p = r.parent, ids.contains(p) { kids[p, default: []].append(r) } else { roots.append(r) }
        }
        let nodeW: CGFloat = 150, nodeH: CGFloat = 58, hGap: CGFloat = 16, vGap: CGFloat = 40
        var width: [String: CGFloat] = [:]
        func measure(_ r: Reminder) -> CGFloat {
            let c = kids[r.id] ?? []
            let w = c.isEmpty ? nodeW : max(nodeW, c.map { measure($0) }.reduce(0, +) + hGap * CGFloat(c.count - 1))
            width[r.id] = w
            return w
        }
        let total = roots.map { measure($0) }.reduce(0, +) + hGap * CGFloat(max(0, roots.count - 1))
        var depth = 0
        func deepest(_ r: Reminder, _ d: Int) { depth = max(depth, d); (kids[r.id] ?? []).forEach { deepest($0, d + 1) } }
        roots.forEach { deepest($0, 0) }
        let docH = CGFloat(depth + 1) * (nodeH + vGap) + 20
        let docW = total + 40
        let (_, docBase) = scrollStage(docHeight: docH, docWidth: docW, horizontal: true)
        let canvas = TreeLinesView(frame: docBase.bounds)
        docBase.addSubview(canvas)
        let now = Date().timeIntervalSince1970
        var frames: [String: NSRect] = [:]
        func place(_ r: Reminder, x: CGFloat, y: CGFloat) {
            let w = width[r.id] ?? nodeW
            let f = NSRect(x: x + (w - nodeW) / 2, y: y, width: nodeW, height: nodeH)
            frames[r.id] = f
            var cx = x
            for c in kids[r.id] ?? [] {
                place(c, x: cx, y: y + nodeH + vGap)
                cx += (width[c.id] ?? nodeW) + hGap
            }
        }
        var x: CGFloat = max(20, (docBase.bounds.width - total) / 2)
        for r in roots { place(r, x: x, y: 14); x += (width[r.id] ?? nodeW) + hGap }
        canvas.links = all.compactMap { r in
            guard let p = r.parent, let a = frames[p], let b = frames[r.id] else { return nil }
            return (a, b)
        }
        for r in all {
            guard let f = frames[r.id] else { continue }
            let c = TaskCardView(frame: f, task: r, style: .node, late: r.isAlarm && r.fireAt <= now)
            wire(c, draggable: true)
            c.onAddChild = { [weak self] id in self?.quickAdd(status: .todo, parent: id) }
            docBase.addSubview(c)
            // Déposer sur un nœud : rattacher dessous.
            let stageF = { [weak self, weak docBase] () -> NSRect in
                guard let s = self, let d = docBase else { return .zero }
                return s.stage.convert(f, from: d)
            }
            dropZones.append((stageF, { [weak self] id in
                guard let s = self, id != r.id else { return }
                if ReminderStore.shared.reparent(id: id, to: r.id) {
                    s.changed("Rattachée à « \(r.title) »")
                } else {
                    s.onStatus?("✕ Impossible : « \(r.title) » est déjà une sous-tâche de celle-ci.")
                }
            }))
        }
        // Le fond : remettre à la racine. En dernier, il ne prend que ce
        // qu'aucun nœud n'a pris.
        let whole = stage.bounds
        dropZones.append(({ whole }, { [weak self] id in
            guard let s = self, s.items.first(where: { $0.id == id })?.parent != nil else { return }
            ReminderStore.shared.reparent(id: id, to: nil)
            s.changed("Remise à la racine")
        }))
    }

    // ── Notes ──

    private func buildNotes() {
        let W = stage.bounds.width, H = stage.bounds.height
        notesScroll.frame = NSRect(x: 0, y: 46, width: W, height: H - 46)
        notesText.backgroundColor = TH.fill(0.06)
        notesText.drawsBackground = true
        notesText.textColor = TH.text
        notesText.insertionPointColor = TH.text
        stage.addSubview(notesScroll)
        var x: CGFloat = 0
        for (key, title, icon) in [("copy", "Copier", "doc.on.doc.fill"), ("markdown", "Markdown", "square.and.arrow.down.fill"),
                                   ("clear", "Effacer", "trash.fill")] {
            let b = GlassButton(frame: NSRect(x: x, y: 4, width: 100, height: 34), title: title, icon: icon)
            b.frame.size.width = b.idealWidth()
            b.destructive = key == "clear"
            b.onClick = { [weak self] _ in self?.onNotes?(key) }
            stage.addSubview(b)
            x += b.frame.width + 8
        }
        notesCount.frame = NSRect(x: W - 160, y: 14, width: 160, height: 16)
        notesCount.font = NSFont.systemFont(ofSize: 11, weight: .medium)
        notesCount.textColor = TH.dim(0.4)
        notesCount.alignment = .right
        stage.addSubview(notesCount)
        window?.makeFirstResponder(notesText)
    }

    // ═════════════ Cartes : clic, statut, glisser ═════════════

    private func wire(_ c: TaskCardView, draggable: Bool = false) {
        c.onOpen = { [weak self] id in
            guard let s = self, let r = s.items.first(where: { $0.id == id }) else { return }
            s.openEditor(r)
        }
        c.onToggle = { [weak self] id in
            guard let s = self, let r = s.items.first(where: { $0.id == id }) else { return }
            if r.status == .done {
                ReminderStore.shared.setStatus(id: id, .todo)
                s.changed("« \(r.title) » rouverte")
            } else if r.isAlarm && r.repeatMode != 0 {
                ReminderStore.shared.complete(id: id)
                s.changed("« \(r.title) » faite — prochaine alarme \(s.items.first { $0.id == id }?.whenLabel ?? "")")
            } else {
                ReminderStore.shared.setStatus(id: id, .done)
                s.changed("✓ « \(r.title) » terminée")
            }
        }
        guard draggable else { return }
        c.onDragBegin = { [weak self] card in self?.beginDrag(card) }
        c.onDragMove = { [weak self] p in self?.ghost?.setFrameOrigin(NSPoint(x: p.x - 40, y: p.y - 20)) }
        c.onDragEnd = { [weak self] p in self?.endDrag(at: p) }
    }

    private func beginDrag(_ card: TaskCardView) {
        guard let rep = card.bitmapImageRepForCachingDisplay(in: card.bounds) else { return }
        card.cacheDisplay(in: card.bounds, to: rep)
        let img = NSImage(size: card.bounds.size)
        img.addRepresentation(rep)
        let g = NSImageView(frame: NSRect(origin: .zero, size: card.bounds.size))
        g.image = img
        g.alphaValue = 0.85
        g.wantsLayer = true
        g.layer?.shadowOpacity = 0.4
        g.layer?.shadowRadius = 10
        addSubview(g, positioned: .above, relativeTo: nil)
        ghost = g
        dragID = card.task.id
        card.alphaValue = 0.35
    }

    /// `p` est dans le repère de la fenêtre.
    private func endDrag(at p: NSPoint) {
        ghost?.removeFromSuperview()
        ghost = nil
        guard let id = dragID else { return }
        dragID = nil
        let at = stage.convert(p, from: nil)
        if let zone = dropZones.first(where: { $0.0().contains(at) }) {
            zone.1(id)
        }
        refresh()
    }

    // ═════════════ Fiche d'une tâche ═════════════

    private func openEditor(_ r: Reminder?, status: Reminder.Status = .todo, parent: String? = nil) {
        editor?.removeFromSuperview()
        var t = r ?? Reminder(title: "", status: status, hasAlarm: false, parent: parent)
        if r == nil { t.title = addBox.field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines) }
        let e = TaskEditorSheet(frame: bounds, task: t, isNew: r == nil, all: items)
        e.onClose = { [weak self] msg in
            self?.editor?.removeFromSuperview()
            self?.editor = nil
            if r == nil { self?.addBox.field.stringValue = "" }
            self?.changed(msg)
        }
        addSubview(e)
        editor = e
    }

    override func setFrameSize(_ s: NSSize) {
        super.setFrameSize(s)
    }
}

// ═══════════════════════════════════════════════════════════
//  La carte d'une tâche
// ═══════════════════════════════════════════════════════════

final class TaskCardView: NSView {
    enum Style { case row, tile, kanban, node }
    let task: Reminder
    let style: Style
    let late: Bool
    var onOpen: ((String) -> Void)?
    var onToggle: ((String) -> Void)?
    var onAddChild: ((String) -> Void)?
    var onDragBegin: ((TaskCardView) -> Void)?
    var onDragMove: ((NSPoint) -> Void)?
    var onDragEnd: ((NSPoint) -> Void)?

    private var hover = false
    private var downAt: NSPoint?
    private var dragging = false

    init(frame: NSRect, task: Reminder, style: Style, late: Bool) {
        self.task = task
        self.style = style
        self.late = late
        super.init(frame: frame)
        wantsLayer = true
        toolTip = task.note.isEmpty ? task.title : task.title + "\n\n" + task.note
    }
    required init?(coder: NSCoder) { fatalError() }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach { removeTrackingArea($0) }
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                       owner: self, userInfo: nil))
    }
    override func mouseEntered(with e: NSEvent) { hover = true; needsDisplay = true }
    override func mouseExited(with e: NSEvent) { hover = false; needsDisplay = true }

    private var toggleRect: NSRect {
        switch style {
        case .row: return NSRect(x: 10, y: bounds.midY - 10, width: 20, height: 20)
        default: return NSRect(x: 10, y: bounds.maxY - 28, width: 18, height: 18)
        }
    }
    private var addRect: NSRect { NSRect(x: bounds.maxX - 26, y: 6, width: 20, height: 20) }

    override func mouseDown(with e: NSEvent) {
        downAt = e.locationInWindow
        dragging = false
    }
    override func mouseDragged(with e: NSEvent) {
        guard let d = downAt, onDragBegin != nil else { return }
        if !dragging, hypot(e.locationInWindow.x - d.x, e.locationInWindow.y - d.y) > 5 {
            dragging = true
            onDragBegin?(self)
        }
        if dragging { onDragMove?(superviewPoint(e)) }
    }
    override func mouseUp(with e: NSEvent) {
        defer { downAt = nil; dragging = false }
        if dragging { onDragEnd?(e.locationInWindow); return }
        let p = convert(e.locationInWindow, from: nil)
        if toggleRect.insetBy(dx: -6, dy: -6).contains(p) { onToggle?(task.id); return }
        if style == .node, onAddChild != nil, addRect.insetBy(dx: -4, dy: -4).contains(p) { onAddChild?(task.id); return }
        onOpen?(task.id)
    }

    /// Le point du pointeur dans le repère du panneau des tâches.
    private func superviewPoint(_ e: NSEvent) -> NSPoint {
        var v: NSView? = superview
        while let x = v, !(x is RemindersPanelView) { v = x.superview }
        return v?.convert(e.locationInWindow, from: nil) ?? e.locationInWindow
    }

    override func draw(_ dirty: NSRect) {
        let b = bounds.insetBy(dx: 0.5, dy: 0.5)
        let st = task.status
        let p = NSBezierPath(roundedRect: b, xRadius: style == .row ? 12 : 14, yRadius: style == .row ? 12 : 14)
        TH.fill(hover ? 0.11 : 0.065).setFill()
        p.fill()
        (late ? warnColor.withAlphaComponent(0.8) : TH.fill(hover ? 0.2 : 0.11)).setStroke()
        p.lineWidth = late ? 1.2 : 0.8
        p.stroke()

        // Le liseré du statut, à gauche.
        NSGraphicsContext.current?.saveGraphicsState()
        p.addClip()
        st.color.withAlphaComponent(0.9).setFill()
        NSRect(x: b.minX, y: b.minY, width: 3, height: b.height).fill()
        NSGraphicsContext.current?.restoreGraphicsState()

        let t = toggleRect
        drawSymbol(st.icon, center: NSPoint(x: t.midX, y: t.midY), size: style == .row ? 15 : 13,
                   weight: .semibold, color: st.color)

        let doneInk: CGFloat = st == .done ? 0.45 : 1
        let x0 = t.maxX + 8
        let right = b.maxX - 10
        var when = ""
        if task.isAlarm || (task.hasAlarm && task.fireAt > 0) {
            when = (task.isAlarm ? "⏰ " : "") + task.whenLabel + (task.repeatMode != 0 ? " · \(task.repeatLabel)" : "")
        }
        let noteLine = task.note.split(separator: "\n").first.map(String.init) ?? ""

        switch style {
        case .row:
            drawString(task.title, in: NSRect(x: x0, y: b.midY + 1, width: right - x0, height: 17),
                       size: 13, weight: .semibold, color: TH.text.withAlphaComponent(doneInk))
            let sub = [when, noteLine].filter { !$0.isEmpty }.joined(separator: "  ·  ")
            drawString(sub.isEmpty ? st.title : sub, in: NSRect(x: x0, y: b.midY - 16, width: right - x0, height: 15),
                       size: 10.5, weight: .medium, color: late ? warnColor : TH.dim(0.5))
        case .tile, .kanban, .node:
            let titleH: CGFloat = style == .tile ? 34 : 17
            drawString(task.title, in: NSRect(x: x0, y: b.maxY - 14 - titleH, width: right - x0, height: titleH),
                       size: style == .node ? 11.5 : 12.5, weight: .semibold, color: TH.text.withAlphaComponent(doneInk))
            if style == .tile, !task.note.isEmpty {
                let para = NSMutableParagraphStyle()
                para.lineBreakMode = .byTruncatingTail
                (task.note as NSString).draw(with: NSRect(x: 12, y: b.minY + 24, width: b.width - 24, height: b.height - 72),
                                             options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
                                             attributes: [.font: NSFont.systemFont(ofSize: 10.5), .foregroundColor: TH.dim(0.55),
                                                          .paragraphStyle: para], context: nil)
            } else if style == .kanban, !noteLine.isEmpty {
                drawString(noteLine, in: NSRect(x: 12, y: b.minY + 26, width: b.width - 24, height: 14),
                           size: 10.5, weight: .regular, color: TH.dim(0.5))
            }
            let foot = when.isEmpty ? (style == .node ? st.title : "") : when
            if !foot.isEmpty {
                drawString(foot, in: NSRect(x: 12, y: b.minY + 7, width: b.width - (style == .node ? 44 : 24), height: 14),
                           size: 10, weight: .medium, color: late ? warnColor : TH.dim(0.45))
            }
            if style == .node && hover && onAddChild != nil {
                let a = addRect
                TH.accent.withAlphaComponent(0.85).setFill()
                NSBezierPath(ovalIn: a).fill()
                drawSymbol("plus", center: NSPoint(x: a.midX, y: a.midY), size: 9, weight: .bold, color: .white)
            }
        }
    }
}

/// Les traits de l'organigramme : du bas du parent au haut de l'enfant,
/// en coude.
final class TreeLinesView: NSView {
    var links: [(NSRect, NSRect)] = [] { didSet { needsDisplay = true } }
    override var isFlipped: Bool { true }
    override func hitTest(_ p: NSPoint) -> NSView? { nil }
    override func draw(_ dirty: NSRect) {
        TH.fill(0.25).setStroke()
        for (a, b) in links {
            let p = NSBezierPath()
            let midY = a.maxY + (b.minY - a.maxY) / 2
            p.move(to: NSPoint(x: a.midX, y: a.maxY))
            p.line(to: NSPoint(x: a.midX, y: midY))
            p.line(to: NSPoint(x: b.midX, y: midY))
            p.line(to: NSPoint(x: b.midX, y: b.minY))
            p.lineWidth = 1.4
            p.lineJoinStyle = .round
            p.stroke()
        }
    }
}

// ═══════════════════════════════════════════════════════════
//  La fiche d'une tâche
// ═══════════════════════════════════════════════════════════

final class TaskEditorSheet: NSView {
    var onClose: ((String?) -> Void)?
    private var task: Reminder
    private let isNew: Bool
    private let all: [Reminder]
    private let titleBox: PillField
    private let noteView = NSTextView(frame: .zero)
    private var statusBar: SegmentedBar!
    private var repeatBar: SegmentedBar!
    private let alarmCheck = NSButton(checkboxWithTitle: "Alarme dans le notch", target: nil, action: nil)
    private let picker = NSDatePicker(frame: .zero)
    private let parentPop = NSPopUpButton(frame: .zero, pullsDown: false)
    private var parentIDs: [String?] = []

    init(frame: NSRect, task: Reminder, isNew: Bool, all: [Reminder]) {
        self.task = task
        self.isNew = isNew
        self.all = all
        titleBox = PillField(frame: NSRect(x: 0, y: 0, width: 420, height: 34), placeholder: "Titre de la tâche", symbol: "checklist")
        super.init(frame: frame)
        wantsLayer = true
        build()
    }
    required init?(coder: NSCoder) { fatalError() }

    override func mouseDown(with e: NSEvent) {}
    override func draw(_ dirty: NSRect) {
        NSColor.black.withAlphaComponent(TH.dark ? 0.55 : 0.3).setFill()
        bounds.fill()
    }

    /// Les tâches qui ne peuvent pas être parentes : elle-même et ses descendantes.
    private func descendants(of id: String) -> Set<String> {
        var out: Set<String> = [id]
        var grew = true
        while grew {
            grew = false
            for r in all where r.parent.map({ out.contains($0) }) == true && !out.contains(r.id) {
                out.insert(r.id); grew = true
            }
        }
        return out
    }

    private func build() {
        let W: CGFloat = min(480, bounds.width - 30), H: CGFloat = min(456, bounds.height - 30)
        let card = NSView(frame: NSRect(x: (bounds.width - W) / 2, y: (bounds.height - H) / 2, width: W, height: H))
        card.wantsLayer = true
        card.layer?.cornerRadius = 20
        card.layer?.backgroundColor = (TH.dark ? NSColor(calibratedWhite: 0.10, alpha: 0.98) : NSColor(calibratedWhite: 0.98, alpha: 0.98)).cgColor
        card.layer?.borderWidth = 0.8
        card.layer?.borderColor = TH.fill(0.18).cgColor
        addSubview(card)

        card.addSubview(mkLabel(isNew ? "Nouvelle tâche" : "Tâche", NSRect(x: 20, y: H - 40, width: W - 40, height: 22), 16, .bold))
        titleBox.frame = NSRect(x: 20, y: H - 84, width: W - 40, height: 34)
        titleBox.field.stringValue = task.title
        card.addSubview(titleBox)

        card.addSubview(mkLabel("Note", NSRect(x: 20, y: H - 106, width: 100, height: 14), 11, .semibold, alpha: 0.6))
        let ns = NSScrollView(frame: NSRect(x: 20, y: H - 196, width: W - 40, height: 86))
        ns.hasVerticalScroller = true
        ns.drawsBackground = false
        ns.wantsLayer = true
        ns.layer?.cornerRadius = 12
        noteView.frame = ns.bounds
        noteView.allowsUndo = true
        noteView.isVerticallyResizable = true
        noteView.autoresizingMask = [.width]
        noteView.textContainer?.widthTracksTextView = true
        noteView.isRichText = false
        noteView.font = NSFont.systemFont(ofSize: 12.5)
        noteView.backgroundColor = TH.fill(0.07)
        noteView.textColor = TH.text
        noteView.insertionPointColor = TH.text
        noteView.textContainerInset = NSSize(width: 8, height: 8)
        noteView.string = task.note
        ns.documentView = noteView
        card.addSubview(ns)

        card.addSubview(mkLabel("Statut", NSRect(x: 20, y: H - 222, width: 100, height: 14), 11, .semibold, alpha: 0.6))
        statusBar = SegmentedBar(frame: NSRect(x: 20, y: H - 258, width: W - 40, height: 32),
                                 items: Reminder.Status.allCases.map { SegmentedBar.Item(title: $0.title, icon: $0.icon) },
                                 selected: task.status.rawValue)
        card.addSubview(statusBar)

        alarmCheck.frame = NSRect(x: 18, y: H - 292, width: 190, height: 22)
        alarmCheck.state = task.hasAlarm && task.fireAt > 0 ? .on : .off
        alarmCheck.target = self
        alarmCheck.action = #selector(alarmToggled)
        card.addSubview(alarmCheck)
        picker.frame = NSRect(x: 210, y: H - 294, width: W - 230, height: 26)
        picker.datePickerStyle = .textFieldAndStepper
        picker.datePickerElements = [.yearMonthDay, .hourMinute]
        picker.locale = Locale(identifier: "fr_FR")
        picker.dateValue = task.fireAt > 0 ? task.date : Date().addingTimeInterval(3600)
        card.addSubview(picker)
        repeatBar = SegmentedBar(frame: NSRect(x: 20, y: H - 332, width: W - 40, height: 30),
                                 items: [SegmentedBar.Item(title: "Une fois", icon: nil),
                                         SegmentedBar.Item(title: "Chaque jour", icon: nil),
                                         SegmentedBar.Item(title: "Chaque semaine", icon: nil)],
                                 selected: task.repeatMode)
        card.addSubview(repeatBar)

        card.addSubview(mkLabel("Tâche parente", NSRect(x: 20, y: H - 360, width: 140, height: 14), 11, .semibold, alpha: 0.6))
        parentPop.frame = NSRect(x: 160, y: H - 366, width: W - 180, height: 26)
        let banned = descendants(of: task.id)
        parentPop.addItem(withTitle: "Aucune (racine)")
        parentIDs = [nil]
        for r in all where !banned.contains(r.id) {
            parentPop.addItem(withTitle: r.title)
            parentIDs.append(r.id)
        }
        if let p = task.parent, let i = parentIDs.firstIndex(of: p) { parentPop.selectItem(at: i) }
        card.addSubview(parentPop)
        alarmToggled()

        if !isNew {
            let del = GlassButton(frame: NSRect(x: 20, y: 16, width: 116, height: 32), title: "Supprimer", icon: "trash")
            del.destructive = true
            del.onClick = { [weak self] _ in
                guard let s = self else { return }
                ReminderStore.shared.remove(id: s.task.id)
                s.onClose?("« \(s.task.title) » supprimée")
            }
            card.addSubview(del)
        }
        let cancel = GlassButton(frame: NSRect(x: W - 244, y: 16, width: 104, height: 32), title: "Annuler")
        cancel.onClick = { [weak self] _ in self?.onClose?(nil) }
        let save = GlassButton(frame: NSRect(x: W - 132, y: 16, width: 112, height: 32), title: "Enregistrer", icon: "checkmark", prominent: true)
        save.onClick = { [weak self] _ in self?.save() }
        card.addSubview(cancel)
        card.addSubview(save)
        DispatchQueue.main.async { [weak self] in self?.window?.makeFirstResponder(self?.titleBox.field) }
    }

    @objc private func alarmToggled() {
        let on = alarmCheck.state == .on
        picker.isEnabled = on
        picker.alphaValue = on ? 1 : 0.4
        repeatBar.alphaValue = on ? 1 : 0.4
    }

    private func save() {
        let title = titleBox.field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else {
            titleBox.layer?.borderColor = dangerColor.cgColor
            NSSound.beep()
            return
        }
        task.title = title
        task.note = noteView.string
        task.status = Reminder.Status(rawValue: statusBar.selected) ?? .todo
        task.done = task.status == .done
        let alarm = alarmCheck.state == .on
        task.hasAlarm = alarm
        task.fireAt = alarm ? picker.dateValue.timeIntervalSince1970 : 0
        task.repeatMode = alarm ? repeatBar.selected : 0
        let parent = parentIDs.indices.contains(parentPop.indexOfSelectedItem) ? parentIDs[parentPop.indexOfSelectedItem] : nil
        task.parent = parent
        let store = ReminderStore.shared
        if isNew {
            let r = store.addTask(title: task.title, note: task.note, status: task.status, parent: parent)
            var full = task
            full.id = r.id
            store.update(full)
        } else {
            store.update(task)
        }
        onClose?(alarm ? "« \(title) » · alarme \(task.whenLabel)" : "« \(title) » enregistrée")
    }
}
