import Foundation

public enum BrowserIssue: Equatable, Sendable {
    case taskWindowUnavailable
    case windowControlUnavailable

    public var message: String {
        switch self {
        case .taskWindowUnavailable:
            return "Не удалось подтвердить окно задач Chrome. Если страница ещё загружается, подождите или нажмите «Открыть задачи» повторно."
        case .windowControlUnavailable:
            return "Chrome не разрешил свернуть другое окно. Можно пропустить утренний этап через NightWatch."
        }
    }
}

/// Re-evaluate health on every observation. A past timeout must not remain an
/// error after a valid document is found, and a single slow AX read is not failure.
public struct BrowserHealth: Sendable {
    public private(set) var issue: BrowserIssue?
    private var missingSince: TimeInterval?
    public init() {}

    @discardableResult
    public mutating func observe(at uptime: TimeInterval, verified: Bool, loading: Bool,
                                 windowControlFailed: Bool) -> BrowserIssue? {
        if windowControlFailed {
            issue = .windowControlUnavailable
        } else if verified || loading {
            missingSince = nil
            issue = nil
        } else {
            if missingSince == nil { missingSince = uptime }
            issue = uptime - missingSince! >= 2 ? .taskWindowUnavailable : nil
        }
        return issue
    }
}
