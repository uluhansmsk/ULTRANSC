import Foundation

/// A determinate progress value that is always safe to pass to SwiftUI.
struct SafeProgress: Equatable, Sendable {
    let value: Double
    let total: Double

    init(value: Double, total: Double) {
        let safeTotal = total.isFinite && total > 0 ? total : 1
        let finiteValue = value.isFinite ? value : 0
        self.total = safeTotal
        self.value = min(safeTotal, max(0, finiteValue))
    }

    static func fraction(_ value: Double) -> SafeProgress {
        SafeProgress(value: value, total: 1)
    }
}
