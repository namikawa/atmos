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
