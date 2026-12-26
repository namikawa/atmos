import Foundation
import Synchronization

public enum SwitchMode: String {
    case paused, auto
}

struct SwitchRequest {
    var scheduledAt: Date?
    var fetchWeather = true
    var useSavedFirst = false
    var checkAtStartup = false
    var isManual = false

    mutating func merge(_ newer: Self) {
        scheduledAt = newer.scheduledAt
        fetchWeather = fetchWeather || newer.fetchWeather
        useSavedFirst = useSavedFirst || newer.useSavedFirst
        checkAtStartup = checkAtStartup || newer.checkAtStartup
        isManual = isManual || newer.isManual
    }
}

final class SwitchPermission: Sendable {
    private let allowed = Mutex(true)

    var mayWrite: Bool { allowed.withLock { $0 } }

    func stop() {
        allowed.withLock { $0 = false }
    }
}
