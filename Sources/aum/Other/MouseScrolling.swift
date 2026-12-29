import CoreGraphics

@MainActor final class MouseScrolling {
    static let shared = MouseScrolling()

    private static let mult: Int64 = 2
    private static let extraLines: Int64 = 2
    private static let pixelsPerLine: Int64 = 10

    private static let axes: [(line: CGEventField, fixed: CGEventField, point: CGEventField)] = [
        (
            .scrollWheelEventDeltaAxis1,
            .scrollWheelEventFixedPtDeltaAxis1,
            .scrollWheelEventPointDeltaAxis1
        ),
        (
            .scrollWheelEventDeltaAxis2,
            .scrollWheelEventFixedPtDeltaAxis2,
            .scrollWheelEventPointDeltaAxis2
        ),
    ]

    func handleEvent(type: CGEventType, event: CGEvent) -> Bool {
        guard type == .scrollWheel, Config.shared.mouseScrolling else { return false }
        guard event.getIntegerValueField(.scrollWheelEventIsContinuous) == 0 else { return false }

        for axis in Self.axes {
            let line = event.getIntegerValueField(axis.line)
            let fixed = event.getDoubleValueField(axis.fixed)
            let point = event.getIntegerValueField(axis.point)
            guard fixed != 0 else { continue }

            let direction: Int64 = fixed > 0 ? -1 : 1

            event.setIntegerValueField(axis.line, value: Self.mult*direction * (abs(line) + Self.extraLines))
            event.setDoubleValueField(
                axis.fixed, value: Double(direction*Self.mult) * (abs(fixed) + Double(Self.extraLines)))
            event.setIntegerValueField(
                axis.point, value: Self.mult*direction * (abs(point) + Self.extraLines * Self.pixelsPerLine))
        }
        return false
    }
}
