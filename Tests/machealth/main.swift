import Foundation
import CoreGraphics

// Test du modèle « Santé du Mac » : tampon circulaire de 60 relevés,
// fenêtre de confirmation de 15 s, liste Ignorer 1 h / Toujours
// autoriser (et son expiration), seuils, conversion du temps CPU,
// courbe lissée bornée au cadre.

setvbuf(stdout, nil, _IONBF, 0)
var failed = false
func check(_ ok: Bool, _ what: String) { print(ok ? "✓ \(what)" : "✕ ÉCHEC : \(what)"); if !ok { failed = true } }

// ── Tampon circulaire ──
var ring = HealthRing<Int>(capacity: 60)
check(ring.isEmpty && ring.values.isEmpty && ring.last == nil, "tampon vide au départ")
for i in 1...10 { ring.append(i) }
check(ring.count == 10 && ring.values == Array(1...10) && ring.last == 10, "10 relevés, dans l'ordre")
for i in 11...75 { ring.append(i) }
check(ring.count == 60, "plafonné à 60")
check(ring.values == Array(16...75), "les 15 plus anciens sont sortis, ordre conservé")
check(ring.last == 75, "le dernier est le plus récent")
ring.removeAll()
check(ring.isEmpty && ring.values.isEmpty, "remise à zéro")
var small = HealthRing<String>(capacity: 3)
["a", "b", "c", "d"].forEach { small.append($0) }
check(small.values == ["b", "c", "d"], "capacité 3 : b, c, d")

// ── Fenêtre de confirmation (15 s) ──
let t0 = Date(timeIntervalSince1970: 1_000_000)
var tr = OverloadTracker(window: 15)
let k = HealthKey.make(.cpu, "com.exemple.app")
var c = tr.update(over: [k], at: t0)
check(c.newly.isEmpty && tr.confirmed.isEmpty, "0 s au-dessus : rien")
c = tr.update(over: [k], at: t0.addingTimeInterval(8))
check(c.newly.isEmpty, "8 s : toujours rien")
check(abs(tr.elapsed(k, at: t0.addingTimeInterval(8)) - 8) < 0.01, "durée au-dessus mesurée : 8 s")
c = tr.update(over: [k], at: t0.addingTimeInterval(15))
check(c.newly == [k] && tr.confirmed == [k], "15 s d'affilée : alerte confirmée")
c = tr.update(over: [k], at: t0.addingTimeInterval(17))
check(c.newly.isEmpty && c.cleared.isEmpty && tr.confirmed == [k], "une seule fois : pas de doublon")
c = tr.update(over: [], at: t0.addingTimeInterval(19))
check(c.cleared == [k] && tr.confirmed.isEmpty, "redescendue : alerte levée")
// Un creux remet le compteur à zéro.
tr.reset()
_ = tr.update(over: [k], at: t0)
_ = tr.update(over: [k], at: t0.addingTimeInterval(12))
_ = tr.update(over: [], at: t0.addingTimeInterval(14))     // un relevé en dessous
c = tr.update(over: [k], at: t0.addingTimeInterval(16))
check(c.newly.isEmpty, "un creux à 14 s : on repart de zéro")
c = tr.update(over: [k], at: t0.addingTimeInterval(30))
check(c.newly.isEmpty, "14 s après la reprise : pas encore")
c = tr.update(over: [k], at: t0.addingTimeInterval(31))
check(c.newly == [k], "15 s après la reprise : confirmée")
// Deux clés indépendantes.
let k2 = HealthKey.make(.memory, "com.autre")
_ = tr.update(over: [k, k2], at: t0.addingTimeInterval(32))
c = tr.update(over: [k, k2], at: t0.addingTimeInterval(47))
check(c.newly == [k2] && tr.confirmed == [k, k2], "deux apps suivies chacune de son côté")
check(HealthKey.split(k2).map { $0.0 == .memory && $0.1 == "com.autre" } ?? false, "clé « memory:com.autre » relue")
check(HealthKey.split("cpu:a:b").map { $0.1 == "a:b" } ?? false, "un identifiant contenant « : » reste entier")
check(HealthKey.split("nimporte") == nil, "clé sans genre refusée")

// ── Ignorer 1 h / Toujours autoriser ──
var mutes = HealthMuteList()
mutes.mute("com.exemple.app", for: 3600, at: t0)
check(mutes.isMuted("com.exemple.app", at: t0.addingTimeInterval(60)), "ignorée pendant l'heure")
check(mutes.isMuted("com.exemple.app", at: t0.addingTimeInterval(3599)), "ignorée jusqu'à 59 min 59 s")
check(!mutes.isMuted("com.exemple.app", at: t0.addingTimeInterval(3601)), "l'heure passée, de nouveau surveillée")
check(mutes.prune(at: t0.addingTimeInterval(3601)) && mutes.mutedUntil.isEmpty, "l'entrée expirée est retirée")
check(!mutes.prune(at: t0.addingTimeInterval(3700)), "rien à retirer ensuite")
mutes.mute("com.autre", for: 3600, at: t0)
mutes.allow("com.autre")
check(mutes.allowed == ["com.autre"] && mutes.mutedUntil["com.autre"] == nil, "autoriser remplace la sourdine")
check(mutes.isMuted("com.autre", at: t0.addingTimeInterval(86400 * 365)), "toujours autorisée, même dans un an")
mutes.forget("com.autre")
check(!mutes.isMuted("com.autre", at: t0), "exclusion effacée")
// Enregistrement.
mutes.allow("com.garde")
mutes.mute("com.pause", for: 3600, at: t0)
let url = FileManager.default.temporaryDirectory.appendingPathComponent("machealth-test-\(getpid()).json")
do {
    try mutes.save(to: url)
    let back = HealthMuteList.load(from: url)
    check(back.allowed == ["com.garde"], "autorisations relues")
    check(back.mutedUntil["com.pause"].map { abs($0.timeIntervalSince(t0.addingTimeInterval(3600))) < 1 } ?? false,
          "échéance de sourdine relue")
} catch { check(false, "enregistrement : \(error)") }
try? FileManager.default.removeItem(at: url)
check(HealthMuteList.load(from: url) == HealthMuteList(), "fichier absent : liste vide")

// ── Seuils ──
let th = HealthThresholds()
check(th.cpuLevel(50) == .ok && th.cpuLevel(80) == .warning && th.cpuLevel(200) == .critical, "processeur : 50 ok, 80 gourmand, 200 critique")
let gb = 1_073_741_824.0
check(th.memLevel(1 * gb, physical: 8 * gb) == .ok, "1 Go sur 8 : ok")
check(th.memLevel(2.5 * gb, physical: 8 * gb) == .warning, "2,5 Go sur 8 : gourmand (plancher 2 Go)")
check(th.memLevel(4.5 * gb, physical: 8 * gb) == .critical, "4,5 Go sur 8 : critique")
check(th.memLevel(5 * gb, physical: 64 * gb) == .ok, "5 Go sur 64 : ok (15 % = 9,6 Go)")
check(th.memLevel(10 * gb, physical: 64 * gb) == .warning, "10 Go sur 64 : gourmand")
check(th.diskLevel(freePercent: 30) == .ok && th.diskLevel(freePercent: 9) == .warning
      && th.diskLevel(freePercent: 4) == .critical, "disque : 30 ok, 9 gourmand, 4 critique")
check(HealthLevel.critical > .warning && HealthLevel.warning > .ok, "niveaux ordonnés")

// ── Temps CPU ──
check(HealthCPU.nanos(ticks: 24_000_000, numer: 125, denom: 3) == 1_000_000_000, "Apple Silicon : 24 M ticks = 1 s")
check(HealthCPU.nanos(ticks: 5, numer: 1, denom: 1) == 5, "Intel : ticks = ns")
check(HealthCPU.nanos(ticks: UInt64.max / 2, numer: 125, denom: 3) > 0, "pas de débordement sur un grand compteur")
check(abs(HealthCPU.percent(prevNanos: 0, nowNanos: 2_000_000_000, wallSeconds: 2) - 100) < 0.001, "2 s de CPU en 2 s : 100 %")
check(abs(HealthCPU.percent(prevNanos: 1_000, nowNanos: 3_000_001_000, wallSeconds: 1) - 300) < 0.001, "3 cœurs pleins : 300 %")
check(HealthCPU.percent(prevNanos: 10, nowNanos: 5, wallSeconds: 1) == 0, "compteur réinitialisé (pid réutilisé) : 0")
check(HealthCPU.percent(prevNanos: 0, nowNanos: 5, wallSeconds: 0) == 0, "pas de durée : 0")

// ── Courbe ──
let frame = CGRect(x: 10, y: 8, width: 118, height: 40)
let pts = HealthCurve.points([0, 50, 100], capacity: 60, in: frame)
check(pts.count == 3, "un point par relevé")
check(abs(pts.last!.x - frame.maxX) < 0.001, "le dernier relevé touche le bord droit")
check(abs(pts[0].y - frame.minY) < 0.001 && abs(pts[2].y - frame.maxY) < 0.001 && abs(pts[1].y - frame.midY) < 0.001,
      "0 en bas, 50 au milieu, 100 en haut")
check(HealthCurve.points([150, -20], capacity: 60, in: frame).allSatisfy { $0.y >= frame.minY && $0.y <= frame.maxY },
      "valeurs hors bornes ramenées dans le cadre")
let full = (0..<60).map { i in i % 2 == 0 ? 0.0 : 100.0 }     // dents de scie, le pire cas
let segs = HealthCurve.segments(HealthCurve.points(full, capacity: 60, in: frame), in: frame)
check(segs.count == 59, "59 segments pour 60 relevés")
check(segs.allSatisfy { $0.c1.y >= frame.minY && $0.c1.y <= frame.maxY && $0.c2.y >= frame.minY && $0.c2.y <= frame.maxY },
      "points de contrôle dans le cadre : pas de dépassement sur un pic")
let line = HealthCurve.line(full, capacity: 60, in: frame)
check(frame.insetBy(dx: -0.5, dy: -0.5).contains(line.boundingBoxOfPath), "la courbe reste dans le cadre")
let area = HealthCurve.area([20, 40, 30], capacity: 60, in: frame)
check(abs(area.boundingBoxOfPath.minY - frame.minY) < 0.001, "la surface descend jusqu'au bas du cadre")
check(HealthCurve.line([], capacity: 60, in: frame).isEmpty, "aucun relevé : aucun tracé")
check(!HealthCurve.line([42], capacity: 60, in: frame).isEmpty, "un seul relevé : un trait")
check(abs(HealthCurve.points([1, 2], capacity: 60, in: frame)[0].x - (frame.maxX - frame.width / 59)) < 0.001,
      "série courte collée à droite, au pas de 1/59")

// ── Mise en forme ──
check(HealthFormat.percent(123.4) == "123 %", "pourcentage : 123 %")
check(HealthFormat.memory(1.5 * gb) == "1,5 Go" && HealthFormat.memory(12 * gb) == "12 Go"
      && HealthFormat.memory(300 * 1_048_576) == "300 Mo", "mémoire : 1,5 Go, 12 Go, 300 Mo")

print(failed ? "\nÉCHEC" : "\nTout est bon.")
exit(failed ? 1 : 0)
