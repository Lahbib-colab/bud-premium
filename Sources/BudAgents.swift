import Cocoa

// ═══════════════════════════════════════════════════════════
//  Sessions / alertes d'agents IA
//  Un agent dépose agents/<id>.json, BUD écrit <id>.reply.
// ═══════════════════════════════════════════════════════════

struct AgentRequest: Codable {
    var id: String
    var source: String
    var title: String
    var detail: String
    var path: String?
    var kind: String        // approval · question · info
    var created: TimeInterval

    var createdDate: Date { Date(timeIntervalSince1970: created) }
    var icon: String {
        switch kind {
        case "question": return "questionmark.bubble.fill"
        case "info": return "info.circle.fill"
        default: return "checkmark.seal.fill"
        }
    }
}

final class AgentCenter {
    static let shared = AgentCenter()

    let dir: URL = {
        let d = budSupportDir.appendingPathComponent("agents", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }()

    private(set) var requests: [AgentRequest] = []
    private var knownIDs = Set<String>()
    private var source: DispatchSourceFileSystemObject?
    private var poll: Timer?

    var onChange: (([AgentRequest], AgentRequest?) -> Void)?

    func start() {
        reload(announce: false)
        let fd = open(dir.path, O_EVTONLY)
        if fd >= 0 {
            let s = DispatchSource.makeFileSystemObjectSource(
                fileDescriptor: fd, eventMask: [.write, .extend, .rename], queue: .main)
            s.setEventHandler { [weak self] in self?.reload(announce: true) }
            s.setCancelHandler { close(fd) }
            s.resume()
            source = s
        }
        let t = Timer(timeInterval: 2.0, repeats: true) { [weak self] _ in self?.reload(announce: true) }
        RunLoop.main.add(t, forMode: .common)
        poll = t
    }

    func reload(announce: Bool) {
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil,
                                                      options: [.skipsHiddenFiles]) else { return }
        var found: [AgentRequest] = []
        for f in files where f.pathExtension.lowercased() == "json" {
            guard let d = try? Data(contentsOf: f),
                  var r = try? JSONDecoder().decode(AgentRequest.self, from: d) else { continue }
            if r.id.isEmpty { r.id = f.deletingPathExtension().lastPathComponent }
            found.append(r)
        }
        found.sort { $0.created < $1.created }

        let newOnes = found.filter { !knownIDs.contains($0.id) }
        let changed = (found.map { $0.id } != requests.map { $0.id })
        requests = found
        knownIDs = Set(found.map { $0.id })
        if changed || !newOnes.isEmpty {
            onChange?(requests, announce ? newOnes.last : nil)
        }
    }

    func answer(_ r: AgentRequest, reply: String) {
        try? reply.write(to: dir.appendingPathComponent("\(r.id).reply"), atomically: true, encoding: .utf8)
        try? FileManager.default.removeItem(at: dir.appendingPathComponent("\(r.id).json"))
        knownIDs.remove(r.id)
        reload(announce: false)
    }

    func reveal(_ r: AgentRequest) {
        guard let p = r.path, !p.isEmpty else { return }
        let u = URL(fileURLWithPath: p)
        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: p, isDirectory: &isDir) {
            if isDir.boolValue { NSWorkspace.shared.open(u) }
            else { NSWorkspace.shared.activateFileViewerSelecting([u]) }
        }
    }

    func clearAll() { for r in requests { answer(r, reply: "dismissed") } }

}

// La section Agents (AgentsPanelView) vit dans BudApprovals.swift : elle
// affiche la file unique d'ApprovalManager, dont ces demandes font partie.
