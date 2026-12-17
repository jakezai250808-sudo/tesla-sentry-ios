import SwiftUI
import UIKit

struct ContinuousTimelineBar: View {
    let playback: PlaybackModel
    @Binding var scrubbing: Bool
    @State private var draft: TimeInterval?
    @State private var previewedAt = Date.distantPast
    @State private var snapped = false
    @State private var resumeAfterDrag = false

    private var time: TimeInterval { draft ?? playback.currentTime }

    var body: some View {
        VStack(spacing: 0) {
            GeometryReader { geometry in
                EventTimelineTrack(timeline: playback.timeline, progress: time, active: scrubbing)
                    .padding(.horizontal, 8)
                    .contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 0)
                        .onChanged { scrub(value(at: $0.location.x, width: geometry.size.width)) }
                        .onEnded { finish(value(at: $0.location.x, width: geometry.size.width)) })
                    .overlay(alignment: .top) {
                        if scrubbing {
                            Text(verbatim: displayTime(time))
                                .font(.caption.weight(.semibold)).monospacedDigit()
                                .padding(.horizontal, 9).padding(.vertical, 5)
                                .background(.regularMaterial, in: .capsule)
                                .offset(y: -12)
                                .allowsHitTesting(false)
                        }
                    }
            }
            .frame(height: 44)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Position")
            .accessibilityValue(Text(verbatim: Display.playback(time)))
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: playback.skip(5)
                case .decrement: playback.skip(-5)
                @unknown default: break
                }
            }
            .accessibilityIdentifier("playback.timeline")
            ViewThatFits(in: .horizontal) {
                HStack {
                    startLabel
                    Spacer(minLength: 4)
                    clipLabel
                    Spacer(minLength: 4)
                    endLabel
                }
                VStack(spacing: 2) {
                    HStack { startLabel; Spacer(minLength: 4); endLabel }
                    clipLabel
                }
            }
            .font(.caption).monospacedDigit().foregroundStyle(Color.labelSecondary)
        }
    }

    private var startLabel: some View { Text(verbatim: displayTime(time)).lineLimit(1) }
    private var endLabel: some View { Text(verbatim: Display.playback(playback.timeline.duration)).lineLimit(1) }

    @ViewBuilder private var clipLabel: some View {
        if let position = playback.timeline.position(at: time), !playback.event.isRealSample {
            Text("Clip \(position.segment.index + 1) of \(playback.event.groups.count)").lineLimit(1)
        }
    }

    private func displayTime(_ time: TimeInterval) -> String {
        if playback.event.isRealSample { return Display.playback(time) }
        return playback.event.start.addingTimeInterval(time).formatted(.dateTime.hour().minute().second())
    }

    private func value(at position: CGFloat, width: CGFloat) -> TimeInterval {
        let eventDuration = playback.timeline.duration
        let raw = Double(max(0, min(1, (position - 8) / max(1, width - 16)))) * eventDuration
        if let trigger = playback.timeline.triggerTime, abs(trigger - raw) <= eventDuration * 0.015 {
            if !snapped { UISelectionFeedbackGenerator().selectionChanged() }
            snapped = true
            return trigger
        }
        snapped = false
        return raw
    }

    private func scrub(_ value: TimeInterval) {
        if !scrubbing {
            scrubbing = true
            resumeAfterDrag = playback.isPlaying
            playback.pause()
        }
        draft = value
        if Date().timeIntervalSince(previewedAt) >= 0.15,
           value < playback.timeline.duration,
           playback.timeline.position(at: value)?.segment.index == playback.groupIndex {
            playback.seek(to: value)
            previewedAt = Date()
        }
    }

    private func finish(_ value: TimeInterval) {
        playback.seek(to: value)
        if resumeAfterDrag { playback.resume() }
        resumeAfterDrag = false
        scrubbing = false
        draft = nil
        snapped = false
    }
}

struct EventTimelineTrack: View {
    let timeline: EventTimeline
    let progress: TimeInterval
    var active = false

    var body: some View {
        Canvas { context, size in
            let duration = max(timeline.duration, 0.001)
            let height: CGFloat = active ? 8 : 4
            let top = (size.height - height) / 2
            func location(_ time: TimeInterval) -> CGFloat { size.width * max(0, min(1, time / duration)) }
            func fill(_ rect: CGRect, _ color: Color) { context.fill(Path(rect), with: .color(color)) }

            let rail = CGRect(x: 0, y: top, width: size.width, height: height)
            context.fill(Path(roundedRect: rail, cornerRadius: height / 2), with: .color(.separatorToken))
            let head = location(progress)
            fill(CGRect(x: 0, y: top, width: head, height: height), .action)
            for segment in timeline.segments.dropFirst() {
                fill(CGRect(x: location(segment.start), y: top, width: 1.5, height: height), .surface)
            }
            for gap in timeline.gaps {
                let start = location(gap.lowerBound)
                let end = location(gap.upperBound)
                let rect = CGRect(x: start, y: top, width: end - start, height: height)
                fill(rect, .tilePlaceholder)
                var hatch = context
                hatch.clip(to: Path(rect))
                var lines = Path()
                for point in stride(from: start - height, to: end, by: 4) {
                    lines.move(to: CGPoint(x: point, y: top + height))
                    lines.addLine(to: CGPoint(x: point + height, y: top))
                }
                hatch.stroke(lines, with: .color(.separatorToken), lineWidth: 1)
            }
            if let trigger = timeline.triggerTime {
                let marker = location(trigger)
                fill(CGRect(x: marker - 1, y: top - 7, width: 2, height: height + 13), .triggerAccent)
                var diamond = Path()
                diamond.move(to: CGPoint(x: marker, y: top - 13))
                diamond.addLine(to: CGPoint(x: marker + 4, y: top - 9))
                diamond.addLine(to: CGPoint(x: marker, y: top - 5))
                diamond.addLine(to: CGPoint(x: marker - 4, y: top - 9))
                diamond.closeSubpath()
                context.fill(diamond, with: .color(.triggerAccent))
            }
            context.fill(Path(ellipseIn: CGRect(x: head - 5, y: size.height / 2 - 5, width: 10, height: 10)),
                         with: .color(.action))
        }
        .accessibilityHidden(true)
    }
}
