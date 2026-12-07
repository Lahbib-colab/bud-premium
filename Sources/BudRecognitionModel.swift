import Foundation

// ═══════════════════════════════════════════════════════════
//  Identifier un morceau — le modèle
//
//  Ce que BUD sait d'un morceau reconnu, la lecture de la
//  réponse du service, et la fabrication de ce qu'il envoie
//  (un extrait WAV dans un formulaire multipart). Foundation
//  seulement : la CI vérifie tout cela sans micro ni réseau.
//
//  Pourquoi AudD et pas ShazamKit : la reconnaissance par
//  ShazamKit n'est accordée qu'aux apps signées avec un compte
//  Apple Developer où le service ShazamKit est activé (sinon
//  erreur 202). BUD est signé sans compte : AudD, avec une clé
//  que l'utilisateur obtient lui-même et que BUD range dans le
//  Trousseau, fonctionne tel quel.
// ═══════════════════════════════════════════════════════════

struct RecognizedTrack: Equatable {
    var title: String
    var artist: String
    /// L'album, ou à défaut la date de sortie.
    var subtitle: String
    var genres: [String]
    var artworkURL: URL?
    var appleMusicURL: URL?
    /// La page du morceau chez AudD (lis.tn), qui mène à toutes les
    /// plateformes d'écoute.
    var pageURL: URL?
    /// Un extrait de 30 s (Apple Music), quand il existe.
    var previewURL: URL?
    var releaseDate: String
    /// Où, dans le morceau, se situait l'extrait écouté (« 02:32 »).
    var timecode: String

    /// Pour le presse-papiers et le chat.
    var oneLine: String { artist.isEmpty ? title : "\(title) — \(artist)" }
}

enum RecognitionOutcome: Equatable {
    case match(RecognizedTrack)
    case noMatch
    /// Le service a répondu par une erreur : son code et son message.
    case apiError(code: Int, message: String)
}

enum AudDResponse {
    /// Lit la réponse de https://api.audd.io/.
    static func parse(_ data: Data) -> RecognitionOutcome {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            let raw = String(data: data.prefix(160), encoding: .utf8) ?? ""
            return .apiError(code: -1, message: raw.isEmpty ? "Réponse vide." : "Réponse illisible : \(raw)")
        }
        let status = (obj["status"] as? String)?.lowercased() ?? ""
        if status == "error" || obj["error"] != nil {
            let err = obj["error"] as? [String: Any] ?? obj
            let code = intValue(err["error_code"]) ?? intValue(err["code"]) ?? -1
            let msg = (err["error_message"] as? String) ?? (err["message"] as? String) ?? "Erreur du service."
            return .apiError(code: code, message: msg)
        }
        // Pas de correspondance : `result` nul, ou tableau vide selon la
        // méthode.
        guard let r = obj["result"] as? [String: Any] else { return .noMatch }
        let title = str(r["title"]), artist = str(r["artist"])
        guard !title.isEmpty else { return .noMatch }

        let am = r["apple_music"] as? [String: Any]
        var genres = (am?["genreNames"] as? [String]) ?? []
        // « Musique » / « Music » est le genre fourre-tout d'Apple : il
        // n'apprend rien.
        genres = genres.filter { !["musique", "music"].contains($0.lowercased()) }
        let artTemplate = ((am?["artwork"] as? [String: Any])?["url"] as? String) ?? ""
        let previews = (am?["previews"] as? [[String: Any]]) ?? []
        let album = str(r["album"]).isEmpty ? str(am?["albumName"]) : str(r["album"])
        let release = str(r["release_date"])

        return .match(RecognizedTrack(
            title: title,
            artist: artist,
            subtitle: album.isEmpty ? release : album,
            genres: genres,
            artworkURL: artwork(artTemplate, size: 600),
            appleMusicURL: url(am?["url"]),
            pageURL: url(r["song_link"]),
            previewURL: url(previews.first?["url"]),
            releaseDate: release,
            timecode: str(r["timecode"])))
    }

    /// La pochette Apple Music est un modèle « …/{w}x{h}bb.jpeg ».
    static func artwork(_ template: String, size: Int) -> URL? {
        guard !template.isEmpty else { return nil }
        let s = template.replacingOccurrences(of: "{w}", with: "\(size)")
            .replacingOccurrences(of: "{h}", with: "\(size)")
        return URL(string: s)
    }

    private static func str(_ v: Any?) -> String {
        (v as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    private static func url(_ v: Any?) -> URL? {
        let s = str(v)
        guard s.hasPrefix("https://") || s.hasPrefix("http://") else { return nil }
        return URL(string: s)
    }

    private static func intValue(_ v: Any?) -> Int? {
        if let i = v as? Int { return i }
        if let n = v as? NSNumber { return n.intValue }
        if let s = v as? String { return Int(s.trimmingCharacters(in: CharacterSet(charactersIn: "# "))) }
        return nil
    }

    /// Une phrase pour l'utilisateur, d'après le code d'erreur du service.
    static func userText(code: Int, message: String) -> String {
        switch code {
        case 900: return "AudD refuse la clé enregistrée : vérifiez-la, ou collez-en une nouvelle."
        case 901: return "La clé AudD a atteint sa limite de requêtes. Vérifiez votre forfait sur le tableau de bord AudD."
        case 300: return "L'extrait était trop court ou trop faible pour être reconnu. Rapprochez le micro de la source et réessayez."
        case 400: return "L'extrait dépasse la taille acceptée par AudD (10 Mo)."
        case 500, 700: return "AudD n'a pas pu lire l'extrait envoyé (\(message))."
        default: return "AudD a répondu par une erreur\(code > 0 ? " n° \(code)" : "") : \(message)"
        }
    }
}

// ─────────────────────────────────────────────────────────
//  Ce qui part
// ─────────────────────────────────────────────────────────

enum AudDRequest {
    static let endpoint = URL(string: "https://api.audd.io/")!

    /// Le formulaire multipart : la clé dans le corps (jamais dans l'URL,
    /// qui finit dans les journaux), l'extrait en WAV, et la demande des
    /// métadonnées Apple Music.
    static func body(token: String, wav: Data, boundary: String, market: String) -> Data {
        var d = Data()
        func field(_ name: String, _ value: String) {
            d.append("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n"
                .data(using: .utf8)!)
        }
        field("api_token", token)
        field("return", "apple_music")
        field("market", market)
        d.append("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"extrait.wav\"\r\nContent-Type: audio/wav\r\n\r\n"
            .data(using: .utf8)!)
        d.append(wav)
        d.append("\r\n--\(boundary)--\r\n".data(using: .utf8)!)
        return d
    }
}

enum WAVEncoder {
    /// PCM 16 bits mono, petit-boutiste : le format le plus simple, lu par
    /// tous les services.
    static func encode(samples: [Int16], sampleRate: Int) -> Data {
        var d = Data()
        func u32(_ v: UInt32) { var x = v.littleEndian; d.append(Data(bytes: &x, count: 4)) }
        func u16(_ v: UInt16) { var x = v.littleEndian; d.append(Data(bytes: &x, count: 2)) }
        let dataBytes = UInt32(samples.count * 2)
        d.append("RIFF".data(using: .ascii)!)
        u32(36 + dataBytes)
        d.append("WAVE".data(using: .ascii)!)
        d.append("fmt ".data(using: .ascii)!)
        u32(16)                                  // taille du bloc fmt
        u16(1)                                   // PCM
        u16(1)                                   // mono
        u32(UInt32(sampleRate))
        u32(UInt32(sampleRate * 2))              // octets par seconde
        u16(2)                                   // octets par échantillon
        u16(16)                                  // bits par échantillon
        d.append("data".data(using: .ascii)!)
        u32(dataBytes)
        // Les Mac (Intel comme Apple Silicon) sont petit-boutistes : les
        // échantillons s'écrivent tels quels, d'un bloc.
        if 1.littleEndian == 1 {
            samples.withUnsafeBytes { d.append(contentsOf: $0) }
        } else {
            for s in samples { var x = s.littleEndian; d.append(Data(bytes: &x, count: 2)) }
        }
        return d
    }
}
