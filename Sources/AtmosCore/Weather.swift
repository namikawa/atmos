import Foundation

public enum WeatherKind: String, Sendable {
    case clear, cloudOrRain, snow

    public var name: String {
        switch self {
        case .clear: "晴れ"
        case .cloudOrRain: "曇り・雨"
        case .snow: "雪"
        }
    }
}

struct SavedWeather: Equatable, Sendable {
    let kind: WeatherKind
    let succeededAt: Date
}

enum SwitchTime {
    private static let tokyo: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Tokyo")!
        return calendar
    }()

    static func selection(at now: Date, scheduledAt: Date? = nil) -> Date {
        max(now, scheduledAt ?? now).addingTimeInterval(5 * 60)
    }

    static func slot(for weather: WeatherKind, at selection: Date) -> Slot {
        let day = (6..<18).contains(tokyo.component(.hour, from: selection))
        return switch (day, weather) {
        case (true, .clear): .dayClear
        case (true, .cloudOrRain): .dayCloudOrRain
        case (true, .snow): .daySnow
        case (false, .clear): .nightClear
        case (false, .cloudOrRain): .nightCloudOrRain
        case (false, .snow): .nightSnow
        }
    }

    static func next(after now: Date) -> Date {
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
