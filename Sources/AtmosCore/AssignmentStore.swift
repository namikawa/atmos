import Foundation

struct AssignmentStore {
    private static let key = "bookmarks"
    let defaults: UserDefaults

    func load() -> [Slot: Data] {
        let saved = defaults.dictionary(forKey: Self.key) ?? [:]
        return Slot.allCases.reduce(into: [:]) { $0[$1] = saved[$1.rawValue] as? Data }
    }

    func save(_ bookmarks: [Slot: Data]) {
        let values = bookmarks.map { ($0.key.rawValue, $0.value) }
        defaults.set(Dictionary(uniqueKeysWithValues: values), forKey: Self.key)
    }
}
