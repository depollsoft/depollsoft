//
//  WatchFaceGeometry.swift
//  PitchPerfectWatch
//

import CoreGraphics
import Foundation

/// Where everything on the watch face sits. The cells ring the face and the range
/// selector is seated in the ring's hole, in the Wear OS app's proportions
/// (WearInstrumentGeometry.kt).
///
/// An Apple Watch display is taller than it is wide by about the height of the
/// system clock, so the ring takes the full width at the foot of the display and
/// leaves the clock the strip above.
struct WatchFaceGeometry: Equatable {
    let bounds: CGSize
    /// The ring's outer diameter, bezel to bezel.
    let size: CGFloat
    let center: CGPoint
    let cellRadius: CGFloat
    let ringRadius: CGFloat
    let cellCenters: [CGPoint]
    let rangeLowRect: CGRect
    let rangeHighRect: CGRect

    init(bounds: CGSize, count: Int = 13) {
        self.bounds = bounds
        let size = min(bounds.width, bounds.height)
        let center = CGPoint(x: bounds.width / 2, y: bounds.height - size / 2)
        let cellRadius = 0.085 * size
        let ringRadius = 0.5 * size - 0.02 * size - cellRadius
        self.size = size
        self.center = center
        self.cellRadius = cellRadius
        self.ringRadius = ringRadius
        let step = 2 * Double.pi / Double(max(count, 1))
        cellCenters = (0..<count).map { index in
            let angle = -Double.pi / 2 + step * (Double(index) + 0.5)
            return CGPoint(x: center.x + ringRadius * cos(angle), y: center.y + ringRadius * sin(angle))
        }
        let width = 0.4 * size
        let row = 0.088 * size
        rangeLowRect = CGRect(x: center.x - width / 2, y: center.y + 0.05 * size, width: width, height: row)
        rangeHighRect = rangeLowRect.offsetBy(dx: 0, dy: row)
    }

    private func distance(_ point: CGPoint) -> CGFloat { hypot(point.x - center.x, point.y - center.y) }

    /// The cell whose sector is under a finger, gaps between cells included. The band
    /// runs from the hole to just past the cells' rims, so the corners play nothing.
    func cell(at point: CGPoint) -> Int? {
        guard size > 0, !cellCenters.isEmpty,
              abs(distance(point) - ringRadius) <= 1.25 * cellRadius else { return nil }
        var turn = atan2(point.y - center.y, point.x - center.x) + .pi / 2
        if turn < 0 { turn += 2 * .pi }
        return min(Int(turn / (2 * .pi) * Double(cellCenters.count)), cellCenters.count - 1)
    }

    /// The range row under a finger: false for C to C, true for F to F. The drawn frame
    /// is small, so its target is the hole around it: from halfway up to the readout
    /// down to the ring.
    func range(at point: CGPoint) -> Bool? {
        guard size > 0, distance(point) < ringRadius - 1.25 * cellRadius else { return nil }
        if rangeLowTarget.contains(point) { return false }
        if rangeHighTarget.contains(point) { return true }
        return nil
    }

    private var rangePad: CGFloat { 0.06 * size }

    var rangeLowTarget: CGRect {
        CGRect(x: rangeLowRect.minX - rangePad, y: rangeLowRect.minY - rangeLowRect.height / 2,
               width: rangeLowRect.width + 2 * rangePad, height: rangeLowRect.height * 1.5)
    }

    var rangeHighTarget: CGRect {
        let bottom = max(rangeHighRect.maxY, center.y + ringRadius - 1.25 * cellRadius)
        return CGRect(x: rangeHighRect.minX - rangePad, y: rangeHighRect.minY,
                      width: rangeHighRect.width + 2 * rangePad, height: bottom - rangeHighRect.minY)
    }

    /// Where VoiceOver finds the readout: the hole above the range selector.
    var readoutTarget: CGRect {
        CGRect(x: center.x - 0.2 * size, y: center.y - 0.2 * size,
               width: 0.4 * size, height: rangeLowTarget.minY - center.y + 0.2 * size)
    }

    /// Where VoiceOver finds a cell: widened to half the distance to its neighbours.
    func cellTarget(_ index: Int) -> CGRect {
        let half = max(cellRadius, ringRadius * sin(.pi / Double(cellCenters.count)))
        let middle = cellCenters[index]
        return CGRect(x: middle.x - half, y: middle.y - half, width: half * 2, height: half * 2)
    }
}
