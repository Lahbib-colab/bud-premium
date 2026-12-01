import Cocoa

// ═══════════════════════════════════════════════════════════
//  L'intelligence en renfort — facultative, désactivée par défaut
//
//  BUD répond lui-même à tout ce qu'il sait faire : le Mac, le
//  courrier, la maison, la météo, la conversation courante. Ce
//  module ne sert qu'au reste — une question libre qu'aucun
//  domaine ne comprend (« explique-moi la photosynthèse »,
//  « aide-moi à formuler ce message ») — et seulement si vous
//  l'avez activé dans Réglages → IA.
//
//  Deux familles de services :
//
//  • Claude (Anthropic), avec votre clé d'API ;
//  • tout service « compatible OpenAI » : OpenAI, Mistral…, ou
//    Ollama / LM Studio qui tournent SUR votre Mac — rien ne
//    sort alors de la machine, et aucune clé n'est nécessaire.
//
//  Règles :
//
//  • La clé se saisit dans BUD et va dans le trousseau
//    (fr.lahbib.bud.ai, cet appareil seulement, Mac
//    déverrouillé). Jamais sur disque, jamais dans le chat.
//  • N'est envoyé que la question, et les échanges précédents
//    AVEC l'IA (pas vos mails, pas vos fichiers, pas les
//    réponses locales de BUD). Votre prénom et la façon de vous
//    adresser à vous accompagnent la question ; vos goûts et
//    souvenirs seulement si vous cochez « Partager ce que BUD
//    sait de moi ».
//  • Une adresse en http:// n'est acceptée que vers ce Mac
//    (localhost) : une clé ne voyage jamais en clair.
//  • Un échec affiche sa vraie raison (clé refusée, quota,
//    réseau, modèle inconnu), jamais une réponse inventée.
//  • L'IA ne pilote rien : elle parle. Les actions restent
//    celles de BUD, avec leurs validations.
// ═══════════════════════════════════════════════════════════

enum AIProvider: String, Codable, CaseIterable {
    case anthropic, openai

    var title: String { self == .anthropic ? "Claude (Anthropic)" : "Compatible OpenAI" }
    var defaultModel: String { self == .anthropic ? "claude-haiku-5-5" : "llama3.2" }
    var defaultURL: String { self == .anthropic ? "https://api.anthropic.com" : "http://localhost:11434/v1" }
}

struct AISettings: Codable {
    var enabled = false
    var provider = AIProvider.anthropic
    var model = ""
    var baseURL = ""
    var shareProfile = false

    init() {}
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? false
        provider = try c.decodeIfPresent(AIProvider.self, forKey: .provider) ?? .anthropic
        model = try c.decodeIfPresent(String.self, forKey: .model) ?? ""
        baseURL = try c.decodeIfPresent(String.self, forKey: .baseURL) ?? ""
        shareProfile = try c.decodeIfPresent(Bool.self, forKey: .shareProfile) ?? false
    }

    var effectiveModel: String { model.trimmingCharacters(in: .whitespaces).isEmpty ? provider.defaultModel : model }
    var effectiveURL: String {
        let u = baseURL.trimmingCharacters(in: .whitespaces)
        return u.isEmpty ? provider.defaultURL : u
    }
}

// ─────────────────────────────────────────────────────────
//  La clé, dans le trousseau
// ─────────────────────────────────────────────────────────

enum AIKeychain {
    static let service = "fr.lahbib.bud.ai"

    private static func account(_ p: AIProvider) -> String { "key." + p.rawValue }

    @discardableResult
    static func set(_ key: String, for p: AIProvider) -> Bool {
        delete(p)
        let q: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account(p),
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
            kSecValueData as String: Data(key.utf8)
        ]
        return SecItemAdd(q as CFDictionary, nil) == errSecSuccess
    }

    static func get(_ p: AIProvider) -> String? {
        let q: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account(p),
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }

    static func delete(_ p: AIProvider) {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                kSecAttrService as String: service,
                                kSecAttrAccount as String: account(p)]
        SecItemDelete(q as CFDictionary)
    }

    /// « ••••3f9a », pour montrer qu'une clé est là sans la montrer.
    static func masked(_ p: AIProvider) -> String? {
        guard let k = get(p), k.count >= 8 else { return nil }
        return "••••" + k.suffix(4)
    }
}

// ─────────────────────────────────────────────────────────
//  Le service
// ─────────────────────────────────────────────────────────

final class BudAI {

    static let shared = BudAI()
    private let url = budSupportDir.appendingPathComponent("ai-settings.json")

    private(set) var settings = AISettings()
    /// Les derniers échanges avec l'IA, et eux seuls (8 messages).
    private var history: [(role: String, text: String)] = []
    private var task: URLSessionDataTask?

    private init() {
        if let d = try? Data(contentsOf: url), let s = try? JSONDecoder().decode(AISettings.self, from: d) {
            settings = s
        }
    }

    func update(_ change: (inout AISettings) -> Void) {
        let before = settings.provider
        change(&settings)
        if settings.provider != before { history.removeAll() }
        if let d = try? JSONEncoder().encode(settings) { try? d.write(to: url, options: .atomic) }
        NotificationCenter.default.post(name: .budAISettingsChanged, object: nil)
    }

    /// Prêt à répondre : activé, et une clé si le service en exige une.
    var ready: Bool { settings.enabled && missing == nil }

    /// Ce qui manque pour fonctionner, en clair ; nil si rien.
    var missing: String? {
        if settings.provider == .anthropic && AIKeychain.get(.anthropic) == nil {
            return "aucune clé d'API Claude enregistrée"
        }
        if let why = urlProblem(settings.effectiveURL) { return why }
        return nil
    }

    /// Refuse une adresse qui ferait voyager la clé ou la question en clair.
    func urlProblem(_ s: String) -> String? {
        guard let u = URL(string: s), let scheme = u.scheme?.lowercased(), let host = u.host?.lowercased() else {
            return "adresse du service invalide"
        }
        if scheme == "https" { return nil }
        if scheme == "http" && (host == "localhost" || host == "127.0.0.1" || host == "::1" || host.hasSuffix(".local")) {
            return nil
        }
        return "adresse en http:// refusée hors de ce Mac (utilisez https://)"
    }

    func forgetConversation() { history.removeAll() }

    // ── Le contexte donné à l'IA ──

    private func systemPrompt() -> String {
        let p = BudPersona.shared.profile
        let tu = p.address == .tu
        var s = """
        Tu es BUD, un petit compagnon de bureau qui vit dans l'encoche d'un Mac. Tu réponds en français, \
        chaleureusement et simplement, en \(tu ? "tutoyant" : "vouvoyant") la personne. \
        Tes réponses sont courtes (2 à 5 phrases) car elles peuvent être lues à voix haute : pas de tableaux, \
        pas de titres, pas de Markdown, sauf un court bloc de code si on t'en demande. \
        Tu es honnête : si tu ne sais pas, tu le dis ; tu n'inventes ni chiffres, ni sources, ni faits récents. \
        Tu ne peux rien faire sur le Mac toi-même : pour la météo, les mails, la musique, la maison, les tâches, \
        l'espace disque ou un focus, suggère la phrase à dire à BUD (par exemple « mes mails », « météo demain »).
        """
        if !p.name.isEmpty { s += " La personne s'appelle \(p.name)." }
        if settings.shareProfile {
            var facts: [String] = []
            if !p.city.isEmpty { facts.append("habite à \(p.city)") }
            if !p.job.isEmpty { facts.append("métier : \(p.job)") }
            if !p.likes.isEmpty { facts.append("aime " + p.likes.prefix(8).joined(separator: ", ")) }
            if !p.dislikes.isEmpty { facts.append("n'aime pas " + p.dislikes.prefix(8).joined(separator: ", ")) }
            for (k, v) in p.favorites.prefix(6) { facts.append("\(k) préféré(e) : \(v)") }
            for (k, v) in p.relations.prefix(6) { facts.append("\(k) : \(v)") }
            facts += p.notes.suffix(6)
            if !facts.isEmpty { s += " Ce que la personne t'a confié : " + facts.joined(separator: " ; ") + "." }
        }
        let f = DateFormatter()
        f.locale = Locale(identifier: "fr_FR")
        f.dateFormat = "EEEE d MMMM yyyy, HH:mm"
        s += " Nous sommes le \(f.string(from: Date()))."
        return s
    }

    // ── Demander ──

    /// Pose la question ; `done` reçoit la réponse ou la vraie raison de
    /// l'échec, sur le fil principal.
    func ask(_ question: String, done: @escaping (Result<String, AIError>) -> Void) {
        task?.cancel()
        let st = settings
        if let m = missing { done(.failure(.config(m))); return }
        var msgs = history
        msgs.append((role: "user", text: question))

        let req: URLRequest
        do {
            req = try st.provider == .anthropic ? anthropicRequest(st, msgs) : openAIRequest(st, msgs)
        } catch let e as AIError {
            done(.failure(e)); return
        } catch {
            done(.failure(.config(error.localizedDescription))); return
        }

        task = URLSession.shared.dataTask(with: req) { [weak self] data, resp, err in
            let result: Result<String, AIError>
            if let e = err as NSError? {
                result = e.code == NSURLErrorCancelled ? .failure(.cancelled) : .failure(.network(e.localizedDescription))
            } else {
                let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
                result = Self.parse(st.provider, code: code, data: data ?? Data())
            }
            DispatchQueue.main.async {
                if case .success(let text) = result, let s = self {
                    s.history.append((role: "user", text: question))
                    s.history.append((role: "assistant", text: text))
                    s.history = Array(s.history.suffix(8))
                }
                done(result)
            }
        }
        task?.resume()
    }

    func cancel() { task?.cancel() }

    private func anthropicRequest(_ st: AISettings, _ msgs: [(role: String, text: String)]) throws -> URLRequest {
        guard let key = AIKeychain.get(.anthropic) else { throw AIError.config("aucune clé d'API Claude enregistrée") }
        var base = st.effectiveURL
        while base.hasSuffix("/") { base.removeLast() }
        guard let u = URL(string: base + "/v1/messages") else { throw AIError.config("adresse du service invalide") }
        var r = URLRequest(url: u, timeoutInterval: 45)
        r.httpMethod = "POST"
        r.setValue("application/json", forHTTPHeaderField: "content-type")
        r.setValue(key, forHTTPHeaderField: "x-api-key")
        r.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        let body: [String: Any] = [
            "model": st.effectiveModel,
            "max_tokens": 500,
            "system": systemPrompt(),
            "messages": msgs.map { ["role": $0.role, "content": $0.text] }
        ]
        r.httpBody = try JSONSerialization.data(withJSONObject: body)
        return r
    }

    private func openAIRequest(_ st: AISettings, _ msgs: [(role: String, text: String)]) throws -> URLRequest {
        var base = st.effectiveURL
        while base.hasSuffix("/") { base.removeLast() }
        guard let u = URL(string: base + "/chat/completions") else { throw AIError.config("adresse du service invalide") }
        var r = URLRequest(url: u, timeoutInterval: 90)   // un modèle local peut être lent à charger
        r.httpMethod = "POST"
        r.setValue("application/json", forHTTPHeaderField: "content-type")
        if let key = AIKeychain.get(.openai), !key.isEmpty {
            r.setValue("Bearer " + key, forHTTPHeaderField: "authorization")
        }
        var all: [[String: String]] = [["role": "system", "content": systemPrompt()]]
        all += msgs.map { ["role": $0.role, "content": $0.text] }
        let body: [String: Any] = [
            "model": st.effectiveModel,
            "max_tokens": 500,
            "temperature": 0.7,
            "messages": all
        ]
        r.httpBody = try JSONSerialization.data(withJSONObject: body)
        return r
    }

    private static func parse(_ p: AIProvider, code: Int, data: Data) -> Result<String, AIError> {
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        guard (200..<300).contains(code) else {
            var msg = ""
            if let e = json?["error"] as? [String: Any] { msg = (e["message"] as? String) ?? "" }
            else if let e = json?["error"] as? String { msg = e }
            switch code {
            case 401, 403: return .failure(.refused("clé refusée par le service" + (msg.isEmpty ? "" : " — \(msg)")))
            case 404:      return .failure(.refused("modèle ou adresse introuvable" + (msg.isEmpty ? "" : " — \(msg)")))
            case 429:      return .failure(.refused("quota ou limite de débit atteint" + (msg.isEmpty ? "" : " — \(msg)")))
            case 529, 503: return .failure(.refused("service surchargé, réessayez dans un instant"))
            default:       return .failure(.refused("erreur \(code)" + (msg.isEmpty ? "" : " — \(msg)")))
            }
        }
        var text = ""
        if p == .anthropic, let content = json?["content"] as? [[String: Any]] {
            text = content.compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }.joined()
        } else if let choices = json?["choices"] as? [[String: Any]],
                  let msg = choices.first?["message"] as? [String: Any] {
            text = (msg["content"] as? String) ?? ""
        }
        text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? .failure(.refused("réponse vide du service")) : .success(text)
    }
}

enum AIError: Error {
    case config(String), network(String), refused(String), cancelled

    var message: String {
        switch self {
        case .config(let s):  return "IA non disponible : \(s). Réglages → IA."
        case .network(let s): return "Le service d'IA ne répond pas : \(s)"
        case .refused(let s): return "Le service d'IA a refusé : \(s)"
        case .cancelled:      return "Question annulée."
        }
    }
}

extension Notification.Name {
    static let budAISettingsChanged = Notification.Name("fr.lahbib.bud.aiSettingsChanged")
}

// ═══════════════════════════════════════════════════════════
//  Réglages → IA
// ═══════════════════════════════════════════════════════════

final class AISettingsController: NSViewController, NSTextFieldDelegate {

    private static var popover: NSPopover?

    static func show(from anchor: NSView) {
        popover?.close()
        let p = NSPopover()
        p.contentViewController = AISettingsController()
        p.behavior = .transient
        p.appearance = NSAppearance(named: TH.dark ? .darkAqua : .aqua)
        p.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .maxY)
        popover = p
    }

    private let W: CGFloat = 400
    private var ai: BudAI { .shared }
    private var onBar: SegmentedBar!
    private var providerBar: SegmentedBar!
    private var urlField: NSTextField!
    private var modelField: NSTextField!
    private var keyField: NSSecureTextField!
    private var keyState: NSTextField!
    private var shareBox: NSButton!
    private var status: NSTextField!
    private var testBtn: GlassButton!

    override func loadView() {
        let v = FlippedView(frame: NSRect(x: 0, y: 0, width: W, height: 486))
        var y: CGFloat = 16
        v.addSubview(mkLabel("Intelligence en renfort", NSRect(x: 18, y: y, width: W - 36, height: 22), 15, .semibold))
        y += 24
        let intro = mkLabel("BUD répond lui-même à ce qu'il sait faire. Activé, un service d'IA prend le relais pour "
                            + "les questions libres qu'il ne comprend pas. Seules la question et les échanges précédents "
                            + "avec l'IA sont envoyés.",
                            NSRect(x: 18, y: y, width: W - 36, height: 44), 11.5, alpha: 0.6)
        intro.maximumNumberOfLines = 3
        intro.lineBreakMode = .byWordWrapping
        intro.cell?.usesSingleLineMode = false
        v.addSubview(intro)
        y += 52

        onBar = SegmentedBar(frame: NSRect(x: 18, y: y, width: W - 36, height: 32),
                             items: [.init(title: "Désactivée", icon: "nosign"), .init(title: "Activée", icon: "sparkles")],
                             selected: ai.settings.enabled ? 1 : 0)
        onBar.onSelect = { [weak self] i in self?.ai.update { $0.enabled = i == 1 }; self?.refresh() }
        v.addSubview(onBar)
        y += 44

        v.addSubview(mkLabel("Service", NSRect(x: 18, y: y + 8, width: 80, height: 18), 12.5, .medium))
        providerBar = SegmentedBar(frame: NSRect(x: 100, y: y, width: W - 118, height: 32),
                                   items: [.init(title: "Claude", icon: "sparkle"),
                                           .init(title: "Compatible OpenAI", icon: "server.rack")],
                                   selected: ai.settings.provider == .anthropic ? 0 : 1)
        providerBar.onSelect = { [weak self] i in
            self?.ai.update { $0.provider = i == 0 ? .anthropic : .openai; $0.baseURL = ""; $0.model = "" }
            self?.refresh()
        }
        v.addSubview(providerBar)
        y += 44

        v.addSubview(mkLabel("Adresse", NSRect(x: 18, y: y + 4, width: 80, height: 18), 12.5, .medium))
        urlField = NSTextField(frame: NSRect(x: 100, y: y, width: W - 118, height: 24))
        urlField.delegate = self
        v.addSubview(urlField)
        y += 34

        v.addSubview(mkLabel("Modèle", NSRect(x: 18, y: y + 4, width: 80, height: 18), 12.5, .medium))
        modelField = NSTextField(frame: NSRect(x: 100, y: y, width: W - 118, height: 24))
        modelField.delegate = self
        v.addSubview(modelField)
        y += 34

        v.addSubview(mkLabel("Clé d'API", NSRect(x: 18, y: y + 4, width: 80, height: 18), 12.5, .medium))
        keyField = NSSecureTextField(frame: NSRect(x: 100, y: y, width: W - 118 - 96, height: 24))
        keyField.placeholderString = "coller la clé ici"
        v.addSubview(keyField)
        let save = GlassButton(frame: NSRect(x: W - 18 - 88, y: y - 3, width: 88, height: 30),
                               title: "Enregistrer", icon: "key.fill", compact: true)
        save.onClick = { [weak self] _ in self?.saveKey() }
        v.addSubview(save)
        y += 30
        keyState = mkLabel("", NSRect(x: 100, y: y, width: W - 118 - 96, height: 16), 11, alpha: 0.55)
        v.addSubview(keyState)
        let del = GlassButton(frame: NSRect(x: W - 18 - 88, y: y - 2, width: 88, height: 24),
                              title: "Supprimer", icon: "trash", compact: true)
        del.onClick = { [weak self] _ in
            guard let s = self else { return }
            AIKeychain.delete(s.ai.settings.provider)
            s.refresh()
        }
        v.addSubview(del)
        y += 30

        shareBox = NSButton(checkboxWithTitle: "Partager ce que BUD sait de moi (goûts, souvenirs…)",
                            target: self, action: #selector(shareToggled))
        shareBox.frame = NSRect(x: 16, y: y, width: W - 32, height: 20)
        v.addSubview(shareBox)
        y += 30

        testBtn = GlassButton(frame: NSRect(x: 18, y: y, width: (W - 46) / 2, height: 34),
                              title: "Tester", icon: "bolt.fill", prominent: true)
        testBtn.onClick = { [weak self] _ in self?.test() }
        v.addSubview(testBtn)
        let reset = GlassButton(frame: NSRect(x: 18 + (W - 46) / 2 + 10, y: y, width: (W - 46) / 2, height: 34),
                                title: "Oublier l'échange", icon: "arrow.counterclockwise")
        reset.onClick = { [weak self] _ in
            self?.ai.forgetConversation()
            self?.status.stringValue = "Fil de la conversation avec l'IA effacé."
        }
        v.addSubview(reset)
        y += 44

        status = mkLabel("", NSRect(x: 18, y: y, width: W - 36, height: 58), 11.5, alpha: 0.75)
        status.maximumNumberOfLines = 4
        status.lineBreakMode = .byWordWrapping
        status.cell?.usesSingleLineMode = false
        v.addSubview(status)

        view = v
        preferredContentSize = v.frame.size
        refresh()
    }

    private func refresh() {
        let st = ai.settings
        onBar.selected = st.enabled ? 1 : 0
        providerBar.selected = st.provider == .anthropic ? 0 : 1
        urlField.placeholderString = st.provider.defaultURL
        urlField.stringValue = st.baseURL
        modelField.placeholderString = st.provider.defaultModel
        modelField.stringValue = st.model
        shareBox.state = st.shareProfile ? .on : .off
        if let m = AIKeychain.masked(st.provider) {
            keyState.stringValue = "Clé dans le trousseau : \(m)"
        } else {
            keyState.stringValue = st.provider == .anthropic ? "Aucune clé — console.anthropic.com"
                                                             : "Facultative (Ollama, LM Studio : aucune)"
        }
        if !st.enabled {
            status.stringValue = "Désactivée : BUD ne contacte aucun service d'IA."
        } else if let m = ai.missing {
            status.stringValue = "À compléter : \(m)."
        } else {
            let local = (URL(string: st.effectiveURL)?.host ?? "").lowercased()
            let where_ = ["localhost", "127.0.0.1", "::1"].contains(local) ? "sur ce Mac" : "chez \(local)"
            status.stringValue = "Prête : \(st.effectiveModel), \(where_). « Tester » pour vérifier."
        }
    }

    func controlTextDidEndEditing(_ n: Notification) {
        let url = urlField.stringValue.trimmingCharacters(in: .whitespaces)
        let model = modelField.stringValue.trimmingCharacters(in: .whitespaces)
        if !url.isEmpty, let why = ai.urlProblem(url) {
            status.stringValue = "Adresse non retenue : \(why)."
            urlField.stringValue = ai.settings.baseURL
            return
        }
        ai.update { $0.baseURL = url; $0.model = model }
        refresh()
    }

    @objc private func shareToggled() { ai.update { $0.shareProfile = shareBox.state == .on } }

    private func saveKey() {
        let k = keyField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !k.isEmpty else { status.stringValue = "Collez d'abord la clé dans le champ."; return }
        let ok = AIKeychain.set(k, for: ai.settings.provider)
        keyField.stringValue = ""          // la clé ne reste pas affichée, ni en mémoire du champ
        refresh()
        status.stringValue = ok ? "Clé enregistrée dans le trousseau." : "Le trousseau a refusé d'enregistrer la clé."
    }

    private func test() {
        controlTextDidEndEditing(Notification(name: NSControl.textDidEndEditingNotification))
        status.stringValue = "Je pose une question de test…"
        testBtn.enabledFlag = false
        let wasOn = ai.settings.enabled
        if !wasOn { ai.update { $0.enabled = true } }
        ai.ask("Réponds seulement : « Bonjour, je suis prête. »") { [weak self] r in
            guard let s = self else { return }
            if !wasOn { s.ai.update { $0.enabled = false } }
            s.ai.forgetConversation()
            s.testBtn.enabledFlag = true
            switch r {
            case .success(let t): s.status.stringValue = "✓ Ça marche. Réponse : « \(t.prefix(120)) »"
            case .failure(let e): s.status.stringValue = "✕ " + e.message
            }
        }
    }
}
