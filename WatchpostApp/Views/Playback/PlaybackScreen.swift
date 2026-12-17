import SwiftUI
import UIKit

struct PlaybackScreen: View {
    let event: RecordedEvent
    var onFullscreenChange: ((Bool) -> Void)?

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @AppStorage("watchpost.mirrorAngles") private var mirrors = true
    @State private var playback: PlaybackModel?
    @State private var preferredMode: CameraLayout.Mode?
    @State private var single = false
    @State private var exporting = false
    @State private var showingOptions = false
    @State private var showingRate = false
    @State private var showingCameras = false
    @State private var scrubbing = false
    @State private var showHUD = true
    @State private var interaction = UUID()
    @State private var zoom: CGFloat = 1

    private var tablet: Bool { UIDevice.current.userInterfaceIdiom == .pad }
    private var wideTablet: Bool { tablet && horizontalSizeClass == .regular }
    private var landscape: Bool { !tablet && verticalSizeClass == .compact }
    private var immersive: Bool { single || landscape }
    private let immersiveToolbarHeight: CGFloat = 44
    private var mode: CameraLayout.Mode {
        if event.isRealSample || single { return .single }
        return preferredMode ?? (wideTablet || landscape ? .grid : .focus)
    }
    private var title: Text {
        if event.isRealSample { return Text("Real recording sample") }
        return Text(verbatim: Display.shortStamp(playback?.event.start ?? event.start))
    }
    private var autoHideEligible: Bool {
        immersive && showHUD && playback?.isPlaying == true && !voiceOver && !scrubbing && !exporting
            && !showingOptions && !showingRate && !showingCameras && zoom <= 1.01
    }

    var body: some View {
        Group {
            if let playback {
                if immersive { immersiveView(playback) }
                else { page(playback) }
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(Color.canvas)
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(immersive ? .hidden : .visible, for: .navigationBar)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) { if let playback { exportButton(playback) } }
        }
        .task {
            guard playback == nil, let source = model.source else { return }
            let created = PlaybackModel(event: event, source: source, preferredQuality: model.preferredQuality)
            created.onQualityChosen = { model.setPreferredQuality($0) }
            playback = created
            await created.open()
        }
        .onChange(of: single) { _, fullscreen in onFullscreenChange?(fullscreen) }
        .onDisappear {
            if single { onFullscreenChange?(false) }
            playback?.close()
            playback = nil
        }
        .onChange(of: scenePhase) { _, phase in if phase != .active { playback?.pause() } }
        .onChange(of: immersive) { _, active in
            zoom = 1
            if active { revealHUD() }
        }
        .onChange(of: mode) { zoom = 1 }
        .task(id: HUDSchedule(interaction: interaction, active: autoHideEligible)) {
            guard autoHideEligible else { return }
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled, autoHideEligible else { return }
            withAnimation(.easeOut(duration: 0.25)) { showHUD = false }
        }
        .sheet(isPresented: $exporting) {
            if let playback {
                if event.isRealSample, let original = playback.exportModel(), let seconds = event.realSampleSeconds {
                    ExportSheet(export: original, clip: Display.sampleLength(seconds))
                } else {
                    CompositeExportSheet(playback: playback, mode: mode, mirrors: mirrors)
                }
            }
        }
        .usageScreen(.playback)
    }

    private func page(_ playback: PlaybackModel) -> some View {
        GeometryReader { geometry in
            ScrollView {
                VStack(spacing: 0) {
                    demoNotice
                    stage(playback, wide: wideTablet)
                        .frame(height: stageHeight(geometry.size, cameras: playback.stageCameras.count))
                        .clipShape(.rect(cornerRadius: wideTablet ? 12 : 0))
                        .padding(.horizontal, wideTablet ? 14 : 0)
                    VStack(alignment: .leading, spacing: 14) {
                        deck(playback)
                        if let notice = qualityNotice(playback) {
                            Text(verbatim: notice).font(.footnote).foregroundStyle(Color.labelSecondary)
                        }
                        eventDetails(playback)
                        if !event.isRealSample {
                            TelemetryPanel(telemetry: playback.telemetry, sample: playback.sample, retry: playback.retryTelemetry)
                        }
                    }
                    .padding(.horizontal, Metrics.side).padding(.vertical, 10)
                    .frame(maxWidth: 740)
                }
            }
        }
    }

    private func stageHeight(_ size: CGSize, cameras: Int) -> CGFloat {
        if wideTablet { return max(240, min(size.width * (cameras > 4 ? 0.56 : 0.7), size.height * 0.65)) }
        if mode == .focus {
            return min(size.width * 0.75, size.height * 0.48) + (cameras > 4 ? 112 : 66)
        }
        return size.width * (cameras > 4 ? 0.56 : 0.75)
    }

    private func immersiveView(_ playback: PlaybackModel) -> some View {
        ZStack {
            Color.videoCanvas.ignoresSafeArea()
            stage(playback, wide: landscape || wideTablet, topHUDInset: showHUD ? immersiveToolbarHeight : 0)
            VStack(spacing: 0) {
                if showHUD {
                    HStack(spacing: 8) {
                        if single {
                            control("Exit full screen", icon: "arrow.down.right.and.arrow.up.left", id: "playback.close-fullscreen") {
                                single = false; revealHUD()
                            }
                        } else {
                            control("Back to events", icon: "chevron.backward", id: "playback.back") { dismiss() }
                        }
                        title.font(.subheadline.weight(.semibold)).lineLimit(1)
                        Spacer()
                        demoBadge
                        exportButton(playback)
                    }
                    .padding(.horizontal, 12)
                    .frame(height: immersiveToolbarHeight)
                    .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                    .background(.black.opacity(0.78))
                    Spacer()
                    deck(playback)
                        .padding(.horizontal, 16).padding(.vertical, 4)
                        .background(.black.opacity(0.78))
                } else if model.isDemo {
                    HStack { Spacer(); demoBadge }
                        .padding(8)
                        .padding(.trailing, zoom > 1.01 ? 48 : 0)
                        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                        .allowsHitTesting(false)
                    Spacer()
                }
            }
            .foregroundStyle(.white)
            .environment(\.colorScheme, .dark)
        }
        .accessibilityIdentifier("playback.immersive")
    }

    private func stage(_ playback: PlaybackModel, wide: Bool, topHUDInset: CGFloat = 0) -> some View {
        CameraStageView(playback: playback, mode: mode, wide: wide, mirrors: mirrors, immersive: immersive,
                        topHUDInset: topHUDInset, zoom: $zoom) { camera in
            if playback.event.cameras.contains(camera) {
                playback.select(camera)
                preferredMode = .focus
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
            }
            revealHUD()
        } expand: { camera in
            guard playback.event.isRealSample || playback.event.cameras.contains(camera) else { return }
            playback.select(camera)
            single = true
            revealHUD()
        } tapPicture: {
            guard immersive else { return }
            interaction = UUID()
            withAnimation(.easeOut(duration: 0.25)) { showHUD.toggle() }
        } interact: {
            interaction = UUID()
        }
    }

    private func deck(_ playback: PlaybackModel) -> some View {
        VStack(spacing: landscape ? 0 : 4) {
            if !event.isRealSample {
                if typeSize.isAccessibilitySize {
                    compactDeck(playback)
                } else {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 4) {
                            angleControls(playback)
                            Spacer(minLength: 0)
                            triggerControl(playback)
                            displayControls(playback)
                        }
                        compactDeck(playback)
                    }
                }
            } else if !single {
                HStack {
                    Spacer()
                    control("Enter full screen", icon: "arrow.up.left.and.arrow.down.right", id: "playback.fullscreen") {
                        single = true; revealHUD()
                    }
                }
            }
            ContinuousTimelineBar(playback: playback, scrubbing: $scrubbing)
            transport(playback)
        }
        .disabled(playback.timeline.segments.isEmpty)
    }

    private func compactDeck(_ playback: PlaybackModel) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 4) {
                angleControls(playback)
                Spacer(minLength: 0)
                displayControls(playback)
            }
            if playback.timeline.triggerTime != nil {
                HStack { Spacer(minLength: 0); triggerControl(playback) }
            }
        }
    }

    @ViewBuilder private func angleControls(_ playback: PlaybackModel) -> some View {
        if !single {
            control("Focus", icon: "rectangle.inset.filled", id: "playback.mode.focus", selected: mode == .focus) {
                preferredMode = .focus; revealHUD()
            }
            control("Grid", icon: "square.grid.3x2", id: "playback.mode.grid", selected: mode == .grid) {
                preferredMode = .grid; revealHUD()
            }
        }
        control("Camera direction", icon: "location.viewfinder", id: "playback.compass") {
            showingCameras = true; revealHUD()
        }
        .popover(isPresented: $showingCameras) { compass(playback).presentationCompactAdaptation(.popover) }
    }

    @ViewBuilder private func displayControls(_ playback: PlaybackModel) -> some View {
        if !single {
            control("Enter full screen", icon: "arrow.up.left.and.arrow.down.right", id: "playback.fullscreen") {
                single = true; revealHUD()
            }
        }
        control("Playback options", icon: "ellipsis.circle", id: "playback.options") {
            showingOptions = true; revealHUD()
        }
        .popover(isPresented: $showingOptions) { options(playback).presentationCompactAdaptation(.popover) }
    }

    @ViewBuilder private func triggerControl(_ playback: PlaybackModel) -> some View {
        if playback.timeline.triggerTime != nil {
            Button { playback.jumpBeforeTrigger(); revealHUD() } label: {
                Label("Trigger -10s", systemImage: "diamond.fill")
                    .font(.caption.weight(.semibold)).monospacedDigit()
                    .lineLimit(1).minimumScaleFactor(0.75)
                    .padding(.horizontal, 8).padding(.vertical, 6)
                    .foregroundStyle(Color.triggerAccent).background(Color.triggerFill, in: .capsule)
                    .frame(minHeight: 44).contentShape(Rectangle())
            }
            .buttonStyle(.plain).accessibilityIdentifier("playback.trigger-pre-roll")
        }
    }

    private func transport(_ playback: PlaybackModel) -> some View {
        Group {
            if typeSize.isAccessibilitySize {
                transportRow(playback, allSteps: false)
            } else {
                ViewThatFits(in: .horizontal) {
                    transportRow(playback, allSteps: true)
                    transportRow(playback, allSteps: false)
                }
            }
        }
        .frame(maxWidth: .infinity)
    }

    private func transportRow(_ playback: PlaybackModel, allSteps: Bool) -> some View {
        HStack(spacing: allSteps ? 10 : 6) {
            if allSteps { step(playback, seconds: -15, label: "Back 15 seconds") }
            step(playback, seconds: -5, label: "Back 5 seconds")
                .accessibilityActions {
                    if !allSteps { Button("Back 15 seconds") { playback.skip(-15); revealHUD() } }
                }
            control(playback.ended ? "Replay" : playback.isPlaying ? "Pause" : "Play",
                    icon: playback.ended ? "arrow.counterclockwise" : playback.isPlaying ? "pause.fill" : "play.fill",
                    id: "playback.transport", selected: true) { playback.togglePlay(); revealHUD() }
            step(playback, seconds: 5, label: "Forward 5 seconds")
                .accessibilityActions {
                    if !allSteps { Button("Forward 15 seconds") { playback.skip(15); revealHUD() } }
                }
            if allSteps { step(playback, seconds: 15, label: "Forward 15 seconds") }
            Button { showingRate = true; revealHUD() } label: {
                Text(verbatim: rateLabel(playback.rate))
                    .font(.callout.weight(.semibold)).monospacedDigit().lineLimit(1)
                    .frame(minWidth: 44, minHeight: 44)
                    .foregroundStyle(playback.rate == 1 ? Color.labelPrimary : Color.action)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain).accessibilityLabel("Playback speed")
            .accessibilityIdentifier("playback.rate")
            .popover(isPresented: $showingRate) {
                HStack(spacing: 4) {
                    ForEach([Float(0.5), 1, 2, 4], id: \.self) { rate in
                        Button { playback.setRate(rate); showingRate = false } label: {
                            Text(verbatim: rateLabel(rate)).monospacedDigit().frame(minWidth: 44, minHeight: 44)
                        }
                        .accessibilityAddTraits(playback.rate == rate ? .isSelected : [])
                    }
                }
                .padding(8).presentationCompactAdaptation(.popover)
            }
        }
    }

    private func step(_ playback: PlaybackModel, seconds: Int, label: LocalizedStringKey) -> some View {
        Button { playback.skip(Double(seconds)); revealHUD() } label: {
            Text(verbatim: seconds > 0 ? "+\(seconds)" : "−\(abs(seconds))")
                .font(.callout.weight(.semibold)).monospacedDigit().lineLimit(1)
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityLabel(Text(label)).accessibilityIdentifier("playback.step.\(seconds)")
    }

    private func rateLabel(_ rate: Float) -> String { rate == 0.5 ? "0.5×" : "\(Int(rate))×" }

    private func control(_ label: LocalizedStringKey, icon: String, id: String, selected: Bool = false,
                         action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.body.weight(.semibold))
                .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                .frame(minWidth: 44, minHeight: 44)
                .foregroundStyle(selected ? Color.action : Color.labelPrimary)
                .background(selected ? Color.selectionFill : .clear, in: .rect(cornerRadius: 10))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityLabel(Text(label)).accessibilityIdentifier(id)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func compass(_ playback: PlaybackModel) -> some View {
        VStack(spacing: 4) {
            Label("Camera direction", systemImage: "location.viewfinder").font(.footnote.weight(.semibold))
            let rows = [[Camera.leftRepeater, .front, .rightRepeater], [.leftPillar, .back, .rightPillar]]
            ForEach(rows, id: \.self) { row in
                HStack(spacing: 4) {
                    ForEach(row, id: \.self) { angle in
                        if playback.stageCameras.contains(angle) {
                            Button {
                                playback.select(angle)
                                showingCameras = false
                            } label: {
                                VStack(spacing: 2) {
                                    Image(systemName: directionSymbol(angle))
                                    Text(verbatim: angle.title).font(.caption2)
                                }
                                .frame(minWidth: 64, minHeight: 44)
                                .foregroundStyle(playback.camera == angle ? Color.action : Color.labelPrimary)
                            }
                            .buttonStyle(.plain)
                            .disabled(!playback.event.cameras.contains(angle))
                            .accessibilityAddTraits(playback.camera == angle ? .isSelected : [])
                        } else {
                            Color.clear.frame(width: 64, height: 44).accessibilityHidden(true)
                        }
                    }
                }
            }
        }
        .padding(10)
    }

    private func directionSymbol(_ angle: Camera) -> String {
        switch angle {
        case .front: "arrow.up"
        case .back: "arrow.down"
        case .leftRepeater: "arrow.up.left"
        case .rightRepeater: "arrow.up.right"
        case .leftPillar: "arrow.left"
        case .rightPillar: "arrow.right"
        }
    }

    private func options(_ playback: PlaybackModel) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle("Mirror rear and repeater views", isOn: $mirrors)
            Picker("Quality", selection: Binding(get: { playback.quality }, set: { playback.select(quality: $0) })) {
                ForEach(Quality.menuOrder, id: \.self) { quality in Text(verbatim: quality.title).tag(quality) }
            }
            HStack {
                step(playback, seconds: -15, label: "Back 15 seconds")
                step(playback, seconds: 15, label: "Forward 15 seconds")
            }
        }
        .padding(16).frame(idealWidth: 260)
    }

    private func qualityNotice(_ playback: PlaybackModel) -> String? {
        if playback.waitingForQuality == playback.camera {
            return String(localized: "Playing original quality; switching soon")
        }
        if playback.unavailableQuality == playback.camera, let actual = playback.actualQuality[playback.camera] {
            return String(format: String(localized: "Couldn't switch to %@. Still playing %@."),
                          playback.quality.title, actual.title)
        }
        return nil
    }

    private func exportButton(_ playback: PlaybackModel) -> some View {
        control("Export and share", icon: "square.and.arrow.up", id: "playback.export") {
            playback.pause()
            exporting = true
        }
        .disabled(playback.timeline.segments.isEmpty)
    }

    @ViewBuilder private var demoBadge: some View {
        if model.isDemo { DemoBadge(kind: event.isRealSample ? .realClip : .data) }
    }

    @ViewBuilder private var demoNotice: some View {
        if model.isDemo {
            HStack(spacing: 8) {
                DemoBadge(kind: .data)
                Text(event.isRealSample ? "Real recording sample" : "Demo footage")
                    .font(.footnote).foregroundStyle(Color.labelSecondary)
                Spacer()
            }
            .padding(.horizontal, Metrics.side).padding(.vertical, 6)
            .accessibilityIdentifier("playback.demo-badge")
        }
    }

    @ViewBuilder private func eventDetails(_ playback: PlaybackModel) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if let seconds = event.realSampleSeconds {
                Text(verbatim: Display.sampleSummary(seconds)).font(.body.weight(.semibold))
                Text("This video combines six camera views in a grid. You can't switch between cameras.")
                Link("Footage: Tesla FSD Drive (5 min, 6 cameras), published by cfahlgren1", destination: DemoClipSource.RealSample.source)
                Link("Creative Commons Attribution 4.0 International license (CC BY 4.0)", destination: DemoClipSource.RealSample.license)
                Text("Watchpost shortened the footage, combined six camera views in a grid, and added camera labels and credits.")
            } else {
                Text(verbatim: playback.reason.title).font(.body.weight(.semibold)).foregroundStyle(Color.labelPrimary)
                Text(verbatim: Display.place(city: playback.event.meta.city, street: playback.event.meta.street))
                Text(verbatim: Display.fullDate(playback.event.start))
            }
        }
        .font(.footnote).foregroundStyle(Color.labelSecondary)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func revealHUD() {
        interaction = UUID()
        withAnimation(.easeOut(duration: 0.25)) { showHUD = true }
    }

    private struct HUDSchedule: Equatable {
        let interaction: UUID
        let active: Bool
    }
}
