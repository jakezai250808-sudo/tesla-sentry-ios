import SwiftUI
import UIKit

// How the camera switcher is laid out: by where the cameras sit on the car and
// by how much room the names need, never by scrolling a camera out of sight.
//
// Six cameras:   左前翼  前视   右前翼          Four cameras:  前视  后视  左前翼  右前翼
//                左B柱   后视   右B柱
// With large text or long names both fold to two columns, then to one.
enum CameraLayout {
    enum Mode: Hashable, Sendable { case focus, grid, single, selectedFour }

    struct Frame: Identifiable {
        let camera: Camera
        let rect: CGRect

        var id: Camera { camera }
    }

    static let spacing: CGFloat = 4
    static let sideMargin: CGFloat = 20
    /// Room on each side of a name inside its chip.
    static let chipPadding: CGFloat = 24

    static func grid(for cameras: [Camera]) -> [[Camera]] {
        guard !cameras.isEmpty else { return [] }
        let four: [Camera] = [.front, .back, .leftRepeater, .rightRepeater]
        let six = cameras.contains(.leftPillar) || cameras.contains(.rightPillar)
        return rows(six ? Camera.displayOrder : four, columns: six ? 3 : 2)
    }

    static func mirrorsByDefault(_ camera: Camera) -> Bool {
        camera == .back || camera == .leftRepeater || camera == .rightRepeater
    }

    static func frames(mode: Mode, cameras: [Camera], selected: Camera, size: CGSize,
                       sideBySide: Bool, seam: CGFloat = 2) -> [Frame] {
        let canvas = CGRect(origin: .zero, size: size)
        guard mode != .single else { return [Frame(camera: selected, rect: canvas)] }
        let four: [Camera] = [.front, .back, .leftRepeater, .rightRepeater]
        guard mode == .focus else {
            return frames(mode == .selectedFour ? rows(four, columns: 2) : grid(for: cameras), in: canvas, seam: seam)
        }
        let others = grid(for: cameras).flatMap { $0 }.filter { $0 != selected }
        guard !others.isEmpty else { return [Frame(camera: selected, rect: canvas)] }
        let main: CGRect
        let strip: CGRect
        if sideBySide {
            let width = (size.width - seam) * 0.72
            main = CGRect(x: 0, y: 0, width: width, height: size.height)
            strip = CGRect(x: width + seam, y: 0, width: size.width - width - seam, height: size.height)
        } else {
            let height = (size.height - seam) * (others.count > 3 ? 0.65 : 0.76)
            main = CGRect(x: 0, y: 0, width: size.width, height: height)
            strip = CGRect(x: 0, y: height + seam, width: size.width, height: size.height - height - seam)
        }
        let columns = sideBySide ? (others.count > 3 ? 2 : 1) : 3
        return [Frame(camera: selected, rect: main)] + frames(rows(others, columns: columns), in: strip, seam: seam)
    }

    private static func frames(_ rows: [[Camera]], in region: CGRect, seam: CGFloat) -> [Frame] {
        guard let columns = rows.map(\.count).max(), columns > 0 else { return [] }
        let width = max(0, (region.width - CGFloat(columns - 1) * seam) / CGFloat(columns))
        let height = max(0, (region.height - CGFloat(rows.count - 1) * seam) / CGFloat(rows.count))
        return rows.enumerated().flatMap { row, angles in
            let x = region.minX + CGFloat(columns - angles.count) * (width + seam) / 2
            return angles.enumerated().map { column, angle in
                Frame(camera: angle, rect: CGRect(x: x + CGFloat(column) * (width + seam),
                                                 y: region.minY + CGFloat(row) * (height + seam),
                                                 width: width, height: height))
            }
        }
    }

    /// The cameras in rows of `columns`, in `Camera.displayOrder`.
    static func rows(_ cameras: [Camera], columns: Int) -> [[Camera]] {
        guard columns > 0 else { return [] }
        return stride(from: 0, to: cameras.count, by: columns).map { Array(cameras[$0..<min($0 + columns, cameras.count)]) }
    }

    /// How many columns the switcher uses. `width` is the whole width the
    /// switcher may take (the chips keep `sideMargin` free on each side).
    static func columnCount(for cameras: [Camera], width: CGFloat,
                            sizeCategory: UIContentSizeCategory = .large,
                            titles: (Camera) -> String = { $0.title }) -> Int {
        let count = max(cameras.count, 1)
        let preferred: Int
        if count >= 5 {
            preferred = 3
        } else if count == 4 {
            preferred = 4
        } else {
            preferred = count
        }
        // Large text always folds to two columns, as the design says, so a name is never squeezed.
        let largest = sizeCategory.isAccessibilityCategory || sizeCategory >= .extraExtraExtraLarge ? 2 : preferred
        let inner = max(width - 2 * sideMargin, 1)
        let font = UIFontMetrics(forTextStyle: .headline).scaledFont(
            for: .systemFont(ofSize: 17, weight: .semibold),
            compatibleWith: UITraitCollection(preferredContentSizeCategory: sizeCategory))
        let widest = cameras.map { camera in
            (titles(camera) as NSString).size(withAttributes: [.font: font]).width
        }.max() ?? 0
        var columns = min(preferred, largest)
        while columns > 1 {
            let columnWidth = (inner - CGFloat(columns - 1) * spacing) / CGFloat(columns)
            if widest + chipPadding <= columnWidth { break }
            columns -= 1
        }
        return max(columns, 1)
    }
}
