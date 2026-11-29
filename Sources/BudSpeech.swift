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
    /// Le mode ou le débit de la voix a changé : le chat met sa pilule à
    /// jour, l'application enregistre le réglage.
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
//  Synthèse
// ═══════════════════════════════════════════════════════════

final class BudSpeaker: NSObject, AVSpeechSynthesizerDelegate {

    static let shared = BudSpeaker()

    var mode: VoiceReplyMode = .auto {
        didSet {
            guard mode != oldValue else { return }
            if mode == .off { stop() }
            NotificationCenter.default.post(name: .budVoiceSettingsChanged, object: nil)
        }
    }

    /// Débit, en crans autour du débit naturel : de −2 (posé) à +2 (vif).
    var rateStep: Int = 0 {
        didSet {
            rateStep = max(-2, min(2, rateStep))
            if rateStep != oldValue {
                NotificationCenter.default.post(name: .budVoiceSettingsChanged, object: nil)
            }
        }
    }

    /// BUD commence ou finit de parler.
    var onSpeaking: ((Bool) -> Void)?

    private(set) var speaking = false

    private var synth: AVSpeechSynthesizer?
    private var releaseTimer: Timer?
    private var levelTimer: Timer?
    /// Les phrases confiées au synthétiseur et pas encore finies. Un
    /// compteur ne suffirait pas : `stopSpeaking` n'annonce pas toujours
    /// l'annulation de celles qui attendaient leur tour.
    private var pending = Set<ObjectIdentifier>()

    private override init() { super.init() }

    /// Faut-il lire cette réponse ? `voiceTurn` : la demande a été dite.
    func shouldSpeak(voiceTurn: Bool) -> Bool {
        switch mode {
        case .off:    return false
        case .auto:   return voiceTurn
        case .always: return true
        }
    }

    // ─────────────────────────────────────────────────────────
    //  La voix française la plus naturelle installée
    //
    //  macOS range ses voix en trois qualités : par défaut,
    //  améliorée, premium (la dernière depuis macOS 13). On prend
    //  la meilleure en français de France, à défaut n'importe quel
    //  français, et jamais une voix « fantaisie » (Bubbles,
    //  Bad News…) que macOS 14 sait signaler.
    // ─────────────────────────────────────────────────────────

    private static var chosenVoice: AVSpeechSynthesisVoice?
    private static var looked = false

    static var voice: AVSpeechSynthesisVoice? {
        if looked { return chosenVoice }
        looked = true
        let french = AVSpeechSynthesisVoice.speechVoices().filter { $0.language.hasPrefix("fr") && !isNovelty($0) }
        func rank(_ v: AVSpeechSynthesisVoice) -> Int {
            // La qualité pèse plus que la région : une voix premium du
            // Canada se comprend mieux qu'une voix de base de France.
            v.quality.rawValue * 10 + (v.language == "fr-FR" ? 3 : 0)
        }
        chosenVoice = french.max { rank($0) < rank($1) } ?? AVSpeechSynthesisVoice(language: "fr-FR")
        return chosenVoice
    }

    private static func isNovelty(_ v: AVSpeechSynthesisVoice) -> Bool {
        if #available(macOS 14.0, *) { return v.voiceTraits.contains(.isNoveltyVoice) }
        return false
    }

    /// « Amélie (améliorée) », pour les réglages.
    var voiceLabel: String {
        guard let v = Self.voice else { return "aucune voix française installée" }
        let q: String
        switch v.quality.rawValue {
        case 3:  q = "premium"
        case 2:  q = "améliorée"
        default: q = "standard"
        }
        return "\(v.name) (\(q))"
    }

    /// Vrai quand seule une voix de base est installée : on suggère alors
    /// d'en télécharger une meilleure, sans l'imposer.
    var voiceIsBasic: Bool { (Self.voice?.quality.rawValue ?? 1) < 2 }

    /// Le débit d'AVSpeechUtterance va de 0 à 1, et 0,5 est le débit
    /// « normal » d'Apple — un peu rapide en français pour des phrases
    /// d'information. On part juste en dessous et on avance par crans.
    private func rate() -> Float {
        let base = AVSpeechUtteranceDefaultSpeechRate * 0.96
        let step: Float = 0.045
        return max(AVSpeechUtteranceMinimumSpeechRate,
                   min(AVSpeechUtteranceMaximumSpeechRate, base + Float(rateStep) * step))
    }

    // ─────────────────────────────────────────────────────────
    //  Parler, se taire
    // ─────────────────────────────────────────────────────────

    /// Lit `text` à voix haute. `interrupt` : coupe ce qui était en cours
    /// (une nouvelle réponse) ; sinon la phrase attend son tour (la suite
    /// d'une réponse : « je regarde le ciel… » puis le relevé).
    func speak(_ text: String, interrupt: Bool = true) {
        guard mode != .off else { return }
        let line = SpeechText.speakable(text)
        guard !line.isEmpty else { return }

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

        let u = AVSpeechUtterance(string: line)
        u.voice = Self.voice
        u.rate = rate()
        u.pitchMultiplier = 1.04
        u.volume = 0.92
        u.preUtteranceDelay = 0.04
        u.postUtteranceDelay = 0.08
        pending.insert(ObjectIdentifier(u))
        s.speak(u)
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

    /// Chaque mot prononcé ouvre la bouche : c'est le signal qui anime le
    /// visage au rythme réel de la phrase, et non sur une boucle.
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
        // Le synthétiseur est libéré après un court délai : assez pour
        // enchaîner une réponse sans latence, pas assez pour rester en
        // mémoire toute la journée.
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

    /// La version à lire d'une réponse : sans symboles ni puces, sans
    /// adresses, les abréviations dites en toutes lettres, et pas plus de
    /// quelques phrases — le reste est à l'écran.
    static func speakable(_ raw: String, maxChars: Int = 330) -> String {
        var lines: [String] = []
        for l in raw.components(separatedBy: .newlines) {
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
        t = t.replacingOccurrences(of: "https?://\\S+", with: "le lien affiché", options: .regularExpression)
        t = t.replacingOccurrences(of: "(~|/)[A-Za-z0-9._/-]{6,}", with: "", options: .regularExpression)
        // « 1 message(s) » → « 1 message » ; « 3 message(s) » → « 3 messages ».
        t = t.replacingOccurrences(of: "\\b1 ([\\p{L}-]+)\\((s|e|es)\\)", with: "1 $1", options: .regularExpression)
        t = t.replacingOccurrences(of: "\\((s|e|es)\\)", with: "$1", options: .regularExpression)

        let subs: [(String, String)] = [
            (" — ", ", "), (" – ", ", "), (" · ", ". "), ("→", ", "), ("«", ""), ("»", ""),
            ("°C", " degrés"), ("°", " degrés"), (" %", " pour cent"), ("%", " pour cent"),
            ("km/h", " kilomètres heure"), (" Go ", " gigaoctets "), (" Mo ", " mégaoctets "),
            ("⌘", "commande "), ("⌥", "option "), (" & ", " et "), ("…", ".")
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
        t = t.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
        t = t.replacingOccurrences(of: " ([.,:!?])", with: "$1", options: .regularExpression)
        t = t.replacingOccurrences(of: "([.:]){2,}", with: ".", options: .regularExpression)
        t = t.trimmingCharacters(in: .whitespaces)

        guard t.count > maxChars else { return t }
        // Trop long pour une réponse parlée : on s'arrête à la dernière
        // phrase entière, et on renvoie à l'écran.
        let head = String(t.prefix(maxChars))
        let cut = head.range(of: ". ", options: .backwards).map { String(head[..<$0.upperBound]) }
            ?? head.range(of: " ", options: .backwards).map { String(head[..<$0.lowerBound]) + "." }
            ?? head
        return cut.trimmingCharacters(in: .whitespaces) + " Le détail est à l'écran."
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

    private var watchdog: Timer?

    private init() {
        BudSpeaker.shared.onSpeaking = { [weak self] on in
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
