import Foundation

public enum LLMStreamEvent: Sendable, Equatable {
    case token(text: String, ttftMs: Int?)
    case finished(totalTokensApprox: Int, ttftMs: Int?, totalMs: Int)
}

public enum LLMClientError: Error, LocalizedError, Equatable {
    case invalidEndpoint(String)
    case externalNetworkForbidden(String)
    case httpError(Int, String)

    public var errorDescription: String? {
        switch self {
        case .invalidEndpoint(let raw): return "Invalid local LLM endpoint URL: \(raw)"
        case .externalNetworkForbidden(let host): return "Blocked non-loopback network call to '\(host)'. interPilot is 100% offline."
        case .httpError(let code, let body): return "Local LLM server returned HTTP \(code): \(body)"
        }
    }
}

public final class LLMStreamingClient: @unchecked Sendable {
    private let session: URLSession

    public init() {
        let config = URLSessionConfiguration.ephemeral
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 120
        self.session = URLSession(configuration: config)
    }

    deinit {
        session.invalidateAndCancel()
    }

    public func flushSessionBuffers() {
        session.flush {}
        URLCache.shared.removeAllCachedResponses()
    }

    public func invalidate() {
        session.invalidateAndCancel()
    }

    /// Strict offline guard: permits ONLY loopback addresses (`127.0.0.1`, `localhost`, `::1`).
    public static func validateLoopbackURL(_ url: URL) throws {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
            throw LLMClientError.invalidEndpoint(url.absoluteString)
        }
        guard let host = url.host?.lowercased(),
              host == "127.0.0.1" || host == "localhost" || host == "::1" || host == "[::1]" else {
            throw LLMClientError.externalNetworkForbidden(url.host ?? "unknown")
        }
    }

    public func streamChatCompletion(
        baseURL: URL,
        model: String?,
        messages: [ChatMessage],
        maxTokens: Int = 220,
        temperature: Double = 0.2,
        topP: Double = 0.9,
        cachePrompt: Bool = true
    ) -> AsyncThrowingStream<LLMStreamEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    try Self.validateLoopbackURL(baseURL)
                    let endpoint = Self.chatCompletionsURL(from: baseURL)
                    try Self.validateLoopbackURL(endpoint)

                    var request = URLRequest(url: endpoint)
                    request.httpMethod = "POST"
                    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                    request.setValue("text/event-stream", forHTTPHeaderField: "Accept")

                    var payload: [String: Any] = [
                        "messages": messages.map { ["role": $0.role, "content": $0.content] },
                        "max_tokens": maxTokens,
                        "temperature": temperature,
                        "top_p": topP,
                        "frequency_penalty": 0.28,
                        "presence_penalty": 0.15,
                        "stream": true
                    ]
                    if let model, !model.isEmpty {
                        payload["model"] = model
                    }
                    if cachePrompt {
                        payload["cache_prompt"] = true
                        payload["id_slot"] = 0
                    }

                    request.httpBody = try JSONSerialization.data(withJSONObject: payload)

                    let startTime = DispatchTime.now().uptimeNanoseconds
                    var ttftMs: Int?
                    var tokenEvents = 0

                    let (bytes, response) = try await session.bytes(for: request)
                    if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                        var errorBody = ""
                        for try await line in bytes.lines {
                            errorBody.append(line)
                            if errorBody.count > 512 { break }
                        }
                        throw LLMClientError.httpError(http.statusCode, errorBody)
                    }

                    for try await line in bytes.lines {
                        if Task.isCancelled { break }
                        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard trimmed.hasPrefix("data:") else { continue }
                        let dataPayload = String(trimmed.dropFirst(5)).trimmingCharacters(in: .whitespaces)
                        if dataPayload == "[DONE]" {
                            break
                        }
                        guard let jsonData = dataPayload.data(using: .utf8),
                              let delta = Self.extractDeltaContent(from: jsonData),
                              !delta.isEmpty else {
                            continue
                        }

                        if ttftMs == nil {
                            let now = DispatchTime.now().uptimeNanoseconds
                            ttftMs = Int((now - startTime) / 1_000_000)
                        }
                        tokenEvents += 1
                        continuation.yield(.token(text: delta, ttftMs: ttftMs))
                    }

                    let totalMs = Int((DispatchTime.now().uptimeNanoseconds - startTime) / 1_000_000)
                    continuation.yield(.finished(totalTokensApprox: tokenEvents, ttftMs: ttftMs, totalMs: totalMs))
                    continuation.finish()
                } catch is CancellationError {
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }

            continuation.onTermination = { _ in
                task.cancel()
            }
        }
    }

    public static func chatCompletionsURL(from baseURL: URL) -> URL {
        let path = baseURL.path
        if path.hasSuffix("/v1/chat/completions") {
            return baseURL
        }
        return baseURL.appendingPathComponent("v1/chat/completions")
    }

    private static func extractDeltaContent(from data: Data) -> String? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let choices = obj["choices"] as? [[String: Any]],
              let first = choices.first else {
            return nil
        }
        if let delta = first["delta"] as? [String: Any],
           let content = delta["content"] as? String {
            return content
        }
        if let message = first["message"] as? [String: Any],
           let content = message["content"] as? String {
            return content
        }
        return nil
    }
}
