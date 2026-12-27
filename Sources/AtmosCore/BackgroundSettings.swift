import CoreGraphics
import CoreImage
import Foundation
internal import OSBridge
import VideoToolbox

/// 切替先。並び順は適用の順、値は `CFBundleIdentifier`。
public enum MeetingApp: String, CaseIterable, Sendable {
    case zoom = "us.zoom.xos"
    case chrome = "com.google.Chrome"
    case teams = "com.microsoft.teams2"
    case slack = "com.tinyspeck.slackmacgap"

    public var name: String {
        switch self {
        case .zoom: "Zoom"
        case .chrome: "Chrome"
        case .teams: "Teams"
        case .slack: "Slack"
        }
    }
}

/// 写真の取り込み元。設定は読むだけで、書き込まない。
let captureSourceIdentifier = "com.apple.PhotoBooth"

enum SettingKey {
    static func enabled(_ bundleIdentifier: String) -> String {
        key(bundleIdentifier, "background-replacement-enabled")
    }

    static func bookmark(_ bundleIdentifier: String) -> String {
        key(bundleIdentifier, "background-replacement-url-bookmark")
    }

    private static func key(_ bundleIdentifier: String, _ name: String) -> String {
        "videoeffects/\(bundleIdentifier.replacing(".", with: "-"))/\(name)"
    }
}

enum BackgroundError: LocalizedError {
    case writeNotAllowed
    case unexpectedValue

    var errorDescription: String? {
        switch self {
        case .writeNotAllowed: "書き込みを許可していない設定です"
        case .unexpectedValue: "背景設定の値が想定外の形式です"
        }
    }
}

protocol OSGateway: Sendable {
    func checkAvailability() throws
    func value(forKey key: String) throws -> Any?
    func write(_ data: Data?, forKey key: String) throws
    func image(forKey key: String) -> CGImage?
    func fullSizePhoto(forKey key: String) -> TransitionPhoto?
}

/// 窓口の直前で、触れてよいキーを絞る。OS への読み書きは必ずここを通す。
struct BackgroundSettings: Sendable {
    let appIdentifier: String
    let probeKey: String
    private let gateway: any OSGateway

    init(appIdentifier: String) {
        self.init(appIdentifier: appIdentifier, gateway: SystemGateway())
    }

    init(appIdentifier: String, gateway: any OSGateway) {
        // 専用キーは点検のたびに書いて消すので、ほかのアプリのキーと重なってはならない。
        precondition(
            MeetingApp(rawValue: appIdentifier) == nil && appIdentifier != captureSourceIdentifier,
            "本アプリの識別子に、ほかのアプリの識別子は使えません")
        self.appIdentifier = appIdentifier
        probeKey = SettingKey.bookmark(appIdentifier)
        self.gateway = gateway
    }

    func checkAvailability() throws {
        try gateway.checkAvailability()
    }

    func isEnabled(_ bundleIdentifier: String) throws -> Bool? {
        guard let value = try gateway.value(forKey: SettingKey.enabled(bundleIdentifier)) else { return nil }
        switch value as? NSNumber {
        case 0: return false
        case 1: return true
        default: throw BackgroundError.unexpectedValue
        }
    }

    func bookmark(forKey key: String) throws -> Data? {
        guard let value = try gateway.value(forKey: key) else { return nil }
        guard let data = value as? Data else { throw BackgroundError.unexpectedValue }
        return data
    }

    /// 書き込み先は切替先 4 アプリの写真と本アプリの専用キーだけ。消去（`nil`）は専用キーだけ。
    /// オン・オフは利用者が決めるもの、Photo Booth は読み取り専用なので、どちらも拒む。
    func write(_ bookmark: Data?, forKey key: String) throws {
        let isMeetingAppBookmark = MeetingApp.allCases.contains { SettingKey.bookmark($0.rawValue) == key }
        guard key == probeKey || (isMeetingAppBookmark && bookmark != nil) else {
            throw BackgroundError.writeNotAllowed
        }
        try gateway.write(bookmark, forKey: key)
    }

    func probeImage() -> CGImage? {
        gateway.image(forKey: probeKey)
    }

    func probeFullSizePhoto() -> TransitionPhoto? {
        gateway.fullSizePhoto(forKey: probeKey)
    }
}

/// 許可リストを通らずに書き込めないよう、このファイルの外には見せない。
private struct SystemGateway: OSGateway {
    func checkAvailability() throws {
        try OSBackgroundDefaults.checkAvailability()
    }

    func value(forKey key: String) throws -> Any? {
        var value: AnyObject?
        try OSBackgroundDefaults.readValue(&value, forKey: key)
        return value
    }

    func write(_ data: Data?, forKey key: String) throws {
        try OSBackgroundDefaults.write(data, forKey: key)
    }

    func image(forKey key: String) -> CGImage? {
        // 写真より小さい寸法を渡すと、縮めた写真ではなく左下の切り取りが返る。
        OSBackgroundDefaults.image(forKey: key, width: 8192, height: 8192).flatMap(makeThumbnail)
    }

    func fullSizePhoto(forKey key: String) -> TransitionPhoto? {
        guard let buffer = OSBackgroundDefaults.image(forKey: key, width: 8192, height: 8192) else { return nil }
        let attachedSpace = CVBufferCopyAttachments(buffer, .shouldPropagate)
            .flatMap(CVImageBufferCreateColorSpaceFromAttachments)?.takeRetainedValue()
        guard let colorSpace = attachedSpace ?? CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        return TransitionPhoto(
            image: CIImage(cvPixelBuffer: buffer, options: [.colorSpace: colorSpace]), colorSpace: colorSpace)
    }
}

func makeThumbnail(from buffer: CVPixelBuffer) -> CGImage? {
    var image: CGImage?
    VTCreateCGImageFromCVPixelBuffer(buffer, options: nil, imageOut: &image)
    guard let image else { return nil }
    let width = min(image.width, 320)
    let height = max(image.height * width / image.width, 1)
    let context = CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
    context?.interpolationQuality = .high
    context?.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
    return context?.makeImage()
}
