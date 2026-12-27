import Foundation
import Testing

@testable import AtmosCore

func date(_ time: String, day: String = "24", offset: String = "+09:00", month: String = "12") -> Date {
    ISO8601DateFormatter().date(from: "2026-\(month)-\(day)T\(time)\(offset)")!
}

struct WeatherTests {
    @Test(arguments: [
        ("05:54:59", TimeOfDay.night), ("05:55:00", .day),
        ("15:24:59", .day), ("15:25:00", .evening),
        ("16:54:59", .evening), ("16:55:00", .night),
    ])
    func 日本時間の切替時刻ちょうどで昼夕方夜を判定する(time: String, expected: TimeOfDay) {
        let at = SwitchTime.selection(at: date(time))
        let times = SwitchTime.automatic(at: at, in: .tokyo)
        #expect(SwitchTime.slot(for: .clear, at: at, times: times) == Slot(expected, .clear))
    }

    @Test(arguments: [
        ("01", "15:55:00", "17:25:00"), ("02", "16:25:00", "17:55:00"),
        ("03", "16:55:00", "18:25:00"), ("04", "17:25:00", "18:55:00"),
        ("05", "17:55:00", "19:25:00"), ("06", "17:55:00", "19:25:00"),
        ("07", "17:55:00", "19:25:00"), ("08", "17:25:00", "18:55:00"),
        ("09", "16:55:00", "18:25:00"), ("10", "16:25:00", "17:55:00"),
        ("11", "15:55:00", "17:25:00"), ("12", "15:25:00", "16:55:00"),
    ])
    func 月ごとの定時に夕方と夜へ替わる(month: String, evening: String, night: String) {
        let eveningAt = SwitchTime.selection(at: date(evening, month: month))
        let nightAt = SwitchTime.selection(at: date(night, month: month))
        let times = SwitchTime.automatic(at: eveningAt, in: .tokyo)
        #expect(SwitchTime.slot(for: .clear, at: eveningAt.addingTimeInterval(-30 * 60), times: times).timeOfDay == .day)
        #expect(SwitchTime.slot(for: .clear, at: eveningAt.addingTimeInterval(-1), times: times).timeOfDay == .day)
        #expect(SwitchTime.slot(for: .clear, at: eveningAt, times: times).timeOfDay == .evening)
        #expect(SwitchTime.slot(for: .clear, at: nightAt.addingTimeInterval(-30 * 60), times: times).timeOfDay == .evening)
        #expect(SwitchTime.slot(for: .clear, at: nightAt.addingTimeInterval(-1), times: times).timeOfDay == .evening)
        #expect(SwitchTime.slot(for: .clear, at: nightAt, times: times).timeOfDay == .night)
    }

    @Test func 端末のタイムゾーンに依存せず定時は遅い方を使う() {
        let local = NSTimeZone.default
        NSTimeZone.default = TimeZone(secondsFromGMT: -8 * 3600)!
        defer { NSTimeZone.default = local }
        let scheduled = date("05:55:00")
        let early = date("05:54:59")
        let late = date("05:57:00")
        #expect(SwitchTime.selection(at: early, scheduledAt: scheduled) == date("05:55:00"))
        #expect(SwitchTime.selection(at: late, scheduledAt: scheduled) == date("05:57:00"))
        let at = SwitchTime.selection(at: early, scheduledAt: scheduled)
        let times = SwitchTime.automatic(at: at, in: .tokyo)
        #expect(SwitchTime.slot(for: .snow, at: at, times: times) == Slot(.day, .snow))
    }

    @Test(arguments: [
        ("17:24:59", "17:25:00"), ("17:25:00", "17:55:00"), ("17:25:01", "17:55:00"),
        ("17:54:59", "17:55:00"), ("17:55:00", "18:25:00"), ("17:55:01", "18:25:00"),
    ])
    func 次回は今より後の二十五分か五十五分(now: String, expected: String) {
        #expect(SwitchTime.next(after: date(now)) == date(expected))
    }

    @Test func 次の定時は日付をまたぐ() {
        #expect(SwitchTime.next(after: date("23:55:00")) == date("00:25:00", day: "25"))
    }

    @Test func 指定時刻は零時を含め境目ちょうどで時間帯が替わる() throws {
        let times = try #require(SwitchTimes(day: 0, evening: 15 * 60 + 32, night: 1439))
        for (time, before, after) in [
            ("00:00:00", TimeOfDay.night, TimeOfDay.day),
            ("15:32:00", .day, .evening), ("23:59:00", .evening, .night),
        ] {
            let at = date(time)
            #expect(SwitchTime.slot(for: .clear, at: at.addingTimeInterval(-1), times: times).timeOfDay == before)
            #expect(SwitchTime.slot(for: .clear, at: at, times: times).timeOfDay == after)
        }
        for (day, evening, night) in [(-1, 1, 2), (0, 1, 1440), (0, 0, 2), (2, 1, 3), (0, 2, 2), (0, 3, 2)] {
            #expect(SwitchTimes(day: day, evening: evening, night: night) == nil)
        }
    }

    @Test func 指定時刻も定時に加え天気の確認と同じ時刻は一つにする() throws {
        let times = try #require(SwitchTimes(day: 0, evening: 15 * 60 + 32, night: 16 * 60 + 55))
        #expect(SwitchTime.next(after: date("15:25:00"), custom: times) == date("15:32:00"))
        #expect(SwitchTime.next(after: date("15:32:00"), custom: times) == date("15:55:00"))
        #expect(SwitchTime.next(after: date("16:54:59"), custom: times) == date("16:55:00"))
        #expect(SwitchTime.next(after: date("16:55:00"), custom: times) == date("17:25:00"))
        #expect(SwitchTime.next(after: date("23:55:00"), custom: times) == date("00:00:00", day: "25"))
    }

    @Test(arguments: [
        ([0, 1, 2], WeatherKind.clear),
        ([3, 45, 48, 51, 53, 55, 56, 57, 61, 63, 65, 66, 67, 80, 81, 82, 95, 96, 97, 99], .cloudOrRain),
        ([71, 73, 75, 77, 85, 86], .snow),
    ])
    func 表の全コードを三つに分ける(codes: [Int], expected: WeatherKind) {
        for code in codes { #expect(CurrentWeather(code: code)?.kind(jma: nil) == expected) }
        #expect(CurrentWeather(code: 4) == nil)
    }

    @Test func 現在値だけを使い欠落は失敗とする() throws {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let valid = Data(#"{"current":{"weather_code":0},"daily":{"weather_code":[86]}}"#.utf8)
        let response = try decoder.decode(OpenMeteoResponse.self, from: valid)
        #expect(response.current.weatherCode == 0)
        for json in [#"{"current":{}}"#, #"{"daily":{"weather_code":[0]}}"#] {
            #expect(throws: DecodingError.self) {
                try decoder.decode(OpenMeteoResponse.self, from: Data(json.utf8))
            }
        }
    }

    @Test(arguments: ["雪", "雨または雪"])
    func 雨だけを雪で補完する(expression: String) throws {
        let snow = try #require(JMAForecast.Weather(rawValue: expression))
        for code in [51, 61, 95] { #expect(CurrentWeather(code: code)?.kind(jma: snow) == .snow) }
        for code in [3, 45, 48] { #expect(CurrentWeather(code: code)?.kind(jma: snow) == .cloudOrRain) }
        #expect(CurrentWeather(code: 0)?.kind(jma: snow) == .clear)
        #expect(CurrentWeather(code: 71)?.kind(jma: .clear) == .snow)
    }

    @Test func 予報枠の通常選択と発表直後の例外() throws {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let forecast = try decoder.decode(
            JMAForecast.self,
            from: Data(
                """
                {"firstAreaCode":"130010","reportDateTime":"2026-12-24T11:00:00+09:00",
                "areaTimeSeries":{"timeDefines":[{"dateTime":"2026-12-24T12:00:00+09:00","duration":"PT3H"},
                {"dateTime":"2026-12-24T15:00:00+09:00","duration":"PT3H"}],"weather":["晴れ","くもり"]}}
                """.utf8))
        let now = date("11:00:00")
        let areaCode = "130010"
        #expect(forecast.weather(at: date("12:00:00"), now: now, areaCode: areaCode) == .clear)
        #expect(forecast.weather(at: date("14:59:59"), now: now, areaCode: areaCode) == .clear)
        #expect(forecast.weather(at: date("15:00:00"), now: now, areaCode: areaCode) == .cloud)
        #expect(forecast.weather(at: date("18:00:00"), now: now, areaCode: areaCode) == nil)
        #expect(forecast.weather(at: date("11:00:00"), now: now, areaCode: areaCode) == .clear)
        #expect(forecast.weather(at: date("10:59:59"), now: now, areaCode: areaCode) == nil)
    }

    @Test(arguments: [
        ("130010", "130010", "PT3H", ["雪"], 300, true),
        ("130010", "130010", "PT3H", ["雪"], 301, false),
        ("130010", "130010", "PT3H", ["雪"], -53999, true),
        ("130010", "130010", "PT3H", ["雪"], -54000, false),
        ("130010", "130010", "PT3H", ["雪"], -54001, false),
        ("130010", "130020", "PT3H", ["雪"], 0, false),
        ("130010", "130010", "PT3H", [], 0, false),
        ("130010", "130010", "PT1H", ["雪"], 0, false),
        ("130010", "130010", "PT3H", ["不明"], 0, false),
        ("016010", "016010", "PT3H", ["雪"], 0, true),
        ("016010", "130010", "PT3H", ["雪"], 0, false),
    ])
    func 予報の採用条件(requestedArea: String, area: String, duration: String, weather: [String], offset: Int, accepted: Bool) {
        let now = date("12:00:00")
        let forecast = JMAForecast(
            firstAreaCode: area, reportDateTime: now.addingTimeInterval(Double(offset)),
            areaTimeSeries: .init(timeDefines: [.init(dateTime: now, duration: duration)], weather: weather))
        #expect(forecast.weather(at: now, now: now, areaCode: requestedArea) == (accepted ? .snow : nil))
    }
}
