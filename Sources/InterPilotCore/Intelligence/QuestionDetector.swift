import Foundation

public enum QuestionDetectionResult: Sendable, Equatable {
    case trigger(confidence: Double, reason: String)
    case duplicate(similarity: Double)
    case ignore(reason: String)

    public var shouldTrigger: Bool {
        if case .trigger = self { return true }
        return false
    }
}

public final class QuestionDetector: @unchecked Sendable {
    public let dedupWindowSeconds: TimeInterval
    public let similarityThreshold: Double

    private let lock = NSLock()
    private var recentTriggers: [(normalized: String, timestamp: Date)] = []

    private static let interrogativePrefixes: [String] = [
        "what", "what all", "what means", "how", "how exactly", "how it",
        "why", "why we", "when", "where", "which", "who", "kindly",
        "can you", "could you", "would you", "will you",
        "do you", "did you", "have you", "are you",
        "is it", "is there", "are there", "does it", "does the",
        "should we", "should you", "if you"
    ]

    private static let interviewActionCues: [String] = [
        "explain", "describe", "walk me through", "tell me about",
        "design", "architect", "implement", "write", "build",
        "compare", "contrast", "optimize", "optimise", "debug", "refactor",
        "difference between", "trade-off", "tradeoff", "trade off",
        "pros and cons", "suppose", "imagine", "let's say",
        "what happens", "how would you", "how do you", "why would you",
        "give an example", "talk about", "elaborate", "clarify",
        "handle", "scale", "prevent", "avoid", "mitigate",
        // Regional English interview cues (Indian, British, European, American)
        "kindly explain", "kindly brief", "do one thing", "what is your understanding",
        "have a go", "rundown", "your take on", "under the bonnet", "under the hood",
        "double click on", "dive deeper into", "can you specify", "could you specify",
        "gotchas", "footguns", "blast radius", "happy path", "ballpark"
    ]

    private static let technicalKeywords: Set<String> = [
        // Java / JVM
        "java", "jvm", "gc", "garbage", "hashmap", "concurrenthashmap", "thread", "threads",
        "virtual", "executor", "completablefuture", "stream", "streams", "optional",
        "volatile", "synchronized", "lock", "deadlock", "heap", "stack", "classloader", "record", "sealed",
        // Spring Boot
        "spring", "springboot", "bean", "beans", "autowired", "transactional", "transaction",
        "propagation", "isolation", "jpa", "hibernate", "mvc", "webflux", "actuator", "filter", "interceptor", "aop",
        // Microservices / Distributed Systems
        "microservice", "microservices", "distributed", "kafka", "rabbit", "queue", "broker",
        "partition", "rebalance", "rebalancing", "consumer", "producer", "idempotent", "idempotency",
        "saga", "outbox", "cqrs", "eventual", "consistency", "cap", "raft", "consensus",
        "sharding", "shard", "replication", "replica", "cache", "caching", "redis", "memcached",
        "circuit", "breaker", "retry", "backoff", "rate", "limiter", "latency", "throughput",
        "load", "balancer", "grpc", "rest", "api", "gateway", "mesh", "docker", "kubernetes", "k8s",
        // AWS / Cloud
        "aws", "ec2", "ecs", "eks", "lambda", "s3", "rds", "aurora", "dynamodb", "sqs", "sns",
        "cloudfront", "vpc", "iam", "kms", "alb", "nlb", "route53", "cloudwatch", "terraform",
        // SQL / Databases
        "sql", "postgres", "postgresql", "mysql", "index", "indexes", "btree", "join", "joins",
        "acid", "mvcc", "deadlocks", "normalization", "query", "explain", "vacuum", "wal", "cte", "window",
        // Python
        "python", "gil", "asyncio", "async", "await", "decorator", "generator", "comprehension",
        "fastapi", "django", "flask", "pydantic", "pytest", "multiprocessing",
        // React / Frontend
        "react", "reactjs", "hook", "hooks", "useeffect", "usememo", "usecallback", "useref",
        "usestate", "reducer", "context", "redux", "fiber", "reconciliation", "dom", "ssr", "hydration",
        "memo", "memoization", "render", "rerender", "nextjs", "typescript", "closure",
        // UK spellings & scale / resilience vocabulary
        "serialisation", "optimise", "optimisation", "synchronised", "queueing", "marshalling",
        "lakh", "crore", "failover", "quorum", "backpressure"
    ]

    private static let pureBackchannels: Set<String> = [
        "ok", "okay", "got it", "great", "good", "nice", "awesome", "cool", "right",
        "yeah", "yes", "yep", "no", "nope", "sure", "mhmm", "uh huh", "ah", "oh",
        "thanks", "thank you", "sounds good", "makes sense", "all right", "alright",
        "one second", "hold on", "just a moment", "can you hear me", "hello", "hi", "hey",
        "bye", "thank you so much", "perfect", "wonderful", "understood", "fair enough"
    ]

    private static let panelHandoffAndLogisticsCues: [String] = [
        "over to you", "pass it to", "hand it over", "hand over to",
        "do you want to go next", "want to go next", "would you like to go next", "you want to go next",
        "want to take the next", "want to ask the next", "go ahead with your questions", "take it from here",
        "any questions from your side", "anything from your side", "anything else from your side", "questions from your end",
        "good on my end", "good from my side", "done from my side", "all from my side",
        "thats it from my side", "that is it from my side",
        "you are on mute", "youre on mute", "still on mute", "think youre on mute",
        "am i audible", "are we audible", "can you see my screen", "is my screen visible", "able to see my screen"
    ]

    public init(dedupWindowSeconds: TimeInterval = 10.0, similarityThreshold: Double = 0.85) {
        self.dedupWindowSeconds = dedupWindowSeconds
        self.similarityThreshold = similarityThreshold
    }

    public func evaluate(
        text: String,
        now: Date = Date(),
        forceTrigger: Bool = false,
        skipNarrativeCheck: Bool = false
    ) -> QuestionDetectionResult {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return .ignore(reason: "Empty transcript")
        }

        let normalized = Self.normalize(trimmed)
        guard !normalized.isEmpty else {
            return .ignore(reason: "Transcript normalized to empty")
        }

        lock.lock()
        defer { lock.unlock() }

        pruneExpired(now: now)

        if forceTrigger {
            recentTriggers.append((normalized: normalized, timestamp: now))
            return .trigger(confidence: 1.0, reason: "Manual force-trigger")
        }

        // 1. Deduplication guard (> 85% similarity within last 10s)
        var maxSim: Double = 0
        for entry in recentTriggers {
            let sim = Self.normalizedSimilarity(normalized, entry.normalized)
            if sim > maxSim { maxSim = sim }
            if sim > similarityThreshold {
                return .duplicate(similarity: sim)
            }
        }

        // 2. Reject pure conversational backchannels / pleasantries
        if Self.pureBackchannels.contains(normalized) {
            return .ignore(reason: "Backchannel or greeting")
        }

        // 2b. Reject first-person mock-candidate answer monologues so they never trigger answer cards
        if !skipNarrativeCheck,
           case .candidateAnswerNarrative(let reason) = InterviewerRoleVerifier.analyze(trimmed) {
            return .ignore(reason: reason)
        }

        let words = normalized.split(separator: " ").map(String.init)
        let hasQuestionMark = trimmed.contains("?")
        let lowerTrimmed = trimmed.lowercased()

        // 3. Technical keyword density & intent scoring
        let matchedKeywords = words.filter { Self.technicalKeywords.contains($0) }
        if Self.isPanelHandoffOrLogistics(normalized, hasTechnicalKeyword: !matchedKeywords.isEmpty) {
            return .ignore(reason: "Panel handoff or call logistics")
        }
        let startsWithInterrogative = Self.interrogativePrefixes.contains { prefix in
            normalized.hasPrefix(prefix + " ") || normalized == prefix
        }
        let containsActionCue = Self.interviewActionCues.contains { cue in
            normalized.contains(cue) || lowerTrimmed.contains(cue)
        }

        if hasQuestionMark && (words.count >= 2 || !matchedKeywords.isEmpty) {
            recentTriggers.append((normalized: normalized, timestamp: now))
            return .trigger(confidence: matchedKeywords.isEmpty ? 0.78 : 0.96, reason: "Question mark prompt")
        }

        if containsActionCue && words.count >= 3 {
            recentTriggers.append((normalized: normalized, timestamp: now))
            return .trigger(confidence: matchedKeywords.isEmpty ? 0.72 : 0.92, reason: "Interview action cue")
        }

        if startsWithInterrogative && words.count >= 4 {
            recentTriggers.append((normalized: normalized, timestamp: now))
            return .trigger(confidence: matchedKeywords.isEmpty ? 0.70 : 0.90, reason: "Interrogative phrase")
        }

        if matchedKeywords.count >= 2 && words.count >= 4 {
            recentTriggers.append((normalized: normalized, timestamp: now))
            return .trigger(confidence: 0.68, reason: "Dense technical prompt (\(matchedKeywords.count) terms)")
        }

        return .ignore(reason: "Did not match question or technical prompt heuristics")
    }

    public func recordTriggered(text: String, at timestamp: Date = Date()) {
        let normalized = Self.normalize(text)
        guard !normalized.isEmpty else { return }
        lock.lock()
        defer { lock.unlock() }
        pruneExpired(now: timestamp)
        recentTriggers.append((normalized: normalized, timestamp: timestamp))
    }

    public func clear() {
        lock.lock()
        defer { lock.unlock() }
        recentTriggers.removeAll(keepingCapacity: false)
    }

    private func pruneExpired(now: Date) {
        recentTriggers.removeAll { now.timeIntervalSince($0.timestamp) > dedupWindowSeconds }
    }

    public static func isPureBackchannel(_ normalized: String) -> Bool {
        pureBackchannels.contains(normalized)
    }

    public static func isPanelHandoffOrLogistics(_ normalized: String, hasTechnicalKeyword: Bool) -> Bool {
        if hasTechnicalKeyword { return false }
        return panelHandoffAndLogisticsCues.contains { normalized.contains($0) }
    }

    public static func hasTechnicalKeyword(_ normalized: String) -> Bool {
        let words = normalized.split(separator: " ").map(String.init)
        return words.contains { technicalKeywords.contains($0) }
    }

    public static func normalize(_ input: String) -> String {
        let lower = input.lowercased()
        var scalars = String.UnicodeScalarView()
        var previousWasSpace = true
        for scalar in lower.unicodeScalars {
            if CharacterSet.alphanumerics.contains(scalar) {
                scalars.append(scalar)
                previousWasSpace = false
            } else if !previousWasSpace {
                scalars.append(" ")
                previousWasSpace = true
            }
        }
        return String(scalars).trimmingCharacters(in: .whitespaces)
    }

    /// Exact normalized Levenshtein character similarity in [0.0, 1.0].
    public static func normalizedSimilarity(_ lhs: String, _ rhs: String) -> Double {
        let a = Array(lhs)
        let b = Array(rhs)
        if a.isEmpty && b.isEmpty { return 1.0 }
        let maxLen = max(a.count, b.count)
        guard maxLen > 0 else { return 1.0 }
        if lhs == rhs { return 1.0 }

        var prev = Array(0...b.count)
        var curr = [Int](repeating: 0, count: b.count + 1)

        for i in 1...a.count {
            curr[0] = i
            for j in 1...b.count {
                let cost = a[i - 1] == b[j - 1] ? 0 : 1
                curr[j] = min(
                    prev[j] + 1,
                    min(curr[j - 1] + 1, prev[j - 1] + cost)
                )
            }
            swap(&prev, &curr)
        }

        let distance = prev[b.count]
        return max(0.0, 1.0 - (Double(distance) / Double(maxLen)))
    }
}
