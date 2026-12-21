import Accelerate
import Foundation

public struct EnrolledVoiceprint: Sendable, Equatable {
    public let version: UInt32
    public let dimension: Int
    public let createdAt: Date
    public let sampleCount: Int
    public let embedding: [Float]

    public init(version: UInt32 = 1, createdAt: Date = Date(), sampleCount: Int, embedding: [Float]) {
        self.version = version
        self.dimension = embedding.count
        self.createdAt = createdAt
        self.sampleCount = sampleCount
        self.embedding = embedding
    }
}

public enum VoiceprintStoreError: Error, LocalizedError {
    case invalidMagic
    case unsupportedVersion(UInt32)
    case corruptedPayload
    case emptyEmbedding

    public var errorDescription: String? {
        switch self {
        case .invalidMagic: return "Voiceprint file header magic does not match VP01."
        case .unsupportedVersion(let v): return "Unsupported voiceprint format version: \(v)."
        case .corruptedPayload: return "Voiceprint binary payload is truncated or corrupted."
        case .emptyEmbedding: return "Cannot save an empty speaker embedding."
        }
    }
}

public final class VoiceprintStore: @unchecked Sendable {
    public static let magic: [UInt8] = Array("VP01".utf8)
    public static let currentVersion: UInt32 = 1
    private static let headerSize = 4 + 4 + 4 + 8 + 4 // magic + version + dim + timestamp + sampleCount = 24 bytes

    public let fileURL: URL

    public init(fileURL: URL = ModelPaths.voiceprintURL()) {
        self.fileURL = fileURL
    }

    public var hasEnrolledVoiceprint: Bool {
        FileManager.default.fileExists(atPath: fileURL.path)
    }

    public func save(embedding: [Float], sampleCount: Int, createdAt: Date = Date()) throws {
        guard !embedding.isEmpty else {
            throw VoiceprintStoreError.emptyEmbedding
        }
        let normalized = Self.l2Normalize(embedding)
        let dir = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        var data = Data(capacity: Self.headerSize + normalized.count * MemoryLayout<Float>.size)
        data.append(contentsOf: Self.magic)

        var versionLE = Self.currentVersion.littleEndian
        withUnsafeBytes(of: &versionLE) { data.append(contentsOf: $0) }

        var dimLE = UInt32(normalized.count).littleEndian
        withUnsafeBytes(of: &dimLE) { data.append(contentsOf: $0) }

        var tsBits = createdAt.timeIntervalSince1970.bitPattern.littleEndian
        withUnsafeBytes(of: &tsBits) { data.append(contentsOf: $0) }

        var sampleCountLE = UInt32(max(0, sampleCount)).littleEndian
        withUnsafeBytes(of: &sampleCountLE) { data.append(contentsOf: $0) }

        for value in normalized {
            var bits = value.bitPattern.littleEndian
            withUnsafeBytes(of: &bits) { data.append(contentsOf: $0) }
        }

        try data.write(to: fileURL, options: [.atomic])
    }

    public func load() throws -> EnrolledVoiceprint? {
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            return nil
        }
        let data = try Data(contentsOf: fileURL)
        guard data.count >= Self.headerSize else {
            throw VoiceprintStoreError.corruptedPayload
        }

        let bytes = [UInt8](data)
        guard Array(bytes[0..<4]) == Self.magic else {
            throw VoiceprintStoreError.invalidMagic
        }

        let version = Self.readUInt32LE(bytes, offset: 4)
        guard version == Self.currentVersion else {
            throw VoiceprintStoreError.unsupportedVersion(version)
        }

        let dim = Int(Self.readUInt32LE(bytes, offset: 8))
        let tsBits = Self.readUInt64LE(bytes, offset: 12)
        let timestamp = Date(timeIntervalSince1970: Double(bitPattern: tsBits))
        let sampleCount = Int(Self.readUInt32LE(bytes, offset: 20))

        guard dim > 0, data.count == Self.headerSize + dim * MemoryLayout<Float>.size else {
            throw VoiceprintStoreError.corruptedPayload
        }

        var embedding = [Float](repeating: 0, count: dim)
        var offset = Self.headerSize
        for i in 0..<dim {
            let bits = Self.readUInt32LE(bytes, offset: offset)
            embedding[i] = Float(bitPattern: bits)
            offset += 4
        }

        return EnrolledVoiceprint(
            version: version,
            createdAt: timestamp,
            sampleCount: sampleCount,
            embedding: Self.l2Normalize(embedding)
        )
    }

    public func delete() throws {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return }
        try FileManager.default.removeItem(at: fileURL)
    }

    public static func l2Normalize(_ vector: [Float]) -> [Float] {
        guard !vector.isEmpty else { return [] }
        var sumSq: Float = 0
        vDSP_svesq(vector, 1, &sumSq, vDSP_Length(vector.count))
        let norm = sqrt(sumSq)
        guard norm > 1e-8 else { return vector }
        var divisor = norm
        var out = [Float](repeating: 0, count: vector.count)
        vDSP_vsdiv(vector, 1, &divisor, &out, 1, vDSP_Length(vector.count))
        return out
    }

    public static func computeCentroid(embeddings: [[Float]]) -> [Float] {
        guard let first = embeddings.first, !first.isEmpty else { return [] }
        let dim = first.count
        var sum = [Float](repeating: 0, count: dim)
        var validCount: Float = 0

        for vec in embeddings where vec.count == dim {
            let norm = l2Normalize(vec)
            vDSP_vadd(sum, 1, norm, 1, &sum, 1, vDSP_Length(dim))
            validCount += 1
        }
        guard validCount > 0 else { return [] }
        var count = validCount
        var avg = [Float](repeating: 0, count: dim)
        vDSP_vsdiv(sum, 1, &count, &avg, 1, vDSP_Length(dim))
        return l2Normalize(avg)
    }

    private static func readUInt32LE(_ bytes: [UInt8], offset: Int) -> UInt32 {
        UInt32(bytes[offset])
            | (UInt32(bytes[offset + 1]) << 8)
            | (UInt32(bytes[offset + 2]) << 16)
            | (UInt32(bytes[offset + 3]) << 24)
    }

    private static func readUInt64LE(_ bytes: [UInt8], offset: Int) -> UInt64 {
        var result: UInt64 = 0
        for i in 0..<8 {
            result |= UInt64(bytes[offset + i]) << (i * 8)
        }
        return result
    }
}
