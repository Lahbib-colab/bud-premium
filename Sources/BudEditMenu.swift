import Cocoa

// ═══════════════════════════════════════════════════════════
//  Copier, coller, couper, tout sélectionner, annuler
//
//  Pourquoi ⌘C ne marchait pas : dans AppKit, ces raccourcis ne
//  sont pas câblés dans les champs de texte. Ce sont les
//  équivalents clavier des éléments du menu Édition ; l'appui
//  sur ⌘C cherche, dans NSApp.mainMenu, l'élément « Copier »,
//  qui envoie `copy:` au premier répondeur. BUD est une
//  application d'accessoire (LSUIElement, pas de barre de
//  menus) et n'avait jamais posé de menu principal : aucun
//  élément, aucun raccourci, dans aucun champ.
//
//  Le correctif tient en deux pièces :
//
//  1. Un menu principal complet, invisible (une application
//     d'accessoire n'affiche pas de barre de menus) mais
//     consulté pour chaque raccourci. Ses éléments visent le
//     premier répondeur : un NSTextField, un NSTextView, un
//     WKWebView (texte d'un mail) répondent chacun à leur façon,
//     et l'élément se grise tout seul quand rien ne répond.
//
//  2. Un relais dans les panneaux sans titre de BUD (le notch,
//     la capture rapide) : un NSPanel « nonactivating » peut
//     être la fenêtre clé sans que BUD soit l'application
//     active, et selon la version de macOS le menu principal
//     n'est alors pas toujours consulté. Le panneau relaie donc
//     lui-même les raccourcis d'édition, après avoir laissé ses
//     vues répondre d'abord (⌘A dans la liste du Courrier
//     sélectionne les messages, pas le texte).
//
//  Ces raccourcis sont réservés : un raccourci de BUD ne peut
//  pas les prendre (voir Shortcuts.isUsable).
// ═══════════════════════════════════════════════════════════

enum StandardEditing {

    /// Les raccourcis d'édition : touche, modificateurs, action.
    private static let bindings: [(key: String, mods: NSEvent.ModifierFlags, action: Selector)] = [
        ("x", [.command], #selector(NSText.cut(_:))),
        ("c", [.command], #selector(NSText.copy(_:))),
        ("v", [.command], #selector(NSText.paste(_:))),
        ("v", [.command, .option, .shift], #selector(NSTextView.pasteAsPlainText(_:))),
        ("a", [.command], #selector(NSText.selectAll(_:))),
        ("z", [.command], Selector(("undo:"))),
        ("z", [.command, .shift], Selector(("redo:")))
    ]

    /// Vrai pour ⌘X ⌘C ⌘V ⌘A ⌘Z ⇧⌘Z ⌥⇧⌘V : personne d'autre ne doit les prendre.
    static func isReserved(_ mods: NSEvent.ModifierFlags, _ key: String) -> Bool {
        let m = mods.intersection([.command, .option, .control, .shift])
        let k = key.lowercased()
        return bindings.contains { $0.key == k && $0.mods == m }
    }

    static func isReserved(_ e: NSEvent) -> Bool {
        guard let ch = e.charactersIgnoringModifiers, !ch.isEmpty else { return false }
        return isReserved(e.modifierFlags, ch)
    }

    // ─────────────────────────────────────────────────────────
    //  Le menu principal
    // ─────────────────────────────────────────────────────────

    static func installMainMenu() {
        let main = NSMenu(title: "Menu principal")

        // ── BUD ──
        let appItem = NSMenuItem()
        let app = NSMenu(title: "BUD")
        app.addItem(withTitle: "Fermer la fenêtre", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        app.addItem(.separator())
        app.addItem(withTitle: "Quitter BUD", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = app
        main.addItem(appItem)

        // ── Édition ──
        let editItem = NSMenuItem()
        let edit = NSMenu(title: "Édition")
        add(edit, "Annuler", Selector(("undo:")), "z")
        add(edit, "Rétablir", Selector(("redo:")), "z", [.command, .shift])
        edit.addItem(.separator())
        add(edit, "Couper", #selector(NSText.cut(_:)), "x")
        add(edit, "Copier", #selector(NSText.copy(_:)), "c")
        add(edit, "Coller", #selector(NSText.paste(_:)), "v")
        add(edit, "Coller et adapter le style", #selector(NSTextView.pasteAsPlainText(_:)), "v",
            [.command, .option, .shift])
        add(edit, "Supprimer", #selector(NSText.delete(_:)), "")
        add(edit, "Tout sélectionner", #selector(NSText.selectAll(_:)), "a")
        edit.addItem(.separator())
        let find = add(edit, "Rechercher…", #selector(NSResponder.performTextFinderAction(_:)), "f")
        find.tag = NSTextFinder.Action.showFindInterface.rawValue
        edit.addItem(.separator())
        add(edit, "Émoji et symboles", #selector(NSApplication.orderFrontCharacterPalette(_:)), " ",
            [.command, .control])
        editItem.submenu = edit
        main.addItem(editItem)

        NSApp.mainMenu = main
    }

    @discardableResult
    private static func add(_ menu: NSMenu, _ title: String, _ action: Selector, _ key: String,
                            _ mods: NSEvent.ModifierFlags = [.command]) -> NSMenuItem {
        let i = NSMenuItem(title: title, action: action, keyEquivalent: key)
        i.keyEquivalentModifierMask = mods
        // Pas de cible : l'action part au premier répondeur, quel qu'il soit.
        i.target = nil
        menu.addItem(i)
        return i
    }

    // ─────────────────────────────────────────────────────────
    //  Le relais des panneaux sans titre
    // ─────────────────────────────────────────────────────────

    /// Envoie l'action d'édition correspondant à `e` au premier répondeur.
    /// Faux si ce n'est pas un raccourci d'édition, ou si personne ne sait
    /// le traiter (un bouton, par exemple, ne sait pas coller) : l'événement
    /// suit alors son chemin.
    static func perform(_ e: NSEvent, in window: NSWindow) -> Bool {
        guard e.type == .keyDown, let ch = e.charactersIgnoringModifiers?.lowercased(), !ch.isEmpty else { return false }
        let m = e.modifierFlags.intersection([.command, .option, .control, .shift])
        guard let b = bindings.first(where: { $0.key == ch && $0.mods == m }) else { return false }
        // Le premier répondeur, ou à défaut la fenêtre (qui sait annuler).
        guard let target = NSApp.target(forAction: b.action, to: nil, from: window) else { return false }
        // Un élément grisé ne s'exécute pas : on respecte la même règle
        // (« Annuler » sans rien à annuler, « Couper » sans sélection…).
        if let v = target as? NSMenuItemValidation {
            let probe = NSMenuItem(title: "", action: b.action, keyEquivalent: "")
            if !v.validateMenuItem(probe) { return true }
        } else if let v = target as? NSUserInterfaceValidations {
            let probe = NSMenuItem(title: "", action: b.action, keyEquivalent: "")
            if !v.validateUserInterfaceItem(probe) { return true }
        }
        return NSApp.sendAction(b.action, to: target, from: window)
    }
}
