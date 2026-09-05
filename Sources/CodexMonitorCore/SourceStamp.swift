import Foundation
import CryptoKit

public struct SourceStamp: Codable, Equatable, Sendable {
    public var size: Int64
    public var modifiedAt: Date
    public var fileNumber: UInt64
    public var prefixDigest: String?
    public var verifiedBytes: Int64?
    public var blockDigests: [String]?
    public init(url: URL) throws {
        let a = try FileManager.default.attributesOfItem(atPath: url.path)
        size = (a[.size] as? NSNumber)?.int64Value ?? 0
        modifiedAt = a[.modificationDate] as? Date ?? .distantPast
        fileNumber = (a[.systemFileNumber] as? NSNumber)?.uint64Value ?? 0
    }
    public func sameFile(as other: SourceStamp) -> Bool { fileNumber != 0 && fileNumber == other.fileNumber }
    public func unchanged(from other: SourceStamp) -> Bool { size == other.size && modifiedAt == other.modifiedAt && fileNumber == other.fileNumber }
}

public enum SourceVerification {
    public static func digest(_ url: URL, through limit: Int64) throws -> String {
        let h = try FileHandle(forReadingFrom: url)
        defer { try? h.close() }
        var hash = SHA256(), remaining = limit
        while remaining > 0 {
            try Task.checkCancellation()
            let data = try h.read(upToCount: Int(min(remaining, 1_048_576))) ?? Data()
            guard !data.isEmpty else { throw CocoaError(.fileReadCorruptFile) }
            hash.update(data: data); remaining -= Int64(data.count)
        }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }
    public static func isPrefix(_ shorter: URL, of longer: URL, length: Int64) throws -> Bool {
        try digest(shorter, through: length) == digest(longer, through: length)
    }
}

extension SourceVerification {
    private static let blockSize: Int64 = 1_048_576
    static func seal(_ file: URL, stamp: SourceStamp, through offset: Int64, previous: SourceStamp? = nil) throws -> SourceStamp {
        var result = stamp
        let reuse = previous.map { min(($0.verifiedBytes ?? 0) / blockSize, offset / blockSize) } ?? 0
        var hashes = Array((previous?.blockDigests ?? []).prefix(Int(reuse)))
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var cursor = Int64(hashes.count) * blockSize
        try handle.seek(toOffset: UInt64(cursor))
        while cursor < offset {
            try Task.checkCancellation()
            let size = Int(min(blockSize, offset - cursor))
            let data = try handle.read(upToCount: size) ?? Data()
            guard data.count == size else { throw CocoaError(.fileReadCorruptFile) }
            hashes.append(SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined())
            cursor += Int64(size)
        }
        result.blockDigests = hashes; result.verifiedBytes = offset
        return result
    }

    static func matches(_ file: URL, seal: SourceStamp, allBlocks: Bool) throws -> Bool {
        guard let hashes = seal.blockDigests, let bytes = seal.verifiedBytes, !hashes.isEmpty else { return true }
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        let indices = allBlocks ? Array(hashes.indices) : Array(Set([0, hashes.count - 1])).sorted()
        for index in indices {
            try Task.checkCancellation()
            let offset = Int64(index) * blockSize
            try handle.seek(toOffset: UInt64(offset))
            let data = try handle.read(upToCount: Int(min(blockSize, bytes - offset))) ?? Data()
            if SHA256.hash(data: data).map({ String(format: "%02x", $0) }).joined() != hashes[index] { return false }
        }
        return true
    }
}
