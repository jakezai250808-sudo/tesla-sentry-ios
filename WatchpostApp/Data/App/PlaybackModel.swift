import AVFoundation
import Foundation
import Observation

@MainActor
@Observable
final class PlaybackModel {
    enum Tile: Equatable { case missing, buffering, failed, ready }

    private struct Bookmark: Hashable {
        let source: SourceIdentity
        let event: String
    }

    private static var leftOff: [Bookmark: (camera: Camera, time: TimeInterval, date: Date)] = [:]

    let source: any ClipSource
    private(set) var event: RecordedEvent
    private(set) var timeline: EventTimeline
    private(set) var camera: Camera
    private(set) var quality: Quality
    private(set) var groupIndex = 0
    private(set) var currentTime: TimeInterval = 0
    private(set) var isPlaying = false
    private(set) var ended = false
    private(set) var rate: Float = 1
    private(set) var tiles: [Camera: Tile] = [:]
    private(set) var telemetry = TelemetryState.loading
    private(set) var sample: TelemetrySample?
    private(set) var waitingForQuality: Camera?
    private(set) var unavailableQuality: Camera?
    private(set) var actualQuality: [Camera: Quality] = [:]
    var onQualityChosen: ((Quality) -> Void)?

    private let players: [Camera: AVPlayer]
    @ObservationIgnored private var loadTask: Task<Void, Never>?
    @ObservationIgnored private var telemetryTask: Task<Void, Never>?
    @ObservationIgnored private var upgradeTask: Task<Void, Never>?
    @ObservationIgnored private var clockTask: Task<Void, Never>?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var pendingSeeks: [Camera: UUID] = [:]
    @ObservationIgnored private var loading: Set<Camera> = []
    @ObservationIgnored private var failed: Set<Camera> = []
    @ObservationIgnored private var measured: [Int: TimeInterval] = [:]
    @ObservationIgnored private var leader: Camera?
    @ObservationIgnored private var joined: Set<Camera> = []
    @ObservationIgnored private var lastCorrection: TimeInterval = 0
    @ObservationIgnored private var export: ExportModel?

    init(event: RecordedEvent, source: any ClipSource, preferredQuality: Quality) {
        self.event = event
        self.source = source
        self.quality = preferredQuality
        timeline = EventTimeline(event: event)
        camera = event.trigger.camera
        players = Dictionary(uniqueKeysWithValues: Camera.allCases.map { camera in
            let player = AVPlayer()
            player.actionAtItemEnd = .pause
            player.automaticallyWaitsToMinimizeStalling = false
            return (camera, player)
        })
    }

    isolated deinit {
        clockTask?.cancel()
        loadTask?.cancel()
        telemetryTask?.cancel()
        upgradeTask?.cancel()
    }

    var group: ClipGroup? { event.groups.indices.contains(groupIndex) ? event.groups[groupIndex] : nil }
    var video: ClipVideo? { group?.video(for: camera) }
    var localTime: TimeInterval { max(0, currentTime - (segment?.start ?? 0)) }
    var reason: ReasonLabel { TriggerReasons.label(for: event.meta.reason) }
    var stageCameras: [Camera] { event.isRealSample ? event.cameras : CameraLayout.grid(for: event.cameras).flatMap { $0 } }
    private var segment: EventTimeline.Segment? { timeline.segments.first { $0.index == groupIndex } }

    func player(for camera: Camera) -> AVPlayer? { players[camera] }

    func open() async {
        let revision = generation
        let detailed = (try? await source.detailedEvent(event)) ?? event
        guard !Task.isCancelled, revision == generation else { return }
        event = detailed
        timeline = EventTimeline(event: detailed)
        let key = Bookmark(source: source.identity, event: event.id)
        let stored = Self.leftOff.removeValue(forKey: key)
        let bookmark = stored.flatMap { Date().timeIntervalSince($0.date) < 900 ? $0 : nil }
        let start = bookmark?.time ?? timeline.leadIn ?? 0
        guard let position = timeline.position(at: start) else { return }
        camera = bookmark?.camera ?? timeline.triggerCamera ?? detailed.trigger.camera
        if detailed.groups[position.segment.index].video(for: camera) == nil {
            camera = detailed.groups[position.segment.index].cameras.first ?? camera
        }
        isPlaying = true
        load(position)
        clockTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(125))
                guard !Task.isCancelled, self != nil else { return }
                self?.tick()
            }
        }
    }

    func close() {
        if !ended, currentTime > 1, currentTime < timeline.duration - 1 {
            Self.leftOff[Bookmark(source: source.identity, event: event.id)] = (camera, currentTime, Date())
        }
        generation += 1
        clockTask?.cancel()
        loadTask?.cancel()
        telemetryTask?.cancel()
        upgradeTask?.cancel()
        pause()
        for player in players.values { player.replaceCurrentItem(with: nil) }
    }

    func select(_ camera: Camera) {
        guard camera != self.camera, event.cameras.contains(camera) else { return }
        self.camera = camera
        updateAudio()
        retryTelemetry()
    }

    func select(quality: Quality) {
        guard let position = timeline.position(at: currentTime),
              self.quality != quality || actualQuality[camera] != quality else { return }
        self.quality = quality
        onQualityChosen?(quality)
        load(position)
    }

    func setRate(_ rate: Float) {
        guard [0.5, 1, 2, 4].contains(rate), self.rate != rate else { return }
        freezePlayers()
        self.rate = rate
        tick()
    }

    func seek(to time: TimeInterval, backwards: Bool = false) {
        guard let position = timeline.position(at: time, backwards: backwards) else { return }
        ended = position.time >= timeline.duration
        if ended { pause() }
        if position.segment.index != groupIndex {
            load(position)
        } else {
            freezePlayers()
            currentTime = position.time
            for camera in stageCameras { positionPlayer(camera) }
            refreshSample()
        }
    }

    func skip(_ seconds: TimeInterval) { seek(to: currentTime + seconds, backwards: seconds < 0) }

    func jumpBeforeTrigger() {
        guard let time = timeline.leadIn else { return }
        seek(to: time)
        if let triggered = timeline.triggerCamera, group?.video(for: triggered) != nil { select(triggered) }
    }

    func pause() {
        isPlaying = false
        freezePlayers()
    }

    func resume() {
        guard !ended else { return }
        isPlaying = true
        tick()
    }

    func togglePlay() {
        if isPlaying { pause(); return }
        if ended { seek(to: 0) }
        resume()
    }

    func retry(_ camera: Camera) {
        guard let video = group?.video(for: camera), !loading.contains(camera) else { return }
        loading.insert(camera)
        failed.remove(camera)
        tiles[camera] = .buffering
        let revision = generation
        let source = source
        Task { [weak self] in
            let plan = try? await source.playbackPlan(for: video, quality: .original)
            guard let self, revision == self.generation else { return }
            self.loading.remove(camera)
            if let plan { self.install(plan.initial, for: camera) }
            else { self.failed.insert(camera) }
            self.updateTiles()
        }
    }

    func exportModel() -> ExportModel? {
        guard let video else { return nil }
        if let export, export.video == video, export.quality == quality { return export }
        let export = ExportModel(source: source, event: event, video: video, quality: quality)
        self.export = export
        return export
    }

    func retryTelemetry() {
        telemetryTask?.cancel()
        sample = nil
        guard let video, !event.isRealSample else { telemetry = .none; return }
        telemetry = .loading
        let source = source
        telemetryTask = Task { [weak self] in
            do {
                let result = try await source.telemetry(for: video)
                guard let self, !Task.isCancelled, self.video == video else { return }
                switch result {
                case .none: self.telemetry = .none
                case .track(let track): self.telemetry = .loaded(track)
                }
                self.refreshSample()
            } catch {
                guard let self, !Task.isCancelled, self.video == video else { return }
                self.telemetry = .unavailable
            }
        }
    }

    private func load(_ position: EventTimeline.Position) {
        generation += 1
        let revision = generation
        loadTask?.cancel()
        upgradeTask?.cancel()
        freezePlayers()
        pendingSeeks.removeAll()
        failed.removeAll()
        actualQuality.removeAll()
        waitingForQuality = nil
        unavailableQuality = nil
        for player in players.values { player.replaceCurrentItem(with: nil) }
        groupIndex = position.segment.index
        currentTime = position.time
        let videos = group?.videos ?? []
        loading = Set(videos.map(\.camera))
        retryTelemetry()
        updateAudio()
        updateTiles()

        let source = source
        let selected = camera
        let preferred = quality
        loadTask = Task { [weak self] in
            await withTaskGroup(of: (Camera, PlaybackPlan?).self) { tasks in
                for video in videos {
                    tasks.addTask {
                        let requested: Quality = video.camera == selected ? preferred : .original
                        return (video.camera, try? await source.playbackPlan(for: video, quality: requested))
                    }
                }
                for await (camera, plan) in tasks {
                    guard let self, self.generation == revision, !Task.isCancelled else { continue }
                    self.loading.remove(camera)
                    guard let plan else { self.failed.insert(camera); continue }
                    self.install(plan.initial, for: camera)
                    if plan.initial.quality != plan.requested {
                        self.follow(plan, for: camera, generation: revision)
                    }
                }
            }
        }
    }

    private func follow(_ plan: PlaybackPlan, for camera: Camera, generation: Int) {
        waitingForQuality = camera
        upgradeTask = Task { [weak self] in
            for await upgrade in plan.upgrades {
                guard let self, !Task.isCancelled, self.generation == generation else { return }
                switch upgrade {
                case .preparing: break
                case .ready(let asset):
                    self.waitingForQuality = nil
                    self.install(asset, for: camera)
                case .unavailable:
                    self.waitingForQuality = nil
                    self.unavailableQuality = camera
                }
            }
        }
    }

    private func install(_ asset: PlaybackAsset, for camera: Camera) {
        guard let player = players[camera] else { return }
        if leader == camera { freezePlayers() }
        player.pause()
        joined.remove(camera)
        let assetURL = AVURLAsset(url: asset.url, options: ["AVURLAssetHTTPHeaderFieldsKey": asset.headers])
        player.replaceCurrentItem(with: AVPlayerItem(asset: assetURL))
        actualQuality[camera] = asset.quality
        positionPlayer(camera)
    }

    private func positionPlayer(_ camera: Camera) {
        guard let player = players[camera], let item = player.currentItem else { return }
        let stamp = UUID()
        item.cancelPendingSeeks()
        pendingSeeks[camera] = nil
        let time = min(localTime, length(for: camera).map { max(0, $0 - 0.05) } ?? localTime)
        guard abs(player.currentTime().seconds - time) > 0.01 || time > 0 else { return }
        pendingSeeks[camera] = stamp
        player.seek(to: CMTime(seconds: time, preferredTimescale: 600), toleranceBefore: .zero,
                    toleranceAfter: .zero) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.pendingSeeks[camera] == stamp else { return }
                self.pendingSeeks[camera] = nil
            }
        }
    }

    private func freezePlayers() {
        for player in players.values { player.pause() }
        leader = nil
        joined.removeAll()
    }

    private func updateAudio() {
        for (angle, player) in players { player.isMuted = angle != camera }
    }

    private func length(for camera: Camera) -> TimeInterval? {
        EventTimeline.validLength(players[camera]?.currentItem?.duration.seconds)
            ?? EventTimeline.validLength(group?.video(for: camera)?.duration)
    }

    private func tick() {
        guard segment != nil else { return }
        if measured[groupIndex] == nil, let videos = group?.videos, !videos.isEmpty {
            let actual = videos.compactMap { EventTimeline.validLength(players[$0.camera]?.currentItem?.duration.seconds) }
            if actual.count == videos.count, let longest = actual.max() {
                measured[groupIndex] = longest
                timeline = EventTimeline(event: event, measured: measured)
            }
        }
        guard let segment else { return }
        if isPlaying, let leader, let clock = players[leader], joined.contains(leader),
           clock.currentItem?.status == .readyToPlay {
            let seconds = clock.currentTime().seconds
            if seconds.isFinite {
                currentTime = min(segment.range.upperBound, max(currentTime, segment.start + seconds))
            }
        }
        let ready = stageCameras.filter { angle in
            players[angle]?.currentItem?.status == .readyToPlay && pendingSeeks[angle] == nil
                && (length(for: angle) ?? .infinity) > localTime + 0.025
        }
        if isPlaying, localTime >= segment.duration - 0.025 {
            advance(from: segment.index)
            return
        }
        if isPlaying {
            if leader.map(ready.contains) != true {
                freezePlayers()
                leader = ready.max { (length(for: $0) ?? 0) < (length(for: $1) ?? 0) }
            }
            if let leader, let clock = players[leader] {
                let stalled = joined.contains(leader) && clock.timeControlStatus != .playing
                if stalled {
                    freezePlayers()
                    self.leader = leader
                }
                if clock.currentItem?.isPlaybackBufferEmpty == false {
                    synchronize(ready, leader: leader)
                }
            } else if loading.isEmpty, pendingSeeks.isEmpty, let videos = group?.videos {
                let playable = videos.filter { players[$0.camera]?.currentItem?.status == .readyToPlay }
                let failedCount = videos.count { failed.contains($0.camera) || players[$0.camera]?.currentItem?.status == .failed }
                if !playable.isEmpty, playable.count + failedCount == videos.count,
                   playable.allSatisfy({ (length(for: $0.camera) ?? .infinity) <= localTime + 0.025 }) {
                    advance(from: segment.index)
                    return
                }
                if failedCount == videos.count { pause() }
            }
        }
        updateTiles()
        refreshSample()
    }

    private func synchronize(_ ready: [Camera], leader: Camera) {
        let now = CMClockGetTime(CMClockGetHostTimeClock())
        let hostTime = CMTimeAdd(now, CMTime(seconds: 0.06, preferredTimescale: 600))
        let starting = !joined.contains(leader)
        let target = localTime + (starting ? 0 : 0.06 * Double(rate))
        let correct = now.seconds - lastCorrection > 0.8
        for angle in ready {
            guard let player = players[angle], player.currentItem?.isPlaybackBufferEmpty == false else { continue }
            let outOfSync = correct && angle != leader && abs(player.currentTime().seconds - localTime) > 0.3
            if !joined.contains(angle) || outOfSync || (angle != leader && player.rate == 0) {
                player.setRate(rate, time: CMTime(seconds: target, preferredTimescale: 600), atHostTime: hostTime)
                joined.insert(angle)
            }
        }
        if correct { lastCorrection = now.seconds }
    }

    private func advance(from index: Int) {
        if let next = timeline.segments.first(where: { $0.index > index }) {
            load(.init(segment: next, time: next.start))
        } else {
            currentTime = timeline.duration
            ended = true
            pause()
            refreshSample()
        }
    }

    private func updateTiles() {
        let next = Dictionary(uniqueKeysWithValues: stageCameras.map { angle -> (Camera, Tile) in
            guard group?.video(for: angle) != nil else { return (angle, .missing) }
            let item = players[angle]?.currentItem
            if loading.contains(angle) { return (angle, .buffering) }
            if failed.contains(angle) || item?.status == .failed { return (angle, .failed) }
            if let length = length(for: angle), localTime > length + 0.05 { return (angle, .missing) }
            if item?.status != .readyToPlay || pendingSeeks[angle] != nil || item?.isPlaybackBufferEmpty == true
                || (isPlaying && abs((players[angle]?.currentTime().seconds ?? 0) - localTime) > 0.4) {
                return (angle, .buffering)
            }
            return (angle, .ready)
        })
        if next != tiles { tiles = next }
    }

    private func refreshSample() {
        sample = telemetry.track?.sample(at: localTime)
    }
}
