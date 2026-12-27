import Foundation
import Testing

@testable import AtmosCore

private let okinawa = Prefecture.all.first { $0.code == "47" }!

extension AppModelTests {
    @Test func 都道府県を保存し復元する() {
        let model = makeModel()
        #expect(model.prefecture == .tokyo)
        for prefecture in Prefecture.all {
            model.setPrefecture(prefecture)
            #expect(defaults.object(forKey: "prefectureCode") as? String == prefecture.code)
            #expect(makeModel().prefecture == prefecture)
        }
    }

    @Test(arguments: [nil, 13, 47, "1", "013", "00", "48", ""] as [(any Sendable)?])
    func 都道府県コードがないか不正なら東京の保存済み天気を使う(code: (any Sendable)?) async {
        defaults.set(code, forKey: "prefectureCode")
        defaults.set(["kind": "snow", "succeededAt": date("12:00:00")] as [String: Any], forKey: "lastWeather")
        gateway.set(MeetingApp.zoom.rawValue, enabled: 1)
        let model = makeModel(completeAssignments, weather: TestWeather(current: nil))
        #expect(model.prefecture == .tokyo)
        model.setPrefecture(.tokyo)
        model.applyNow()
        await model.waitForSwitches()
        #expect(model.selection?.prefecture == .tokyo && model.selection?.weather == .snow)
        #expect(gateway.writes(to: .zoom) == [photo])
    }

    @Test(arguments: [true, false])
    func 自動切替中に場所を変えると天気と予定を更新する(succeeds: Bool) async throws {
        let store = AssignmentStore(defaults: defaults)
        let clock = TestClock(date("17:00:00"))
        let weather = ControlledWeather()
        var calls = weather.calls.makeAsyncIterator()
        gateway.set(MeetingApp.zoom.rawValue, enabled: 1)
        let model = makeModel(completeAssignments, weather: weather, now: { clock.now })
        model.enableAutoSwitch()
        try #require(await calls.next()).finish(.clear)
        await model.waitForSwitches()
        #expect(model.hasWarning && model.jmaUnavailable)
        #expect(model.nextSwitch(after: clock.now) != nil)

        clock.now = date("17:26:00")
        model.setPrefecture(okinawa)
        let call = try #require(await calls.next())
        #expect(call.prefecture == okinawa && !call.waitsForConnectivity)
        #expect(store.lastWeather == nil && !model.hasWarning && !model.jmaUnavailable)
        #expect(!model.weatherUnavailable && model.nextSwitch(after: clock.now) == nil)
        #expect(model.nextScheduledAt == date("17:55:00"))
        #expect(model.nextWeatherCheck(after: clock.now) == date("17:55:00"))
        let restored = makeModel(completeAssignments)
        #expect(restored.prefecture == okinawa && restored.nextSwitch(after: clock.now) == nil)
        #expect(model.selection?.prefecture == .tokyo)

        call.finish(succeeds ? .snow : nil, at: clock.now)
        await model.waitForSwitches()
        #expect(model.selection?.prefecture == (succeeds ? okinawa : .tokyo))
        #expect(gateway.writes(to: .zoom) == (succeeds ? [otherPhoto, photo] : [otherPhoto]))
        #expect(model.nextSwitch(after: clock.now)?.at == (succeeds ? date("18:25:00") : nil))
        #expect(model.warningMessages == (succeeds ? [] : ["天気を取得できません"]))
        #expect(store.lastWeather?.kind == (succeeds ? .snow : nil))
    }

    @Test(arguments: [true, false], [nil, .snow] as [CurrentWeather?])
    func 取得中に場所を変えると応答時の選択で結果を扱い変更は一回にまとめる(returns: Bool, current: CurrentWeather?) async throws {
        let weather = ControlledWeather()
        var calls = weather.calls.makeAsyncIterator()
        gateway.set(MeetingApp.zoom.rawValue, enabled: 1)
        let model = makeModel(completeAssignments, weather: weather)
        model.enableAutoSwitch()
        let first = try #require(await calls.next())
        #expect(first.prefecture == .tokyo)
        model.setPrefecture(try #require(Prefecture.all.first { $0.code == "01" }))
        let latest = returns ? .tokyo : okinawa
        model.setPrefecture(latest)
        first.finish(current)

        let next = try #require(await calls.next())
        #expect(next.prefecture == latest)
        #expect(model.selection?.weather == (returns && current != nil ? .snow : nil))
        #expect(model.jmaUnavailable == returns)
        #expect(model.weatherUnavailable == (returns && current == nil))
        #expect(AssignmentStore(defaults: defaults).lastWeather?.kind == (returns && current != nil ? .snow : nil))
        next.finish(.clear)
        await model.waitForSwitches()
        #expect(weather.count == 2 && model.selection?.prefecture == latest)
    }

    @Test(arguments: [true, false])
    func 写真の確認中に場所を変えても四アプリの反映を終えてから新しい場所で反映する(savedFirst: Bool) async throws {
        let store = AssignmentStore(defaults: defaults)
        store.mode = .auto
        if savedFirst { store.lastWeather = .init(kind: .clear, succeededAt: date("17:00:00")) }
        let weather = ControlledWeather()
        var calls = weather.calls.makeAsyncIterator()
        let (blocked, signal) = AsyncStream<Void>.makeStream()
        var reads = blocked.makeAsyncIterator()
        let release = DispatchSemaphore(value: 0)
        gateway.beforeRead = { key in
            if key == probeKey {
                signal.yield()
                release.wait()
            }
        }
        for app in MeetingApp.allCases { gateway.set(app.rawValue, enabled: 1) }
        let model = makeModel(completeAssignments, weather: weather, now: { date("17:00:00") })
        if savedFirst { model.wake() } else {
            model.applyNow()
            try #require(await calls.next()).finish(.clear, at: date("17:00:00"))
        }
        _ = await reads.next()
        model.setPrefecture(okinawa)
        release.signal()

        let next = try #require(await calls.next())
        gateway.beforeRead = nil
        #expect(next.prefecture == okinawa && !next.waitsForConnectivity)
        #expect(model.selection?.prefecture == .tokyo)
        for app in MeetingApp.allCases { #expect(gateway.writes(to: app) == [otherPhoto]) }
        next.finish(.snow, at: date("17:00:00"))
        await model.waitForSwitches()
        #expect(weather.count == (savedFirst ? 1 : 2) && model.selection?.prefecture == okinawa)
        for app in MeetingApp.allCases { #expect(gateway.writes(to: app) == [otherPhoto, photo]) }
    }

    @Test(arguments: [true, false])
    func 一時停止中の場所変更は取得も反映も始めず手動の取得待ちなら結果を捨てる(fetching: Bool) async throws {
        let store = AssignmentStore(defaults: defaults)
        store.lastWeather = .init(kind: .clear, succeededAt: date("12:00:00"))
        let weather = ControlledWeather()
        var calls = weather.calls.makeAsyncIterator()
        let model = makeModel(completeAssignments, weather: weather)
        if fetching {
            model.applyNow()
            let call = try #require(await calls.next())
            model.setPrefecture(okinawa)
            call.finish(.snow)
        } else {
            model.setPrefecture(okinawa)
        }
        await model.waitForSwitches()

        #expect(store.prefecture == okinawa && store.lastWeather == nil)
        #expect(weather.count == (fetching ? 1 : 0) && gateway.writes.isEmpty)
        #expect(!model.weatherUnavailable && !model.hasWarning && !model.jmaUnavailable)
    }

    @Test(arguments: [true, false], [true, false])
    func 場所を変えるとカメラの保留を解き選択中の場所の天気が取れたときだけ保留する(blocks: Bool, succeeds: Bool) async throws {
        let store = AssignmentStore(defaults: defaults)
        store.mode = .auto
        store.deferWhileCameraInUse = true
        store.lastWeather = .init(kind: .clear, succeededAt: date("12:00:00"))
        let (blocked, signal) = AsyncStream<Void>.makeStream()
        var reads = blocked.makeAsyncIterator()
        let release = DispatchSemaphore(value: 0)
        let camera = FakeCamera(inUse: true) { _ in
            if blocks {
                signal.yield()
                release.wait()
            }
        }
        let weather = ControlledWeather()
        var calls = weather.calls.makeAsyncIterator()
        gateway.set(MeetingApp.zoom.rawValue, enabled: 1)
        let model = makeModel(completeAssignments, weather: weather, camera: camera)
        model.start()
        if blocks { _ = await reads.next() } else {
            try #require(await calls.next()).finish(.clear)
            await model.waitForSwitches()
            #expect(model.isWaitingForCamera)
        }

        model.setPrefecture(okinawa)
        #expect(!model.isWaitingForCamera)
        release.signal()
        let call = try #require(await calls.next())
        #expect(call.prefecture == okinawa && !model.isWaitingForCamera)
        call.finish(succeeds ? .snow : nil)
        await model.waitForSwitches()
        await model.waitForCameraReview()
        #expect(model.isWaitingForCamera == succeeds)
        #expect(gateway.writes(to: .zoom).isEmpty)
    }

    @Test func 自動の切替時刻は場所に従い指定時刻は場所にかかわらず保つ() async throws {
        let store = AssignmentStore(defaults: defaults)
        store.mode = .auto
        let time = date("12:00:00")
        let weather = ControlledWeather()
        var calls = weather.calls.makeAsyncIterator()
        let model = makeModel(completeAssignments, weather: weather, now: { time })
        #expect(model.switchTimes(at: time) == SwitchTimes(day: 355, evening: 925, night: 1015))
        model.startCustomSwitchTimes()
        let custom = try #require(model.customSwitchTimes)
        model.setPrefecture(okinawa)
        let call = try #require(await calls.next())
        #expect(call.prefecture == okinawa && model.switchTimes(at: time) == custom)
        call.finish(.clear)
        await model.waitForSwitches()
        model.useAutomaticSwitchTimes()
        await model.waitForSwitches()
        #expect(model.switchTimes(at: time) == SwitchTimes(day: 355, evening: 1015, night: 1105))
        #expect(weather.count == 1)
    }
}
