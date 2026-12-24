import CoreGraphics
import Foundation

@testable import AtmosCore

/// OS の窓口の偽物。状態の変更は処理の合間に行う。
final class FakeGateway: OSGateway, @unchecked Sendable {
    var values: [String: Any] = [:]
    var hasImage = true
    var unavailablePhotos: Set<Data> = []
    /// 書いても値が変わらないキー。
    var stuckKeys: Set<String> = []
    var failsToErase = false
    var beforeRead: (@Sendable (String) -> Void)?
    private(set) var writes: [(key: String, data: Data?)] = []

    func checkAvailability() throws {}

    func value(forKey key: String) throws -> Any? {
        beforeRead?(key)
        return values[key]
    }

    func write(_ data: Data?, forKey key: String) throws {
        writes.append((key, data))
        if data == nil && failsToErase { throw CocoaError(.featureUnsupported) }
        if !stuckKeys.contains(key) { values[key] = data }
    }

    func image(forKey key: String) -> CGImage? {
        guard hasImage, values[key] != nil else { return nil }
        if let bookmark = values[key] as? Data, unavailablePhotos.contains(bookmark) { return nil }
        return CGContext(
            data: nil, width: 2, height: 1, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        )?.makeImage()
    }

    func set(_ bundleIdentifier: String, enabled: Any? = nil, bookmark: Any? = nil) {
        values[SettingKey.enabled(bundleIdentifier)] = enabled
        values[SettingKey.bookmark(bundleIdentifier)] = bookmark
    }

    func writes(to app: MeetingApp) -> [Data?] {
        writes.filter { $0.key == SettingKey.bookmark(app.rawValue) }.map(\.data)
    }
}

let testAppIdentifier = "local.atmos.tests"
let probeKey = "videoeffects/local-atmos-tests/background-replacement-url-bookmark"
let photoBooth = "com.apple.PhotoBooth"
let photo = Data([1, 2, 3])
let otherPhoto = Data([4, 5, 6])
