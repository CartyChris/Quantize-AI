import Foundation
import Observation
import QuantizeCore

// qai-server: the Mac app's own stores behind one JSON object per line on stdin and stdout (see desktop/PROTOCOL.md).

@main
struct ServerMain {
    static func main() async {
        Wire.start()
        ServerRegistry.reapOrphans()
        let (requests, incoming) = AsyncStream<Data>.makeStream()
        let reader = Thread {
            while let text = readLine() {
                let data = Data(text.utf8)
                // Answers are delivered here: the main thread may be waiting on one.
                if let m = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any], m["method"] as? String == "answer" {
                    let p = m["params"] as? [String: Any] ?? [:]
                    Wire.answer(p["id"] as? String ?? "", p["value"] as? Bool ?? false)
                    if let id = m["id"] { Wire.send(["id": id, "result": true]) }
                } else {
                    incoming.yield(data)
                }
            }
            Wire.close()
            incoming.finish()
        }
        reader.start()
        await serve(requests)
        exit(0)
    }

    @MainActor static func serve(_ requests: AsyncStream<Data>) async {
        let server = Server()
        for await data in requests { server.receive(data) }
        server.shutDown()
    }
}

@MainActor
final class Server {
    let app = AppModel()
    private var sent: [String: Data] = [:]
    private var dirty = Set<String>()
    private var scheduled = false
    private var cycle: Task<Void, Never>?
    private var cycleMinutes = 0
    var hasKey: [String: Bool] = [:]
    var inspected: (url: URL, model: SourceModel?)?
    var envKeys: [UUID: [String]] = [:]
    lazy var agentTools: [[String: String]] = AgentTools.all(app).map { ["name": $0.name, "summary": $0.summary] }

    init() {
        changed()
        startSceneCycle()
    }

    func receive(_ data: Data) {
        guard let m = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any], let method = m["method"] as? String else { return }
        let id = m["id"], params = m["params"] as? [String: Any] ?? [:]
        Task {
            do {
                let result = try await dispatch(method, params)
                if let id { Wire.send(["id": id, "result": result ?? true]) }
            } catch {
                if let id { Wire.send(["id": id, "error": error.localizedDescription]) }
            }
            if method == "ready" { sent = [:] }
            changed()
        }
    }

    /// Everything may have changed (files, keys and traces are not observed): look again, send what differs.
    func changed() {
        dirty.formUnion(Self.keys)
        schedule()
    }

    private func schedule() {
        guard !scheduled else { return }
        scheduled = true
        Task {
            try? await Task.sleep(nanoseconds: 50_000_000)
            flush()
        }
    }

    private func flush() {
        scheduled = false
        var parts: [String] = []
        for key in Self.keys where dirty.remove(key) != nil {
            let value = withObservationTracking { snapshot(key) } onChange: { [weak self] in
                Task { @MainActor in self?.dirty.insert(key); self?.schedule() }
            }
            guard let data = Wire.data(value), sent[key] != data else { continue }
            sent[key] = data
            parts.append("\"\(key)\":" + String(decoding: data, as: UTF8.self))
        }
        if !parts.isEmpty { Wire.line(Data("{\"event\":\"state\",\"data\":{\(parts.joined(separator: ","))}}".utf8)) }
        if app.sceneCycle != cycleMinutes { startSceneCycle() }
    }

    /// The Mac window's timer that moves to the next scene every few minutes.
    private func startSceneCycle() {
        cycle?.cancel()
        cycleMinutes = app.sceneCycle
        let minutes = cycleMinutes
        guard minutes > 0 else { return }
        cycle = Task {
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: UInt64(minutes) * 60_000_000_000)
                if !Task.isCancelled, app.sceneOn { let all = SceneKind.real; app.scene = all[((all.firstIndex(of: app.sceneKind) ?? 0) + 1) % all.count].rawValue }
            }
        }
    }

    func shutDown() {
        app.chat.unload()
        ServerRegistry.killAll()
        app.quantize.cancel(); app.train.cancel(); app.compare.stop(); app.agent.stop(); app.lab.cancel(); app.lab.stopAsking(); app.nvidia.disconnect(); app.discover.cancelAll(); app.toolServers.stopAll()
        UserDefaults.standard.synchronize()
    }
}
