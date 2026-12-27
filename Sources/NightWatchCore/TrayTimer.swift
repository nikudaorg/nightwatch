import Foundation

/// Whole-second value keeps status-bar rendering independent of the 100 ms
/// enforcement loop. This timer never creates a floating window or changes color.
public struct TrayTimer: Equatable, Sendable {
    public let name: String
    public let seconds: Int
    public init(name: String, remaining: TimeInterval) {
        self.name = name
        seconds = remaining.isFinite && remaining < Double(Int.max / 2) ? Int(max(0, ceil(remaining))) : 0
    }
    public var clock: String { String(format: "%02d:%02d", seconds / 60, seconds % 60) }
    public var title: String { " " + clock }
    public var tooltip: String { "NightWatch · \(name) — \(clock). Нажмите, чтобы открыть NightWatch." }
}
