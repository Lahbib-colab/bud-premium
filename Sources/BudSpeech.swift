import Cocoa
import AVFoundation

// ═══════════════════════════════════════════════════════════
//  La voix de BUD — synthèse vocale, et la boucle de dialogue
//
//  La reconnaissance (BudVoice) transforme la parole en texte ;
//  ce fichier fait le chemin retour, et tient les trois temps
//  d'un échange à voix haute pour que le visage les suive :
//
//      j'écoute  →  je réfléchis  →  je parle  →  repos
//
//  Trois principes :
//
//  • Le texte d'abord. La réponse s'écrit toujours dans le fil ;
//    la voix la double, elle ne la remplace jamais. Ce qui est lu
//    est une version « dicible » du même texte :
//    sans puces, sans symboles, sans adresses web, et coupée
//    après quelques phrases quand le détail est une liste.
//
//  • Rien en continu. Le synthétiseur n'existe que pendant qu'il
//    parle (et vingt secondes après, pour enchaîner sans
//    latence), puis il est libéré.
//
//  • Pas d'écho. Pendant que BUD parle, l'écoute « Hey Bud » est
//    suspendue : sinon le micro entendrait le haut-parleur et
//    BUD se répondrait à lui-même. Reprendre le micro (bouton ou
//    raccourci) coupe la parole immédiatement.
// ═══════════════════════════════════════════════════════════

extension Notification.Name {
    /// Un réglage de la voix a changé (mode, voix, débit, hauteur, voix
    /// installées) : le chat et les réglages se mettent à jour,
    /// l'application enregistre.
    static let budVoiceSettingsChanged = Notification.Name("fr.lahbib.bud.voiceSettingsChanged")
}

/// Quand BUD lit ses réponses.
enum VoiceReplyMode: Int, CaseIterable {
    /// Texte seul : la voix est coupée.
    case off = 0
    /// Voix quand on lui a parlé (dictée ou « Hey Bud »), texte sinon.
    case auto = 1
    /// Toutes les réponses du chat sont lues.
    case always = 2

    var title: String {
        switch self {
        case .off:    return "Texte seul"
        case .auto:   return "Voix quand je vous parle"
        case .always: return "Voix pour toutes les réponses"
        }
    }
    var icon: String {
        switch self {
        case .off:    return "speaker.slash.fill"
        case .auto:   return "speaker.wave.1.fill"
        case .always: return "speaker.wave.2.fill"
        }
    }
}

// ═══════════════════════════════════════════════════════════
//  Synthèse — VoiceSynthesizerManager
//
//  Ce qui rend une voix de synthèse naturelle, par ordre
//  d'importance :
//
//  1. La voix elle-même. macOS livre des voix « compactes »
//     (robotiques) et propose de télécharger des voix
//     « améliorées » et « premium » (neuronales, macOS 13+).
//     BUD prend la meilleure installée, ou celle que vous
//     choisissez dans Réglages → Voix.
//  2. Le débit. 0,5 est la valeur « normale » d'Apple, perçue
//     comme pressée en français informatif : BUD part de 0,49,
//     réglable entre 0,42 et 0,58.
//  3. Le découpage. Une réponse est confiée phrase par phrase,
//     avec un court silence après chaque point et un plus
//     court après deux-points : c'est là que l'oreille respire.
//     Cela fait aussi entendre le premier mot plus tôt.
//  4. Le texte. Rien de ce qui n'est pas fait pour être dit
//     (Markdown, code, liens, symboles) n'arrive au moteur.
//
//  Les voix Siri ne sont pas accessibles aux applications par
//  AVSpeechSynthesizer : on ne les promet donc pas.
// ═══════════════════════════════════════════════════════════

/// Une voix installée, telle que les réglages la proposent.
struct VoiceOption {
    let id: String
    let name: String
    let language: String
    /// 1 standard (compacte) · 2 améliorée · 3 premium.
    let quality: Int

    var qualityLabel: String {
        switch quality {
        case 3:  return "premium"
        case 2:  return "améliorée"
        default: return "standard"
        }
    }
    /// « Amélie — premium (France) »
    var label: String {
        let region: String
        switch language {
        case "fr-FR": region = "France"
        case "fr-CA": region = "Canada"
        case "fr-BE": region = "Belgique"
        case "fr-CH": region = "Suisse"
        default:      region = language
        }
        return "\(name) — \(qualityLabel) (\(region))"
    }
}

final class VoiceSynthesizerManager: NSObject, AVSpeechSynthesizerDelegate {

    static let shared = VoiceSynthesizerManager()

    // ─────────────────────────────────────────────────────────
    //  Réglages
    // ─────────────────────────────────────────────────────────

    var mode: VoiceReplyMode = .auto {
        didSet {
            guard mode != oldValue else { return }
            if mode == .off { stop() }
            changed()
        }
    }

    static let rateRange: ClosedRange<Float> = 0.42...0.58
    static let pitchRange: ClosedRange<Float> = 0.85...1.15
    static let defaultRate: Float = 0.49
    static let defaultPitch: Float = 1.0

    /// Débit d'AVSpeechUtterance (0,5 = « normal » d'Apple).
    var rate: Float = VoiceSynthesizerManager.defaultRate {
        didSet {
            rate = min(Self.rateRange.upperBound, max(Self.rateRange.lowerBound, rate))
            if rate != oldValue { changed() }
        }
    }
    /// Hauteur : 1 = la voix telle qu'enregistrée.
    var pitch: Float = VoiceSynthesizerManager.defaultPitch {
        didSet {
            pitch = min(Self.pitchRange.upperBound, max(Self.pitchRange.lowerBound, pitch))
            if pitch != oldValue { changed() }
        }
    }
    /// Identifiant de la voix choisie ; vide = la meilleure installée.
    var voiceID: String = "" {
        didSet { if voiceID != oldValue { resolved = nil; changed() } }
    }

    /// Un cran de débit, pour la voix (« parle plus vite ») et le menu du
    /// chat. Faux quand la borne est déjà atteinte.
    @discardableResult
    func nudgeRate(_ delta: Int) -> Bool {
        let before = rate
        rate += Float(delta) * 0.02
        return rate != before
    }

    private func changed() {
        NotificationCenter.default.post(name: .budVoiceSettingsChanged, object: nil)
    }

    // ─────────────────────────────────────────────────────────
    //  État, pour l'interface
    // ─────────────────────────────────────────────────────────

    /// BUD commence ou finit de parler.
    var onSpeaking: ((Bool) -> Void)?

    private(set) var speaking = false
    var isSpeaking: Bool { speaking }
    /// Ouverture de la bouche, 0…1 — réelle : chaque mot prononcé la relève.
    var level: CGFloat { BudSprite.speechLevel }

    private var synth: AVSpeechSynthesizer?
    private var releaseTimer: Timer?
    private var levelTimer: Timer?
    /// Les phrases confiées au synthétiseur et pas encore finies. Un
    /// compteur ne suffirait pas : `stopSpeaking` n'annonce pas toujours
    /// l'annulation de celles qui attendaient leur tour.
    private var pending = Set<ObjectIdentifier>()

    private override init() {
        super.init()
        // Une voix téléchargée pendant que BUD tourne apparaît sans
        // relancer l'application (macOS 14+ le signale ; avant, la liste
        // est relue à chaque ouverture des réglages).
        if #available(macOS 14.0, *) {
            NotificationCenter.default.addObserver(forName: AVSpeechSynthesizer.availableVoicesDidChangeNotification,
                                                   object: nil, queue: .main) { [weak self] _ in
                self?.reloadVoices()
            }
        }
    }

    /// Faut-il lire cette réponse ? `voiceTurn` : la demande a été dite.
    func shouldSpeak(voiceTurn: Bool) -> Bool {
        switch mode {
        case .off:    return false
        case .auto:   return voiceTurn
        case .always: return true
        }
    }

    // ─────────────────────────────────────────────────────────
    //  Les voix
    // ─────────────────────────────────────────────────────────

    private var cachedOptions: [VoiceOption]?
    private var resolved: AVSpeechSynthesisVoice?

    private static func isNovelty(_ v: AVSpeechSynthesisVoice) -> Bool {
        if #available(macOS 14.0, *) {
            return v.voiceTraits.contains(.isNoveltyVoice) || v.voiceTraits.contains(.isPersonalVoice)
        }
        return false
    }

    /// Relit les voix installées (après un téléchargement).
    func reloadVoices() {
        cachedOptions = nil
        resolved = nil
        changed()
    }

    /// Les voix françaises installées, les meilleures d'abord. Les voix
    /// « fantaisie » (Bulles, Mauvaise nouvelle…) et la voix personnelle
    /// sont écartées : la première n'est pas faite pour informer, la
    /// seconde demande une autorisation à part.
    var voices: [VoiceOption] {
        if let c = cachedOptions { return c }
        let list = AVSpeechSynthesisVoice.speechVoices()
            .filter { $0.language.hasPrefix("fr") && !Self.isNovelty($0) }
            .map { VoiceOption(id: $0.identifier, name: $0.name, language: $0.language, quality: $0.quality.rawValue) }
            .sorted { a, b in
                if a.quality != b.quality { return a.quality > b.quality }
                if (a.language == "fr-FR") != (b.language == "fr-FR") { return a.language == "fr-FR" }
                return a.name.localizedCompare(b.name) == .orderedAscending
            }
        cachedOptions = list
        return list
    }

    /// La voix utilisée : celle choisie si elle est toujours installée,
    /// sinon la meilleure en français.
    var voice: AVSpeechSynthesisVoice? {
        if let r = resolved { return r }
        var v: AVSpeechSynthesisVoice?
        if !voiceID.isEmpty { v = AVSpeechSynthesisVoice(identifier: voiceID) }
        if v == nil, let best = voices.first { v = AVSpeechSynthesisVoice(identifier: best.id) }
        resolved = v ?? AVSpeechSynthesisVoice(language: "fr-FR")
        return resolved
    }

    /// « Amélie — premium (France) », pour les réglages et le chat.
    var voiceLabel: String {
        guard let v = voice else { return "aucune voix française installée" }
        return VoiceOption(id: v.identifier, name: v.name, language: v.language, quality: v.quality.rawValue).label
    }

    /// Vrai quand aucune voix améliorée ni premium n'est installée : les
    /// réglages proposent alors d'en télécharger une.
    var voiceIsBasic: Bool { (voices.first?.quality ?? 1) < 2 }

    // ─────────────────────────────────────────────────────────
    //  Parler, se taire
    // ─────────────────────────────────────────────────────────

    /// Lit `text` à voix haute. `interrupt` : coupe ce qui était en cours
    /// (une nouvelle réponse) ; sinon la suite attend son tour (« je
    /// regarde le ciel… » puis le relevé). `force` : même en texte seul
    /// (l'aperçu des réglages).
    func speak(_ text: String, interrupt: Bool = true, force: Bool = false) {
        guard force || mode != .off else { return }
        let line = SpeechText.speakable(text)
        let parts = SpeechText.chunks(line)
        guard !parts.isEmpty else { return }

        releaseTimer?.invalidate(); releaseTimer = nil
        let s: AVSpeechSynthesizer
        if let existing = synth {
            s = existing
        } else {
            s = AVSpeechSynthesizer()
            s.delegate = self
            synth = s
        }
        if interrupt && (s.isSpeaking || !pending.isEmpty) {
            pending.removeAll()
            s.stopSpeaking(at: .immediate)
        }

        let v = voice
        for (i, part) in parts.enumerated() {
            let u = AVSpeechUtterance(string: part.text)
            u.voice = v
            u.rate = rate
            u.pitchMultiplier = pitch
            u.volume = 0.92
            u.preUtteranceDelay = i == 0 ? 0.03 : 0
            u.postUtteranceDelay = part.pause
            pending.insert(ObjectIdentifier(u))
            s.speak(u)
        }
    }

    /// L'aperçu des réglages : une phrase qui fait entendre la voix, le
    /// débit et la hauteur, ponctuation comprise.
    func preview() {
        speak("Bonjour, je suis BUD. Voici ma voix, à ce débit : il fait quatorze degrés à Paris, "
              + "et vous avez trois messages non lus. On continue ?", force: true)
    }

    /// Se tait tout de suite, et oublie ce qui attendait.
    func stop() {
        guard let s = synth else { return }
        pending.removeAll()
        if s.isSpeaking { s.stopSpeaking(at: .immediate) }
        finished()
    }

    // ─────────────────────────────────────────────────────────
    //  Délégué — appelé hors du fil principal sur certaines
    //  versions de macOS : on y revient systématiquement.
    // ─────────────────────────────────────────────────────────

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didStart utterance: AVSpeechUtterance) {
        DispatchQueue.main.async { [weak self] in
            guard let s = self, !s.speaking, s.pending.contains(ObjectIdentifier(utterance)) else { return }
            s.speaking = true
            s.startLevel()
            s.onSpeaking?(true)
        }
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        DispatchQueue.main.async { [weak self] in self?.done(utterance) }
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        DispatchQueue.main.async { [weak self] in self?.done(utterance) }
    }

    /// Chaque mot prononcé ouvre la bouche : le visage suit le rythme réel
    /// de la phrase, et non une boucle. Un mot long l'ouvre davantage.
    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer,
                           willSpeakRangeOfSpeechString characterRange: NSRange,
                           utterance: AVSpeechUtterance) {
        let k = CGFloat(min(characterRange.length, 9)) / 9
        DispatchQueue.main.async { BudSprite.speechLevel = max(BudSprite.speechLevel, 0.55 + k * 0.45) }
    }

    private func done(_ u: AVSpeechUtterance) {
        pending.remove(ObjectIdentifier(u))
        if pending.isEmpty { finished() }
    }

    private func finished() {
        levelTimer?.invalidate(); levelTimer = nil
        BudSprite.speechLevel = 0
        if speaking {
            speaking = false
            onSpeaking?(false)
        }
        // Libéré après un court délai : assez pour enchaîner une réponse
        // sans latence, pas assez pour rester en mémoire toute la journée.
        releaseTimer?.invalidate()
        releaseTimer = Timer.scheduledTimer(withTimeInterval: 20, repeats: false) { [weak self] _ in
            guard let s = self, !s.speaking, s.pending.isEmpty else { return }
            s.synth?.delegate = nil
            s.synth = nil
        }
    }

    /// L'ouverture de la bouche retombe entre deux mots.
    private func startLevel() {
        levelTimer?.invalidate()
        let t = Timer(timeInterval: 1.0 / 30, repeats: true) { _ in
            BudSprite.speechLevel *= 0.80
            if BudSprite.speechLevel < 0.02 { BudSprite.speechLevel = 0 }
        }
        RunLoop.main.add(t, forMode: .common)
        levelTimer = t
    }
}

// ═══════════════════════════════════════════════════════════
//  Du texte écrit au texte dit
// ═══════════════════════════════════════════════════════════

enum SpeechText {

    private static func re(_ s: String, _ pattern: String, _ template: String) -> String {
        s.replacingOccurrences(of: pattern, with: template, options: .regularExpression)
    }

    /// Le Markdown et le code, réduits à ce qui se dit.
    static func stripMarkdown(_ raw: String) -> String {
        var t = raw
        // Un bloc de code ne se lit pas : on le signale, il est à l'écran.
        let codeNote = "\nVoici le bloc de code demandé, il est à l'écran.\n"
        t = re(t, "```[\\s\\S]*?```", codeNote)
        t = re(t, "```[\\s\\S]*$", codeNote)              // bloc non refermé
        t = re(t, "(?m)^(?: {4}|\\t)\\S.*$", "")           // code indenté
        t = re(t, "`([^`\\n]+)`", "$1")                    // `code` en ligne : le mot reste
        t = re(t, "!\\[([^\\]]*)\\]\\([^)]*\\)", "$1")     // images
        t = re(t, "\\[([^\\]]+)\\]\\([^)]*\\)", "$1")      // [texte](lien) → texte
        t = re(t, "<https?://[^>]+>", "")
        t = re(t, "(\\*\\*|__)(.+?)\\1", "$2")             // gras
        t = re(t, "~~(.+?)~~", "$1")                       // barré
        t = re(t, "(?<![\\w*])\\*(?!\\s)([^*\\n]+?)\\*(?!\\w)", "$1")   // italique *x*
        t = re(t, "(?<![\\w_])_(?!\\s)([^_\\n]+?)_(?!\\w)", "$1")       // italique _x_
        t = re(t, "(?m)^\\s{0,3}#{1,6}\\s*(.+?)\\s*#*\\s*$", "$1.")    // titres
        t = re(t, "(?m)^\\s*>\\s?", "")                    // citations
        t = re(t, "(?m)^\\s*([-*_]\\s*){3,}$", "")          // filets
        t = re(t, "(?m)^\\s*\\|?\\s*:?-{3,}:?\\s*(\\|\\s*:?-{3,}:?\\s*)*\\|?\\s*$", "")  // séparateurs de tableau
        t = re(t, "(?m)^\\s*\\|\\s*", "")
        t = re(t, "\\s*\\|\\s*$", "")
        t = t.replacingOccurrences(of: " | ", with: ", ")
        t = re(t, "(?m)^\\s*(?:[-*+]|\\d{1,2}[.)])\\s+", "• ")         // listes
        return t
    }

    /// La version à lire d'une réponse : sans Markdown, symboles ni puces,
    /// sans adresses, les abréviations dites en toutes lettres, et pas plus
    /// de quelques phrases — le reste est à l'écran.
    static func speakable(_ raw: String, maxChars: Int = 360) -> String {
        var lines: [String] = []
        for l in stripMarkdown(raw).components(separatedBy: .newlines) {
            var s = l.trimmingCharacters(in: .whitespaces)
            if s.isEmpty { continue }
            // Une commande ou une sortie de terminal ne se lit pas.
            if s.hasPrefix("$ ") || s.hasPrefix("# ") || s.hasPrefix("— ") { continue }
            for b in ["• ", "· ", "▸ ", "- ", "– ", "⚠︎ ", "✓ ", "✕ "] where s.hasPrefix(b) {
                s = String(s.dropFirst(b.count))
            }
            if let last = s.last, !".!?:…".contains(last) { s += "." }
            lines.append(s)
        }
        var t = lines.joined(separator: " ")

        // Adresses web et chemins : illisibles à voix haute.
        t = re(t, "https?://\\S+", "le lien affiché")
        t = re(t, "(~|/)[A-Za-z0-9._/-]{6,}", "")
        // « 1 message(s) » → « 1 message » ; « 3 message(s) » → « 3 messages ».
        t = re(t, "\\b1 ([\\p{L}-]+)\\((s|e|es)\\)", "1 $1")
        t = re(t, "\\((s|e|es)\\)", "$1")
        // Les heures : « 17h30 » → « 17 heures 30 », « 9h » → « 9 heures ».
        t = re(t, "\\b(\\d{1,2}) ?h ?(\\d{2})\\b", "$1 heures $2")
        t = re(t, "\\b(\\d{1,2}) ?h\\b", "$1 heures")

        let subs: [(String, String)] = [
            (" — ", ", "), (" – ", ", "), (" · ", ". "), ("→", ", "), ("«", ""), ("»", ""),
            ("°C", " degrés"), ("°", " degrés"), (" %", " pour cent"), ("%", " pour cent"),
            ("km/h", " kilomètres heure"), (" Go ", " gigaoctets "), (" Mo ", " mégaoctets "),
            (" Ko ", " kilooctets "), ("⌘", "commande "), ("⌥", "option "), ("⇧", "majuscule "),
            (" & ", " et "), ("…", "."), (" / ", " sur "), ("*", "")
        ]
        for (a, b) in subs { t = t.replacingOccurrences(of: a, with: b) }

        // Émojis et symboles (✓, ✕, ⚠︎, ▸…) : silencieux.
        var kept = String.UnicodeScalarView()
        for sc in t.unicodeScalars {
            if sc.properties.isEmojiPresentation { continue }
            switch sc.properties.generalCategory {
            case .otherSymbol, .modifierSymbol, .privateUse, .format: continue
            default: kept.append(sc)
            }
        }
        t = String(kept)
        t = re(t, "\\s+", " ")
        t = re(t, " ([.,:!?])", "$1")
        t = re(t, "([.:]){2,}", ".")
        t = re(t, "\\.\\s*\\.", ".")
        t = t.trimmingCharacters(in: .whitespaces)
        if t == "." { return "" }

        guard t.count > maxChars else { return t }
        // Trop long pour une réponse parlée : on s'arrête à la dernière
        // phrase entière, et on renvoie à l'écran.
        let head = String(t.prefix(maxChars))
        let cut = head.range(of: ". ", options: .backwards).map { String(head[..<$0.upperBound]) }
            ?? head.range(of: " ", options: .backwards).map { String(head[..<$0.lowerBound]) + "." }
            ?? head
        return cut.trimmingCharacters(in: .whitespaces) + " Le détail est à l'écran."
    }

    /// Le texte en phrases, chacune suivie de son silence : un peu plus
    /// long après un point, plus court après deux-points ou point-virgule.
    /// Une phrase très courte (« Bonjour. ») est rattachée à la suivante :
    /// trop de coupures hachent la diction autant que pas assez.
    static func chunks(_ text: String) -> [(text: String, pause: TimeInterval)] {
        var out: [(text: String, pause: TimeInterval)] = []
        var cur = ""
        let chars = Array(text)
        var i = 0
        while i < chars.count {
            let c = chars[i]
            cur.append(c)
            let next: Character? = i + 1 < chars.count ? chars[i + 1] : nil
            let atBreak = next == nil || next == " "
            // Seule une ponctuation suivie d'un espace coupe : « 3.5 » et
            // « 17:30 » restent entiers.
            if atBreak, ".!?:;".contains(c) {
                let pause: TimeInterval = (c == ":" || c == ";") ? 0.07 : 0.16
                let piece = cur.trimmingCharacters(in: .whitespaces)
                if !piece.isEmpty {
                    if let last = out.last, last.text.count < 14 {
                        out[out.count - 1] = (last.text + " " + piece, pause)
                    } else {
                        out.append((piece, pause))
                    }
                }
                cur = ""
            }
            i += 1
        }
        let rest = cur.trimmingCharacters(in: .whitespaces)
        if !rest.isEmpty {
            if let last = out.last, last.text.count < 14 { out[out.count - 1] = (last.text + " " + rest, 0) }
            else { out.append((rest, 0)) }
        }
        return out
    }
}

// ═══════════════════════════════════════════════════════════
//  La boucle de dialogue
//
//  Un seul endroit sait où en est l'échange à voix haute ; le
//  visage, la pilule du micro et l'écoute « Hey Bud » s'y
//  abonnent. Une réflexion qui n'aboutit pas (réponse vide,
//  action silencieuse) retombe d'elle-même au repos.
// ═══════════════════════════════════════════════════════════

final class VoiceLoop {

    static let shared = VoiceLoop()

    enum Phase: Equatable {
        case idle, listening, thinking
        /// `confused` : BUD lit un « je n'ai pas saisi » — le visage reste
        /// perplexe au lieu de prendre l'air de quelqu'un qui répond.
        case speaking(confused: Bool)
    }

    private(set) var phase: Phase = .idle
    var onPhase: ((Phase) -> Void)?

    /// Le ton de la prochaine réponse lue.
    var confusedTone = false
    /// L'humeur sociale de la réponse lue (content d'un merci…) : le
    /// visage la garde pendant la parole au lieu de l'air « je réponds ».
    var socialMood: BudMood?

    private var watchdog: Timer?

    private init() {
        VoiceSynthesizerManager.shared.onSpeaking = { [weak self] on in
            guard let s = self else { return }
            s.set(on ? .speaking(confused: s.confusedTone) : .idle)
        }
    }

    func set(_ p: Phase) {
        guard p != phase else { return }
        let was = phase
        phase = p
        watchdog?.invalidate(); watchdog = nil

        // Pas d'écho : le micro de veille se tait pendant que BUD parle.
        if case .speaking = p { BudVoice.shared.suspendWake() }
        if case .speaking = was { BudVoice.shared.resumeWake() }

        if p == .thinking {
            // Une réflexion ne dure pas : une réponse qui n'arrive pas ne
            // doit pas laisser BUD figé, le regard en l'air.
            watchdog = Timer.scheduledTimer(withTimeInterval: 12, repeats: false) { [weak self] _ in
                if self?.phase == .thinking { self?.set(.idle) }
            }
        }
        onPhase?(p)
    }

    /// Retour au repos s'il n'y a rien à dire.
    func settle() {
        if phase == .thinking || phase == .listening { set(.idle) }
    }
}
