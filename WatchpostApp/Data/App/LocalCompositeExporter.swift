import AVFoundation
import CoreImage
import CoreText
import Foundation

struct CompositeOptions: Sendable {
    enum Resolution: Hashable, Sendable { case hd1080, hd720, source }

    struct BadgeStyle {
        let fontSize: CGFloat
        let inset: CGFloat

        init(canvasHeight: CGFloat) {
            fontSize = max(18, floor(canvasHeight / 34))
            inset = max(16, floor(canvasHeight / 50))
        }
    }

    let mode: CameraLayout.Mode
    let camera: Camera
    let range: Range<TimeInterval>
    let resolution: Resolution
    let timestamp: Bool
    let labels: Bool
    let telemetry: Bool
    let mirror: Bool

    static func stamp(_ date: Date) -> String {
        date.formatted(Date.ISO8601FormatStyle(dateTimeSeparator: .space, timeZone: .current)
            .year().month().day().time(includingFractionalSeconds: false))
    }

    func canvas(naturalSize: CGSize?) -> CGSize {
        let source = naturalSize ?? CGSize(width: 1920, height: 1080)
        let maximum = switch resolution {
        case .hd1080: CGSize(width: 1920, height: 1080)
        case .hd720: CGSize(width: 1280, height: 720)
        case .source: CGSize(width: 3840, height: 2160)
        }
        let ratio = mode == .single ? source.width / max(1, source.height) : 16.0 / 9.0
        let sourceHeight = source.height * (mode == .single ? 1 : 2)
        let height = min(maximum.height, maximum.width / ratio, resolution == .source ? sourceHeight : .infinity)
        return CGSize(width: max(2, floor(height * ratio / 2) * 2), height: max(2, floor(height / 2) * 2))
    }
}

enum LocalCompositeExporter {
    enum Failure: Error { case noFootage, cannotEncode, cannotRender }
    enum Progress: Equatable { case preparing(Int, Int), encoding(Double) }

    static func render(event: RecordedEvent, timeline: EventTimeline, source: any ClipSource, options: CompositeOptions,
                       into folder: URL, progress: @escaping @Sendable (Progress) -> Void) async throws -> URL {
        let files = FileManager.default
        let inputs = folder.appendingPathComponent("inputs", isDirectory: true)
        try files.createDirectory(at: inputs, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: inputs) }
        let result = folder.appendingPathComponent("Watchpost.mp4")
        var finished = false
        defer { if !finished { try? files.removeItem(at: result) } }

        let cut = options.range.clamped(to: 0..<timeline.duration)
        guard !cut.isEmpty else { throw Failure.noFootage }
        let layout = CameraLayout.frames(mode: options.mode, cameras: event.cameras, selected: options.camera,
                                         size: CGSize(width: 1920, height: 1080), sideBySide: true)
        let cameras = layout.map(\.camera)
        let segments = timeline.segments.filter { $0.range.overlaps(cut) }
        let count = segments.reduce(0) { count, segment in
            count + event.groups[segment.index].videos.count(where: { cameras.contains($0.camera) })
        }
        guard count > 0 else { throw Failure.noFootage }
        progress(.preparing(0, count))

        let composition = AVMutableComposition()
        var tracks: [Camera: AVMutableCompositionTrack] = [:]
        var audio: AVMutableCompositionTrack?
        var spans: [Camera: [CompositeSpan]] = [:]
        var measurements: [Camera: CGSize] = [:]
        var readings: [CompositeReadings] = []
        var prepared = 0
        let soundCamera = cameras.contains(options.camera) ? options.camera : cameras.first
        for segment in segments {
            let intersection = segment.range.clamped(to: cut)
            let group = event.groups[segment.index]
            for video in group.videos where cameras.contains(video.camera) {
                try Task.checkCancellation()
                defer { prepared += 1; progress(.preparing(prepared, count)) }
                let destination = inputs.appendingPathComponent("\(prepared).mp4")
                guard let url = try await source.localOriginal(for: video, to: destination) else { continue }
                let asset = AVURLAsset(url: url)
                guard let track = try await asset.loadTracks(withMediaType: .video).first else { continue }
                let (available, naturalSize, transform) = try await track.load(.timeRange, .naturalSize, .preferredTransform)
                let sourceStart = intersection.lowerBound - segment.start
                let length = min(intersection.upperBound - intersection.lowerBound, available.duration.seconds - sourceStart)
                guard length.isFinite, length > 0 else { continue }
                let insertion = intersection.lowerBound - cut.lowerBound
                let range = CMTimeRange(start: available.start + time(sourceStart), duration: time(length))
                if tracks[video.camera] == nil {
                    tracks[video.camera] = composition.addMutableTrack(withMediaType: .video,
                                                                     preferredTrackID: kCMPersistentTrackID_Invalid)
                }
                guard let destinationTrack = tracks[video.camera] else { throw Failure.cannotEncode }
                try insert(track, range: range, at: time(insertion), into: destinationTrack)
                spans[video.camera, default: []].append(.init(range: insertion..<(insertion + length), transform: transform))
                let rotated = CGRect(origin: .zero, size: naturalSize).applying(transform).size
                if rotated.height > (measurements[video.camera]?.height ?? 0) { measurements[video.camera] = rotated }

                if video.camera == soundCamera {
                    if let originalAudio = try await asset.loadTracks(withMediaType: .audio).first {
                        let overlap = CMTimeRangeGetIntersection(range, otherRange: try await originalAudio.load(.timeRange))
                        if overlap.duration.seconds > 0 {
                            if audio == nil {
                                audio = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
                            }
                            if let audio {
                                try insert(originalAudio, range: overlap, at: time(insertion) + overlap.start - range.start, into: audio)
                            }
                        }
                    }
                    if options.telemetry, case .track(let track) = try? await source.telemetry(for: video) {
                        readings.append(.init(range: insertion..<(insertion + length), sourceStart: sourceStart, track: track))
                    }
                }
            }
        }

        guard !tracks.isEmpty else { throw Failure.noFootage }
        let duration = time(cut.upperBound - cut.lowerBound)
        if composition.duration < duration {
            composition.insertEmptyTimeRange(.init(start: composition.duration, end: duration))
        }
        let largest = measurements.values.max { $0.height < $1.height }
        let size = options.canvas(naturalSize: options.mode == .single ? measurements[options.camera] : largest)
        let frames = CameraLayout.frames(mode: options.mode, cameras: event.cameras, selected: options.camera,
                                         size: size, sideBySide: true)
        let angles = frames.map { frame in
            CompositeAngle(track: tracks[frame.camera]?.trackID, rect: frame.rect, spans: spans[frame.camera] ?? [],
                           caption: options.labels ? frame.camera.title : nil,
                           mirror: options.mirror && CameraLayout.mirrorsByDefault(frame.camera))
        }
        let instruction = CompositeInstruction(duration: duration, angles: angles, readings: readings,
                                               timestamp: options.timestamp ? event.start.addingTimeInterval(cut.lowerBound) : nil)
        let video = AVMutableVideoComposition()
        video.renderSize = size
        video.frameDuration = CMTime(value: 1, timescale: 30)
        video.customVideoCompositorClass = WatchpostCompositor.self
        video.instructions = [instruction]
        guard let session = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetHighestQuality) else {
            throw Failure.cannotEncode
        }
        session.videoComposition = video
        session.shouldOptimizeForNetworkUse = true
        let states = session.states(updateInterval: 0.25)
        let monitor = Task {
            for await state in states {
                if Task.isCancelled { return }
                if case .exporting(let value) = state { progress(.encoding(value.fractionCompleted)) }
            }
        }
        defer { monitor.cancel() }
        progress(.encoding(0))
        try await session.export(to: result, as: .mp4)
        try Task.checkCancellation()
        finished = true
        return result
    }

    private static func insert(_ source: AVAssetTrack, range: CMTimeRange, at position: CMTime,
                               into track: AVMutableCompositionTrack) throws {
        let end = track.timeRange.end
        if position > end { track.insertEmptyTimeRange(.init(start: end, end: position)) }
        try track.insertTimeRange(range, of: source, at: position)
    }

    private static func time(_ seconds: TimeInterval) -> CMTime { CMTime(seconds: seconds, preferredTimescale: 600) }
}

private struct CompositeSpan: Sendable {
    let range: Range<TimeInterval>
    let transform: CGAffineTransform
}

private struct CompositeAngle: Sendable {
    let track: CMPersistentTrackID?
    let rect: CGRect
    let spans: [CompositeSpan]
    let caption: String?
    let mirror: Bool
}

private struct CompositeReadings: Sendable {
    let range: Range<TimeInterval>
    let sourceStart: TimeInterval
    let track: TelemetryTrack
}

private final class CompositeInstruction: NSObject, AVVideoCompositionInstructionProtocol {
    let timeRange: CMTimeRange
    let angles: [CompositeAngle]
    let readings: [CompositeReadings]
    let timestamp: Date?
    let enablePostProcessing = false
    let containsTweening = true
    let passthroughTrackID = kCMPersistentTrackID_Invalid
    var requiredSourceTrackIDs: [NSValue]? { angles.compactMap { $0.track.map { NSNumber(value: $0) } } }

    init(duration: CMTime, angles: [CompositeAngle], readings: [CompositeReadings], timestamp: Date?) {
        timeRange = CMTimeRange(start: .zero, duration: duration)
        self.angles = angles
        self.readings = readings
        self.timestamp = timestamp
    }
}

private final class WatchpostCompositor: NSObject, AVVideoCompositing, @unchecked Sendable {
    private let context = CIContext(options: [.cacheIntermediates: false])
    private let captions = NSCache<NSString, CGImage>()
    private let colorSpace = CGColorSpaceCreateDeviceRGB()

    var sourcePixelBufferAttributes: [String: any Sendable]? { [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA] }
    var requiredPixelBufferAttributesForRenderContext: [String: any Sendable] {
        [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
    }

    override init() {
        super.init()
        captions.countLimit = 96
    }

    func renderContextChanged(_ newRenderContext: AVVideoCompositionRenderContext) {}

    func startRequest(_ request: AVAsynchronousVideoCompositionRequest) {
        guard let instruction = request.videoCompositionInstruction as? CompositeInstruction,
              let output = request.renderContext.newPixelBuffer() else {
            request.finish(with: LocalCompositeExporter.Failure.cannotRender)
            return
        }
        let size = request.renderContext.size
        let canvas = CGRect(origin: .zero, size: size)
        let time = request.compositionTime.seconds
        let badgeStyle = CompositeOptions.BadgeStyle(canvasHeight: size.height)
        let inset = badgeStyle.inset
        var picture = CIImage(color: .black).cropped(to: canvas)
        for angle in instruction.angles {
            let target = CGRect(x: angle.rect.minX, y: size.height - angle.rect.maxY, width: angle.rect.width, height: angle.rect.height)
            if let id = angle.track, let span = angle.spans.first(where: { $0.range.contains(time) }),
               let frame = request.sourceFrame(byTrackID: id) {
                let rotation = span.transform
                var image = CIImage(cvPixelBuffer: frame).transformed(by: .init(a: rotation.a, b: -rotation.b,
                                                                               c: -rotation.c, d: rotation.d, tx: 0, ty: 0))
                let factor = min(target.width / image.extent.width, target.height / image.extent.height)
                image = image.transformed(by: .init(scaleX: angle.mirror ? -factor : factor, y: factor))
                image = image.transformed(by: .init(translationX: target.midX - image.extent.midX,
                                                     y: target.midY - image.extent.midY))
                picture = image.cropped(to: target).composited(over: picture)
            }
            if let title = angle.caption,
               let badge = caption(title, size: badgeStyle.fontSize, widthLimit: target.width - 2 * inset) {
                picture = badge.transformed(by: .init(translationX: target.minX + inset, y: target.maxY - badge.extent.height - inset))
                    .cropped(to: target).composited(over: picture)
            }
        }
        if let date = instruction.timestamp?.addingTimeInterval(time),
           let badge = caption(CompositeOptions.stamp(date), size: badgeStyle.fontSize) {
            picture = badge.transformed(by: .init(translationX: size.width - badge.extent.width - inset, y: inset)).composited(over: picture)
        }
        if let item = instruction.readings.first(where: { $0.range.contains(time) }),
           let sample = item.track.sample(at: item.sourceStart + time - item.range.lowerBound) {
            let parts = [sample.speedKmh.map { String(format: "%.0f km/h", $0) }, sample.gear].compactMap { $0 }
            if !parts.isEmpty, let badge = caption(parts.joined(separator: " · "), size: badgeStyle.fontSize) {
                picture = badge.transformed(by: .init(translationX: inset, y: inset)).composited(over: picture)
            }
        }
        context.render(picture, to: output, bounds: canvas, colorSpace: colorSpace)
        request.finish(withComposedVideoFrame: output)
    }

    private func caption(_ text: String, size: CGFloat, widthLimit: CGFloat = .infinity) -> CIImage? {
        guard widthLimit > 0 else { return nil }
        let key = "\(size):\(widthLimit):\(text)" as NSString
        if let cached = captions.object(forKey: key) { return CIImage(cgImage: cached) }
        func makeLine(size: CGFloat) -> CTLine {
            let font = CTFontCreateUIFontForLanguage(.emphasizedSystem, size, nil)
                ?? CTFontCreateWithName("Helvetica" as CFString, size, nil)
            let attributes: [NSAttributedString.Key: Any] = [
                .init(kCTFontAttributeName as String): font,
                .init(kCTForegroundColorAttributeName as String): CGColor(gray: 1, alpha: 1),
            ]
            return CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attributes))
        }
        let initial = makeLine(size: size)
        let initialWidth = CGFloat(CTLineGetTypographicBounds(initial, nil, nil, nil)) + size * 0.6
        let fitted = size * min(1, widthLimit / initialWidth)
        let line = fitted < size ? makeLine(size: fitted) : initial
        var ascent: CGFloat = 0
        var descent: CGFloat = 0
        let textWidth = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, nil))
        let horizontalPadding = fitted * 0.3
        let verticalPadding = fitted * 0.2
        let radius = fitted * 0.24
        let width = Int(ceil(textWidth + 2 * horizontalPadding))
        let height = Int(ceil(ascent + descent + 2 * verticalPadding))
        guard let drawing = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        drawing.setFillColor(CGColor(gray: 0, alpha: 0.75))
        drawing.addPath(CGPath(roundedRect: CGRect(x: 0, y: 0, width: width, height: height),
                               cornerWidth: radius, cornerHeight: radius, transform: nil))
        drawing.fillPath()
        drawing.textPosition = CGPoint(x: horizontalPadding, y: descent + verticalPadding)
        CTLineDraw(line, drawing)
        guard let image = drawing.makeImage() else { return nil }
        captions.setObject(image, forKey: key)
        return CIImage(cgImage: image)
    }
}
