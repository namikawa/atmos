import Observation
import ServiceManagement

@MainActor @Observable
public final class LoginItem {
    public private(set) var isEnabled = false
    public private(set) var changeFailed = false

    private let status: () -> SMAppService.Status
    private let register: () throws -> Void
    private let unregister: () throws -> Void

    public convenience init() {
        self.init(
            status: { SMAppService.mainApp.status },
            register: { try SMAppService.mainApp.register() },
            unregister: { try SMAppService.mainApp.unregister() })
    }

    init(
        status: @escaping () -> SMAppService.Status, register: @escaping () throws -> Void,
        unregister: @escaping () throws -> Void
    ) {
        self.status = status
        self.register = register
        self.unregister = unregister
    }

    public func refresh() {
        isEnabled = status() == .enabled
        changeFailed = false
    }

    public func setEnabled(_ enabled: Bool) {
        // エラーが出ても選択どおりになっていることがあるので、読み直した状態だけで判断する。
        try? enabled ? register() : unregister()
        refresh()
        changeFailed = isEnabled != enabled
    }
}
