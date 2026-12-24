import Foundation
import Synchronization
import Testing

@testable import AtmosCore

let completeAssignments = Dictionary(
    uniqueKeysWithValues: Slot.allCases.map {
        ($0, $0.rawValue.hasPrefix("day.") ? photo : otherPhoto)
    })

struct TestWeather: WeatherFetching {
    var current: CurrentWeather? = .clear
    var forecast: JMAForecast?

    func fetch(waitForConnectivity: Bool) async -> WeatherResponse {
        .init(observation: current.map { .init(weather: $0, receivedAt: date("12:00:00")) }, forecast: forecast)
    }
}

@MainActor
final class ControlledWeather: WeatherFetching {
    struct Call: Sendable {
        let waitsForConnectivity: Bool
        let reply: CheckedContinuation<WeatherResponse, Never>

        func finish(_ current: CurrentWeather? = nil, at time: Date = date("12:00:00")) {
            reply.resume(returning: .init(observation: current.map { .init(weather: $0, receivedAt: time) }))
        }
    }

    private let stream = AsyncStream<Call>.makeStream()
    var calls: AsyncStream<Call> { stream.stream }
    private(set) var count = 0

    func fetch(waitForConnectivity: Bool) async -> WeatherResponse {
        count += 1
        return await withCheckedContinuation {
            stream.continuation.yield(Call(waitsForConnectivity: waitForConnectivity, reply: $0))
        }
    }
}

final class TestClock: Sendable {
    private let time: Mutex<Date>

    init(_ time: Date) { self.time = Mutex(time) }

    var now: Date {
        get { time.withLock { $0 } }
        set { time.withLock { $0 = newValue } }
    }
}

extension AppModelTests {
    @Test func 気象庁だけ失敗しても現在の天気で適用し時刻を保存する() async {
        gateway.set(MeetingApp.zoom.rawValue, enabled: 1)
        let model = makeModel(completeAssignments)
        model.applyNow()
        await model.waitForSwitches()

        #expect(model.mode == .paused)
        #expect(model.jmaUnavailable)
        #expect(gateway.writes(to: .zoom) == [photo])
        #expect(model.selection?.weather == .clear)
        #expect(model.selection?.usesSavedWeather == false)
        #expect(AssignmentStore(defaults: defaults).lastWeather == .init(kind: .clear, succeededAt: date("12:00:00")))
    }

    @Test(arguments: [true, false])
    func 取得に失敗したら保存済みの天気で昼夜を替える(saved: Bool) async {
        let store = AssignmentStore(defaults: defaults)
        if saved { store.lastWeather = .init(kind: .cloudOrRain, succeededAt: date("12:00:00")) }
        gateway.set(MeetingApp.zoom.rawValue, enabled: 1, bookmark: photo)
        let forecast = JMAForecast(
            firstAreaCode: "130010", reportDateTime: date("17:55:00"),
            areaTimeSeries: .init(timeDefines: [.init(dateTime: date("18:00:00"), duration: "PT3H")], weather: ["雪"]))
        let model = makeModel(
            completeAssignments, weather: TestWeather(current: nil, forecast: forecast), now: { date("17:55:00") })
        model.applyNow()
        await model.waitForSwitches()

        #expect(gateway.writes(to: .zoom) == (saved ? [otherPhoto] : []))
        #expect(model.selection?.slot == (saved ? .nightCloudOrRain : nil))
        #expect(model.selection?.usesSavedWeather == (saved ? true : nil))
        #expect(store.lastWeather?.succeededAt == (saved ? date("12:00:00") : nil))
        #expect(!model.jmaUnavailable)
        #expect(model.weatherUnavailable == !saved)
        #expect(!model.hasWarning)
    }

    @Test(arguments: [true, false], [(true, true), (true, false), (false, true), (false, false)])
    func 起動と復帰は保存値を先に使い取得成功時だけ改めて選ぶ(
        startup: Bool, scenario: (Bool, Bool)
    ) async throws {
        let (saved, succeeds) = scenario
        let store = AssignmentStore(defaults: defaults)
        store.mode = .auto
        if saved { store.lastWeather = .init(kind: .clear, succeededAt: date("12:00:00")) }
        gateway.set(MeetingApp.zoom.rawValue, enabled: 1)
        let weather = ControlledWeather()
        var calls = weather.calls.makeAsyncIterator()
        let clock = TestClock(date("17:54:59"))
        let model = makeModel(completeAssignments, weather: weather, now: { clock.now })

        if startup { model.start() } else { model.wake() }
        let call = try #require(await calls.next())
        #expect(call.waitsForConnectivity)
        #expect(gateway.writes(to: .zoom) == (saved ? [photo] : []))
        #expect(model.selection?.usesSavedWeather == (saved ? true : nil))
        clock.now = date("17:55:00")
        call.finish(succeeds ? .snow : nil, at: date("17:55:00"))
        await model.waitForSwitches()

        #expect(gateway.writes(to: .zoom) == ((saved ? [photo] : []) + (succeeds ? [otherPhoto] : [])))
        #expect(model.selection?.slot == (succeeds ? .nightSnow : saved ? .dayClear : nil))
        #expect(store.lastWeather?.kind == (succeeds ? .snow : saved ? .clear : nil))
    }

    @Test func 復帰や時計変更で次の定時を計算し直す() async {
        let clock = TestClock(date("12:13:00"))
        let store = AssignmentStore(defaults: defaults)
        store.mode = .auto
        let model = makeModel(completeAssignments, now: { clock.now })
        model.clockChanged()
        #expect(model.nextScheduledAt == date("12:25:00"))
        clock.now = date("14:38:00")
        model.wake()
        await model.waitForSwitches()
        #expect(model.nextScheduledAt == date("14:55:00"))
        clock.now = date("09:26:00")
        model.clockChanged()
        #expect(model.nextScheduledAt == date("09:55:00"))
    }

    @Test func 繰り返しのきっかけは復帰を引き継ぎ一度にまとまる() async throws {
        let weather = ControlledWeather()
        var calls = weather.calls.makeAsyncIterator()
        let model = makeModel(completeAssignments, weather: weather)
        model.enableAutoSwitch()
        let first = try #require(await calls.next())
        #expect(!first.waitsForConnectivity)
        model.applyNow()
        model.wake()
        model.scheduled(at: date("12:25:00"))
        model.applyNow()
        first.finish(.clear)

        let second = try #require(await calls.next())
        #expect(second.waitsForConnectivity)
        #expect(model.selection?.usesSavedWeather == true)
        second.finish(.snow)
        await model.waitForSwitches()
        #expect(weather.count == 2)
        #expect(model.selection?.slot == .daySnow)
    }

    @Test func 結果を一件ずつ表示し停止後の書き込みとやり直しを取り消す() async throws {
        let weather = ControlledWeather()
        var calls = weather.calls.makeAsyncIterator()
        let (blocked, signal) = AsyncStream<Void>.makeStream()
        var reads = blocked.makeAsyncIterator()
        let release = DispatchSemaphore(value: 0)
        gateway.beforeRead = { key in
            if key == SettingKey.enabled(MeetingApp.chrome.rawValue) {
                signal.yield()
                release.wait()
            }
        }
        for app in MeetingApp.allCases { gateway.set(app.rawValue, enabled: 1) }

        let model = makeModel(completeAssignments, weather: weather)
        model.enableAutoSwitch()
        let call = try #require(await calls.next())
        model.scheduled(at: date("12:25:00"))
        #expect(!model.hasWarning)
        call.finish(.clear)
        _ = await reads.next()

        #expect(model.results[.zoom] == AppResult(status: .applied, checkedAt: date("12:00:00")))
        #expect(model.results.count == 1)
        model.scheduled(at: date("12:55:00"))
        #expect(model.warningMessages.contains { $0.contains("起動し直して") })
        model.pause()
        release.signal()
        await model.waitForSwitches()

        #expect(weather.count == 1)
        #expect(model.mode == .paused)
        #expect(AssignmentStore(defaults: defaults).mode == .paused)
        #expect(model.results.count == 1)
        #expect(!model.hasWarning)
        #expect(gateway.writes(to: .chrome).isEmpty)
        #expect(gateway.writes(to: .teams).isEmpty)
        #expect(gateway.writes(to: .slack).isEmpty)
    }

    @Test func 天気の警告は最初の失敗後と保存から二時間後に付き停止か取得で消える() async throws {
        let weather = ControlledWeather()
        var calls = weather.calls.makeAsyncIterator()
        let clock = TestClock(date("12:00:00"))
        gateway.set(MeetingApp.zoom.rawValue, enabled: 0)
        let model = makeModel(completeAssignments, weather: weather, now: { clock.now })
        model.enableAutoSwitch()
        let first = try #require(await calls.next())
        #expect(!model.hasWarning)
        first.finish()
        await model.waitForSwitches()
        #expect(model.hasWarning)

        model.applyNow()
        try #require(await calls.next()).finish(.clear)
        await model.waitForSwitches()
        #expect(!model.hasWarning)

        clock.now = date("13:59:59")
        model.clockChanged()
        #expect(!model.hasWarning)
        clock.now = date("14:00:00")
        model.clockChanged()
        #expect(model.hasWarning)
        model.pause()
        #expect(!model.hasWarning)
    }

    @Test func 警告は該当する枠とアプリの次の結果で解消する() async {
        let model = makeModel(completeAssignments)
        model.applyNow()
        await model.waitForSwitches()
        #expect(model.warningMessages.contains { $0.contains("4 アプリ") })
        gateway.set(MeetingApp.zoom.rawValue, enabled: 0)
        gateway.set(MeetingApp.chrome.rawValue, enabled: 1)
        gateway.stuckKeys = [SettingKey.bookmark(MeetingApp.chrome.rawValue)]
        model.applyNow()
        await model.waitForSwitches()
        #expect(model.warningMessages.isEmpty)
        #expect(model.hasWarning)

        gateway.hasImage = false
        await model.checkAssignedPhotos()
        #expect(model.unusableSlots.count == 6)
        gateway.hasImage = true
        model.applyNow()
        await model.waitForSwitches()
        #expect(model.unusableSlots.count == 5)
        #expect(model.results[.chrome]?.status == .failed("書き込んだ写真が反映されていません"))

        await model.checkAssignedPhotos()
        #expect(model.unusableSlots.isEmpty)
        #expect(model.hasWarning)
        gateway.stuckKeys = []
        model.applyNow()
        await model.waitForSwitches()
        #expect(!model.hasWarning)
    }

    @Test func 自動切替中の再割り当てでは適用した写真の表示を次回まで保つ() async throws {
        let weather = ControlledWeather()
        var calls = weather.calls.makeAsyncIterator()
        let model = makeModel(completeAssignments, weather: weather)
        model.enableAutoSwitch()
        try #require(await calls.next()).finish(.clear)
        await model.waitForSwitches()
        let thumbnail = try #require(model.selection?.thumbnail)

        gateway.set(photoBooth, enabled: 1, bookmark: otherPhoto)
        await model.capture(for: .dayClear)
        model.confirmCandidate()
        #expect(model.bookmarks[.dayClear] == otherPhoto)
        #expect(model.thumbnails[.dayClear] !== thumbnail)
        #expect(model.selection?.thumbnail === thumbnail)

        try #require(await calls.next()).finish(.clear)
        await model.waitForSwitches()
        #expect(model.selection?.thumbnail !== thumbnail)
    }

    @Test func モードと天気を復元し壊れた設定は無いものとする() {
        let store = AssignmentStore(defaults: defaults)
        store.mode = .auto
        store.lastWeather = .init(kind: .snow, succeededAt: date("12:00:00"))
        let model = makeModel([.dayClear: photo])
        #expect(model.mode == .auto)
        #expect(store.lastWeather == .init(kind: .snow, succeededAt: date("12:00:00")))

        defaults.set("unknown", forKey: "mode")
        for value: [String: Any] in [
            ["kind": "unknown", "succeededAt": date("12:00:00")],
            ["kind": "snow", "succeededAt": "昨日"],
            ["kind": "snow"],
        ] {
            defaults.set(value, forKey: "lastWeather")
            #expect(store.lastWeather == nil)
        }
        #expect(makeModel([.dayClear: photo, .daySnow: Data()]).mode == .paused)
        #expect(store.load() == [.dayClear: photo])
    }
}
