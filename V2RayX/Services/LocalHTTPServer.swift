import Foundation
import Network
import os

public final class LocalHTTPServer: @unchecked Sendable {
    private struct State {
        var pacProvider: @Sendable () -> Data = { Data() }
        var configProvider: @Sendable () -> Data = { Data() }
        var listener: NWListener?
        var actualPort: UInt16?
    }

    private let state = OSAllocatedUnfairLock(initialState: State())
    private let queue = DispatchQueue(label: "cenmrev.V2RayX.localHTTPServer", qos: .utility)

    public init() {}

    public var port: UInt16? {
        state.withLock { $0.actualPort }
    }

    public func updateProviders(
        pacProvider: @escaping @Sendable () -> Data,
        configProvider: @escaping @Sendable () -> Data
    ) {
        state.withLock {
            $0.pacProvider = pacProvider
            $0.configProvider = configProvider
        }
    }

    public func start(port requestedPort: UInt16 = SysconfConstants.defaultPACPort) async throws -> UInt16 {
        stop()

        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        let nwPort: NWEndpoint.Port = requestedPort == 0
            ? .any
            : (NWEndpoint.Port(rawValue: requestedPort) ?? .any)
        params.requiredLocalEndpoint = NWEndpoint.hostPort(
            host: .ipv4(.loopback),
            port: nwPort
        )

        let listener = try NWListener(using: params)

        return try await withCheckedThrowingContinuation { continuation in
            let resumed = OSAllocatedUnfairLock(initialState: false)

            listener.stateUpdateHandler = { [weak self] newState in
                switch newState {
                case .ready:
                    let boundPort = listener.port?.rawValue ?? requestedPort
                    self?.state.withLock {
                        $0.listener = listener
                        $0.actualPort = boundPort
                    }
                    let shouldResume = resumed.withLock { done -> Bool in
                        guard !done else { return false }
                        done = true
                        return true
                    }
                    if shouldResume {
                        continuation.resume(returning: boundPort)
                    }
                case .failed(let error):
                    let shouldResume = resumed.withLock { done -> Bool in
                        guard !done else { return false }
                        done = true
                        return true
                    }
                    if shouldResume {
                        continuation.resume(throwing: error)
                    }
                case .cancelled:
                    let shouldResume = resumed.withLock { done -> Bool in
                        guard !done else { return false }
                        done = true
                        return true
                    }
                    if shouldResume {
                        continuation.resume(throwing: CancellationError())
                    }
                default:
                    break
                }
            }

            listener.newConnectionHandler = { [weak self] connection in
                self?.handleConnection(connection)
            }

            listener.start(queue: queue)
        }
    }

    public func stop() {
        let existing = state.withLock { s -> NWListener? in
            let l = s.listener
            s.listener = nil
            s.actualPort = nil
            return l
        }
        existing?.cancel()
    }

    deinit {
        stop()
    }

    private func handleConnection(_ connection: NWConnection) {
        connection.start(queue: queue)
        connection.receive(minimumIncompleteLength: 1, maximumLength: 8192) { [weak self] data, _, _, error in
            guard let self, error == nil, let data, let requestText = String(data: data, encoding: .utf8) else {
                connection.cancel()
                return
            }

            let responseData = self.buildResponse(for: requestText)
            connection.send(content: responseData, completion: .contentProcessed { _ in
                connection.cancel()
            })
        }
    }

    private func buildResponse(for requestText: String) -> Data {
        let firstLine = requestText.split(separator: "\r\n", maxSplits: 1).first
            ?? requestText.split(separator: "\n", maxSplits: 1).first
            ?? ""
        let parts = firstLine.split(separator: " ")
        guard parts.count >= 2 else {
            return httpResponse(status: "400 Bad Request", contentType: "text/plain", body: Data("Bad Request".utf8))
        }

        let method = String(parts[0]).uppercased()
        let rawPath = String(parts[1])
        let path = rawPath.split(separator: "?", maxSplits: 1).first.map(String.init) ?? rawPath

        guard method == "GET" || method == "HEAD" else {
            return httpResponse(status: "405 Method Not Allowed", contentType: "text/plain", body: Data("Method Not Allowed".utf8))
        }

        let (pacProvider, configProvider) = state.withLock { ($0.pacProvider, $0.configProvider) }

        switch path {
        case "/proxy.pac":
            let body = pacProvider()
            return httpResponse(
                status: "200 OK",
                contentType: "application/x-ns-proxy-autoconfig",
                body: body,
                headOnly: method == "HEAD"
            )
        case "/config.json":
            let body = configProvider()
            return httpResponse(
                status: "200 OK",
                contentType: "application/json; charset=utf-8",
                body: body,
                headOnly: method == "HEAD"
            )
        default:
            return httpResponse(
                status: "404 Not Found",
                contentType: "text/plain; charset=utf-8",
                body: Data("Not Found".utf8),
                headOnly: method == "HEAD"
            )
        }
    }

    private func httpResponse(
        status: String,
        contentType: String,
        body: Data,
        headOnly: Bool = false
    ) -> Data {
        let header = [
            "HTTP/1.1 \(status)",
            "Content-Type: \(contentType)",
            "Content-Length: \(body.count)",
            "Cache-Control: no-store, no-cache, must-revalidate",
            "Connection: close",
            "",
            ""
        ].joined(separator: "\r\n")

        var result = Data(header.utf8)
        if !headOnly {
            result.append(body)
        }
        return result
    }
}
