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
        now: @escaping @Sendable () -> Date = { date("12:00:00") },
        registration: BackgroundRegistration = .system, camera: FakeCamera = FakeCamera(),
        cameraStopDelay: @escaping @MainActor () async -> Void = {}
    ) -> AppModel {
        AssignmentStore(defaults: defaults).save(bookmarks)
        let settings = BackgroundSettings(appIdentifier: testAppIdentifier, gateway: gateway)
        return AppModel(
            settings: settings, defaults: defaults, weatherClient: weather, now: now, registration: registration,
            camera: camera, cameraStopDelay: cameraStopDelay)
    }

    @Test func 割り当てはバイト列のまま保存し未設定の枠は省く() {
        let store = AssignmentStore(defaults: defaults)
        #expect(store.load().isEmpty)

        let bookmarks = [
            Slot(.day, .cloudOrRain): photo, Slot(.evening, .clear): otherPhoto, Slot(.night, .snow): otherPhoto,
        ]
        store.save(bookmarks)
        #expect(store.load() == bookmarks)
        #expect(
            defaults.dictionary(forKey: "bookmarks") as? [String: Data]
                == ["day.cloudOrRain": photo, "evening.clear": otherPhoto, "night.snow": otherPhoto])
    }

    @Test func 確定で保存するのは表示した候補() async {
        gateway.set(photoBooth, enabled: 1, bookmark: photo)
        let model = makeModel()
        await model.capture(for: Slot(.day, .clear))
        #expect(model.candidate?.slot == Slot(.day, .clear))
        #expect(!model.isAssigned(Slot(.day, .clear)))

        gateway.set(photoBooth, enabled: 1, bookmark: otherPhoto)
        model.confirmCandidate()

        #expect(model.candidate == nil)
        #expect(model.thumbnails[Slot(.day, .clear)] != nil)
        #expect(AssignmentStore(defaults: defaults).load() == [Slot(.day, .clear): photo])
        #expect(gateway.writes.allSatisfy { $0.key == probeKey })
    }

    @Test func 取り消しと点検の失敗では元の割り当てを保つ() async {
        gateway.set(photoBooth, enabled: 1, bookmark: otherPhoto)
        let model = makeModel([Slot(.day, .clear): photo])
        await model.capture(for: Slot(.day, .clear))
        model.cancelCandidate()
        model.confirmCandidate()
        #expect(model.bookmarks == [Slot(.day, .clear): photo])

        gateway.hasImage = false
        await model.capture(for: Slot(.day, .clear))
        #expect(model.candidate == nil)
        #expect(model.captureNotice?.message == "写真を取得できません")
        model.confirmCandidate()
        #expect(AssignmentStore(defaults: defaults).load() == [Slot(.day, .clear): photo])
    }

    @Test func PhotoBoothがオフか写真がなければ案内する() async {
        let model = makeModel()
        let states: [(Any?, Any?)] = [(nil, photo), (0, photo), (1, nil), (1, Data())]
        for (enabled, bookmark) in states {
            gateway.set(photoBooth, enabled: enabled, bookmark: bookmark)
            await model.capture(for: Slot(.night, .clear))
            #expect(model.candidate == nil)
            #expect(model.captureNotice?.message.contains("Photo Booth") == true)
        }
        #expect(gateway.writes.isEmpty)
    }

    @Test func 起動時は全枠を点検するだけでアプリを変えない() async {
        for app in MeetingApp.allCases {
            gateway.set(app.rawValue, enabled: 1, bookmark: otherPhoto)
        }
        let model = makeModel([Slot(.day, .clear): photo, Slot(.night, .snow): otherPhoto])
        model.start()
        await model.waitForSwitches()
        #expect(Set(model.thumbnails.keys) == [Slot(.day, .clear), Slot(.night, .snow)])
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
        #expect(model.unusableSlots == [Slot(.day, .snow)])
        #expect(model.results.isEmpty)
        #expect(gateway.writes.allSatisfy { $0.key == probeKey })

        gateway.hasImage = true
        model.applyNow()
        await model.waitForSwitches()
        #expect(model.unusableSlots.isEmpty)
        #expect(model.results.count == 4)
    }

    @Test(arguments: [false, true])
    func 昼と夜の枠がそろうまで自動切替も今すぐ反映もできない(sixAssigned: Bool) async {
        let bookmarks = sixAssigned
            ? Dictionary(uniqueKeysWithValues: Slot.allCases.filter { $0.timeOfDay != .night }.map { ($0, photo) })
            : [Slot(.day, .clear): photo]
        let model = makeModel(bookmarks)
        model.enableAutoSwitch()
        model.applyNow()
        await model.waitForSwitches()
        #expect(model.mode == .paused)
        #expect(gateway.writes.isEmpty)

        defaults.set("auto", forKey: "mode")
        #expect(makeModel(bookmarks).warningMessages == ["昼と夜の空いている枠に写真を割り当ててください"])
    }

    @Test func 自動切替中に空いた枠があれば警告する() {
        let store = AssignmentStore(defaults: defaults)
        store.mode = .auto
        #expect(!makeModel(completeAssignments).hasWarning)

        let model = makeModel([Slot(.day, .clear): photo])
        #expect(model.warningMessages == ["昼と夜の空いている枠に写真を割り当ててください"])
        #expect(model.hasWarning)
        model.pause()
        #expect(!model.hasWarning)
    }

    @Test func 夕方が空でも昼と夜がそろえば警告なしで自動切替を始める() async {
        gateway.set(MeetingApp.zoom.rawValue, enabled: 1)
        let model = makeModel(completeAssignments)
        model.enableAutoSwitch()
        await model.waitForSwitches()

        #expect(model.mode == .auto)
        #expect(gateway.writes(to: .zoom) == [photo])
        #expect(!model.hasWarning)
    }

    @Test(arguments: [false, true])
    func 夕方は割り当てがあれば使い空なら同じ天気の昼を使う(assigned: Bool) async {
        let evening = Slot(.evening, .cloudOrRain)
        let day = Slot(.day, .cloudOrRain)
        var bookmarks = completeAssignments
        bookmarks[evening] = assigned ? otherPhoto : nil
        gateway.set(MeetingApp.zoom.rawValue, enabled: 1)
        let model = makeModel(bookmarks, weather: TestWeather(current: .cloud), now: { date("15:25:00") })

        model.applyNow()
        await model.waitForSwitches()

        let selected = assigned ? evening : day
        #expect(gateway.writes(to: .zoom) == [assigned ? otherPhoto : photo])
        #expect(Set(model.thumbnails.keys) == [selected])
        #expect(model.selection?.slot == selected)
        #expect(model.selection?.thumbnail === model.thumbnails[selected])
        #expect(!model.hasWarning)
    }

    @Test func 夕方に割り当てた写真が使えなければどのアプリも変えない() async {
        let evening = Slot(.evening, .clear)
        var bookmarks = completeAssignments
        bookmarks[evening] = otherPhoto
        for app in MeetingApp.allCases { gateway.set(app.rawValue, enabled: 1) }
        gateway.unavailablePhotos = [otherPhoto]
        let model = makeModel(bookmarks, now: { date("15:25:00") })

        model.applyNow()
        await model.waitForSwitches()

        #expect(gateway.writes.allSatisfy { $0.key == probeKey })
        #expect(gateway.writes.map(\.data) == [otherPhoto, nil])
        #expect(model.results.isEmpty)
        #expect(model.unusableSlots == [evening])
        #expect(model.warningMessages == ["夕方・晴れの写真を取得できません。割り当て直してください"])
    }

    @Test(arguments: [false, true])
    func 一時停止中に夕方を空に戻すと枠の表示と案内が消える(unusable: Bool) async {
        let evening = Slot(.evening, .clear)
        var bookmarks = completeAssignments
        let eveningPhoto = Data([7, 8, 9])
        bookmarks[evening] = eveningPhoto
        if unusable {
            gateway.unavailablePhotos = [eveningPhoto]
            gateway.set(photoBooth, enabled: 1, bookmark: eveningPhoto)
        }
        gateway.set(MeetingApp.zoom.rawValue, enabled: 1)
        let model = makeModel(bookmarks, now: { date("15:25:00") })
        await model.checkAssignedPhotos()
        await model.capture(for: evening)
        #expect((model.thumbnails[evening] == nil) == unusable)
        #expect(model.unusableSlots.contains(evening) == unusable)
        #expect(model.captureNotice?.slot == evening)
        let writesBefore = gateway.writes.count

        model.clearEveningPhoto(for: Slot(.day, .clear))
        model.clearEveningPhoto(for: Slot(.night, .clear))
        model.clearEveningPhoto(for: evening)
        await model.waitForSwitches()

        #expect(AssignmentStore(defaults: defaults).load() == completeAssignments)
        #expect(!model.isAssigned(evening))
        #expect(model.thumbnails[evening] == nil)
        #expect(model.unusableSlots.isEmpty)
        #expect(!model.hasWarning)
        #expect(model.captureNotice == nil)
        #expect(gateway.writes.count == writesBefore)
    }
}
