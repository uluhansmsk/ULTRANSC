@preconcurrency import Foundation
import UIKit

@MainActor
final class ThermalMonitor {
    private var observer: NSObjectProtocol?
    private(set) var start: ThermalLevel = .nominal
    private(set) var peak: ThermalLevel = .nominal
    private(set) var transitions: [ThermalTransition] = []
    var onChange: ((ThermalLevel) -> Void)?

    func begin() {
        stopObserving()
        let initial = ProcessInfo.processInfo.thermalState.ultranscLevel
        start = initial
        peak = initial
        transitions = []
        _ = ProcessInfo.processInfo.thermalState
        observer = NotificationCenter.default.addObserver(
            forName: ProcessInfo.thermalStateDidChangeNotification,
            object: ProcessInfo.processInfo, queue: .main
        ) { [weak self] _ in
            let level = ProcessInfo.processInfo.thermalState.ultranscLevel
            Task { @MainActor [weak self] in self?.record(level) }
        }
    }

    func finish() -> ThermalRecord {
        let end = ProcessInfo.processInfo.thermalState.ultranscLevel
        record(end)
        stopObserving()
        return ThermalRecord(start: start, peak: peak, end: end, transitions: transitions)
    }

    private func record(_ level: ThermalLevel) {
        peak = max(peak, level)
        if transitions.last?.state != level, level != start {
            transitions.append(ThermalTransition(at: RFC3339.string(from: Date()), state: level))
        }
        onChange?(level)
    }

    private func stopObserving() {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
    }

    deinit { if let observer { NotificationCenter.default.removeObserver(observer) } }
}

extension ProcessInfo.ThermalState {
    var ultranscLevel: ThermalLevel {
        switch self {
        case .nominal: .nominal
        case .fair: .fair
        case .serious: .serious
        case .critical: .critical
        @unknown default: .serious
        }
    }
}

enum DeviceDetails {
    @MainActor
    static var current: RunDevice {
        var info = utsname()
        uname(&info)
        let identifier = Mirror(reflecting: info.machine).children.reduce(into: "") { output, child in
            guard let value = child.value as? Int8, value != 0 else { return }
            output.append(Character(UnicodeScalar(UInt8(value))))
        }
        return RunDevice(
            model: identifier.isEmpty ? UIDevice.current.model : identifier,
            os: "\(UIDevice.current.systemName) \(UIDevice.current.systemVersion)",
            lowPowerMode: ProcessInfo.processInfo.isLowPowerModeEnabled
        )
    }
}
