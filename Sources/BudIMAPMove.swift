import Foundation

// ═══════════════════════════════════════════════════════════
//  IMAP — lecture des réponses pour déplacer un message
//
//  Le déplacement vers les indésirables (ou la corbeille) dépend de
//  trois réponses du serveur : la liste des dossiers (où est le
//  dossier « \Junk » ?), le résultat d'une recherche par UID (le
//  message est-il encore dans la boîte ?), et le motif d'un refus,
//  à montrer tel quel plutôt qu'un message inventé.
//
//  Fichier sans dépendance, testé en CI (Tests/workspace).
// ═══════════════════════════════════════════════════════════

enum IMAPReply {
    /// Une ligne `* LIST (\HasNoChildren \Junk) "/" "[Gmail]/Spam"`.
    /// `literal` : le nom arrive sur la ligne suivante (`{12}`), cas des
    /// noms non ASCII chez certains serveurs.
    struct ListEntry: Equatable {
        var attributes: [String]
        var name: String?
        var literal: Int?
    }

    static func listEntry(_ line: String) -> ListEntry? {
        let up = line.uppercased()
        guard up.hasPrefix("* LIST ") || up.hasPrefix("* XLIST ") else { return nil }
        guard let open = line.firstIndex(of: "("), let close = line[open...].firstIndex(of: ")") else { return nil }
        let attrs = line[line.index(after: open)..<close].split(separator: " ").map(String.init)
        var rest = line[line.index(after: close)...].trimmingCharacters(in: .whitespaces)
        // Le délimiteur : "/" ou NIL.
        if rest.hasPrefix("\"") {
            let afterQuote = rest.index(after: rest.startIndex)
            if let end = rest[afterQuote...].firstIndex(of: "\"") {
                rest = String(rest[rest.index(after: end)...]).trimmingCharacters(in: .whitespaces)
            }
        } else if rest.uppercased().hasPrefix("NIL") {
            rest = String(rest.dropFirst(3)).trimmingCharacters(in: .whitespaces)
        }
        if rest.hasPrefix("{"), rest.hasSuffix("}"), let n = Int(rest.dropFirst().dropLast()) {
            return ListEntry(attributes: attrs, name: nil, literal: n)
        }
        if rest.hasPrefix("\""), rest.hasSuffix("\""), rest.count >= 2 {
            var name = String(rest.dropFirst().dropLast())
            name = name.replacingOccurrences(of: "\\\"", with: "\"").replacingOccurrences(of: "\\\\", with: "\\")
            return ListEntry(attributes: attrs, name: name, literal: nil)
        }
        return ListEntry(attributes: attrs, name: rest.isEmpty ? nil : rest, literal: nil)
    }

    /// Vrai si l'entrée porte le rôle demandé (`\Junk`, `\Trash`), sans
    /// tenir compte de la casse.
    static func has(_ e: ListEntry, role: String) -> Bool {
        e.attributes.contains { $0.caseInsensitiveCompare(role) == .orderedSame }
    }

    /// Les numéros d'une ligne `* SEARCH 12 15 18`.
    static func searchUIDs(_ line: String) -> [String]? {
        guard line.uppercased().hasPrefix("* SEARCH") else { return nil }
        return line.split(separator: " ").dropFirst(2).map(String.init).filter { Int($0) != nil }
    }

    /// Le statut d'une réponse étiquetée : `q4 OK …`, `q4 NO …`, `q4 BAD …`.
    enum Status: Equatable { case ok, no, bad }

    static func tagged(_ line: String, tag: String) -> Status? {
        guard line.hasPrefix(tag + " ") else { return nil }
        let rest = line.dropFirst(tag.count + 1).uppercased()
        if rest.hasPrefix("OK") { return .ok }
        if rest.hasPrefix("NO") { return .no }
        if rest.hasPrefix("BAD") { return .bad }
        return nil
    }

    /// Le motif donné par le serveur, sans l'étiquette ni le statut :
    /// « q5 NO [TRYCREATE] Folder doesn't exist (Failure) » →
    /// « [TRYCREATE] Folder doesn't exist ».
    static func reason(_ line: String, tag: String) -> String {
        var r = Substring(line)
        if r.hasPrefix(tag + " ") { r = r.dropFirst(tag.count + 1) }
        for s in ["OK ", "NO ", "BAD "] where r.uppercased().hasPrefix(s) { r = r.dropFirst(s.count); break }
        var out = r.trimmingCharacters(in: .whitespaces)
        for suffix in [" (Failure)", " (Success)"] where out.hasSuffix(suffix) { out = String(out.dropLast(suffix.count)) }
        return out.isEmpty ? "sans motif" : out
    }

    /// Le code entre crochets, s'il y en a un : TRYCREATE, NONEXISTENT…
    static func code(_ line: String) -> String? {
        guard let o = line.firstIndex(of: "["), let c = line[o...].firstIndex(of: "]") else { return nil }
        let inside = line[line.index(after: o)..<c]
        return inside.split(separator: " ").first.map { String($0).uppercased() }
    }

    /// Un dossier introuvable côté serveur.
    static func missingFolder(_ line: String) -> Bool {
        if let c = code(line), c == "TRYCREATE" || c == "NONEXISTENT" { return true }
        let l = line.lowercased()
        return l.contains("doesn't exist") || l.contains("does not exist") || l.contains("unknown mailbox")
            || l.contains("no such mailbox") || l.contains("folder not found")
    }
}
