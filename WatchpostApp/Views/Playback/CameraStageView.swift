import SwiftUI
import UIKit

struct CameraStageView: View {
    let playback: PlaybackModel
    let mode: CameraLayout.Mode
    let wide: Bool
    let mirrors: Bool
    let immersive: Bool
    let topHUDInset: CGFloat
    @Binding var zoom: CGFloat
    let select: (Camera) -> Void
    let expand: (Camera) -> Void
    let tapPicture: () -> Void
    let interact: () -> Void

    @State private var offset: CGSize = .zero
    @GestureState private var pinch: CGFloat = 1
    @GestureState private var drag: CGSize = .zero

    var body: some View {
        GeometryReader { geometry in
            let frames = CameraLayout.frames(mode: mode, cameras: playback.event.cameras, selected: playback.camera,
                                             size: geometry.size, sideBySide: wide, seam: wide ? 2 : 1.5)
            ZStack(alignment: .topLeading) {
                Color.videoCanvas.onTapGesture(perform: tapPicture)
                ForEach(frames) { frame in
                    tile(frame.camera, size: frame.rect.size, topInset: max(0, topHUDInset - frame.rect.minY))
                        .position(x: frame.rect.midX, y: frame.rect.midY)
                }
            }
        }
        .clipped()
        .onChange(of: playback.camera) { reset() }
        .onChange(of: mode) { reset() }
    }

    private func tile(_ camera: Camera, size: CGSize, topInset: CGFloat) -> some View {
        let featured = mode != .grid && camera == playback.camera
        let state = playback.tiles[camera] ?? .buffering
        let player = playback.player(for: camera)
        let showsVideo = state == .ready || state == .buffering
        let mirror = mirrors && !playback.event.isRealSample && CameraLayout.mirrorsByDefault(camera)
        let fired = playback.timeline.triggerCamera == camera && playback.timeline.triggerTime != nil
        let scale = featured ? min(5, max(1, zoom * pinch)) : 1
        let movement = featured ? bounded(size, scale: scale, adding: drag) : .zero
        return ZStack(alignment: .topLeading) {
            Color.tilePlaceholder
            if let player, showsVideo {
                VideoLayerView(player: player)
                    .frame(width: size.width, height: size.height)
                    .scaleEffect(x: mirror ? -scale : scale, y: scale)
                    .offset(movement)
                    .accessibilityHidden(true)
            }
            if state != .ready {
                placeholder(state, camera: camera, compact: size.width < 110)
                    .frame(width: size.width, height: size.height)
            }
            if !playback.event.isRealSample {
                HStack(spacing: 3) {
                    if fired { Image(systemName: "circle.fill").font(.system(size: 5)).foregroundStyle(Color.triggerAccent) }
                    Text(verbatim: camera.title).lineLimit(1)
                    if mirror { Image(systemName: "arrow.left.and.right").accessibilityHidden(true) }
                }
                .font(.caption2.weight(.semibold))
                .dynamicTypeSize(...DynamicTypeSize.large)
                .foregroundStyle(.white)
                .padding(.horizontal, 5)
                .padding(.vertical, 3)
                .background(Color.videoOverlay, in: .rect(cornerRadius: 4))
                .padding(5)
                .padding(.top, topInset)
                .allowsHitTesting(false)
            }
        }
        .frame(width: size.width, height: size.height)
        .clipped()
        .overlay {
            if camera == playback.camera && mode == .grid {
                Rectangle().strokeBorder(Color.action, lineWidth: 2).allowsHitTesting(false)
            }
        }
        .contentShape(Rectangle())
        .gesture(pictureGesture(camera, width: size.width, featured: featured))
        .simultaneousGesture(magnify(in: size), isEnabled: featured && showsVideo && player?.currentItem != nil)
        .simultaneousGesture(pan(in: size), isEnabled: featured && zoom > 1)
        .overlay(alignment: .topTrailing) {
            if featured, zoom > 1.01 {
                Button(action: reset) {
                    Label("Reset zoom", systemImage: "arrow.counterclockwise")
                        .font(.caption.weight(.semibold)).labelStyle(.iconOnly)
                        .frame(minWidth: 44, minHeight: 44)
                        .background(Color.videoOverlay, in: .capsule)
                }
                .buttonStyle(.plain).foregroundStyle(.white).padding(4).padding(.top, topInset)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(tileName(camera))
        .accessibilityValue(statusText(state))
        .accessibilityAddTraits(camera == playback.camera ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { primaryAction(camera) }
        .accessibilityAction(named: Text("Enter full screen")) { expand(camera) }
        .accessibilityActions {
            if featured && zoom > 1.01 { Button("Reset zoom", action: reset) }
            if immersive { Button("Show or hide playback controls", action: tapPicture) }
        }
        .accessibilityIdentifier("playback.tile.\(camera.rawValue)")
    }

    @ViewBuilder
    private func placeholder(_ state: PlaybackModel.Tile, camera: Camera, compact: Bool) -> some View {
        if state == .buffering {
            ProgressView().controlSize(.small).tint(.white)
                .padding(8).background(Color.videoOverlay, in: .capsule)
                .allowsHitTesting(false)
        } else {
            VStack(spacing: 2) {
                Image(systemName: state == .missing ? "video.slash" : "exclamationmark.triangle")
                    .foregroundStyle(.white.opacity(0.72))
                if !compact { statusText(state).lineLimit(1) }
                if state == .failed {
                    Button { playback.retry(camera); interact() } label: {
                        Group {
                            if compact { Image(systemName: "arrow.clockwise") }
                            else { Label("Retry", systemImage: "arrow.clockwise") }
                        }
                        .frame(minWidth: 44, minHeight: 44)
                    }
                    .buttonStyle(.plain).foregroundStyle(.white)
                    .accessibilityLabel("Retry")
                }
            }
            .font(.caption2).foregroundStyle(.white.opacity(0.9))
            .dynamicTypeSize(...DynamicTypeSize.large)
        }
    }

    private func tileName(_ camera: Camera) -> Text {
        if playback.event.isRealSample { return Text("Real recording sample, six camera views in a grid") }
        return Text(verbatim: camera.title)
    }

    private func statusText(_ state: PlaybackModel.Tile) -> Text {
        switch state {
        case .missing: Text("No footage")
        case .buffering: Text("Buffering")
        case .failed: Text("Can't play this clip")
        case .ready: Text("Ready to play")
        }
    }

    private func primaryAction(_ camera: Camera) {
        if playback.tiles[camera] == .failed { playback.retry(camera) }
        else if mode == .single || (camera == playback.camera && (mode == .focus || immersive)) { tapPicture() }
        else { select(camera) }
    }

    private func pictureGesture(_ camera: Camera, width: CGFloat, featured: Bool) -> some Gesture {
        SpatialTapGesture(count: 2).exclusively(before: TapGesture()).onEnded { result in
            switch result {
            case .first(let value):
                if featured, zoom > 1.01 { reset() }
                else if mode == .single {
                    if value.location.x < width * 0.35 { playback.skip(-5) }
                    else if value.location.x > width * 0.65 { playback.skip(5) }
                    else { tapPicture() }
                } else { expand(camera) }
                interact()
            case .second: primaryAction(camera)
            }
        }
    }

    private func magnify(in size: CGSize) -> some Gesture {
        MagnifyGesture().updating($pinch) { value, pinch, _ in pinch = value.magnification }
            .onEnded { value in
                zoom = min(5, max(1, zoom * value.magnification))
                offset = bounded(size, scale: zoom, adding: .zero)
                interact()
            }
    }

    private func pan(in size: CGSize) -> some Gesture {
        DragGesture().updating($drag) { value, drag, _ in drag = value.translation }
            .onEnded { value in
                offset = bounded(size, scale: zoom, adding: value.translation)
                interact()
            }
    }

    private func bounded(_ size: CGSize, scale: CGFloat, adding change: CGSize) -> CGSize {
        let native = playback.player(for: playback.camera)?.currentItem?.presentationSize ?? .zero
        let fit = native.width > 0 && native.height > 0 ? min(size.width / native.width, size.height / native.height) : 0
        let horizontal = max(0, ((fit > 0 ? fit * native.width : size.width) * scale - size.width) / 2)
        let vertical = max(0, ((fit > 0 ? fit * native.height : size.height) * scale - size.height) / 2)
        return CGSize(width: min(horizontal, max(-horizontal, offset.width + change.width)),
                      height: min(vertical, max(-vertical, offset.height + change.height)))
    }

    private func reset() {
        zoom = 1
        offset = .zero
    }
}
