import Foundation
import Testing

@testable import AtmosCore

func date(_ time: String, day: String = "24", offset: String = "+09:00", month: String = "12") -> Date {
    ISO8601DateFormatter().date(from: "2026-\(month)-\(day)T\(time)\(offset)")!
}

struct WeatherTests {
    @Test(arguments: [
        ("05:54:59", TimeOfDay.night), ("05:55:00", .day),
        ("15:23:59", .day), ("15:24:00", .evening),
        ("16:53:59", .evening), ("16:54:00", .night),
    ])
    func 日本時間の五分先で昼夕方夜を判定する(time: String, expected: TimeOfDay) {
        #expect(SwitchTime.slot(for: .clear, at: SwitchTime.selection(at: date(time))) == Slot(expected, .clear))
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
        #expect(SwitchTime.slot(for: .clear, at: eveningAt.addingTimeInterval(-30 * 60)).timeOfDay == .day)
        #expect(SwitchTime.slot(for: .clear, at: eveningAt).timeOfDay == .evening)
        #expect(SwitchTime.slot(for: .clear, at: nightAt.addingTimeInterval(-30 * 60)).timeOfDay == .evening)
        #expect(SwitchTime.slot(for: .clear, at: nightAt).timeOfDay == .night)
    }

    @Test func 端末のタイムゾーンに依存せず定時は遅い方を使う() {
        let local = NSTimeZone.default
        NSTimeZone.default = TimeZone(secondsFromGMT: -8 * 3600)!
        defer { NSTimeZone.default = local }
        let scheduled = date("05:55:00")
        let early = date("05:54:59")
        let late = date("05:57:00")
        #expect(SwitchTime.selection(at: early, scheduledAt: scheduled) == date("06:00:00"))
        #expect(SwitchTime.selection(at: late, scheduledAt: scheduled) == date("06:02:00"))
        #expect(SwitchTime.slot(for: .snow, at: SwitchTime.selection(at: early, scheduledAt: scheduled)) == Slot(.day, .snow))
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
        #expect(forecast.weather(at: date("12:00:00"), now: now) == .clear)
        #expect(forecast.weather(at: date("14:59:59"), now: now) == .clear)
        #expect(forecast.weather(at: date("15:00:00"), now: now) == .cloud)
        #expect(forecast.weather(at: date("18:00:00"), now: now) == nil)
        #expect(forecast.weather(at: date("11:00:00"), now: now) == .clear)
        #expect(forecast.weather(at: date("10:59:59"), now: now) == nil)
    }

    @Test(arguments: [
        ("130010", "PT3H", ["雪"], 300, true),
        ("130010", "PT3H", ["雪"], 301, false),
        ("130010", "PT3H", ["雪"], -53999, true),
        ("130010", "PT3H", ["雪"], -54000, false),
        ("130010", "PT3H", ["雪"], -54001, false),
        ("130020", "PT3H", ["雪"], 0, false),
        ("130010", "PT3H", [], 0, false),
        ("130010", "PT1H", ["雪"], 0, false),
        ("130010", "PT3H", ["不明"], 0, false),
    ])
    func 予報の採用条件(area: String, duration: String, weather: [String], offset: Int, accepted: Bool) {
        let now = date("12:00:00")
        let forecast = JMAForecast(
            firstAreaCode: area, reportDateTime: now.addingTimeInterval(Double(offset)),
            areaTimeSeries: .init(timeDefines: [.init(dateTime: now, duration: duration)], weather: weather))
        #expect((forecast.weather(at: now, now: now) == .snow) == accepted)
        if !accepted { #expect(forecast.weather(at: now, now: now) == nil) }
    }
}
