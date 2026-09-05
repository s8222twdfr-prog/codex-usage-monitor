import Foundation

public enum JSONLStreamReader {
    public struct Result: Sendable { public let completeOffset: Int64 }

    public static func read(file: URL, from offset: Int64, maxLineBytes: Int = 1_048_576,
                            through end: Int64? = nil, byteLimit: Int64? = nil,
                            onLine: (Data) -> Void) throws -> Result {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        try handle.seek(toOffset: UInt64(offset))
        var cursor = offset
        var complete = offset
        var carry = Data()
        var discarding = false
        while end == nil || cursor < end! {
            try Task.checkCancellation()
            let count = Int(min(1_048_576, end.map { $0 - cursor } ?? 1_048_576))
            guard count > 0, let chunk = try handle.read(upToCount: count), !chunk.isEmpty else { break }
            var start = chunk.startIndex
            while start < chunk.endIndex {
                let newline = chunk[start...].firstIndex(of: 10)
                let stop = newline ?? chunk.endIndex
                if !discarding {
                    if carry.count + stop - start <= maxLineBytes { carry.append(chunk[start..<stop]) }
                    else { carry.removeAll(keepingCapacity: true); discarding = true }
                }
                guard let newline else { break }
                if !discarding && !carry.isEmpty { onLine(carry) }
                carry.removeAll(keepingCapacity: true)
                discarding = false
                complete = cursor + Int64(newline - chunk.startIndex) + 1
                start = newline + 1
            }
            cursor += Int64(chunk.count)
            if let byteLimit, cursor - offset >= byteLimit, complete > offset { break }
        }
        return Result(completeOffset: complete)
    }
}
