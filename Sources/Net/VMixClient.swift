import Foundation
import Observation

/// Minimal vMix client over its HTTP Web API (port 8088): reads the input list
/// and what is on preview and program, and puts an input on Preview or on
/// Output 2, 3 or 4. Nothing else is ever sent.
@MainActor @Observable
final class VMixClient {
    /// Where the selected camera goes in vMix.
    enum Target: String, CaseIterable {
        case preview, output2, output3, output4

        var title: String {
            switch self {
            case .preview: "Preview"
            case .output2: "Output 2"
            case .output3: "Output 3"
            case .output4: "Output 4"
            }
        }
    }

    private(set) var connected = false
    private(set) var version: String?
    /// Input number → title, as vMix reports them.
    private(set) var inputNames: [Int: String] = [:]
    /// Input on preview and on program.
    private(set) var preview: Int?
    private(set) var active: Int?
    private(set) var lastError: String?
    /// Goes up with every new connection, so "send again after reconnecting" can be noticed.
    private(set) var generation = 0

    @ObservationIgnored private(set) var host = ""
    @ObservationIgnored private var poller: Task<Void, Never>?
    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 2
        config.waitsForConnectivity = false
        return URLSession(configuration: config)
    }()

    /// "192.0.2.20" or "192.0.2.20:8088"; empty disconnects.
    func connect(to host: String) {
        disconnect()
        self.host = host
        guard !host.isEmpty else { return }
        poller = Task { [weak self] in
            while !Task.isCancelled {
                await self?.poll()
                try? await Task.sleep(for: .seconds(1.5))
            }
        }
    }

    func disconnect() {
        poller?.cancel()
        poller = nil
        host = ""
        connected = false
        version = nil
        inputNames = [:]
        preview = nil
        active = nil
        lastError = nil
    }

    private var baseURL: URL? {
        let withPort = host.contains(":") ? host : "\(host):8088"
        return URL(string: "http://\(withPort)/api/")
    }

    private func poll() async {
        guard let url = baseURL else { lastError = "Not a valid address."; return }
        do {
            let (data, response) = try await Self.session.data(from: url)
            guard (response as? HTTPURLResponse)?.statusCode == 200, let state = VMixState(data) else {
                throw URLError(.badServerResponse)
            }
            if !connected { generation += 1 }
            connected = true
            lastError = nil
            if version != state.version { version = state.version }
            if inputNames != state.inputs { inputNames = state.inputs }
            if preview != state.preview { preview = state.preview }
            if active != state.active { active = state.active }
        } catch {
            connected = false
            lastError = "No answer from vMix on \(url.host ?? host)."
        }
    }

    /// Puts `input` on the target. False when not connected.
    @discardableResult
    func route(input: Int, to target: Target) -> Bool {
        guard connected, let base = baseURL, var parts = URLComponents(url: base, resolvingAgainstBaseURL: false) else {
            return false
        }
        switch target {
        case .preview:
            parts.queryItems = [.init(name: "Function", value: "PreviewInput"), .init(name: "Input", value: String(input))]
        case .output2, .output3, .output4:
            let function = "SetOutput" + target.rawValue.dropFirst("output".count)
            parts.queryItems = [.init(name: "Function", value: function), .init(name: "Value", value: "Input"),
                                .init(name: "Input", value: String(input))]
        }
        guard let url = parts.url else { return false }
        Task { [weak self] in
            do {
                let (_, response) = try await Self.session.data(from: url)
                let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                if status != 200 { self?.lastError = "vMix refused the command (HTTP \(status))." }
            } catch {
                self?.lastError = "vMix didn't answer the command."
            }
        }
        return true
    }
}

/// The parts of vMix's /api XML the bridge uses.
struct VMixState {
    var version: String?
    var inputs: [Int: String] = [:]
    var preview: Int?
    var active: Int?

    init?(_ data: Data) {
        let reader = Reader()
        let parser = XMLParser(data: data)
        parser.delegate = reader
        guard parser.parse(), reader.sawRoot else { return nil }
        version = reader.text["version"]
        inputs = reader.inputs
        preview = reader.text["preview"].flatMap { Int($0) }
        active = reader.text["active"].flatMap { Int($0) }
    }

    /// `<vmix><version>…</version><inputs><input number="1" title="Cam 1" …>…</input></inputs>
    /// <preview>2</preview><active>1</active>…</vmix>`
    private final class Reader: NSObject, XMLParserDelegate {
        var sawRoot = false
        var inputs: [Int: String] = [:]
        var text: [String: String] = [:]
        private var path: [String] = []
        private var buffer = ""

        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
                    qualifiedName: String?, attributes: [String: String] = [:]) {
            if path.isEmpty && name == "vmix" { sawRoot = true }
            // Inputs inside <inputs>, not the overlay or audio lists.
            if name == "input", path == ["vmix", "inputs"], let number = attributes["number"].flatMap({ Int($0) }) {
                inputs[number] = attributes["title"] ?? attributes["shortTitle"] ?? ""
            }
            path.append(name)
            buffer = ""
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) { buffer += string }

        func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
            // Top-level values only: <vmix><preview>, <vmix><active>, <vmix><version>.
            if path.count == 2, path.first == "vmix" {
                text[name] = buffer.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            path.removeLast()
            buffer = ""
        }
    }
}
