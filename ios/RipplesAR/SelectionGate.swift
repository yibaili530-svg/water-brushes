import Foundation

/// Select only while the finger is near an independently detected physical surface.
struct SelectionGate {
    private var began: Double?
    private var captured = false
    private var lastCapture = -Double.infinity
    mutating func update(pointing: Bool, separation: Float?, measuredDepth: Bool, time: Double) -> Bool {
        let limit: Float = measuredDepth ? 0.03 : 0.04
        guard pointing, let separation, separation.isFinite, separation <= limit else {
            began = nil
            if !pointing || separation == nil || separation! > limit*1.7 { captured = false }
            return false
        }
        guard !captured else { return false }
        if began == nil { began = time }
        guard time-(began ?? time) >= 0.045, time-lastCapture >= 0.35 else { return false }
        captured = true; lastCapture = time; return true
    }
    mutating func reset() { began = nil; captured = false }
}
