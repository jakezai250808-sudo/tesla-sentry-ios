import AVFoundation
import CoreImage
import Testing
@testable import WatchpostApp

@MainActor
struct MultiCameraPlaybackTests {
    @Test func sentryPrerollCrossesTheSegmentBoundaryAndDoesNotInventTriggers() {
        let event = Self.event(secondStart: 12, trigger: 16)
        let timeline = EventTimeline(event: event)
        #expect(timeline.triggerTime == 16)
        #expect(timeline.triggerCamera == .front)
        #expect(timeline.leadIn == 6)
        #expect(timeline.position(at: 6)?.segment.index == 0)
        #expect(timeline.position(at: 16)?.offset == 4)
        #expect(timeline.gaps.isEmpty)

        #expect(EventTimeline(event: Self.event(secondStart: 12, trigger: 16, category: .saved)).triggerTime == nil)
        #expect(EventTimeline(event: Self.event(secondStart: 16, trigger: 14)).triggerTime == nil)
        let absentAngle = EventTimeline(event: Self.event(secondStart: 12, trigger: 16, cameraNumber: 7))
        #expect(absentAngle.triggerTime == 16 && absentAngle.triggerCamera == nil)
        let unknownCause = EventTimeline(event: Self.event(secondStart: 12, trigger: 16, reason: nil))
        #expect(unknownCause.triggerTime == 16 && unknownCause.triggerCamera == nil)
    }

    @Test func gapPositionsSnapToMediaAndFourAndSixCamerasKeepTheirPhysicalPositions() {
        let timeline = EventTimeline(event: Self.event(secondStart: 16, trigger: 18))
        #expect(timeline.gaps == [12..<16])
        #expect(timeline.position(at: 14)?.time == 16)
        #expect(timeline.position(at: 14, backwards: true)?.time == 11.9)
        #expect(CameraLayout.grid(for: [.front, .back]) == [[.front, .back], [.leftRepeater, .rightRepeater]])
        #expect(CameraLayout.grid(for: [.front, .leftPillar]) == [
            [.leftRepeater, .front, .rightRepeater], [.leftPillar, .back, .rightPillar],
        ])
    }

    @Test func focusDoesNotReplacePlayersAndPlaybackContinuesAcrossMissingMedia() async throws {
        let source = try await Source()
        let model = PlaybackModel(event: Self.event(secondStart: 16, trigger: 17), source: source,
                                  preferredQuality: .original)
        await model.open()
        defer { model.close() }
        #expect(await settle(timeout: .seconds(6)) { model.tiles[.front] == .ready && model.tiles[.back] == .ready })
        model.pause()
        let front = try #require(model.player(for: .front)?.currentItem)
        let back = try #require(model.player(for: .back)?.currentItem)
        let pausedAt = model.currentTime
        model.select(.back)
        #expect(model.currentTime == pausedAt)
        #expect(model.player(for: .front)?.currentItem === front)
        #expect(model.player(for: .back)?.currentItem === back)
        #expect(!model.isPlaying)

        model.seek(to: 11.5)
        model.resume()
        #expect(await settle(timeout: .seconds(7)) { model.groupIndex == 1 && model.currentTime > 16.25 })
        #expect(model.tiles[.back] == .missing)
        #expect(model.tiles[.front] == .ready)
    }

    @Test func cancelledSegmentLoadCannotReplaceTheNewAngle() async throws {
        let source = try await Source(slowFirstSegment: true)
        let model = PlaybackModel(event: Self.event(secondStart: 16, trigger: 17), source: source,
                                  preferredQuality: .original)
        await model.open()
        defer { model.close() }
        #expect(await settle { source.delayed.get() > 0 })
        model.pause()
        model.seek(to: 16)
        #expect(await settle(timeout: .seconds(5)) { model.tiles[.front] == .ready && source.completedDelay.get() > 0 })
        let playerURL = (model.player(for: .front)?.currentItem?.asset as? AVURLAsset)?.url
        #expect(playerURL == source.secondURL)
        #expect(model.groupIndex == 1 && model.tiles[.back] == .missing)
    }

    @Test func sourceSizedExportsScaleTwoRowsWithoutEnlargingSingleCamera() {
        func canvas(_ mode: CameraLayout.Mode, _ source: CGSize) -> CGSize {
            CompositeOptions(mode: mode, camera: .front, range: 0..<4, resolution: .source,
                             timestamp: true, labels: true, telemetry: false, mirror: false).canvas(naturalSize: source)
        }
        let cameraSize = CGSize(width: 1280, height: 960)
        #expect(canvas(.grid, cameraSize) == CGSize(width: 3412, height: 1920))
        #expect(canvas(.focus, cameraSize) == canvas(.grid, cameraSize))
        #expect(canvas(.single, cameraSize) == cameraSize)
        #expect(canvas(.selectedFour, CGSize(width: 1920, height: 1200)) == CGSize(width: 3840, height: 2160))
    }

    @Test func localExportPreservesTrimGapAndMissingAngles() async throws {
        let source = try await Source()
        let event = Self.event(secondStart: 14, trigger: 16)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let options = CompositeOptions(mode: .grid, camera: .front, range: 10..<16, resolution: .hd720,
                                       timestamp: false, labels: false, telemetry: false, mirror: false)
        let output = try await LocalCompositeExporter.render(event: event, timeline: EventTimeline(event: event),
                                                             source: source, options: options, into: folder) { _ in }
        let asset = AVURLAsset(url: output)
        #expect(abs(try await asset.load(.duration).seconds - 6) < 0.08)
        let track = try #require(try await asset.loadTracks(withMediaType: .video).first)
        #expect(try await track.load(.naturalSize) == CGSize(width: 1280, height: 720))
        let generator = AVAssetImageGenerator(asset: asset)
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        let first = try await generator.image(at: CMTime(seconds: 1, preferredTimescale: 600)).image
        let gap = try await generator.image(at: CMTime(seconds: 3, preferredTimescale: 600)).image
        let second = try await generator.image(at: CMTime(seconds: 5, preferredTimescale: 600)).image
        let front = CGRect(x: 32, y: 390, width: 576, height: 300)
        let rear = CGRect(x: 672, y: 390, width: 576, height: 300)
        #expect(Self.brightness(first, in: front) > 5)
        #expect(Self.brightness(first, in: rear) > 5)
        #expect(Self.brightness(gap, in: front) < 5)
        #expect(Self.brightness(second, in: front) > 5)
        #expect(Self.brightness(second, in: rear) < 5)
        #expect(!FileManager.default.fileExists(atPath: folder.appendingPathComponent("inputs").path))
    }

    private static func brightness(_ image: CGImage, in rect: CGRect) -> UInt8 {
        let mean = CIImage(cgImage: image).applyingFilter("CIAreaAverage", parameters: [kCIInputExtentKey: CIVector(cgRect: rect)])
        var pixel = [UInt8](repeating: 0, count: 4)
        CIContext().render(mean, toBitmap: &pixel, rowBytes: 4, bounds: CGRect(x: 0, y: 0, width: 1, height: 1),
                           format: .RGBA8, colorSpace: CGColorSpaceCreateDeviceRGB())
        return pixel.prefix(3).max() ?? 0
    }

    private static func event(secondStart: TimeInterval, trigger: TimeInterval, category: ClipCategory = .sentry,
                              cameraNumber: Int = 0, reason: String? = "sentry_aware_object_detection") -> RecordedEvent {
        let start = Date(timeIntervalSince1970: 0)
        let first = ClipGroup(start: start, videos: [video(.front, second: false), video(.back, second: false)])
        let second = ClipGroup(start: start.addingTimeInterval(secondStart), videos: [video(.front, second: true)])
        let meta = EventMeta(reason: reason, cameraNumber: cameraNumber, timestamp: start.addingTimeInterval(trigger))
        return RecordedEvent(category: category, name: "fixture-\(UUID().uuidString)", meta: meta,
                             groups: [first, second], sizeBytes: 0, isLocked: nil)
    }

    private static func video(_ camera: Camera, second: Bool) -> ClipVideo {
        let name = "\(second ? "second" : "first")-\(camera.rawValue).mp4"
        return ClipVideo(file: name, camera: camera, path: name, duration: 12)
    }

    private struct Source: ClipSource {
        let identity = SourceIdentity.demo
        let firstURLs: [Camera: URL]
        let secondURL: URL
        let slowFirstSegment: Bool
        let delayed = Box(0)
        let completedDelay = Box(0)

        init(slowFirstSegment: Bool = false) async throws {
            self.slowFirstSegment = slowFirstSegment
            let demo = DemoClipSource()
            let events = try await demo.events()
            let parked = try #require(events.first { !$0.isRealSample && $0.category == .sentry && $0.cameras.count == 6 })
            let moving = try #require(events.first { !$0.isRealSample && $0.category == .recent })
            let front = try #require(parked.groups.first?.video(for: .front))
            let rear = try #require(parked.groups.first?.video(for: .back))
            let movingFront = try #require(moving.groups.first?.video(for: .front))
            firstURLs = [
                .front: try await demo.playbackPlan(for: front, quality: .original).initial.url,
                .back: try await demo.playbackPlan(for: rear, quality: .original).initial.url,
            ]
            secondURL = try await demo.playbackPlan(for: movingFront, quality: .original).initial.url
        }

        func events() async throws -> [RecordedEvent] { [] }
        func syncStatus() async throws -> SyncStatus { .unknown }
        func thumbnail(for video: ClipVideo, at time: TimeInterval) -> MediaRequest { MediaRequest(url: secondURL) }
        func imageData(for request: MediaRequest) async throws -> Data { Data() }

        func playbackPlan(for video: ClipVideo, quality: Quality) async throws -> PlaybackPlan {
            let second = video.file.hasPrefix("second-")
            if slowFirstSegment && !second {
                delayed.update { $0 += 1 }
                await Task.detached { try? await Task.sleep(for: .milliseconds(450)) }.value
                completedDelay.update { $0 += 1 }
            }
            guard let url = second ? secondURL : firstURLs[video.camera] else { throw ExportFailure.expired }
            return .exact(.init(url: url, quality: quality), requested: quality)
        }

        func telemetry(for video: ClipVideo) async throws -> TelemetryOutcome { .none }
        func watermarkAvailability() async throws -> WatermarkAvailability { .unavailable }
        func startExport(event: RecordedEvent, video: ClipVideo, quality: Quality) async throws -> ExportHandle {
            throw ExportFailure.watermarkUnavailable
        }
        func exportJob(_ handle: ExportHandle) async throws -> ExportJobStatus { throw ExportFailure.expired }
        func downloadExport(_ handle: ExportHandle, progress: @escaping @Sendable (ExportProgress) -> Void) async throws -> URL {
            throw ExportFailure.expired
        }
    }
}
