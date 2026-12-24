import CoreVideo
import Foundation
import Testing

@testable import AtmosCore

struct BackgroundTests {
    let gateway = FakeGateway()
    var settings: BackgroundSettings {
        BackgroundSettings(appIdentifier: testAppIdentifier, gateway: gateway)
    }
    var service: BackgroundService { BackgroundService(settings: settings) }

    private func applyPhoto() -> [MeetingApp: AppResult.Status] {
        guard service.verify(photo) != nil else { return [:] }
        return Dictionary(
            uniqueKeysWithValues: MeetingApp.allCases.compactMap { app in
                service.apply(photo, to: app, mayWrite: { true }).map { (app, $0) }
            })
    }

    @Test func キーはドットだけをハイフンに変える() {
        #expect(
            SettingKey.bookmark("com.google.Chrome")
                == "videoeffects/com-google-Chrome/background-replacement-url-bookmark")
        #expect(
            SettingKey.enabled("us.zoom.xos") == "videoeffects/us-zoom-xos/background-replacement-enabled")
        #expect(settings.probeKey == probeKey)
    }

    @Test(arguments: [
        "videoeffects/us-zoom-xos/background-replacement-url-bookmark",
        "videoeffects/com-google-Chrome/background-replacement-url-bookmark",
        "videoeffects/com-microsoft-teams2/background-replacement-url-bookmark",
        "videoeffects/com-tinyspeck-slackmacgap/background-replacement-url-bookmark",
    ])
    func 切替先の写真は書けるが消せない(key: String) throws {
        try settings.write(photo, forKey: key)
        #expect(throws: BackgroundError.writeNotAllowed) { try settings.write(nil, forKey: key) }
        #expect(gateway.writes.map(\.data) == [photo])
    }

    @Test func 専用キーは書けて消せる() throws {
        try settings.write(photo, forKey: probeKey)
        try settings.write(nil, forKey: probeKey)
        #expect(gateway.writes.map(\.data) == [photo, nil])
    }

    @Test(
        arguments: MeetingApp.allCases.map { SettingKey.enabled($0.rawValue) } + [
            SettingKey.enabled(photoBooth),
            SettingKey.bookmark(photoBooth),
            SettingKey.enabled(testAppIdentifier),
            SettingKey.bookmark("com.apple.FaceTime"),
            SettingKey.bookmark("com.google.chrome"),
        ])
    func 許可していないキーには書けない(key: String) {
        #expect(throws: BackgroundError.writeNotAllowed) { try settings.write(photo, forKey: key) }
        #expect(throws: BackgroundError.writeNotAllowed) { try settings.write(nil, forKey: key) }
        #expect(gateway.writes.isEmpty)
    }

    @Test func ほかのアプリの識別子を本アプリの識別子にできない() async {
        await #expect(processExitsWith: .failure) {
            _ = BackgroundSettings(appIdentifier: "us.zoom.xos", gateway: FakeGateway())
        }
        await #expect(processExitsWith: .failure) {
            _ = BackgroundSettings(appIdentifier: "com.apple.PhotoBooth", gateway: FakeGateway())
        }
    }

    @Test func 読み戻しが一致し画像を受け取れた写真だけを使う() {
        #expect(service.verify(photo) != nil)

        gateway.hasImage = false
        #expect(service.verify(photo) == nil)

        gateway.hasImage = true
        gateway.stuckKeys = [probeKey]
        gateway.values[probeKey] = otherPhoto
        #expect(service.verify(photo) == nil)

        #expect(gateway.writes.map(\.data) == [photo, nil, photo, nil, photo, nil])
        #expect(gateway.writes.allSatisfy { $0.key == probeKey })
    }

    @Test func 専用キーを消せなくても点検の結果は変わらない() {
        gateway.failsToErase = true
        #expect(service.verify(photo) != nil)
    }

    @Test func 背景の状態に応じて適用する() {
        gateway.set(MeetingApp.chrome.rawValue, enabled: 0, bookmark: otherPhoto)
        gateway.set(MeetingApp.teams.rawValue, enabled: 1)
        gateway.set(MeetingApp.slack.rawValue, enabled: 1, bookmark: otherPhoto)

        let results = applyPhoto()

        #expect(results[.zoom] == .notConfigured)
        #expect(results[.chrome] == .off)
        #expect(results[.teams] == .applied)
        #expect(results[.slack] == .applied)
        #expect(gateway.writes(to: .zoom).isEmpty)
        #expect(gateway.writes(to: .chrome).isEmpty)
        #expect(gateway.writes(to: .teams) == [photo])
        #expect(gateway.writes(to: .slack) == [photo])
    }

    @Test func 同じ写真なら書かない() {
        gateway.set(MeetingApp.zoom.rawValue, enabled: 1, bookmark: photo)
        #expect(applyPhoto()[.zoom] == .applied)
        #expect(gateway.writes(to: .zoom).isEmpty)
    }

    @Test func 失敗したアプリがあっても残りに適用する() {
        gateway.set(MeetingApp.zoom.rawValue, enabled: 1, bookmark: otherPhoto)
        gateway.stuckKeys = [SettingKey.bookmark(MeetingApp.zoom.rawValue)]
        gateway.set(MeetingApp.chrome.rawValue, enabled: "1", bookmark: otherPhoto)
        gateway.set(MeetingApp.teams.rawValue, enabled: 1, bookmark: "写真")
        gateway.set(MeetingApp.slack.rawValue, enabled: 1, bookmark: otherPhoto)

        let results = applyPhoto()

        #expect(results[.zoom] == .failed("書き込んだ写真が反映されていません"))
        #expect(results[.chrome] == .failed("背景設定の値が想定外の形式です"))
        #expect(results[.teams] == .failed("背景設定の値が想定外の形式です"))
        #expect(results[.slack] == .applied)
        #expect(gateway.writes(to: .chrome).isEmpty)
        #expect(gateway.writes(to: .teams).isEmpty)
    }

    @Test func オンオフが0と1以外の数なら変更しない() {
        gateway.set(MeetingApp.zoom.rawValue, enabled: 2, bookmark: otherPhoto)
        #expect(applyPhoto()[.zoom] == .failed("背景設定の値が想定外の形式です"))
        #expect(gateway.writes(to: .zoom).isEmpty)
    }

    @Test func OSと同じ形式で受け取った写真の全体をサムネイルに縮める() throws {
        var buffer: CVPixelBuffer?
        CVPixelBufferCreate(nil, 1920, 1280, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, nil, &buffer)
        let source = try #require(buffer)
        CVPixelBufferLockBaseAddress(source, [])
        let luma = try #require(CVPixelBufferGetBaseAddressOfPlane(source, 0))
        let chroma = try #require(CVPixelBufferGetBaseAddressOfPlane(source, 1))
        // 左半分を黒、右半分を白にする。
        for y in 0..<1280 {
            let row = luma + y * CVPixelBufferGetBytesPerRowOfPlane(source, 0)
            memset(row, 16, 960)
            memset(row + 960, 235, 960)
        }
        memset(chroma, 128, CVPixelBufferGetBytesPerRowOfPlane(source, 1) * 640)
        CVPixelBufferUnlockBaseAddress(source, [])

        let image = try #require(makeThumbnail(from: source))
        #expect(image.width == 320 && image.height == 213)
        let pixels = try #require(image.dataProvider?.data as Data?)
        #expect(pixels[0] < 32)
        #expect(pixels[319 * 4] > 223)
    }
}
