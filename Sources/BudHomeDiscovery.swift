import Cocoa
import Network

// ═══════════════════════════════════════════════════════════
//  Ce que la maison annonce sur le réseau
//
//  BUD ne lit pas l'app Maison d'Apple, et ce n'est pas un
//  choix : sur macOS, HMHomeManager n'existe que pour une app
//  Mac Catalyst portant l'entitlement HomeKit, qui exige un
//  profil de provisionnement Apple. BUD est une app AppKit
//  signée ad hoc — l'API lui est fermée. Et même ouverte, elle
//  ne donnerait ni le jeton TaHoma, ni la clé Aqara, ni
//  l'adresse RTSP de la G3, ni l'accès Netatmo : HomeKit expose
//  des noms, des pièces et des caractéristiques, jamais les
//  secrets des ponts tiers.
//
//  Ce qui est réel et accessible : chaque accessoire HomeKit
//  s'annonce en Bonjour (`_hap._tcp`) avec son nom, son modèle,
//  sa catégorie et son état d'appairage ; une box TaHoma en
//  mode développeur s'annonce en `_kizboxdev._tcp` avec son
//  PIN. BUD écoute ces annonces, résout leur adresse, et
//  propose le pont qui va avec — en pré-remplissant ce qui
//  peut l'être sans rien deviner.
// ═══════════════════════════════════════════════════════════

struct HomeAnnounce {
    var name: String
    var model: String
    var category: Int          // catégorie HAP, 0 si inconnue
    var paired: Bool?          // nil : non annoncé
    var host: String?          // adresse résolue
    var service: String        // _hap._tcp, _matter._tcp ou _kizboxdev._tcp
    var pin: String?           // TaHoma
    var port: UInt16? = nil    // port résolu
    var deviceID: String? = nil   // HomeKit : identifiant d'appairage (TXT id)

    var isHAP: Bool { service == "_hap._tcp" }
    var isMatter: Bool { service == "_matter._tcp" || service == "_matterc._udp" }
    /// Matter en mode d'appairage (fenêtre ouverte) : prêt pour BUD.
    var matterCommissionable: Bool { service == "_matterc._udp" }
    /// HomeKit : prêt à être appairé (sf = 1), ou déjà pris par un contrôleur.
    var pairable: Bool { paired == false }

    var categoryLabel: String {
        switch category {
        case 2: return "Pont"
        case 5: return "Éclairage"
        case 7: return "Prise"
        case 8: return "Interrupteur"
        case 9: return "Thermostat"
        case 10: return "Capteur"
        case 11: return "Alarme"
        case 12: return "Porte"
        case 13: return "Fenêtre"
        case 14: return "Volet"
        case 15: return "Bouton"
        case 17: return "Caméra"
        case 18: return "Sonnette vidéo"
        case 20: return "Chauffage"
        case 32: return "Téléviseur"
        default: return service == "_kizboxdev._tcp" ? "Box TaHoma" : (matterCommissionable ? "Matter · mode d'appairage" : (isMatter ? "Matter" : "Accessoire"))
        }
    }

    /// Le pont de BUD qui pilote cet appareil, d'après ce qu'il annonce.
    var suggested: BridgeKind? {
        if service == "_kizboxdev._tcp" { return .tahoma }
        if isMatter { return nil }
        let t = (name + " " + model).lowercased()
        if t.contains("somfy") || t.contains("tahoma") || t.contains("kizbox") { return .tahoma }
        if t.contains("netatmo") { return .netatmo }
        if t.contains("aqara") || t.contains("lumi") {
            return (category == 17 || t.contains("g3") || t.contains("camera")) ? .aqaraG3 : .aqara
        }
        return nil
    }
}

enum HomeNetworkScan {

    /// Écoute les annonces pendant `seconds`, puis résout l'adresse de
    /// chacune. `done` est appelé sur le fil principal, avec la liste ou
    /// l'erreur réelle du réseau.
    static func run(seconds: TimeInterval = 5,
                    done: @escaping (Result<[HomeAnnounce], HubError>) -> Void) {
        var found: [String: (NWEndpoint, HomeAnnounce)] = [:]
        var failure: String?
        var browsers: [NWBrowser] = []

        for type in ["_hap._tcp", "_matter._tcp", "_matterc._udp", "_kizboxdev._tcp"] {
            let b = NWBrowser(for: .bonjourWithTXTRecord(type: type, domain: nil), using: .tcp)
            b.stateUpdateHandler = { st in
                switch st {
                case .failed(let e): failure = explain(e)
                case .waiting(let e): failure = explain(e)
                default: break
                }
            }
            b.browseResultsChangedHandler = { results, _ in
                for r in results {
                    guard case .service(let name, _, _, _) = r.endpoint else { continue }
                    var txt: [String: String] = [:]
                    if case .bonjour(let t) = r.metadata { txt = t.dictionary }
                    let sf = txt["sf"].flatMap { Int($0) }
                    var a = HomeAnnounce(name: name, model: txt["md"] ?? "", category: Int(txt["ci"] ?? "") ?? 0,
                                         paired: type == "_hap._tcp" ? sf.map { $0 & 1 == 0 } : nil, host: nil, service: type,
                                         pin: txt["gateway_pin"])
                    a.deviceID = txt["id"]
                    found[type + "/" + name] = (r.endpoint, a)
                }
            }
            b.start(queue: .main)
            browsers.append(b)
        }

        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) {
            browsers.forEach { $0.cancel() }
            if found.isEmpty, let f = failure { return done(.failure(HubError(message: f))) }
            resolve(Array(found.values)) { list in
                done(.success(list.sorted {
                    ($0.suggested == nil ? 1 : 0, $0.name) < ($1.suggested == nil ? 1 : 0, $1.name)
                }))
            }
        }
    }

    /// L'adresse d'un service Bonjour : on ouvre une connexion, on lit le
    /// point d'arrivée une fois prête, on la ferme aussitôt. Rien n'est
    /// envoyé à l'appareil.
    private static func resolve(_ items: [(NWEndpoint, HomeAnnounce)], done: @escaping ([HomeAnnounce]) -> Void) {
        guard !items.isEmpty else { return done([]) }
        var out: [HomeAnnounce] = []
        let group = DispatchGroup()
        for (ep, a) in items {
            group.enter()
            var item = a
            var left = true
            let c = NWConnection(to: ep, using: a.service.hasSuffix("._udp") ? .udp : .tcp)
            let finish = {
                guard left else { return }
                left = false
                c.cancel()
                out.append(item)
                group.leave()
            }
            c.stateUpdateHandler = { st in
                switch st {
                case .ready:
                    if case .hostPort(let h, let p)? = c.currentPath?.remoteEndpoint {
                        item.port = p.rawValue
                        var s = "\(h)"
                        if let pct = s.firstIndex(of: "%") { s = String(s[s.startIndex..<pct]) }
                        item.host = s
                    }
                    finish()
                case .failed, .cancelled: finish()
                default: break
                }
            }
            c.start(queue: .main)
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { finish() }
        }
        group.notify(queue: .main) { done(out) }
    }

    /// L'erreur du réseau, dite pour quelqu'un : le refus « Réseau local »
    /// de macOS 15 arrive comme une erreur DNS-SD.
    private static func explain(_ e: NWError) -> String {
        if case .dns(let code) = e, code == -65570 || code == -65555 {
            return "Accès au réseau local refusé : Réglages Système → Confidentialité et sécurité → Réseau local → activez BUD."
        }
        return "Recherche réseau impossible : \(e.localizedDescription)"
    }

    /// La recherche, sous le nœud « Météo & Maison » du Flux : BUDs au
    /// travail pendant, puis content (quelque chose trouvé), neutre (rien
    /// d'annoncé) ou déçu (erreur réelle).
    static func runWithFlux(done: @escaping (Result<[HomeAnnounce], HubError>) -> Void) {
        let m = BudAgentManager.shared
        let id = "weatherhome"
        var outcome: Result<[HomeAnnounce], HubError> = .success([])
        let work: (AgentContext, @escaping (AgentResult) -> Void) -> Void = { ctx, finish in
            ctx.progress("Écoute des annonces HomeKit, Matter et TaHoma…")
            run { r in
                outcome = r
                finish(result(r))
            }
        }
        if m.agent(id) != nil && m.state(id).status != .running {
            m.runTask(id, title: "Découverte Maison", then: { _ in done(outcome) }, work)
        } else {
            // L'agent tourne déjà (relevé météo) : on cherche quand même,
            // l'expression de BUDs suit sans toucher au nœud.
            m.onExpression?(.working, 20)
            run { r in
                let res = result(r)
                m.onExpression?(res.expression, res.hold)
                done(r)
            }
        }
    }

    private static func result(_ r: Result<[HomeAnnounce], HubError>) -> AgentResult {
        switch r {
        case .failure(let e):
            return AgentResult(status: .failure, expression: .sad, headline: "✕ Échec : \(e.message)", hold: 5)
        case .success(let list):
            let ours = list.filter { $0.suggested != nil }
            guard !list.isEmpty else {
                return AgentResult(status: .idle, expression: .neutral,
                                   headline: "Aucun appareil HomeKit ni box TaHoma annoncé sur ce réseau.", hold: 3)
            }
            let cards = [
                BudCard(icon: "homekit", title: "ANNONCES", value: "\(list.count)",
                        detail: "accessoires et ponts sur le réseau",
                        tint: NSColor(calibratedRed: 0.42, green: 0.70, blue: 1.00, alpha: 1)),
                BudCard(icon: "link", title: "PONTS BUD", value: "\(ours.count)",
                        detail: ours.isEmpty ? "aucun TaHoma, Aqara ou Netatmo" : ours.prefix(3).map { $0.name }.joined(separator: ", "),
                        tint: NSColor(calibratedRed: 0.36, green: 0.82, blue: 0.62, alpha: 1))
            ]
            return AgentResult(status: .success, expression: .happy,
                               headline: "✓ \(list.count) annonce\(list.count > 1 ? "s" : "") · \(ours.count) pont\(ours.count > 1 ? "s" : "") pour BUD",
                               cards: cards, hold: 3)
        }
    }
}
