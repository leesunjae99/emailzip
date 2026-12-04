import Foundation

/// Outcome of evaluating a `Range` request header against a file size (RFC 7233, single range only).
public enum ByteRangeResult: Equatable, Sendable {
    /// No usable range: serve the whole file with 200.
    case full
    /// Serve these bytes with 206.
    case partial(ClosedRange<Int64>)
    /// Serve 416.
    case unsatisfiable
}

public enum HTTPByteRange {
    /// Missing, malformed and multi-range headers are ignored (`.full`), which RFC 7233 allows.
    public static func resolve(header: String?, size: Int64) -> ByteRangeResult {
        guard let header, header.lowercased().hasPrefix("bytes=") else { return .full }
        let spec = header.dropFirst(6).trimmingCharacters(in: .whitespaces)
        guard !spec.contains(",") else { return .full }
        let bounds = spec.split(separator: "-", omittingEmptySubsequences: false).map(String.init)
        guard bounds.count == 2 else { return .full }

        if bounds[0].isEmpty {
            // Suffix range "-N": the last N bytes.
            guard let suffix = Int64(bounds[1]), suffix >= 0 else { return .full }
            guard suffix > 0, size > 0 else { return .unsatisfiable }
            return .partial(max(0, size - suffix)...(size - 1))
        }

        guard let start = Int64(bounds[0]), start >= 0 else { return .full }
        var end = size - 1
        if !bounds[1].isEmpty {
            guard let requestedEnd = Int64(bounds[1]), requestedEnd >= start else { return .full }
            end = min(requestedEnd, size - 1)
        }
        guard start < size else { return .unsatisfiable }
        return .partial(start...end)
    }
}
