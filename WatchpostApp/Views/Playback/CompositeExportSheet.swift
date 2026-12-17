import AVKit
import Photos
import SwiftUI
import UIKit

struct CompositeExportSheet: View {
    let playback: PlaybackModel
    let mirrors: Bool
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var singleCamera: Bool
    @State private var multiLayout: CameraLayout.Mode
    @State private var camera: Camera
    @State private var range: Range<TimeInterval>
    @State private var resolution: CompositeOptions.Resolution = .hd1080
    @State private var wantsTimestamp = true
    @State private var wantsLabels = true
    @State private var wantsTelemetry = true
    @State private var phase = Phase.idle
    @State private var job: Task<Void, Never>?
    @State private var compatibility: ExportModel?
    @State private var saving = false
    @State private var folder: URL?

    private enum Phase: Equatable {
        case idle, processing(LocalCompositeExporter.Progress), cancelling, ready(URL), failed
    }

    init(playback: PlaybackModel, mode: CameraLayout.Mode, mirrors: Bool) {
        self.playback = playback
        self.mirrors = mirrors
        _singleCamera = State(initialValue: mode == .single)
        _multiLayout = State(initialValue: mode == .single ? .grid : mode)
        _camera = State(initialValue: playback.camera)
        _range = State(initialValue: Self.preset(timeline: playback.timeline, before: 15, after: 45))
    }

    private var running: Bool { job != nil }
    private var mode: CameraLayout.Mode { singleCamera ? .single : multiLayout }
    private var hasTelemetry: Bool { playback.telemetry.track?.samples.isEmpty == false }
    private var selection: CompositeOptions {
        CompositeOptions(mode: mode, camera: camera, range: range, resolution: resolution, timestamp: wantsTimestamp,
                         labels: wantsLabels, telemetry: wantsTelemetry && hasTelemetry, mirror: mirrors)
    }
    private var size: CGSize {
        let native = playback.player(for: camera)?.currentItem?.presentationSize
        return selection.canvas(naturalSize: native.flatMap { $0.width > 0 && $0.height > 0 ? $0 : nil })
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if app.isDemo { DemoBadge(kind: .data).accessibilityIdentifier("export.demo-badge") }
                    switch phase {
                    case .ready(let url): ready(url)
                    default:
                        preview
                        if !running { settings }
                        progress
                        if !running { beginRow }
                    }
                }
                .padding(Metrics.side).frame(maxWidth: 640).frame(maxWidth: .infinity)
            }
            .background(Color.canvas)
            .navigationTitle("Export and share")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() }.disabled(running || saving) } }
        }
        .presentationDetents([.large])
        .interactiveDismissDisabled(running || saving)
        .sheet(isPresented: Binding(get: { compatibility != nil }, set: { if !$0 { compatibility = nil } })) {
            if let compatibility, let group = playback.group {
                ExportSheet(export: compatibility, clip: Display.minutes(group.start))
            }
        }
        .onDisappear {
            job?.cancel()
            if !running { removeOutput() }
        }
    }

    private var preview: some View {
        VStack(spacing: 0) {
            GeometryReader { geometry in
                let badgeStyle = CompositeOptions.BadgeStyle(canvasHeight: size.height)
                let scale = geometry.size.height / size.height
                let frames = CameraLayout.frames(mode: mode, cameras: playback.event.cameras, selected: camera,
                                                 size: geometry.size, sideBySide: true)
                let position = playback.timeline.position(at: range.lowerBound)
                let group = position.flatMap { playback.event.groups[$0.segment.index] }
                ZStack(alignment: .topLeading) {
                    Color.videoCanvas
                    ForEach(frames) { frame in
                        let video = group?.video(for: frame.camera)
                        let request = video.map { playback.source.thumbnail(for: $0, at: position?.offset ?? 0) }
                        ExportStill(request: request, mirrored: mirrors && CameraLayout.mirrorsByDefault(frame.camera))
                            .overlay(alignment: .topLeading) {
                                if wantsLabels { ExportBadge(frame.camera.title, style: badgeStyle, scale: scale) }
                            }
                            .frame(width: frame.rect.width, height: frame.rect.height).clipped()
                            .position(x: frame.rect.midX, y: frame.rect.midY)
                    }
                }
                .overlay(alignment: .bottomTrailing) {
                    if wantsTimestamp {
                        ExportBadge(CompositeOptions.stamp(playback.event.start.addingTimeInterval(range.lowerBound)),
                                    style: badgeStyle, scale: scale)
                    }
                }
                .overlay(alignment: .bottomLeading) {
                    if wantsTelemetry, let position, position.segment.index == playback.groupIndex, camera == playback.camera,
                       let speed = playback.telemetry.track?.sample(at: position.offset)?.speedKmh {
                        ExportBadge(String(format: "%.0f km/h", speed), style: badgeStyle, scale: scale)
                    }
                }
                .accessibilityHidden(true)
            }
            .aspectRatio(size.width / size.height, contentMode: .fit)
            .clipShape(.rect(cornerRadius: 4))
            VStack(alignment: .trailing, spacing: 2) {
                if resolution == .source { Text("Estimated output size") }
                Text(verbatim: "\(Int(size.width))×\(Int(size.height)) · \(Display.playback(range.upperBound - range.lowerBound))")
            }
            .font(.caption).monospacedDigit().foregroundStyle(Color.labelSecondary)
            .frame(maxWidth: .infinity, alignment: .trailing).padding(.top, 5)
        }
    }

    private var settings: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Layout").font(.headline)
            if typeSize.isAccessibilitySize {
                cameraCountPicker.pickerStyle(.menu)
            } else {
                cameraCountPicker.pickerStyle(.segmented)
            }
            if !singleCamera {
                LabeledContent("Multi-camera layout") {
                    Picker("Multi-camera layout", selection: $multiLayout) {
                        Text("Grid").tag(CameraLayout.Mode.grid)
                        Text("Focus").tag(CameraLayout.Mode.focus)
                        if playback.stageCameras.count > 4 { Text("Selected four").tag(CameraLayout.Mode.selectedFour) }
                    }
                    .labelsHidden().pickerStyle(.menu)
                }
            }
            if mode != .grid && mode != .selectedFour {
                LabeledContent("Camera") {
                    Picker("Camera", selection: $camera) {
                        ForEach(playback.event.cameras, id: \.self) { angle in Text(verbatim: angle.title).tag(angle) }
                    }
                    .labelsHidden().pickerStyle(.menu)
                }
            }
            Divider()
            Text("Trim range").font(.headline)
            TrimRangeBar(timeline: playback.timeline, range: $range)
            ViewThatFits(in: .horizontal) {
                HStack {
                    trimDate(range.lowerBound)
                    Spacer(minLength: 4)
                    Image(systemName: "arrow.right").accessibilityHidden(true)
                    Spacer(minLength: 4)
                    trimDate(range.upperBound)
                }
                VStack(alignment: .leading) {
                    trimDate(range.lowerBound)
                    trimDate(range.upperBound)
                }
            }
            .font(.caption).monospacedDigit().foregroundStyle(Color.labelSecondary)
            ViewThatFits(in: .horizontal) {
                HStack { presets }
                VStack(alignment: .leading) { presets }
            }
            .buttonStyle(.bordered)
            if missingFootage {
                Label("Missing footage stays black in the export.", systemImage: "exclamationmark.triangle")
                    .font(.footnote).foregroundStyle(Color.warning)
            }
            Divider()
            Toggle("Timestamp", isOn: $wantsTimestamp)
            Toggle("Camera labels", isOn: $wantsLabels)
            Toggle("Telemetry", isOn: $wantsTelemetry).disabled(!hasTelemetry)
            if !hasTelemetry {
                Text("No telemetry for this clip").font(.footnote).foregroundStyle(Color.labelSecondary)
            }
            LabeledContent("Output resolution") {
                Picker("Output resolution", selection: $resolution) {
                    Text(verbatim: "1080p").tag(CompositeOptions.Resolution.hd1080)
                    Text(verbatim: "720p").tag(CompositeOptions.Resolution.hd720)
                    Text("Source-sized").tag(CompositeOptions.Resolution.source)
                }
                .labelsHidden().pickerStyle(.menu)
            }
        }
        .padding(14).card()
        .accessibilityIdentifier("export.options")
    }

    private var cameraCountPicker: some View {
        Picker("Camera count", selection: $singleCamera) {
            Text("Multi-camera").tag(false)
            Text("Single camera").tag(true)
        }
    }

    private func trimDate(_ time: TimeInterval) -> some View {
        Text(verbatim: CompositeOptions.stamp(playback.event.start.addingTimeInterval(time))).lineLimit(1)
    }

    @ViewBuilder private var presets: some View {
        if playback.timeline.triggerTime != nil {
            Button("Around trigger: 30s") { range = Self.preset(timeline: playback.timeline, before: 10, after: 20) }
            Button("Around trigger: 60s") { range = Self.preset(timeline: playback.timeline, before: 15, after: 45) }
        }
        Button("Entire event") { range = 0..<playback.timeline.duration }
    }

    private var missingFootage: Bool {
        let frames = CameraLayout.frames(mode: mode, cameras: playback.event.cameras, selected: camera,
                                         size: size, sideBySide: true)
        return playback.timeline.gaps.contains { $0.overlaps(range) }
            || playback.timeline.segments.contains { segment in
                segment.range.overlaps(range) && frames.contains { playback.event.groups[segment.index].video(for: $0.camera) == nil }
            }
    }

    @ViewBuilder private var progress: some View {
        switch phase {
        case .processing(.preparing(let count, let total)):
            ProgressView(value: Double(count), total: Double(max(1, total))) { Text("Preparing footage \(count) of \(total)") }
            cancelButton
        case .processing(.encoding(let percent)):
            ProgressView(value: percent) { Text("Compositing on this device") }
            cancelButton
        case .cancelling:
            ProgressView("Cancelling…")
        case .failed:
            Label("Export failed. Try again later.", systemImage: "exclamationmark.triangle").foregroundStyle(Color.errorToken)
        case .idle, .ready: EmptyView()
        }
    }

    private var cancelButton: some View {
        Button(action: cancel) { Text("Cancel").exportHitTarget() }
            .buttonStyle(.plain).foregroundStyle(Color.action)
    }

    private var beginRow: some View {
        VStack(spacing: 8) {
            Button("Generate video", action: start)
                .buttonStyle(PrimaryButtonStyle()).disabled(range.isEmpty)
                .accessibilityIdentifier("export.generate-composite")
            if case .server = playback.source.identity, playback.video != nil {
                Button("Export current clip on server") { compatibility = playback.exportModel() }
                    .buttonStyle(.plain).foregroundStyle(Color.action).frame(minHeight: 44)
                Text("The server exports one whole camera clip with its own watermark.")
                    .font(.footnote).multilineTextAlignment(.center).foregroundStyle(Color.labelSecondary)
            }
        }
    }

    private func ready(_ url: URL) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            ExportVideo(url: url).aspectRatio(size.width / size.height, contentMode: .fit)
                .clipShape(.rect(cornerRadius: 4))
            Label("Video ready", systemImage: "checkmark.circle.fill").foregroundStyle(Color.success).font(.headline)
            if let bytes = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize {
                Text(verbatim: "\(Display.playback(range.upperBound - range.lowerBound)) · \(Display.storage(Int64(bytes)))")
                    .font(.caption).monospacedDigit().foregroundStyle(Color.labelSecondary)
            }
            PhotosExportButton(url: url, saving: $saving)
            ViewThatFits(in: .horizontal) {
                HStack { share(url); Spacer(minLength: 8); startOver }
                VStack(alignment: .leading) { share(url); startOver }
            }
            .buttonStyle(.plain).foregroundStyle(Color.action)
            .disabled(saving)
        }
    }

    private func share(_ url: URL) -> some View {
        ShareLink(item: url) { Label("Share", systemImage: "square.and.arrow.up").exportHitTarget() }
    }

    private var startOver: some View {
        Button { removeOutput(); phase = .idle } label: { Text("Start over").exportHitTarget() }
    }

    private static func preset(timeline: EventTimeline, before: TimeInterval, after: TimeInterval) -> Range<TimeInterval> {
        guard let trigger = timeline.triggerTime else { return 0..<timeline.duration }
        return max(0, trigger - before)..<min(timeline.duration, trigger + after)
    }

    private func start() {
        guard job == nil, !range.isEmpty else { return }
        removeOutput()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Watchpost-\(UUID())", isDirectory: true)
        self.folder = folder
        let event = playback.event, timeline = playback.timeline, source = playback.source, options = selection
        phase = .processing(.preparing(0, 0))
        job = Task {
            do {
                let url = try await LocalCompositeExporter.render(event: event, timeline: timeline, source: source, options: options,
                                                                  into: folder) { update in
                    Task { @MainActor in
                        guard self.folder == folder, case .processing = phase else { return }
                        phase = .processing(update)
                    }
                }
                try Task.checkCancellation()
                phase = .ready(url)
            } catch {
                let cancelled = Task.isCancelled || error is CancellationError
                removeOutput()
                phase = cancelled ? .idle : .failed
            }
            job = nil
        }
    }

    private func cancel() {
        phase = .cancelling
        job?.cancel()
    }

    private func removeOutput() {
        if let folder { try? FileManager.default.removeItem(at: folder) }
        folder = nil
    }
}

struct PhotosExportButton: View {
    let url: URL
    @Binding var saving: Bool
    @State private var saved = false
    @State private var photoError: PhotoError?

    private enum PhotoError { case permission, failed }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button(action: save) {
                if saved { Text("Saved to Photos") } else { Text("Save to Photos") }
            }
            .buttonStyle(PrimaryButtonStyle()).disabled(saved || saving)
            .accessibilityIdentifier("export.save-photos")
            if saving { ProgressView() }
            if photoError == .permission {
                Text("Allow photo additions in Settings to save here.").font(.footnote)
                Button {
                    if let settings = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(settings) }
                } label: { Text("Open Settings").exportHitTarget() }
                .buttonStyle(.plain).foregroundStyle(Color.action)
            } else if photoError == .failed {
                Text("Couldn't save to Photos.").font(.footnote).foregroundStyle(Color.errorToken)
            }
        }
    }

    private func save() {
        guard !saved, !saving else { return }
        let output = url
        saving = true
        photoError = nil
        Task {
            defer { saving = false }
            let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
            guard status == .authorized || status == .limited else { photoError = .permission; return }
            do {
                try await PHPhotoLibrary.shared().performChanges { @Sendable in
                    PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: output)
                }
                saved = true
                UINotificationFeedbackGenerator().notificationOccurred(.success)
            } catch { photoError = .failed }
        }
    }

}

private struct TrimRangeBar: View {
    let timeline: EventTimeline
    @Binding var range: Range<TimeInterval>

    var body: some View {
        GeometryReader { geometry in
            let size = geometry.size
            let width = max(size.width - 44, 1)
            let duration = max(timeline.duration, 0.001)
            let start = 22 + width * range.lowerBound / duration
            let end = 22 + width * range.upperBound / duration
            ZStack(alignment: .leading) {
                EventTimelineTrack(timeline: timeline, progress: 0).padding(.horizontal, 22)
                Capsule().fill(Color.action.opacity(0.52)).frame(width: max(0, end - start), height: 6)
                    .position(x: (start + end) / 2, y: 22).allowsHitTesting(false)
                handle(start: true, x: start, width: width, duration: duration)
                handle(start: false, x: end, width: width, duration: duration)
            }
            .coordinateSpace(name: "trim")
        }
        .frame(height: 44)
    }

    private func handle(start: Bool, x: CGFloat, width: CGFloat, duration: TimeInterval) -> some View {
        Capsule().fill(Color.action).frame(width: 8, height: 30)
            .frame(width: 44, height: 44).contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named("trim")).onChanged {
                update(start: start, at: ($0.location.x - 22) / width * duration)
            })
            .position(x: x, y: 22)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(start ? "Trim start" : "Trim end"))
            .accessibilityValue(Text(verbatim: Display.playback(start ? range.lowerBound : range.upperBound)))
            .accessibilityAdjustableAction { direction in
                let value = start ? range.lowerBound : range.upperBound
                update(start: start, at: value + (direction == .increment ? 1 : -1))
            }
    }

    private func update(start: Bool, at time: TimeInterval) {
        let minimum = min(3, timeline.duration)
        if start { range = max(0, min(time, range.upperBound - minimum))..<range.upperBound }
        else { range = range.lowerBound..<min(timeline.duration, max(time, range.lowerBound + minimum)) }
    }
}

private struct ExportStill: View {
    let request: MediaRequest?
    let mirrored: Bool
    @Environment(AppModel.self) private var app
    @State private var picture: UIImage?

    var body: some View {
        Color.videoCanvas.overlay {
            if let picture { Image(uiImage: picture).resizable().scaledToFit().scaleEffect(x: mirrored ? -1 : 1, y: 1) }
        }
        .task(id: request) {
            picture = nil
            guard let request else { return }
            try? await Task.sleep(for: .milliseconds(140))
            guard !Task.isCancelled else { return }
            let image = await app.image(for: request)
            if !Task.isCancelled { picture = image }
        }
    }
}

private struct ExportBadge: View {
    let caption: String
    let style: CompositeOptions.BadgeStyle
    let scale: CGFloat

    init(_ caption: String, style: CompositeOptions.BadgeStyle, scale: CGFloat) {
        self.caption = caption
        self.style = style
        self.scale = scale
    }

    var body: some View {
        let font = max(8, style.fontSize * scale)
        Text(verbatim: caption).font(.system(size: font, weight: .semibold)).monospacedDigit()
            .foregroundStyle(.white).lineLimit(1).minimumScaleFactor(0.65)
            .padding(.horizontal, font * 0.3).padding(.vertical, font * 0.2)
            .background(.black.opacity(0.75), in: .rect(cornerRadius: font * 0.24))
            .padding(max(4, style.inset * scale))
    }
}

private extension View {
    func exportHitTarget() -> some View {
        frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
    }
}

private struct ExportVideo: View {
    @State private var player: AVPlayer

    init(url: URL) { _player = State(initialValue: AVPlayer(url: url)) }

    var body: some View { VideoPlayer(player: player).onDisappear { player.pause() } }
}
