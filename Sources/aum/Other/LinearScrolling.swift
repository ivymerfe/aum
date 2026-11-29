import CoreGraphics
import CoreVideo
import Foundation
import QuartzCore
import os

@MainActor
final class LinearScrolling {
    static let shared = LinearScrolling()

    private static let deltaFields: [(CGEventField, CGEventField, CGEventField)] = [
        (
            .scrollWheelEventDeltaAxis1, .scrollWheelEventPointDeltaAxis1,
            .scrollWheelEventFixedPtDeltaAxis1
        ),
        (
            .scrollWheelEventDeltaAxis2, .scrollWheelEventPointDeltaAxis2,
            .scrollWheelEventFixedPtDeltaAxis2
        ),
    ]

    func handleEvent(type: CGEventType, event: CGEvent) -> Bool {
        guard type == .scrollWheel && Config.shared.linearScrolling else { return false }

        var out = [0.0, 0.0]
        for i in 0..<2 {
            guard let sign = Self.sign(of: event, axis: i) else { continue }
            out[i] = -sign * Config.shared.scrollSpeed
        }
        apply(out, to: event)
        return false
    }
    
    private static func sign(of event: CGEvent, axis i: Int) -> Double? {
        let (deltaField, _, fixedField) = deltaFields[i]
        let d = event.getIntegerValueField(deltaField)
        let f = event.getDoubleValueField(fixedField)
        let value = d != 0 ? Double(d) : f
        return value == 0 ? nil : (value > 0 ? 1 : -1)
    }

    private func apply(_ values: [Double], to event: CGEvent) {
        event.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
        for (i, (deltaField, pointField, fixedField)) in Self.deltaFields.enumerated() {
            let whole = values[i].rounded()
            event.setIntegerValueField(deltaField, value: Int64(whole))
            event.setIntegerValueField(pointField, value: Int64(whole))
            event.setDoubleValueField(fixedField, value: whole / 10)
        }
    }
}
