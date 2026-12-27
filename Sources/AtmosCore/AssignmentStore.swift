import Foundation

struct AssignmentStore {
    private static let key = "bookmarks"
    let defaults: UserDefaults

    func load() -> [Slot: Data] {
        let saved = defaults.dictionary(forKey: Self.key) ?? [:]
        return Slot.allCases.reduce(into: [:]) { bookmarks, slot in
            if let bookmark = saved[slot.rawValue] as? Data, !bookmark.isEmpty {
                bookmarks[slot] = bookmark
            }
        }
    }

    func save(_ bookmarks: [Slot: Data]) {
        let values = bookmarks.map { ($0.key.rawValue, $0.value) }
        defaults.set(Dictionary(uniqueKeysWithValues: values), forKey: Self.key)
    }

    var backgroundFolderBookmark: Data? {
        get { defaults.data(forKey: "backgroundFolderBookmark") }
        nonmutating set { defaults.set(newValue, forKey: "backgroundFolderBookmark") }
    }

    var mode: SwitchMode {
        get { defaults.string(forKey: "mode").flatMap(SwitchMode.init(rawValue:)) ?? .paused }
        nonmutating set { defaults.set(newValue.rawValue, forKey: "mode") }
    }

    var prefecture: Prefecture {
        get {
            guard let code = defaults.object(forKey: "prefectureCode") as? String else { return .tokyo }
            return Prefecture.all.first { $0.code == code } ?? .tokyo
        }
        nonmutating set { defaults.set(newValue.code, forKey: "prefectureCode") }
    }

    var customSwitchTimes: SwitchTimes? {
        get {
            guard let saved = defaults.dictionary(forKey: "customSwitchTimes") as? [String: Int],
                let day = saved["day"], let evening = saved["evening"], let night = saved["night"]
            else { return nil }
            return SwitchTimes(day: day, evening: evening, night: night)
        }
        nonmutating set {
            defaults.set(
                newValue.map { ["day": $0.day, "evening": $0.evening, "night": $0.night] },
                forKey: "customSwitchTimes")
        }
    }

    var deferWhileCameraInUse: Bool {
        get { defaults.object(forKey: "deferWhileCameraInUse") as? Bool ?? false }
        nonmutating set { defaults.set(newValue, forKey: "deferWhileCameraInUse") }
    }

    var slowTransition: Bool {
        get { defaults.object(forKey: "slowTransition") as? Bool ?? true }
        nonmutating set { defaults.set(newValue, forKey: "slowTransition") }
    }

    var lastWeather: SavedWeather? {
        get {
            guard let saved = defaults.dictionary(forKey: "lastWeather"),
                let raw = saved["kind"] as? String, let kind = WeatherKind(rawValue: raw),
                let succeededAt = saved["succeededAt"] as? Date, succeededAt.timeIntervalSinceReferenceDate.isFinite
            else { return nil }
            return SavedWeather(kind: kind, succeededAt: succeededAt)
        }
        nonmutating set {
            defaults.set(
                newValue.map { ["kind": $0.kind.rawValue, "succeededAt": $0.succeededAt] },
                forKey: "lastWeather")
        }
    }
}
