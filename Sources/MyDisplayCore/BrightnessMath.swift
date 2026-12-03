import Foundation

public enum BrightnessDirection: Sendable {
    case up
    case down
}

public enum BrightnessMath {
    /// Standard macOS brightness bar has 16 discrete segments.
    public static let standardDivisions: Double = 16.0
    /// Option+Shift fine brightness adjustment uses 1/4 of a segment (64 divisions).
    public static let fineDivisions: Double = 64.0

    public static func clamp(_ value: Double) -> Double {
        min(max(value, 0.0), 1.0)
    }

    /// Steps normalized brightness `[0.0, 1.0]` onto the next 1/16 (standard) or 1/64 (fine) grid tick.
    public static func step(
        from currentNormalized: Double,
        direction: BrightnessDirection,
        fine: Bool
    ) -> Double {
        let clamped = clamp(currentNormalized)
        let divisions = fine ? fineDivisions : standardDivisions
        let epsilon = 1e-6

        let nextTick: Double
        switch direction {
        case .up:
            nextTick = floor(clamped * divisions + epsilon) + 1.0
        case .down:
            nextTick = ceil(clamped * divisions - epsilon) - 1.0
        }
        return clamp(nextTick / divisions)
    }

    /// Converts normalized brightness `[0.0, 1.0]` to a hardware integer in `[0, maxValue]`.
    public static func toHardwareValue(normalized: Double, maxValue: UInt16) -> UInt16 {
        guard maxValue > 0 else { return 0 }
        let scaled = (clamp(normalized) * Double(maxValue)).rounded()
        return UInt16(min(max(scaled, 0.0), Double(maxValue)))
    }

    /// Converts a hardware integer in `[0, maxValue]` to normalized `[0.0, 1.0]`.
    public static func toNormalized(hardwareValue: UInt16, maxValue: UInt16) -> Double {
        guard maxValue > 0 else { return 0.0 }
        return clamp(Double(hardwareValue) / Double(maxValue))
    }

    /// Converts a percentage `[0, 100]` to normalized `[0.0, 1.0]`.
    public static func normalizedFromPercent(_ percent: Double) -> Double {
        clamp(percent / 100.0)
    }

    /// Converts normalized `[0.0, 1.0]` to an integer percentage `0...100`.
    public static func percentFromNormalized(_ normalized: Double) -> Int {
        Int((clamp(normalized) * 100.0).rounded())
    }
}
