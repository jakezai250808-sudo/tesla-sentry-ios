import Foundation

struct EventTimeline: Equatable, Sendable {
    struct Segment: Equatable, Sendable {
        let index: Int
        let range: Range<TimeInterval>

        var start: TimeInterval { range.lowerBound }
        var duration: TimeInterval { range.upperBound - range.lowerBound }
    }

    struct Position: Equatable, Sendable {
        let segment: Segment
        let time: TimeInterval

        var offset: TimeInterval { time - segment.start }
    }

    let segments: [Segment]
    let triggerTime: TimeInterval?
    let triggerCamera: Camera?

    var duration: TimeInterval { segments.last?.range.upperBound ?? 0 }
    var leadIn: TimeInterval? { triggerTime.map { max(0, $0 - 10) } }
    var gaps: [Range<TimeInterval>] {
        zip(segments, segments.dropFirst()).compactMap { previous, next in
            previous.range.upperBound + 0.5 < next.start ? previous.range.upperBound..<next.start : nil
        }
    }

    init(event: RecordedEvent, measured: [Int: TimeInterval] = [:]) {
        let first = event.start
        let groups = event.groups
        let ranges = groups.indices.compactMap { index -> Segment? in
            let group = groups[index]
            let start = group.start.timeIntervalSince(first)
            let lengths = group.videos.map { Self.validLength($0.duration) }
            let length = Self.validLength(measured[index])
                ?? (lengths.contains(nil) ? max(60, lengths.compactMap { $0 }.max() ?? 0) : lengths.compactMap { $0 }.max())
                ?? 60
            let nextStart = groups.indices.contains(index + 1)
                ? groups[index + 1].start.timeIntervalSince(first) : start + length
            let end = min(start + length, nextStart)
            guard end > start else { return nil }
            return Segment(index: index, range: start..<end)
        }
        segments = ranges
        if event.category == .sentry, !event.isRealSample, let stamp = event.meta.timestamp,
           let segment = ranges.first(where: { $0.range.contains(stamp.timeIntervalSince(first)) }) {
            triggerTime = stamp.timeIntervalSince(first)
            if event.meta.reason?.hasPrefix("sentry_") == true,
               let camera = Camera.triggerCamera(event.meta.cameraNumber), groups[segment.index].video(for: camera) != nil {
                triggerCamera = camera
            } else {
                triggerCamera = nil
            }
        } else {
            triggerTime = nil
            triggerCamera = nil
        }
    }

    func position(at time: TimeInterval, backwards: Bool = false) -> Position? {
        guard let last = segments.last, time.isFinite else { return nil }
        let clamped = max(0, min(time, duration))
        if let following = segments.first(where: { clamped < $0.range.upperBound }) {
            if backwards, clamped < following.start,
               let previous = segments.last(where: { $0.range.upperBound <= clamped }) {
                return Position(segment: previous, time: max(previous.start, previous.range.upperBound - 0.1))
            }
            return Position(segment: following, time: max(clamped, following.start))
        }
        return Position(segment: last, time: clamped)
    }

    static func validLength(_ duration: TimeInterval?) -> TimeInterval? {
        guard let duration, duration.isFinite, duration > 0 else { return nil }
        return duration
    }
}
