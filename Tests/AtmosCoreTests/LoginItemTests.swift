import Foundation
import ServiceManagement
import Testing

@testable import AtmosCore

@MainActor
struct LoginItemTests {
    @MainActor private final class FakeService {
        var status: SMAppService.Status
        var calls: [String] = []

        init(_ status: SMAppService.Status) { self.status = status }

        func item(result: SMAppService.Status? = nil, fails: Bool = false) -> LoginItem {
            func change(_ call: String) throws {
                calls.append(call)
                if let result { status = result }
                if fails { throw CocoaError(.featureUnsupported) }
            }
            return LoginItem(
                status: { self.status }, register: { try change("register") },
                unregister: { try change("unregister") })
        }
    }

    @Test func 読み直すだけでは登録も解除もせず今の状態を示して前の案内を消す() {
        let service = FakeService(.notFound)
        let item = service.item()
        item.setEnabled(true)
        #expect(item.changeFailed)
        service.calls = []
        for status: SMAppService.Status in [.notFound, .enabled, .notRegistered, .requiresApproval] {
            service.status = status
            item.refresh()
            #expect(item.isEnabled == (status == .enabled))
            #expect(!item.changeFailed)
        }
        #expect(service.calls.isEmpty)
    }

    @Test(arguments: [true, false], [true, false])
    func 選択どおりになればエラーが出ても案内を出さない(enabled: Bool, fails: Bool) {
        let service = FakeService(enabled ? .notRegistered : .enabled)
        let item = service.item(result: enabled ? .enabled : .notRegistered, fails: fails)
        item.refresh()
        item.setEnabled(enabled)
        #expect(service.calls == [enabled ? "register" : "unregister"])
        #expect(item.isEnabled == enabled)
        #expect(!item.changeFailed)
    }

    @Test(arguments: [(true, SMAppService.Status.requiresApproval), (true, .notFound), (false, .enabled)], [true, false])
    func 選択どおりにならなければ今の状態に戻して案内を出す(change: (Bool, SMAppService.Status), fails: Bool) {
        let (enabled, result) = change
        let service = FakeService(enabled ? .notRegistered : .enabled)
        let item = service.item(result: result, fails: fails)
        item.refresh()
        item.setEnabled(enabled)
        #expect(service.calls == [enabled ? "register" : "unregister"])
        #expect(item.isEnabled == !enabled)
        #expect(item.changeFailed)
    }
}
