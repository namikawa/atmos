public enum TimeOfDay: String, CaseIterable, Sendable {
    case day, evening, night

    public var name: String {
        switch self {
        case .day: "昼"
        case .evening: "夕方"
        case .night: "夜"
        }
    }
}

public struct Slot: Hashable, CaseIterable, Sendable {
    public let timeOfDay: TimeOfDay
    public let weather: WeatherKind

    public init(_ timeOfDay: TimeOfDay, _ weather: WeatherKind) {
        self.timeOfDay = timeOfDay
        self.weather = weather
    }

    public static let allCases = TimeOfDay.allCases.flatMap { time in
        WeatherKind.allCases.map { Slot(time, $0) }
    }

    var rawValue: String { "\(timeOfDay.rawValue).\(weather.rawValue)" }
    public var name: String { "\(timeOfDay.name)・\(weather.slotName)" }
}
