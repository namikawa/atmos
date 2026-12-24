import Foundation
import Testing

@testable import AtmosCore

@MainActor
final class AppModelTests {
    let gateway = FakeGateway()
    // 名前だけの suite は、消しても空の plist が ~/Library/Preferences に残るので、一時フォルダに置く。
    let directory = FileManager.default.temporaryDirectory.appending(path: "atmos-tests-\(UUID().uuidString)")
    let defaults: UserDefaults

    init() throws {
        defaults = try #require(UserDefaults(suiteName: directory.appending(path: "settings").path))
    }

    isolated deinit {
        defaults.removePersistentDomain(forName: directory.appending(path: "settings").path)
        try? FileManager.default.removeItem(at: directory)
    }

    func makeModel(
        _ bookmarks: [Slot: Data] = [:], weather: any WeatherFetching = TestWeather(),
        now: @escaping @Sendable () -> Date = { date("12:00:00") }
    ) -> AppModel {
        AssignmentStore(defaults: defaults).save(bookmarks)
        let settings = BackgroundSettings(appIdentifier: testAppIdentifier, gateway: gateway)
        return AppModel(settings: settings, defaults: defaults, weatherClient: weather, now: now)
    }

    @Test func 割り当てはバイト列のまま保存し未設定の枠は省く() {
        let store = AssignmentStore(defaults: defaults)
        #expect(store.load().isEmpty)

        store.save([.dayCloudOrRain: photo, .nightSnow: otherPhoto])
        #expect(store.load() == [.dayCloudOrRain: photo, .nightSnow: otherPhoto])
        #expect(
            defaults.dictionary(forKey: "bookmarks") as? [String: Data]
                == ["day.cloudOrRain": photo, "night.snow": otherPhoto])
    }

    @Test func 確定で保存するのは表示した候補() async {
        gateway.set(photoBooth, enabled: 1, bookmark: photo)
        let model = makeModel()
        await model.capture(for: .dayClear)
        #expect(model.candidate?.slot == .dayClear)
        #expect(!model.isAssigned(.dayClear))

        gateway.set(photoBooth, enabled: 1, bookmark: otherPhoto)
        model.confirmCandidate()

        #expect(model.candidate == nil)
        #expect(model.thumbnails[.dayClear] != nil)
        #expect(AssignmentStore(defaults: defaults).load() == [.dayClear: photo])
        #expect(gateway.writes.allSatisfy { $0.key == probeKey })
    }

    @Test func 取り消しと点検の失敗では元の割り当てを保つ() async {
        gateway.set(photoBooth, enabled: 1, bookmark: otherPhoto)
        let model = makeModel([.dayClear: photo])
        await model.capture(for: .dayClear)
        model.cancelCandidate()
        model.confirmCandidate()
        #expect(model.bookmarks == [.dayClear: photo])

        gateway.hasImage = false
        await model.capture(for: .dayClear)
        #expect(model.candidate == nil)
        #expect(model.captureNotice?.message == "写真を取得できません")
        model.confirmCandidate()
        #expect(AssignmentStore(defaults: defaults).load() == [.dayClear: photo])
    }

    @Test func PhotoBoothがオフか写真がなければ案内する() async {
        let model = makeModel()
        let states: [(Any?, Any?)] = [(nil, photo), (0, photo), (1, nil), (1, Data())]
        for (enabled, bookmark) in states {
            gateway.set(photoBooth, enabled: enabled, bookmark: bookmark)
            await model.capture(for: .nightClear)
            #expect(model.candidate == nil)
            #expect(model.captureNotice?.message.contains("Photo Booth") == true)
        }
        #expect(gateway.writes.isEmpty)
    }

    @Test func 起動時は全枠を点検するだけでアプリを変えない() async {
        for app in MeetingApp.allCases {
            gateway.set(app.rawValue, enabled: 1, bookmark: otherPhoto)
        }
        let model = makeModel([.dayClear: photo, .nightSnow: otherPhoto])
        model.start()
        await model.waitForSwitches()
        #expect(Set(model.thumbnails.keys) == [.dayClear, .nightSnow])
        #expect(gateway.writes.map(\.data) == [photo, nil, otherPhoto, nil])
        #expect(gateway.writes.allSatisfy { $0.key == probeKey })
    }

    @Test func 写真を取得できなければどのアプリも変えず枠に警告する() async {
        for app in MeetingApp.allCases {
            gateway.set(app.rawValue, enabled: 1, bookmark: otherPhoto)
        }
        let model = makeModel(completeAssignments, weather: TestWeather(current: .snow))
        gateway.hasImage = false
        model.applyNow()
        await model.waitForSwitches()
        #expect(model.unusableSlots == [.daySnow])
        #expect(model.results.isEmpty)
        #expect(gateway.writes.allSatisfy { $0.key == probeKey })

        gateway.hasImage = true
        model.applyNow()
        await model.waitForSwitches()
        #expect(model.unusableSlots.isEmpty)
        #expect(model.results.count == 4)
    }

    @Test func 枠がそろうまで自動切替も今すぐ反映もできない() async {
        let model = makeModel([.dayClear: photo])
        model.enableAutoSwitch()
        model.applyNow()
        await model.waitForSwitches()
        #expect(model.mode == .paused)
        #expect(gateway.writes.isEmpty)
    }

    @Test func 自動切替中に空いた枠があれば警告する() {
        let store = AssignmentStore(defaults: defaults)
        store.mode = .auto
        #expect(!makeModel(completeAssignments).hasWarning)

        let model = makeModel([.dayClear: photo])
        #expect(model.warningMessages == ["残りの枠に写真を割り当ててください"])
        #expect(model.hasWarning)
        model.pause()
        #expect(!model.hasWarning)
    }
}
