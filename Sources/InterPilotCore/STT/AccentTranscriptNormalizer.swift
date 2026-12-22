import Foundation

/// Normalizes multi-accent English (Indian, European, British, American) phonetic homophones,
/// regional interview idioms, and numeric scale units without altering normal non-technical speech.
public enum AccentTranscriptNormalizer {
    private static let unconditionalTechRules: [(pattern: String, template: String)] = [
        (#"\b(item|idem|eye\s*dem|adam)\s+potency\b"#, "idempotency"),
        (#"\b(item|idem)\s+potent\b"#, "idempotent"),
        (#"\bspring\s+(boat|board|booth)\b"#, "Spring Boot"),
        (#"\bvirtual\s+(threats|treads)\b"#, "virtual threads"),
        (#"\bcon\s*current\s+hash\s*map\b"#, "ConcurrentHashMap"),
        (#"\bcompletable\s+future\b"#, "CompletableFuture"),
        (#"\b(cuber|coober|kuber)\s*(netties|netes|netis)\b"#, "Kubernetes"),
        (#"\bpost\s*(grace|gress|gray|gres)\b"#, "PostgreSQL"),
        (#"\bpostgres\s+sequel\b"#, "PostgreSQL"),
        (#"\bmy\s+sequel\b"#, "MySQL"),
        (#"\bno\s+sequel\b"#, "NoSQL"),
        (#"\bsequel\s+(query|queries|server|injection|database|table|index|join|joins|script)\b"#, "SQL $1"),
        (#"\b(in|write|using|with)\s+sequel\b"#, "$1 SQL"),
        (#"\bfast\s+a\s*p\s*i\b"#, "FastAPI"),
        (#"\brest\s+a\s*p\s*i\b"#, "REST API"),
        (#"\btransaction(al)?\s+box(\s+pattern)?\b"#, "transactional outbox$2"),
        (#"\bout\s+box\s+pattern\b"#, "outbox pattern"),
        (#"\bc\s+a\s+p\s+theorem\b"#, "CAP theorem"),
        (#"\bj\s+d\s+k\b"#, "JDK"),
        (#"\bj\s+r\s+e\b"#, "JRE"),
        (#"\bj\s+v\s+m\b"#, "JVM"),
        (#"\boops\s+(concept|concepts|pillar|pillars|principle|principles)\b"#, "OOPs $1"),
        (#"\barray\s+list\b"#, "ArrayList"),
        (#"\blinked\s+list\b"#, "LinkedList"),
        (#"\bhash\s+table\b"#, "Hashtable"),
        (#"\bhash\s+set\b"#, "HashSet"),
        (#"\bstring\s+builder\b"#, "StringBuilder"),
        (#"\bstring\s+buffer\b"#, "StringBuffer"),
        (#"\bhikari\s*c\s*p\b"#, "HikariCP"),
        (#"\bshed\s+lock\b"#, "ShedLock")
    ]

    private static let reactContextWords: Set<String> = [
        "react", "reactjs", "hook", "hooks", "component", "render", "rerender", "frontend", "state", "jsx"
    ]

    private static let kafkaContextWords: Set<String> = [
        "partition", "partitions", "consumer", "consumers", "producer", "producers", "topic", "topics",
        "broker", "brokers", "offset", "offsets", "stream", "streams", "queue", "event", "events",
        "outbox", "rebalance", "rebalancing", "lag", "microservice", "microservices", "spring"
    ]

    private static let cacheContextWords: Set<String> = [
        "redis", "reddish", "cache", "cached", "invalidation", "invalidate", "miss", "hit", "ttl", "eviction", "lru",
        "distributed", "memory", "layer", "stampede", "aside", "write-through", "read-through", "memcached", "stale"
    ]

    private static let redisContextWords: Set<String> = [
        "cache", "cash", "lock", "locks", "cluster", "ttl", "sorted", "rate", "limiter",
        "session", "memory", "pub", "sub", "stream", "invalidation", "failover"
    ]

    private static let regionalIdiomRules: [(pattern: String, template: String)] = [
        (#"\bsuppose\s+if\b"#, "suppose"),
        (#"\brevert\s+back\b"#, "reply"),
        (#"\bprepone\b"#, "move earlier"),
        (#"\bunder\s+the\s+bonnet\b"#, "under the hood"),
        (#"\bgive\s+(us|me)\s+a\s+rundown\s+(of|on)\b"#, "explain"),
        (#"\bhave\s+a\s+go\s+at\b"#, "try"),
        (#"\b(can|could)\s+you\s+precise\b"#, "$1 you specify"),
        (#"\bwhat\s+means\s+"#, "what is "),
        (#"\bdouble[- ]click\s+on\b(?!\s+(the\s+)?(button|icon|mouse|row|cell|file)\b)"#, "dive deeper into")
    ]

    public static func normalize(_ raw: String, contextHint: String? = nil) -> String {
        guard !raw.isEmpty else { return raw }
        var text = raw

        let combinedContext = (raw + " " + (contextHint ?? "")).lowercased()
        let contextTokens = Set(
            combinedContext.components(separatedBy: CharacterSet.alphanumerics.inverted)
                .filter { !$0.isEmpty }
        )

        // 1. Unconditional technical phonetic repairs
        for rule in unconditionalTechRules {
            text = replaceRegex(text, pattern: rule.pattern, template: rule.template)
        }

        // 2. Context-gated homophone repairs
        if !contextTokens.isDisjoint(with: reactContextWords) {
            text = replaceReactHooks(text)
        }
        if !contextTokens.isDisjoint(with: kafkaContextWords) {
            text = replaceRegex(text, pattern: #"\b(coffee|cafka|kaf\s+ka)\b"#, template: "Kafka")
        }
        if !contextTokens.isDisjoint(with: cacheContextWords) {
            text = replaceRegex(text, pattern: #"\bcash\b"#, template: "cache")
            text = replaceRegex(text, pattern: #"\bcatching\b"#, template: "caching")
        }
        if !contextTokens.isDisjoint(with: redisContextWords) {
            text = replaceRegex(text, pattern: #"\breddish\b"#, template: "Redis")
        }
        let jvmContextWords: Set<String> = ["jdk", "jvm", "bytecode"]
        if !contextTokens.isDisjoint(with: jvmContextWords) {
            text = replaceRegex(text, pattern: #"\b(gre|jerry|jie)\b"#, template: "JRE")
        }

        // 3. Indian English scale units (lakh / crore) -> inline numeric annotation
        text = annotateIndianScaleUnit(text, pattern: #"\b(\d+(?:\.\d+)?)\s*(lakhs?)\b(?!\s*\()"#, multiplier: 100_000)
        text = annotateIndianScaleUnit(text, pattern: #"\b(\d+(?:\.\d+)?)\s*(crores?)\b(?!\s*\()"#, multiplier: 10_000_000)

        // 4. Regional English interview idioms (Indian / British / European / American)
        for rule in regionalIdiomRules {
            text = replaceRegex(text, pattern: rule.pattern, template: rule.template)
        }

        return text
    }

    private static func replaceRegex(_ input: String, pattern: String, template: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return input
        }
        let range = NSRange(location: 0, length: (input as NSString).length)
        return regex.stringByReplacingMatches(in: input, options: [], range: range, withTemplate: template)
    }

    private static func replaceReactHooks(_ input: String) -> String {
        guard let regex = try? NSRegularExpression(
            pattern: #"\buse\s+(effect|memo|callback|state|ref|context|reducer)\b"#,
            options: [.caseInsensitive]
        ) else {
            return input
        }
        let ns = input as NSString
        let matches = regex.matches(in: input, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return input }

        let mutable = NSMutableString(string: input)
        for match in matches.reversed() {
            let word = mutable.substring(with: match.range(at: 1)).lowercased()
            let hookName = "use" + word.prefix(1).uppercased() + word.dropFirst()
            mutable.replaceCharacters(in: match.range, with: hookName)
        }
        return mutable as String
    }

    private static func annotateIndianScaleUnit(_ input: String, pattern: String, multiplier: Double) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return input
        }
        let ns = input as NSString
        let matches = regex.matches(in: input, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return input }

        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.locale = Locale(identifier: "en_US")
        formatter.maximumFractionDigits = 0

        let mutable = NSMutableString(string: input)
        for match in matches.reversed() {
            let numberStr = mutable.substring(with: match.range(at: 1))
            let unitStr = mutable.substring(with: match.range(at: 2)).lowercased()
            guard let value = Double(numberStr) else { continue }
            let expanded = Int(round(value * multiplier))
            guard let formatted = formatter.string(from: NSNumber(value: expanded)) else { continue }
            let replacement = "\(numberStr) \(unitStr) (\(formatted))"
            mutable.replaceCharacters(in: match.range, with: replacement)
        }
        return mutable as String
    }
}
