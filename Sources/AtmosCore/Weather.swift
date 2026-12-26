import Foundation

public enum WeatherKind: String, CaseIterable, Sendable {
    case clear, cloudOrRain, snow

    public var name: String {
        switch self {
        case .clear: "晴れ"
        case .cloudOrRain: "曇り・雨"
        case .snow: "雪"
        }
    }

    public var slotName: String { self == .cloudOrRain ? "曇り/雨" : name }
}

struct SavedWeather: Equatable, Sendable {
    let kind: WeatherKind
    let succeededAt: Date
}

public struct SwitchTimes: Equatable, Sendable {
    let day: Int
    let evening: Int
    let night: Int

    init?(day: Int, evening: Int, night: Int) {
        guard 0 <= day, day < evening, evening < night, night <= 1439 else { return nil }
        self.day = day
        self.evening = evening
        self.night = night
    }

    public subscript(_ period: TimeOfDay) -> Int {
        switch period {
        case .day: day
        case .evening: evening
        case .night: night
        }
    }

    public func range(for period: TimeOfDay) -> ClosedRange<Int> {
        switch period {
        case .day: 0...(evening - 1)
        case .evening: (day + 1)...(night - 1)
        case .night: (evening + 1)...1439
        }
    }
}

public enum SwitchTime {
    public static let tokyo: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Tokyo")!
        return calendar
    }()

    // 東京の日の入りの月別中央値をもとに、会議の開始と重なりにくい定時にそろえた。
    private static let automatic = [
        (15 * 60 + 55, 17 * 60 + 25), (16 * 60 + 25, 17 * 60 + 55), (16 * 60 + 55, 18 * 60 + 25),
        (17 * 60 + 25, 18 * 60 + 55), (17 * 60 + 55, 19 * 60 + 25), (17 * 60 + 55, 19 * 60 + 25),
        (17 * 60 + 55, 19 * 60 + 25), (17 * 60 + 25, 18 * 60 + 55), (16 * 60 + 55, 18 * 60 + 25),
        (16 * 60 + 25, 17 * 60 + 55), (15 * 60 + 55, 17 * 60 + 25), (15 * 60 + 25, 16 * 60 + 55),
    ].map { SwitchTimes(day: 5 * 60 + 55, evening: $0.0, night: $0.1)! }

    static func automatic(at time: Date) -> SwitchTimes {
        automatic[tokyo.component(.month, from: time) - 1]
    }

    public static func minute(at time: Date) -> Int {
        let parts = tokyo.dateComponents([.hour, .minute], from: time)
        return parts.hour! * 60 + parts.minute!
    }

    public static func date(for minute: Int, on day: Date) -> Date {
        tokyo.startOfDay(for: day).addingTimeInterval(Double(minute * 60))
    }

    static func selection(at now: Date, scheduledAt: Date? = nil) -> Date {
        max(now, scheduledAt ?? now)
    }

    static func slot(for weather: WeatherKind, at selection: Date, custom: SwitchTimes? = nil) -> Slot {
        let times = custom ?? automatic(at: selection)
        let time = minute(at: selection)
        if time < times.day || time >= times.night { return Slot(.night, weather) }
        if time >= times.evening { return Slot(.evening, weather) }
        return Slot(.day, weather)
    }

    static func boundaries(after time: Date, custom: SwitchTimes?) -> [Date] {
        let tomorrow = tokyo.date(byAdding: .day, value: 1, to: time)!
        return [time, tomorrow].flatMap { day in
            let times = custom ?? automatic(at: day)
            return TimeOfDay.allCases.map { date(for: times[$0], on: day) }
        }.filter { $0 > time }
    }

    static func next(after now: Date, custom: SwitchTimes? = nil) -> Date {
        let weatherCheck = nextWeatherCheck(after: now)
        guard let custom, let boundary = boundaries(after: now, custom: custom).first else { return weatherCheck }
        return min(weatherCheck, boundary)
    }

    static func checksWeather(at time: Date) -> Bool {
        minute(at: time) % 30 == 25
    }

    static func nextWeatherCheck(after now: Date) -> Date {
        let hour = tokyo.dateInterval(of: .hour, for: now)!.start
        return [25, 55, 85].map { hour.addingTimeInterval(Double($0 * 60)) }.first { $0 > now }!
    }
}

enum CurrentWeather: Sendable {
    case clear, cloud, rain, snow

    init?(code: Int) {
        switch code {
        case 0, 1, 2: self = .clear
        case 3, 45, 48: self = .cloud
        case 51, 53, 55, 56, 57, 61, 63, 65, 66, 67, 80, 81, 82, 95, 96, 97, 99: self = .rain
        case 71, 73, 75, 77, 85, 86: self = .snow
        default: return nil
        }
    }

    func kind(jma: JMAForecast.Weather?) -> WeatherKind {
        switch self {
        case .clear: .clear
        case .cloud: .cloudOrRain
        case .rain: jma == .snow || jma == .rainOrSnow ? .snow : .cloudOrRain
        case .snow: .snow
        }
    }
}

struct OpenMeteoResponse: Decodable, Sendable {
    struct Current: Decodable, Sendable {
        let weatherCode: Int
    }

    let current: Current
}

struct JMAForecast: Decodable, Sendable {
    enum Weather: String {
        case clear = "晴れ"
        case cloud = "くもり"
        case rain = "雨"
        case snow = "雪"
        case rainOrSnow = "雨または雪"
    }

    struct Series: Decodable, Sendable {
        struct Frame: Decodable, Sendable {
            let dateTime: Date
            let duration: String
        }

        let timeDefines: [Frame]
        let weather: [String]
    }

    let firstAreaCode: String
    let reportDateTime: Date
    let areaTimeSeries: Series

    func weather(at selection: Date, now: Date) -> Weather? {
        let frames = areaTimeSeries.timeDefines
        let age = now.timeIntervalSince(reportDateTime)
        guard firstAreaCode == "130010", (-5 * 60..<15 * 3600).contains(age),
            frames.count == areaTimeSeries.weather.count,
            frames.allSatisfy({ $0.duration == "PT3H" })
        else { return nil }

        var index = frames.firstIndex {
            ($0.dateTime..<$0.dateTime.addingTimeInterval(3 * 3600)).contains(selection)
        }
        if index == nil, let first = frames.first {
            let gap = first.dateTime.timeIntervalSince(selection)
            if gap > 0 && gap <= 3600 { index = 0 }
        }
        return index.flatMap { Weather(rawValue: areaTimeSeries.weather[$0]) }
    }
}
