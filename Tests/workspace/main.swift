import Foundation
import CoreGraphics

// Test du modèle du BUD Workspace : grille, glissement, câbles sans
// boucle, clic sur un câble, profils, statut unifié, IMAP IDLE, et
// enregistrement de la disposition.

setvbuf(stdout, nil, _IONBF, 0)
var failed = false
func check(_ ok: Bool, _ what: String) { print(ok ? "✓ \(what)" : "✕ ÉCHEC : \(what)"); if !ok { failed = true } }

// ── Grille et glissement ──
check(WorkspaceLayout.snap(CGPoint(x: 23, y: -9)) == CGPoint(x: 16, y: -16), "aimant : 23,-9 → 16,-16")
check(WorkspaceLayout.snap(CGPoint(x: 24.1, y: 7.9)) == CGPoint(x: 32, y: 0), "aimant : 24,1 → 32 ; 7,9 → 0")
check(!WorkspaceLayout.isDrag(from: .zero, to: CGPoint(x: 2, y: 3)), "3,6 pt : encore un clic")
check(WorkspaceLayout.isDrag(from: .zero, to: CGPoint(x: 3, y: 3)), "4,2 pt : un glissement")

// ── Câbles ──
let nodes = [workspaceMailNode, "security", "files", "weatherhome", "cleanup"]
var l = WorkspaceLayout.standard(nodes: nodes)
check(l.links == [WorkspaceLink(from: workspaceMailNode, to: "security")], "disposition d'origine : Courrier → Cybersécurité")
check(Set(l.positions.keys) == Set(nodes), "chaque carte a sa place")
check(l.positions.values.allSatisfy { WorkspaceLayout.snap($0) == $0 }, "places alignées sur la grille")
check(l.connect("security", "files") == .added, "Cybersécurité → Fichiers ajouté")
check(l.connect("security", "files") == .duplicate, "doublon refusé")
check(l.connect("files", "files") == .selfLink, "boucle sur soi refusée")
check(l.connect("files", workspaceMailNode) == .cycle, "boucle indirecte refusée (Fichiers → Courrier)")
check(l.connect("files", "security") == .cycle, "boucle directe refusée (Fichiers → Cybersécurité)")
check(l.connect("files", "cleanup") == .added, "chaîne prolongée sans boucle")
check(l.downstream(of: "security") == ["files"], "aval de Cybersécurité")
l.disconnect(WorkspaceLink(from: "security", to: "files"))
check(l.connect("files", "security") == .added, "après suppression, le sens inverse est permis")
l.prune(keeping: [workspaceMailNode, "security"])
check(l.links == [WorkspaceLink(from: workspaceMailNode, to: "security")] && l.positions.count == 2,
      "une carte disparue emporte ses câbles et sa place")
var p = l
p.place("nouveau")
check(p.positions["nouveau"] != nil, "une carte nouvelle trouve une place")

// ── Clic sur un câble ──
let a = CGPoint(x: 0, y: 0), b = CGPoint(x: 300, y: 120)
let mid = WorkspaceWire.point(a, b, t: 0.5)
check(WorkspaceWire.distance(from: mid, a, b) < 0.5, "un point du câble est à distance nulle")
check(WorkspaceWire.distance(from: CGPoint(x: mid.x, y: mid.y + 30), a, b) > 20, "30 pt à côté : hors du câble")
check(WorkspaceWire.point(a, b, t: 0) == a && WorkspaceWire.point(a, b, t: 1) == b, "le câble part et arrive aux ports")

// ── Profils ──
var q = WorkspaceLayout.standard(nodes: nodes)
WorkspaceProfile.eco.apply(to: &q, nodes: nodes)
check(nodes.filter { q.isEnabled($0) } == ["security"], "Éco : Cybersécurité seule")
WorkspaceProfile.work.apply(to: &q, nodes: nodes)
check(Set(nodes.filter { q.isEnabled($0) }) == [workspaceMailNode, "security", "files"], "Travail : Courrier, Cybersécurité, Fichiers")
WorkspaceProfile.home.apply(to: &q, nodes: nodes)
check(Set(nodes.filter { q.isEnabled($0) }) == [workspaceMailNode, "weatherhome"], "Maison : Météo & Maison, Courrier")
check(q.profile == "home", "le profil appliqué est retenu")

// ── Statut unifié ──
check(WorkspaceStatus(enabled: false, running: true, needsAction: true, alert: true) == .off, "en veille : gris, quoi qu'il arrive")
check(WorkspaceStatus(enabled: true, running: true, needsAction: true, alert: true) == .running, "en cours : cyan pulsant")
check(WorkspaceStatus(enabled: true, running: false, needsAction: true, alert: true) == .alert, "alerte avant action requise")
check(WorkspaceStatus(enabled: true, running: false, needsAction: true, alert: false) == .action, "action requise : ambre")
check(WorkspaceStatus(enabled: true, running: false, needsAction: false, alert: false) == .ready, "prêt : vert")
check(WorkspaceStatus.running.pulses && !WorkspaceStatus.ready.pulses, "seul « en cours » pulse")

// ── IMAP IDLE ──
check(IMAPIdle.parse("+ idling") == .continuation, "« + idling »")
check(IMAPIdle.parse("* 43 EXISTS") == .exists(43), "« * 43 EXISTS »")
check(IMAPIdle.parse("* 7 EXPUNGE") == .expunge(7), "« * 7 EXPUNGE »")
check(IMAPIdle.parse("* 3 FETCH (FLAGS (\\Seen))") == .fetch(3), "« * 3 FETCH »")
check(IMAPIdle.parse("* BYE Temporary System Problem") == .bye("Temporary System Problem"), "« * BYE »")
check(IMAPIdle.parse("i5 OK IDLE terminated") == .tagged("i5", ok: true), "fin d'IDLE étiquetée")
check(IMAPIdle.parse("i1 NO [AUTHENTICATIONFAILED] Invalid credentials") == .tagged("i1", ok: false), "refus étiqueté")
check(IMAPIdle.renewAfter == 24 * 60, "renouvellement toutes les 24 min")
check(IMAPIdle.backoff(attempt: 0) == 2 && IMAPIdle.backoff(attempt: 99) == 120, "reprise : 2 s, plafond 2 min")
check(IMAPIdle.newUIDs(["98", "99", "100", "101"], above: 99) == ["100", "101"], "relevé incrémental : UID > 99")

// ── Enregistrement ──
var s = WorkspaceLayout.standard(nodes: nodes)
s.enabled["cleanup"] = false
s.positions["files"] = CGPoint(x: 512, y: -64)
let url = FileManager.default.temporaryDirectory.appendingPathComponent("workspace-test.json")
do {
    try s.save(to: url)
    check(WorkspaceLayout.load(from: url) == s, "disposition enregistrée puis relue à l'identique")
} catch {
    check(false, "enregistrement : \(error)")
}

// ── IMAP : déplacement vers les indésirables ──
let spam = IMAPReply.listEntry(#"* LIST (\HasNoChildren \Junk) "/" "[Gmail]/Spam""#)
check(spam?.name == "[Gmail]/Spam" && spam.map { IMAPReply.has($0, role: "\\Junk") } == true, "LIST : dossier \\Junk trouvé")
let bin = IMAPReply.listEntry(#"* LIST (\HasNoChildren \Trash) "/" "[Gmail]/Corbeille""#)
check(bin?.name == "[Gmail]/Corbeille" && bin.map { IMAPReply.has($0, role: "\\trash") } == true, "LIST : corbeille en français, rôle sans casse")
check(IMAPReply.listEntry(#"* LIST (\HasNoChildren) "/" "INBOX""#).map { IMAPReply.has($0, role: "\\Junk") } == false, "LIST : INBOX n'est pas \\Junk")
let lit = IMAPReply.listEntry(#"* LIST (\Junk) "/" {14}"#)
check(lit?.literal == 14 && lit?.name == nil, "LIST : nom en littéral annoncé")
check(IMAPReply.listEntry(#"* LIST (\Junk) NIL Junk"#)?.name == "Junk", "LIST : délimiteur NIL, nom nu")
check(IMAPReply.listEntry(#"* LIST (\Junk) "/" "Dossier \"cité\"""#)?.name == #"Dossier "cité""#, "LIST : guillemets échappés")
check(IMAPReply.listEntry("* SEARCH 1 2") == nil, "une autre réponse n'est pas un LIST")
check(IMAPReply.searchUIDs("* SEARCH 12 15 18") == ["12", "15", "18"], "SEARCH : trois UID")
check(IMAPReply.searchUIDs("* SEARCH") == [], "SEARCH : aucun message")
check(IMAPReply.tagged("q5 NO [TRYCREATE] Folder doesn't exist (Failure)", tag: "q5") == .no, "statut NO")
check(IMAPReply.tagged("q15 OK done", tag: "q1") == nil, "q15 n'est pas la réponse de q1")
check(IMAPReply.reason("q5 NO [TRYCREATE] Folder doesn't exist (Failure)", tag: "q5") == "[TRYCREATE] Folder doesn't exist",
      "motif rendu tel quel, sans étiquette")
check(IMAPReply.missingFolder("q5 NO [TRYCREATE] Folder doesn't exist"), "TRYCREATE : dossier absent")
check(!IMAPReply.missingFolder("q5 NO [OVERQUOTA] Account exceeded command or bandwidth limits"), "quota : pas un dossier absent")
check(IMAPReply.code("q4 BAD [CLIENTBUG] Invalid arguments") == "CLIENTBUG", "code entre crochets")

exit(failed ? 1 : 0)
