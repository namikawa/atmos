import Foundation
import Observation
import Synchronization
import Testing

@testable import AtmosCore

private actor CountingWeather: WeatherFetching {
    private(set) var count = 0

    func fetch(for prefecture: Prefecture, waitForConnectivity: Bool) async -> WeatherResponse {
        count += 1
        return await TestWeather().fetch(for: prefecture, waitForConnectivity: waitForConnectivity)
    }
}

extension AppModelTests {
    @Test(arguments: [("15:19:59", WeatherKind.cloudOrRain), ("15:20:00", .snow)])
    func 予報だけ五分先の枠を使い時間帯は今で選ぶ(value: String, kind: WeatherKind) async {
        let time = date(value)
        let evenings = Dictionary(uniqueKeysWithValues: WeatherKind.allCases.map { (Slot(.evening, $0), otherPhoto) })
        let forecast = JMAForecast(
            firstAreaCode: "130010", reportDateTime: date("15:00:00"),
            areaTimeSeries: .init(
                timeDefines: ["12:25:00", "15:25:00"].map { .init(dateTime: date($0), duration: "PT3H") },
                weather: ["雨", "雪"]))
        let model = makeModel(
            completeAssignments.merging(evenings) { $1 },
            weather: TestWeather(current: .rain, forecast: forecast), now: { time })
        model.applyNow()
        await model.waitForSwitches()
        #expect(model.selection?.slot == Slot(.day, kind))
        #expect(!model.jmaUnavailable)
    }

    @Test(arguments: [("15:32:00", true, false), ("15:55:00", true, true), ("15:32:00", false, false)])
    func 指定の定時は天気の確認と重なるときだけ取得する(scenario: (String, Bool, Bool)) async {
        let (value, saved, fetches) = scenario
        let time = date(value)
        let store = AssignmentStore(defaults: defaults)
        store.mode = .auto
        store.customSwitchTimes = SwitchTimes(day: 355, evening: SwitchTime.minute(at: time), night: 1100)
        if saved { store.lastWeather = .init(kind: .cloudOrRain, succeededAt: date("15:00:00")) }
        let evening = Slot(.evening, fetches ? .clear : .cloudOrRain)
        gateway.set(MeetingApp.zoom.rawValue, enabled: 1, bookmark: photo)
        let weather = CountingWeather()
        let model = makeModel(
            completeAssignments.merging([evening: otherPhoto]) { $1 },
            weather: weather, now: { time.addingTimeInterval(-1) })
        model.clockChanged()
        #expect(model.nextScheduledAt == time)
        model.timerFired(deadline: time, scheduledAt: time)
        await model.waitForSwitches()

        #expect(await weather.count == (fetches ? 1 : 0))
        #expect(model.selection?.slot == (saved ? evening : nil))
        #expect(gateway.writes(to: .zoom) == (saved ? [otherPhoto] : []))
        if !saved { #expect(gateway.writes.isEmpty) }
        #expect(model.jmaUnavailable == fetches)
        #expect(!model.weatherUnavailable)
    }

    @Test(arguments: [true, false])
    func 天気を取り直さない回は天気の表示と警告を保つ(saved: Bool) async {
        let time = date("15:32:00")
        let store = AssignmentStore(defaults: defaults)
        store.mode = .auto
        if saved { store.lastWeather = .init(kind: .clear, succeededAt: date("12:00:00")) }
        let model = makeModel(completeAssignments, weather: TestWeather(current: nil), now: { time })
        model.applyNow()
        await model.waitForSwitches()
        let warnings = model.warningMessages
        #expect(model.jmaUnavailable && model.weatherUnavailable == !saved)
        #expect(warnings.contains { $0.contains(saved ? "2 時間" : "天気を取得できません") })

        model.startCustomSwitchTimes()
        model.setSwitchTime(.evening, minute: SwitchTime.minute(at: time))
        model.scheduled(at: time)
        await model.waitForSwitches()
        #expect(model.jmaUnavailable && model.weatherUnavailable == !saved)
        #expect(model.warningMessages == warnings)
    }

    @Test(arguments: [true, false])
    func 保存値だけの回と天気の確認は順序にかかわらず一回の取得と反映にまとまる(weatherFirst: Bool) async throws {
        let weather = ControlledWeather()
        var calls = weather.calls.makeAsyncIterator()
        let model = makeModel(completeAssignments, weather: weather)
        model.enableAutoSwitch()
        let first = try #require(await calls.next())
        let times = [date("12:25:00"), date("12:32:00")]
        for time in weatherFirst ? times : Array(times.reversed()) { model.scheduled(at: time) }
        first.finish(.clear)
        try #require(await calls.next()).finish(.snow)
        await model.waitForSwitches()
        #expect(weather.count == 2)
        #expect(gateway.writes.filter { $0.key == probeKey && $0.data != nil }.count == 2)
        #expect(model.selection?.slot == Slot(.day, .snow))
    }

    @Test(arguments: [true, false])
    func 時刻を保存し自動切替中だけ次の定時を計算し直して保存済みの天気で合わせる(auto: Bool) async {
        let time = date("15:30:00")
        let store = AssignmentStore(defaults: defaults)
        store.mode = auto ? .auto : .paused
        store.lastWeather = .init(kind: .clear, succeededAt: time)
        let evening = Slot(.evening, .clear)
        let bookmarks = completeAssignments.merging([evening: photo]) { $1 }
        gateway.set(MeetingApp.zoom.rawValue, enabled: 1)
        let weather = CountingWeather()
        let model = makeModel(bookmarks, weather: weather, now: { time })

        model.startCustomSwitchTimes()
        await model.waitForSwitches()
        #expect(store.customSwitchTimes == SwitchTime.automatic(at: time, in: .tokyo))
        #expect(gateway.writes.isEmpty)
        #expect(model.nextScheduledAt == (auto ? date("15:55:00") : nil))

        model.setSwitchTime(.night, minute: 15 * 60 + 32)
        await model.waitForSwitches()
        #expect(model.nextScheduledAt == (auto ? date("15:32:00") : nil))
        #expect(model.selection?.slot == (auto ? evening : nil))

        model.setSwitchTime(.night, minute: 15 * 60 + 30)
        await model.waitForSwitches()
        #expect(model.nextScheduledAt == (auto ? date("15:55:00") : nil))
        #expect(model.selection?.slot == (auto ? Slot(.night, .clear) : nil))
        #expect(defaults.dictionary(forKey: "customSwitchTimes") as? [String: Int] == [
            "day": 355, "evening": 925, "night": 930,
        ])
        #expect(makeModel(bookmarks).customSwitchTimes == model.customSwitchTimes)

        let writes = gateway.writes.count
        model.setSwitchTime(.night, minute: 15 * 60 + 30)
        await model.waitForSwitches()
        #expect(gateway.writes.count == writes)
        model.setSwitchTime(.evening, minute: 1439)
        await model.waitForSwitches()
        #expect(store.customSwitchTimes?.evening == 15 * 60 + 29)
        model.useAutomaticSwitchTimes()
        await model.waitForSwitches()
        #expect(defaults.object(forKey: "customSwitchTimes") == nil)
        #expect(gateway.writes(to: .zoom) == (auto ? [photo, otherPhoto, photo] : []))
        #expect(await weather.count == 0)
    }

    @Test func 指定の保存値が欠けているか形式や範囲や順序が不正なら自動になる() {
        for invalid: Any in [
            "15:30", ["day": 0, "night": 1439], ["day": "0", "evening": 1, "night": 2] as [String: Any],
            ["day": 0.5, "evening": 1, "night": 2] as [String: Any],
            ["day": 0, "evening": 1, "night": 1440], ["day": 0, "evening": 2, "night": 2],
        ] {
            defaults.set(invalid, forKey: "customSwitchTimes")
            #expect(makeModel().customSwitchTimes == nil)
        }
    }

    @Test(arguments: [
        ("13:00:00", true, "15:25:00", "24", TimeOfDay.evening),
        ("13:00:00", false, "16:55:00", "24", .night),
        ("15:25:00", true, "16:55:00", "24", .night),
        ("20:00:00", true, "05:55:00", "25", .day),
    ])
    func 最後の天気で枠が変わる最初の時刻を出す(scenario: (String, Bool, String, String, TimeOfDay)) {
        let (value, assigned, expected, day, period) = scenario
        let store = AssignmentStore(defaults: defaults)
        store.mode = .auto
        store.lastWeather = .init(kind: .clear, succeededAt: date("12:00:00"))
        var bookmarks = completeAssignments
        if assigned { bookmarks[Slot(.evening, .clear)] = photo }
        let model = makeModel(bookmarks)
        let next = model.nextSwitch(after: date(value))
        #expect(next?.at == date(expected, day: day))
        #expect(next?.slot == Slot(period, .clear))
        #expect(gateway.writes.isEmpty)
    }

    @Test func 次の切替では月をまたぐ日ごとの時刻か指定時刻を使う() {
        let time = date("23:55:00", day: "30", month: "11")
        let store = AssignmentStore(defaults: defaults)
        store.mode = .auto
        store.lastWeather = .init(kind: .clear, succeededAt: time)
        let boundaries = SwitchTime.boundaries(after: time) { SwitchTime.automatic(at: $0, in: .tokyo) }
        #expect(boundaries == [
            date("05:55:00", day: "01"), date("15:25:00", day: "01"), date("16:55:00", day: "01"),
        ])
        let model = makeModel(completeAssignments)
        #expect(model.nextSwitch(after: time)?.at == date("05:55:00", day: "01"))
        #expect(model.nextWeatherCheck(after: time) == date("00:25:00", day: "01"))

        store.customSwitchTimes = SwitchTimes(day: 0, evening: 930, night: 1439)
        let custom = makeModel(completeAssignments)
        #expect(custom.nextSwitch(after: time)?.at == date("23:59:00", day: "30", month: "11"))
        #expect(custom.nextSwitch(after: date("23:59:00", day: "30", month: "11"))?.at == date("00:00:00", day: "01"))
    }

    @Test func 天気未取得なら確認だけを出し一時停止中は予定を出さない() {
        let time = date("13:00:00")
        let store = AssignmentStore(defaults: defaults)
        store.mode = .auto
        let model = makeModel(completeAssignments)
        #expect(model.nextSwitch(after: time) == nil)
        #expect(model.nextWeatherCheck(after: time) == date("13:25:00"))
        store.lastWeather = .init(kind: .clear, succeededAt: time)
        let paused = makeModel(completeAssignments)
        paused.pause()
        #expect(paused.nextSwitch(after: time) == nil)
        #expect(paused.nextWeatherCheck(after: time) == nil)
    }

    @Test(arguments: [0, -1])
    func 定時の処理がわずかに早く始まっても予定を取得の前に進め取得の後も戻さない(offset: TimeInterval) async {
        let scheduled = date("15:25:00")
        let clock = TestClock(scheduled.addingTimeInterval(-1))
        let store = AssignmentStore(defaults: defaults)
        store.mode = .auto
        store.lastWeather = .init(kind: .clear, succeededAt: clock.now)
        let model = makeModel(
            completeAssignments.merging([Slot(.evening, .clear): photo]) { $1 }, now: { clock.now })
        model.clockChanged()
        let changed = Mutex(false)
        withObservationTracking {
            #expect(model.nextSwitch(after: model.scheduleTime)?.at == scheduled)
            #expect(model.nextWeatherCheck(after: model.scheduleTime) == scheduled)
        } onChange: {
            changed.withLock { $0 = true }
        }
        clock.now = scheduled.addingTimeInterval(offset)
        model.timerFired(deadline: scheduled, scheduledAt: scheduled)
        #expect(changed.withLock { $0 })
        for fetched in [false, true] {
            if fetched { await model.waitForSwitches() }
            #expect(model.nextSwitch(after: model.scheduleTime)?.at == date("16:55:00"))
            #expect(model.nextWeatherCheck(after: model.scheduleTime) == date("15:55:00"))
        }
    }
}
