import Foundation

public struct InterviewerIdentity: Sendable, Equatable, Codable {
    public let index: Int
    public let similarityToCluster: Float
    public let totalPanelists: Int

    public var displayLabel: String { "Interviewer \(index)" }
    public var shortTag: String { "INT \(index)" }

    public init(index: Int, similarityToCluster: Float, totalPanelists: Int) {
        self.index = index
        self.similarityToCluster = similarityToCluster
        self.totalPanelists = totalPanelists
    }
}

/// Online voice clusterer for remote interviewer audio (`WeSpeaker CAM++` L2-normalized embeddings).
/// Requires zero pre-enrollment and maintains consistent panelist labels (`Interviewer 1`, `Interviewer 2`, ...)
/// across the session while guarding against short-clip phantom clusters.
public final class InterviewerPanelTracker: @unchecked Sendable {
    public let clusterMatchThreshold: Float
    public let minSamplesForNewCluster: Int
    public let maxPanelists: Int
    public let maxIdleSeconds: TimeInterval

    private struct Cluster {
        let index: Int
        var centroid: [Float]
        var sampleCount: Int
        var lastSeenAt: Date
    }

    private let lock = NSLock()
    private var clusters: [Cluster] = []
    private var nextClusterIndex: Int = 1
    private var lastActiveIndex: Int?

    public init(
        clusterMatchThreshold: Float = 0.56,
        minSamplesForNewCluster: Int = 14_400, // 0.90s at 16 kHz
        maxPanelists: Int = 8,
        maxIdleSeconds: TimeInterval = 20 * 60
    ) {
        self.clusterMatchThreshold = clusterMatchThreshold
        self.minSamplesForNewCluster = minSamplesForNewCluster
        self.maxPanelists = max(1, maxPanelists)
        self.maxIdleSeconds = max(60, maxIdleSeconds)
    }

    public var detectedInterviewerCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return clusters.count
    }

    public var latestActiveIndex: Int? {
        lock.lock()
        defer { lock.unlock() }
        return lastActiveIndex
    }

    public func identifyOrRegister(
        embedding: [Float]?,
        segmentSampleCount: Int,
        now: Date = Date()
    ) -> InterviewerIdentity {
        lock.lock()
        defer { lock.unlock() }

        _ = pruneExpiredLocked(olderThan: maxIdleSeconds, now: now)

        guard let embedding, !embedding.isEmpty else {
            if let mostRecentPos = clusters.indices.max(by: { clusters[$0].lastSeenAt < clusters[$1].lastSeenAt }) {
                clusters[mostRecentPos].lastSeenAt = now
                let idx = clusters[mostRecentPos].index
                lastActiveIndex = idx
                return InterviewerIdentity(index: idx, similarityToCluster: 1.0, totalPanelists: clusters.count)
            }
            return InterviewerIdentity(
                index: lastActiveIndex ?? 1,
                similarityToCluster: 1.0,
                totalPanelists: max(1, clusters.count)
            )
        }

        let normEmb = VoiceprintStore.l2Normalize(embedding)

        if clusters.isEmpty {
            let idx = nextClusterIndex
            nextClusterIndex += 1
            clusters.append(Cluster(index: idx, centroid: normEmb, sampleCount: 1, lastSeenAt: now))
            lastActiveIndex = idx
            return InterviewerIdentity(index: idx, similarityToCluster: 1.0, totalPanelists: 1)
        }

        var bestPos: Int?
        var bestSim: Float = -1.0
        for i in clusters.indices where clusters[i].centroid.count == normEmb.count {
            let sim = SpeakerVerifier.cosineSimilarity(normEmb, clusters[i].centroid)
            if sim > bestSim {
                bestSim = sim
                bestPos = i
            }
        }

        // Case A: matches an existing panelist cluster
        if let pos = bestPos, bestSim >= clusterMatchThreshold {
            let w = Float(min(clusters[pos].sampleCount, 6))
            var updated = [Float](repeating: 0, count: normEmb.count)
            for i in 0..<normEmb.count {
                updated[i] = (clusters[pos].centroid[i] * w + normEmb[i]) / (w + 1.0)
            }
            clusters[pos].centroid = VoiceprintStore.l2Normalize(updated)
            clusters[pos].sampleCount += 1
            clusters[pos].lastSeenAt = now
            let idx = clusters[pos].index
            lastActiveIndex = idx
            return InterviewerIdentity(index: idx, similarityToCluster: bestSim, totalPanelists: clusters.count)
        }

        // Case B: too short to reliably mint a new panelist cluster
        if segmentSampleCount < minSamplesForNewCluster {
            let targetPos: Int
            if let pos = bestPos, bestSim >= 0.40 {
                targetPos = pos
            } else if let mostRecentPos = clusters.indices.max(by: { clusters[$0].lastSeenAt < clusters[$1].lastSeenAt }) {
                targetPos = mostRecentPos
            } else {
                targetPos = 0
            }
            clusters[targetPos].lastSeenAt = now
            let idx = clusters[targetPos].index
            lastActiveIndex = idx
            return InterviewerIdentity(index: idx, similarityToCluster: max(0, bestSim), totalPanelists: clusters.count)
        }

        // Case C: new distinct panelist on a sufficiently long segment
        if clusters.count >= maxPanelists {
            if let oldestPos = clusters.indices.min(by: { clusters[$0].lastSeenAt < clusters[$1].lastSeenAt }),
               now.timeIntervalSince(clusters[oldestPos].lastSeenAt) > 120 {
                clusters.remove(at: oldestPos)
            } else if let pos = bestPos {
                clusters[pos].lastSeenAt = now
                let idx = clusters[pos].index
                lastActiveIndex = idx
                return InterviewerIdentity(index: idx, similarityToCluster: max(0, bestSim), totalPanelists: clusters.count)
            }
        }

        let idx = nextClusterIndex
        nextClusterIndex += 1
        clusters.append(Cluster(index: idx, centroid: normEmb, sampleCount: 1, lastSeenAt: now))
        lastActiveIndex = idx
        return InterviewerIdentity(index: idx, similarityToCluster: 1.0, totalPanelists: clusters.count)
    }

    @discardableResult
    public func pruneExpired(olderThan maxAgeSeconds: TimeInterval? = nil, now: Date = Date()) -> Int {
        lock.lock()
        defer { lock.unlock() }
        return pruneExpiredLocked(olderThan: maxAgeSeconds ?? maxIdleSeconds, now: now)
    }

    public func reset() {
        lock.lock()
        defer { lock.unlock() }
        clusters.removeAll(keepingCapacity: false)
        nextClusterIndex = 1
        lastActiveIndex = nil
    }

    private func pruneExpiredLocked(olderThan maxAgeSeconds: TimeInterval, now: Date) -> Int {
        let before = clusters.count
        clusters.removeAll { now.timeIntervalSince($0.lastSeenAt) > maxAgeSeconds }
        let removed = before - clusters.count
        if clusters.isEmpty {
            nextClusterIndex = 1
            lastActiveIndex = nil
        } else if let active = lastActiveIndex, !clusters.contains(where: { $0.index == active }) {
            lastActiveIndex = clusters.max(by: { $0.lastSeenAt < $1.lastSeenAt })?.index
        }
        return removed
    }
}
