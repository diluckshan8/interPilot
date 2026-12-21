import Foundation

public struct ConversationTurn: Identifiable, Sendable, Equatable, Codable {
    public let id: UUID
    public let role: SpeakerRole
    public let text: String
    public let timestamp: Date
    public let similarityScore: Float?

    public init(
        id: UUID = UUID(),
        role: SpeakerRole,
        text: String,
        timestamp: Date = Date(),
        similarityScore: Float? = nil
    ) {
        self.id = id
        self.role = role
        self.text = text
        self.timestamp = timestamp
        self.similarityScore = similarityScore
    }

    public var labeledText: String {
        "[\(role.rawValue)] \(text)"
    }
}

public final class RollingConversationMemory: @unchecked Sendable {
    public let maxRecentTurns: Int
    public let maxTotalPromptTokens: Int
    public let maxSummaryTokens: Int
    public let maxTurnAgeSeconds: TimeInterval

    private let lock = NSLock()
    private var turns: [ConversationTurn] = []
    private var summaryEntries: [(bullet: String, timestamp: Date)] = []

    private static let topicStopwords: Set<String> = [
        "the", "and", "for", "that", "this", "with", "from", "have", "has", "was", "were",
        "are", "you", "your", "about", "into", "when", "what", "how", "why", "where",
        "which", "would", "could", "should", "can", "will", "just", "like", "then", "also",
        "more", "some", "very", "well", "really", "actually", "basically", "think", "know",
        "mean", "used", "using", "use", "make", "makes", "does", "done", "been", "being"
    ]

    public init(
        maxRecentTurns: Int = 10,
        maxTotalPromptTokens: Int = 1850,
        maxSummaryTokens: Int = 300,
        maxTurnAgeSeconds: TimeInterval = 20 * 60
    ) {
        self.maxRecentTurns = max(2, maxRecentTurns)
        self.maxTotalPromptTokens = max(500, maxTotalPromptTokens)
        self.maxSummaryTokens = max(80, maxSummaryTokens)
        self.maxTurnAgeSeconds = max(60, maxTurnAgeSeconds)
    }

    public var recentTurns: [ConversationTurn] {
        lock.lock()
        defer { lock.unlock() }
        return turns
    }

    public var earlierTopicsSummary: String {
        lock.lock()
        defer { lock.unlock() }
        return summaryEntries.map(\.bullet).joined(separator: "\n")
    }

    public func append(role: SpeakerRole, text: String, timestamp: Date = Date(), similarityScore: Float? = nil, systemPromptTokens: Int = 260) {
        let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return }

        lock.lock()
        defer { lock.unlock() }

        _ = pruneExpiredLocked(olderThan: maxTurnAgeSeconds, now: timestamp)
        let turn = ConversationTurn(role: role, text: cleaned, timestamp: timestamp, similarityScore: similarityScore)
        turns.append(turn)
        compactLocked(systemPromptTokens: systemPromptTokens)
    }

    @discardableResult
    public func pruneExpired(olderThan maxAgeSeconds: TimeInterval? = nil, now: Date = Date()) -> Int {
        lock.lock()
        defer { lock.unlock() }
        return pruneExpiredLocked(olderThan: maxAgeSeconds ?? maxTurnAgeSeconds, now: now)
    }

    public func latestTurn(for role: SpeakerRole) -> ConversationTurn? {
        lock.lock()
        defer { lock.unlock() }
        return turns.last(where: { $0.role == role })
    }

    public func correctLatestInterviewerTurn(
        with correctedQuestion: String,
        timestamp: Date = Date(),
        systemPromptTokens: Int = 260
    ) {
        let cleaned = correctedQuestion.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return }

        lock.lock()
        defer { lock.unlock() }

        if let idx = turns.lastIndex(where: { $0.role == .interviewer }),
           idx >= turns.count - 2 {
            let existing = turns[idx]
            turns[idx] = ConversationTurn(
                id: existing.id,
                role: .interviewer,
                text: cleaned,
                timestamp: timestamp,
                similarityScore: existing.similarityScore
            )
        } else {
            turns.append(ConversationTurn(role: .interviewer, text: cleaned, timestamp: timestamp))
        }
        compactLocked(systemPromptTokens: systemPromptTokens)
    }

    public func clear() {
        lock.lock()
        defer { lock.unlock() }
        turns.removeAll(keepingCapacity: false)
        summaryEntries.removeAll(keepingCapacity: false)
    }

    public func totalPromptTokens(systemPromptTokens: Int = 260) -> Int {
        lock.lock()
        defer { lock.unlock() }
        return estimatedTokensLocked(systemPromptTokens: systemPromptTokens)
    }

    public func snapshot() -> (turns: [ConversationTurn], summary: String) {
        lock.lock()
        defer { lock.unlock() }
        return (turns, summaryEntries.map(\.bullet).joined(separator: "\n"))
    }

    public static func estimateTokens(_ text: String) -> Int {
        guard !text.isEmpty else { return 0 }
        return Int(ceil(Double(text.utf8.count) / 3.5)) + 6
    }

    private func estimatedTokensLocked(systemPromptTokens: Int) -> Int {
        let summaryText = summaryEntries.map(\.bullet).joined(separator: "\n")
        let summaryTokens = summaryText.isEmpty ? 0 : Self.estimateTokens(summaryText)
        let turnsTokens = turns.reduce(0) { $0 + Self.estimateTokens($1.labeledText) }
        return systemPromptTokens + summaryTokens + turnsTokens
    }

    private func compactLocked(systemPromptTokens: Int) {
        while turns.count > maxRecentTurns {
            let evicted = turns.removeFirst()
            foldIntoSummaryLocked(evicted)
        }

        while turns.count > 1 && estimatedTokensLocked(systemPromptTokens: systemPromptTokens) > maxTotalPromptTokens {
            let evicted = turns.removeFirst()
            foldIntoSummaryLocked(evicted)
        }

        // Guarantee even a single oversized turn stays compact enough alongside system prompt
        if let last = turns.last, estimatedTokensLocked(systemPromptTokens: systemPromptTokens) > maxTotalPromptTokens {
            let allowedChars = max(120, (maxTotalPromptTokens - systemPromptTokens - maxSummaryTokens) * 3)
            if last.text.count > allowedChars {
                let truncated = String(last.text.prefix(allowedChars)) + "…"
                turns[turns.count - 1] = ConversationTurn(
                    id: last.id,
                    role: last.role,
                    text: truncated,
                    timestamp: last.timestamp,
                    similarityScore: last.similarityScore
                )
            }
        }

        trimSummaryLocked()
    }

    private func foldIntoSummaryLocked(_ turn: ConversationTurn) {
        let gist = Self.compactGist(for: turn)
        guard !gist.isEmpty else { return }
        summaryEntries.append((bullet: gist, timestamp: turn.timestamp))
        trimSummaryLocked()
    }

    private func trimSummaryLocked() {
        while !summaryEntries.isEmpty && Self.estimateTokens(summaryEntries.map(\.bullet).joined(separator: "\n")) > maxSummaryTokens {
            summaryEntries.removeFirst()
        }
    }

    private func pruneExpiredLocked(olderThan maxAgeSeconds: TimeInterval, now: Date) -> Int {
        let beforeTurns = turns.count
        let beforeSummary = summaryEntries.count
        turns.removeAll { now.timeIntervalSince($0.timestamp) > maxAgeSeconds }
        summaryEntries.removeAll { now.timeIntervalSince($0.timestamp) > maxAgeSeconds }
        let removed = (beforeTurns - turns.count) + (beforeSummary - summaryEntries.count)
        if removed > 0 {
            turns = turns.isEmpty ? [] : Array(turns)
            summaryEntries = summaryEntries.isEmpty ? [] : Array(summaryEntries)
        }
        return removed
    }

    private static func compactGist(for turn: ConversationTurn) -> String {
        let normalized = QuestionDetector.normalize(turn.text)
        let tokens = normalized.split(separator: " ").map(String.init)
        var seen = Set<String>()
        var keywords: [String] = []
        for token in tokens where token.count >= 3 && !topicStopwords.contains(token) {
            if seen.insert(token).inserted {
                keywords.append(token)
            }
            if keywords.count == 7 { break }
        }
        let tag = turn.role == .interviewer ? "Q" : "C"
        if keywords.isEmpty {
            let short = String(turn.text.prefix(64))
            return "- [\(tag)] \(short)"
        }
        return "- [\(tag)] \(keywords.joined(separator: ", "))"
    }
}
