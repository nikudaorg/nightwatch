import Foundation
import NightWatchCore

struct RuntimeStatus: Encodable {
    let version: String
    let sourceRevision: String
    let phase: String
    let scheduleRequested: Bool
    let accessibilityGranted: Bool
    let enforcementActive: Bool
    let interactive: Bool
    let privatePageConfigured: Bool
    let chromeTaskWindowVerified: Bool
    let morningError: String?
    let safetyError: String?
    let updatedAt: Date
}
