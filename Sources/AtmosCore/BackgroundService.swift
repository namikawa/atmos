import CoreGraphics
import Foundation

public struct AppResult: Equatable, Sendable {
    public enum Status: Equatable, Sendable {
        case notConfigured
        case off
        case applied
        case failed(String)
    }

    public let status: Status
    public let checkedAt: Date
}

/// 背景設定の点検と適用。どの処理も OS の返事を待って止まるので、1 本の直列キューから呼ぶ。
struct BackgroundService: Sendable {
    let settings: BackgroundSettings

    enum CaptureResult: Sendable {
        case candidate(Data, CGImage)
        case noPhoto
        case failed(String)
    }

    /// 消えた写真のブックマークもそのまま読み戻せることがあるので、画像を受け取れるかまで確かめる。
    func verify(_ bookmark: Data) -> CGImage? {
        probe(bookmark, readImage: settings.probeImage)
    }

    private func probe<Image>(_ bookmark: Data, readImage: () -> Image?) -> Image? {
        // 消せなくても次の点検で上書きされるので、結果には影響させない。
        defer { try? settings.write(nil, forKey: settings.probeKey) }
        do {
            try settings.write(bookmark, forKey: settings.probeKey)
            guard try settings.bookmark(forKey: settings.probeKey) == bookmark else { return nil }
            return readImage()
        } catch {
            return nil
        }
    }

    func prepareTransition(
        to bookmark: Data, folderBookmark: Data, registration: BackgroundRegistration
    ) -> [MeetingApp: [Data]] {
        var referenced: [Data] = []
        var groups: [Data: [MeetingApp]] = [:]
        for app in MeetingApp.allCases {
            let enabled = try? settings.isEnabled(app.rawValue)
            guard let current = try? settings.bookmark(forKey: SettingKey.bookmark(app.rawValue)) else { continue }
            referenced.append(current)
            if enabled == true, !current.isEmpty, current != bookmark {
                groups[current, default: []].append(app)
            }
        }
        guard !groups.isEmpty, let endAccess = registration.restoreAccessSynchronously(folderBookmark) else { return [:] }

        var prepared: [Data: [Data]] = [:]
        do {
            defer { endAccess() }
            let images = TransitionImages(
                folder: registration.folder.appending(path: settings.appIdentifier, directoryHint: .isDirectory))
            images.removeUnused(keeping: referenced)
            guard let next = probe(bookmark, readImage: settings.probeFullSizePhoto) else { return [:] }
            for current in groups.keys {
                prepared[current] = autoreleasepool {
                    probe(current, readImage: settings.probeFullSizePhoto).flatMap {
                        try? images.write(from: $0, to: next, makeBookmark: registration.makePhotoBookmark)
                    }
                }
            }
        }

        var result: [MeetingApp: [Data]] = [:]
        for (current, apps) in groups {
            guard let frames = prepared[current], frames.allSatisfy({ verify($0) != nil }) else { continue }
            for app in apps { result[app] = frames }
        }
        return result
    }

    func capture() -> CaptureResult {
        do {
            guard try settings.isEnabled(captureSourceIdentifier) == true,
                let bookmark = try settings.bookmark(forKey: SettingKey.bookmark(captureSourceIdentifier)),
                !bookmark.isEmpty
            else { return .noPhoto }
            guard let image = verify(bookmark) else { return .failed("写真を取得できません") }
            return .candidate(bookmark, image)
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    func apply(
        _ bookmark: Data, to app: MeetingApp, mayWrite: () -> Bool
    ) -> AppResult.Status? {
        guard mayWrite() else { return nil }
        do {
            guard let isEnabled = try settings.isEnabled(app.rawValue) else { return .notConfigured }
            guard isEnabled else { return .off }
            let key = SettingKey.bookmark(app.rawValue)
            if try settings.bookmark(forKey: key) == bookmark { return .applied }
            // 読み取りの応答待ちに一時停止が選ばれることがある。
            guard mayWrite() else { return nil }
            try settings.write(bookmark, forKey: key)
            return try settings.bookmark(forKey: key) == bookmark
                ? .applied : .failed("書き込んだ写真が反映されていません")
        } catch {
            return .failed(error.localizedDescription)
        }
    }
}
