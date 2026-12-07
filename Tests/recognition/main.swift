import Foundation

// Test du modèle « Identifier un morceau » (BudRecognitionModel) : lecture
// des réponses d'AudD, fabrication de l'extrait WAV et du formulaire.
// Sans micro ni réseau.

setvbuf(stdout, nil, _IONBF, 0)
var failed = false
func check(_ ok: Bool, _ what: String) { print(ok ? "✓ \(what)" : "✕ ÉCHEC : \(what)"); if !ok { failed = true } }
func json(_ s: String) -> Data { s.data(using: .utf8)! }

// ── Un morceau trouvé (champs de la documentation AudD) ──
let success = json("""
{"status":"success","result":{"artist":"Imagine Dragons","title":"Warriors","album":"Warriors",
"release_date":"2014-09-18","label":"Universal Music","timecode":"02:32","song_link":"https://lis.tn/Warriors",
"apple_music":{"previews":[{"url":"https://audio-ssl.itunes.apple.com/preview.m4a"}],
"artwork":{"width":1500,"height":1500,"url":"https://is1-ssl.mzstatic.com/image/thumb/Music/{w}x{h}bb.jpeg"},
"artistName":"Imagine Dragons","url":"https://music.apple.com/us/album/warriors/1440831203?i=1440831624",
"genreNames":["Alternative","Music"],"name":"Warriors","albumName":"Smoke + Mirrors (Deluxe)"}}}
""")
if case .match(let t) = AudDResponse.parse(success) {
    check(t.title == "Warriors" && t.artist == "Imagine Dragons", "titre et artiste lus")
    check(t.subtitle == "Warriors", "album en sous-titre")
    check(t.genres == ["Alternative"], "genres lus, « Music » écarté (\(t.genres))")
    check(t.artworkURL?.absoluteString == "https://is1-ssl.mzstatic.com/image/thumb/Music/600x600bb.jpeg", "pochette en 600 × 600")
    check(t.appleMusicURL?.host == "music.apple.com", "lien Apple Music")
    check(t.pageURL?.absoluteString == "https://lis.tn/Warriors", "page du morceau")
    check(t.previewURL != nil, "extrait Apple Music")
    check(t.timecode == "02:32", "position de l'extrait")
    check(t.oneLine == "Warriors — Imagine Dragons", "une ligne pour le chat")
} else {
    check(false, "réponse « success » lue comme un morceau")
}

// Sans métadonnées Apple Music : on garde l'essentiel.
if case .match(let t) = AudDResponse.parse(json(#"{"status":"success","result":{"artist":"A","title":"B","release_date":"2020-01-01"}}"#)) {
    check(t.genres.isEmpty && t.appleMusicURL == nil && t.subtitle == "2020-01-01", "sans Apple Music : date en sous-titre")
} else { check(false, "morceau sans Apple Music") }

// ── Rien de reconnu ──
check(AudDResponse.parse(json(#"{"status":"success","result":null}"#)) == .noMatch, "result nul : aucun morceau")
check(AudDResponse.parse(json(#"{"status":"success","result":[]}"#)) == .noMatch, "result vide : aucun morceau")

// ── Erreurs ──
check(AudDResponse.parse(json(#"{"status":"error","error":{"error_code":900,"error_message":"Recognition failed: authorization failed"}}"#))
      == .apiError(code: 900, message: "Recognition failed: authorization failed"), "erreur 900 lue (forme imbriquée)")
check(AudDResponse.parse(json(##"{"status":"error","error_code":"#901","error_message":"limit reached"}"##))
      == .apiError(code: 901, message: "limit reached"), "erreur 901 lue (forme à plat, code « #901 »)")
if case .apiError(let c, _) = AudDResponse.parse(json("<html>502</html>")) {
    check(c == -1, "réponse non JSON : erreur explicite")
} else { check(false, "réponse non JSON") }
check(AudDResponse.userText(code: 900, message: "").contains("clé"), "900 : message sur la clé")
check(AudDResponse.userText(code: 300, message: "").contains("trop court"), "300 : extrait trop court")

// ── L'extrait WAV ──
let pcm: [Int16] = [0, 1000, -1000, 32767, -32768]
let wav = WAVEncoder.encode(samples: pcm, sampleRate: 16_000)
check(wav.count == 44 + pcm.count * 2, "WAV : en-tête de 44 octets + données (\(wav.count))")
check(String(data: wav.prefix(4), encoding: .ascii) == "RIFF" && String(data: wav[8..<12], encoding: .ascii) == "WAVE", "WAV : RIFF/WAVE")
func u32(_ d: Data, _ o: Int) -> UInt32 { d[o..<(o + 4)].enumerated().reduce(0) { $0 | UInt32($1.element) << (8 * UInt32($1.offset)) } }
func i16(_ d: Data, _ o: Int) -> Int16 { Int16(bitPattern: UInt16(d[o]) | UInt16(d[o + 1]) << 8) }
check(u32(wav, 24) == 16_000 && u32(wav, 40) == UInt32(pcm.count * 2), "WAV : fréquence et taille des données")
check(i16(wav, 44 + 6) == 32767 && i16(wav, 44 + 8) == -32768, "WAV : échantillons en petit-boutiste")

// ── Le formulaire ──
let body = AudDRequest.body(token: "SECRET-TOKEN", wav: wav, boundary: "B0UND", market: "fr")
let text = String(decoding: body, as: UTF8.self)
check(text.contains("name=\"api_token\"\r\n\r\nSECRET-TOKEN\r\n"), "la clé est dans le corps du formulaire")
check(!AudDRequest.endpoint.absoluteString.contains("SECRET"), "la clé n'est jamais dans l'URL")
check(text.contains("name=\"return\"\r\n\r\napple_music\r\n") && text.contains("name=\"market\"\r\n\r\nfr\r\n"),
      "métadonnées Apple Music et pays demandés")
check(text.contains("filename=\"extrait.wav\"\r\nContent-Type: audio/wav"), "l'extrait part en WAV")
check(text.hasSuffix("\r\n--B0UND--\r\n"), "le formulaire est bien fermé")

exit(failed ? 1 : 0)
