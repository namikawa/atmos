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
    private struct State {
        var mayWrite = true
        var transitionStarted = false
    }

    private let state = Mutex(State())

    var mayWrite: Bool { state.withLock { $0.mayWrite } }
    var transitionStarted: Bool { state.withLock { $0.transitionStarted } }

    func beginTransitionStep() -> Bool {
        state.withLock {
            guard $0.mayWrite else { return false }
            $0.transitionStarted = true
            return true
        }
    }

    func finishTransition() {
        state.withLock { $0.transitionStarted = false }
    }

    func stop() {
        state.withLock { $0.mayWrite = false }
    }
}
