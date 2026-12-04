import Foundation
@preconcurrency import Photos

/// Inclusive date range at day granularity: from the start of `from`'s day through the end of `to`'s day.
public struct DateRange: Equatable, Sendable {
    public let start: Date
    /// First instant after the range (start of the day after `to`).
    public let endExclusive: Date

    /// Reversed dates are swapped.
    public init(from: Date, to: Date, calendar: Calendar = .current) {
        let first = min(from, to)
        let last = max(from, to)
        self.start = calendar.startOfDay(for: first)
        let lastDayStart = calendar.startOfDay(for: last)
        self.endExclusive = calendar.date(byAdding: .day, value: 1, to: lastDayStart) ?? lastDayStart.addingTimeInterval(86_400)
    }

    public func contains(_ date: Date) -> Bool {
        date >= start && date < endExclusive
    }

    /// Last instant inside the range, for display in date pickers.
    public var inclusiveEnd: Date { endExclusive.addingTimeInterval(-1) }
}

public enum MediaTypeFilter: String, CaseIterable, Sendable {
    case all
    case photos
    case videos

    public var mediaTypes: [PHAssetMediaType] {
        switch self {
        case .all: return [.image, .video]
        case .photos: return [.image]
        case .videos: return [.video]
        }
    }
}

/// What the asset grid shows (and what "Select All" applies to).
public struct SelectionCriteria: Equatable, Sendable {
    public var mediaFilter: MediaTypeFilter
    public var dateRange: DateRange?

    public init(mediaFilter: MediaTypeFilter = .all, dateRange: DateRange? = nil) {
        self.mediaFilter = mediaFilter
        self.dateRange = dateRange
    }

    /// Predicate for `PHFetchOptions.predicate`. Always restricts to photos and videos.
    public func fetchPredicate() -> NSPredicate {
        let types = mediaFilter.mediaTypes.map { NSNumber(value: $0.rawValue) }
        var predicates = [NSPredicate(format: "mediaType IN %@", types)]
        if let dateRange {
            predicates.append(NSPredicate(
                format: "creationDate >= %@ AND creationDate < %@",
                dateRange.start as NSDate,
                dateRange.endExclusive as NSDate
            ))
        }
        return NSCompoundPredicate(andPredicateWithSubpredicates: predicates)
    }
}
