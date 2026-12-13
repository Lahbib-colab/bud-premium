import Foundation

// Test du rangement par glisser-déposer, sur de vrais fichiers dans un
// dossier temporaire : catégories, mois, homonymes, déjà rangés, dossier
// déposé (premier niveau seulement), paquets entiers, téléchargements en
// cours, emplacements système, source en lecture seule, annulation.

setvbuf(stdout, nil, _IONBF, 0)
var failed = false
func check(_ ok: Bool, _ what: String) { print(ok ? "✓ \(what)" : "✕ ÉCHEC : \(what)"); if !ok { failed = true } }

let fm = FileManager.default
let base = fm.temporaryDirectory.appendingPathComponent("bud-sort-\(getpid())", isDirectory: true)
try? fm.removeItem(at: base)
let inbox = base.appendingPathComponent("Téléchargements", isDirectory: true)
let root = base.appendingPathComponent("BUD Rangement", isDirectory: true)
try! fm.createDirectory(at: inbox, withIntermediateDirectories: true)

@discardableResult
func touch(_ dir: URL, _ name: String, _ body: String = "x") -> URL {
    let u = dir.appendingPathComponent(name)
    try! fm.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
    try! body.write(to: u, atomically: true, encoding: .utf8)
    return u
}
func exists(_ u: URL) -> Bool { fm.fileExists(atPath: u.path) }
func cat(_ u: URL) -> String {
    switch u.pathExtension.lowercased() {
    case "jpg", "png": return "Images"
    case "pdf", "txt": return "Documents"
    case "app", "pages": return "Installeurs"
    default: return "Divers"
    }
}

// ── 1. Rangement simple ──
let a = touch(inbox, "photo.jpg"), b = touch(inbox, "facture.pdf"), c = touch(inbox, "notes.xyz")
var o = DropSorter.sort([a, b, c], into: root, month: nil, category: cat)
check(o.moves.count == 3 && o.errors.isEmpty, "3 fichiers déplacés, aucun échec")
check(exists(root.appendingPathComponent("Images/photo.jpg")) && !exists(a), "photo.jpg → Images")
check(exists(root.appendingPathComponent("Documents/facture.pdf")), "facture.pdf → Documents")
check(exists(root.appendingPathComponent("Divers/notes.xyz")), "extension inconnue → Divers")
check(o.counts == ["Images": 1, "Documents": 1, "Divers": 1], "comptes par catégorie")

// ── 2. Homonyme : numéroté, jamais écrasé ──
let a2 = touch(inbox, "photo.jpg", "autre")
o = DropSorter.sort([a2], into: root, month: nil, category: cat)
check(exists(root.appendingPathComponent("Images/photo 2.jpg")), "homonyme → « photo 2.jpg »")
check((try? String(contentsOf: root.appendingPathComponent("Images/photo.jpg"), encoding: .utf8)) == "x", "l'original n'est pas écrasé")

// ── 3. Déjà rangé : ni déplacé ni renommé ──
let placed = root.appendingPathComponent("Images/photo.jpg")
o = DropSorter.sort([placed], into: root, month: nil, category: cat)
check(o.moves.isEmpty && o.alreadySorted == 1, "un fichier déjà à sa place est compté « déjà rangé »")
check(exists(placed) && !exists(root.appendingPathComponent("Images/photo 3.jpg")), "et n'est pas renommé « photo 3 »")

// ── 4. Par mois ──
let m = touch(inbox, "scan.pdf")
o = DropSorter.sort([m], into: root, month: "2026-12", category: cat)
check(exists(root.appendingPathComponent("Documents/2026-12/scan.pdf")), "rangement par mois : Documents/2026-12")

// ── 5. Dossier déposé : premier niveau seulement ──
let proj = inbox.appendingPathComponent("Projet", isDirectory: true)
touch(proj, "lisez-moi.txt")
touch(proj, "src/main.c")
touch(proj, "src/util.c")
touch(proj, ".cache")
let pkg = proj.appendingPathComponent("Rapport.pages", isDirectory: true)
touch(pkg, "Index.xml")
let ex = DropSorter.expand([proj])
check(ex.files.map { $0.lastPathComponent }.sorted() == ["Rapport.pages", "lisez-moi.txt"], "dossier : fichiers du 1er niveau + paquet, sans fichier caché")
check(ex.keptFolders == 1, "dossier : le sous-dossier src est compté « laissé entier »")
o = DropSorter.sort(ex.files, into: root, month: nil, category: cat)
check(exists(proj.appendingPathComponent("src/main.c")) && exists(proj.appendingPathComponent("src/util.c")), "src/ reste entier, à sa place")
check(exists(root.appendingPathComponent("Installeurs/Rapport.pages/Index.xml")), "le paquet .pages est déplacé entier")
check(!exists(root.appendingPathComponent("Divers/Index.xml")), "on ne descend jamais dans un paquet")
check(DropSorter.isPackage(URL(fileURLWithPath: "/tmp/x.app")), ".app reconnu comme paquet")
check(DropSorter.expand([proj, proj]).files.count == DropSorter.expand([proj]).files.count, "un élément déposé deux fois compte une fois")

// ── 6. Téléchargement en cours ──
let dl = touch(inbox, "film.mp4.crdownload")
o = DropSorter.sort([dl], into: root, month: nil, category: cat)
check(o.moves.isEmpty && o.skipped.first?.why == "téléchargement en cours" && exists(dl), "un .crdownload reste en place")

// ── 7. Emplacements système ──
let home = URL(fileURLWithPath: "/Users/test")
check(DropSorter.protected(URL(fileURLWithPath: "/Applications/Safari.app"), home: home) != nil, "/Applications protégé")
check(DropSorter.protected(URL(fileURLWithPath: "/Users/test/Library/Preferences/x.plist"), home: home) != nil, "~/Library protégé")
check(DropSorter.protected(URL(fileURLWithPath: "/Users/test/Library/Mobile Documents/com~apple~CloudDocs/a.pdf"), home: home) == nil, "iCloud Drive autorisé")
check(DropSorter.protected(URL(fileURLWithPath: "/Users/test/Library/Containers/com.apple.mail/Data/Library/Mail Downloads/X/f.pdf"), home: home) == nil, "pièce jointe de Mail autorisée")
check(DropSorter.protected(URL(fileURLWithPath: "/Users/test/Downloads/a.pdf"), home: home) == nil, "Téléchargements autorisé")
check(DropSorter.protected(URL(fileURLWithPath: "/Volumes/Clé"), home: home) != nil, "racine d'un disque protégée")
check(DropSorter.protected(URL(fileURLWithPath: "/Users/test"), home: home) != nil, "dossier personnel protégé")

// ── 8. Le dossier de rangement déposé sur lui-même ──
o = DropSorter.sort([root], into: root, month: nil, category: cat)
check(o.moves.isEmpty && o.skipped.first?.why == "contient le dossier de rangement", "le dossier de rangement ne se range pas dans lui-même")
o = DropSorter.sort([base], into: root, month: nil, category: cat)
check(o.moves.isEmpty && exists(root), "ni un de ses parents")

// ── 9. Source en lecture seule : copie, original intact ──
let ro = inbox.appendingPathComponent("verrou", isDirectory: true)
let locked = touch(ro, "contrat.pdf")
try! fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: ro.path)
o = DropSorter.sort([locked], into: root, month: nil, category: cat)
check(o.moves.count == 1 && o.moves[0].copied, "source non supprimable : copiée")
check(exists(locked) && exists(root.appendingPathComponent("Documents/contrat.pdf")), "original intact, copie rangée")

// ── 10. Annuler ──
let u1 = touch(inbox, "retour.jpg")
o = DropSorter.sort([u1, locked], into: root, month: nil, category: cat)
let undo = DropSorter.undo(o.moves)
check(undo.restored == 2 && undo.errors.isEmpty, "annulation : 2 remis en place (dont la copie à la corbeille)")
check(exists(u1) && !exists(root.appendingPathComponent("Images/retour.jpg")), "le fichier déplacé revient")
check(exists(locked) && !exists(root.appendingPathComponent("Documents/contrat 2.pdf")), "la copie quitte le rangement, l'original reste")
// Une place d'origine occupée : on le dit, on n'écrase pas.
let u2 = touch(inbox, "conflit.txt", "un")
o = DropSorter.sort([u2], into: root, month: nil, category: cat)
touch(inbox, "conflit.txt", "deux")
let undo2 = DropSorter.undo(o.moves)
check(undo2.restored == 0 && undo2.errors.count == 1, "place d'origine occupée : refus, avec la raison")
check((try? String(contentsOf: u2, encoding: .utf8)) == "deux", "rien n'est écrasé")

try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: ro.path)
try? fm.removeItem(at: base)
print(failed ? "\nÉCHEC" : "\nTout est bon.")
exit(failed ? 1 : 0)
