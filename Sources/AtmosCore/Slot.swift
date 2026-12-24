public enum Slot: String, CaseIterable, Sendable {
    case dayClear = "day.clear"
    case dayCloudOrRain = "day.cloudOrRain"
    case daySnow = "day.snow"
    case nightClear = "night.clear"
    case nightCloudOrRain = "night.cloudOrRain"
    case nightSnow = "night.snow"

    public var name: String {
        switch self {
        case .dayClear: "昼・晴れ"
        case .dayCloudOrRain: "昼・曇り/雨"
        case .daySnow: "昼・雪"
        case .nightClear: "夜・晴れ"
        case .nightCloudOrRain: "夜・曇り/雨"
        case .nightSnow: "夜・雪"
        }
    }
}
