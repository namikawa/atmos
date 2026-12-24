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
        // 消せなくても次の点検で上書きされるので、結果には影響させない。
        defer { try? settings.write(nil, forKey: settings.probeKey) }
        do {
            try settings.write(bookmark, forKey: settings.probeKey)
            guard try settings.bookmark(forKey: settings.probeKey) == bookmark else { return nil }
            return settings.probeImage()
        } catch {
            return nil
        }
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

    /// 写真を取得できなければ、どのアプリにも触れず、結果は空になる。
    func apply(_ bookmark: Data) -> (thumbnail: CGImage?, results: [MeetingApp: AppResult]) {
        guard let thumbnail = verify(bookmark) else { return (nil, [:]) }
        var results: [MeetingApp: AppResult] = [:]
        for app in MeetingApp.allCases {
            let status = apply(bookmark, to: app)
            results[app] = AppResult(status: status, checkedAt: .now)
        }
        return (thumbnail, results)
    }

    private func apply(_ bookmark: Data, to app: MeetingApp) -> AppResult.Status {
        do {
            guard let isEnabled = try settings.isEnabled(app.rawValue) else { return .notConfigured }
            guard isEnabled else { return .off }
            let key = SettingKey.bookmark(app.rawValue)
            if try settings.bookmark(forKey: key) == bookmark { return .applied }
            try settings.write(bookmark, forKey: key)
            return try settings.bookmark(forKey: key) == bookmark
                ? .applied : .failed("書き込んだ写真が反映されていません")
        } catch {
            return .failed(error.localizedDescription)
        }
    }
}
