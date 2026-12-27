import CoreImage
import Foundation
import ImageIO
import Synchronization
import Testing

@testable import AtmosCore

private final class AccessLog: Sendable {
    private let events = Mutex<[String]>([])
    var log: [String] { events.withLock { $0 } }
    func record(_ event: String) { events.withLock { $0.append(event) } }
}

final class TransitionTests {
    private let folder = FileManager.default.temporaryDirectory.appending(path: "atmos-tests-\(UUID())")
    private let gateway = FakeGateway()
    private let access = AccessLog()
    private let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!
    private var storage: URL { folder.appending(path: testAppIdentifier) }

    init() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let access = self.access
        gateway.fileImage = {
            #expect(access.log == ["resolve", "start", "stop"])
            return Self.readImage($0)
        }
    }

    deinit { try? FileManager.default.removeItem(at: folder) }

    enum Permission: CaseIterable {
        case valid, invalid, wrongFolder, denied
    }

    private func prepare(_ permission: Permission = .valid) -> [MeetingApp: [Data]] {
        let access = self.access
        let folder = self.folder
        let permissionBookmark = Data([0])
        let registration = BackgroundRegistration(
            folder: folder, isAvailable: { false },
            resolveFolder: {
                #expect($0 == permissionBookmark)
                access.record("resolve")
                if permission == .invalid { return nil }
                return permission == .wrongFolder ? folder.deletingLastPathComponent() : folder
            },
            startAccess: { _ in
                access.record("start")
                return permission != .denied
            },
            stopAccess: { _ in access.record("stop") },
            makeFolderBookmark: { _ in throw CocoaError(.featureUnsupported) },
            addImage: { _ in throw CocoaError(.featureUnsupported) },
            makePhotoBookmark: {
                #expect(access.log == ["resolve", "start"])
                return try $0.bookmarkData(options: .withoutImplicitSecurityScope)
            })
        let settings = BackgroundSettings(appIdentifier: testAppIdentifier, gateway: gateway)
        let frames = BackgroundService(settings: settings).prepareTransition(
            to: photo, folderBookmark: permissionBookmark, registration: registration)
        #expect(gateway.writes.allSatisfy { $0.key == probeKey } && gateway.values[probeKey] == nil)
        return frames
    }

    private static func readImage(_ bookmark: Data) -> CGImage? {
        var stale = false
        guard let url = try? URL(resolvingBookmarkData: bookmark, options: [.withoutUI], bookmarkDataIsStale: &stale),
            let source = CGImageSourceCreateWithURL(url as CFURL, nil)
        else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }

    private func solid(_ value: CGFloat, in rect: CGRect = CGRect(x: 0, y: 0, width: 32, height: 32)) -> CIImage {
        CIImage(color: CIColor(red: value, green: value, blue: value, alpha: 1, colorSpace: sRGB)!).cropped(to: rect)
    }

    private func pixel(_ image: CGImage, x: Int = 0, y: Int = 0) throws -> [Double] {
        let space = try #require(image.colorSpace)
        let pixel = try #require(image.cropping(to: CGRect(x: x, y: y, width: 1, height: 1)))
        let context = try #require(CGContext(
            data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: space,
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue))
        context.draw(pixel, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        let data = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        return (0..<3).map { Double(data[$0]) / 255 }
    }

    private func setPhotos(previous: CIImage, next: CIImage, source: CGColorSpace? = nil, destination: CGColorSpace? = nil) {
        gateway.fullSizePhotos[otherPhoto] = TransitionPhoto(image: previous, colorSpace: source ?? sRGB)
        gateway.fullSizePhotos[photo] = TransitionPhoto(image: next, colorSpace: destination ?? sRGB)
        gateway.set(MeetingApp.zoom.rawValue, enabled: 1, bookmark: otherPhoto)
    }

    @Test func 同じ寸法の写真は元の寸法で一割ずつ混ぜる() throws {
        setPhotos(previous: solid(0), next: solid(1))
        let frames = try #require(prepare()[.zoom])
        #expect(frames.count == 9 && Set(frames).count == 9)
        for (index, bookmark) in frames.enumerated() {
            let image = try #require(Self.readImage(bookmark))
            #expect(image.width == 32 && image.height == 32)
            let value = try pixel(image)[0]
            #expect(abs(value - Double(index + 1) / 10) < 0.015)
        }
    }

    @Test func 縦長と横長の写真は中央を残してフルHDにする() throws {
        let wide = solid(1, in: CGRect(x: 16, y: 0, width: 64, height: 32))
            .composited(over: solid(0, in: CGRect(x: 0, y: 0, width: 96, height: 32)))
        let tall = solid(1, in: CGRect(x: 0, y: 32, width: 32, height: 32))
            .composited(over: solid(0, in: CGRect(x: 0, y: 0, width: 32, height: 96)))
        setPhotos(previous: wide, next: tall)
        let frames = try #require(prepare()[.zoom])
        let image = try #require(frames.dropFirst(4).first.flatMap(Self.readImage))
        #expect(image.width == 1920 && image.height == 1080)
        #expect(try pixel(image)[0] > 0.98 && pixel(image, x: 1919, y: 1079)[0] > 0.98)
    }

    @Test(arguments: [false, true])
    func 次の写真の色空間にそろえて色を混ぜる(nextIsP3: Bool) throws {
        let p3 = try #require(CGColorSpace(name: CGColorSpace.displayP3))
        let source = nextIsP3 ? sRGB : p3
        let destination = nextIsP3 ? p3 : sRGB
        let original = try #require(CGColor(colorSpace: source, components: [0.78, 0.19, 0.35, 1]))
        setPhotos(
            previous: CIImage(color: CIColor(cgColor: original)).cropped(to: solid(0).extent),
            next: solid(0), source: source, destination: destination)
        let expected = try #require(original.converted(to: destination, intent: .defaultIntent, options: nil)?.components)
        let image = try #require(prepare()[.zoom]?.first.flatMap(Self.readImage))
        #expect(image.colorSpace?.name == destination.name)
        for (value, component) in zip(try pixel(image), expected) {
            #expect(abs(value - 0.9 * Double(component)) < 0.02)
        }
    }

    @Test func 同じ今の写真を共有し読める組だけ準備する() {
        let third = Data([7])
        setPhotos(previous: solid(0), next: solid(1))
        gateway.fullSizePhotos[third] = TransitionPhoto(image: solid(0.5), colorSpace: sRGB)
        gateway.set(MeetingApp.chrome.rawValue, enabled: 1, bookmark: otherPhoto)
        gateway.set(MeetingApp.teams.rawValue, enabled: 1, bookmark: third)
        gateway.set(MeetingApp.slack.rawValue, enabled: 1, bookmark: Data([8]))
        let frames = prepare()
        #expect(frames[.zoom]?.count == 9 && frames[.zoom] == frames[.chrome])
        #expect(frames[.teams]?.count == 9 && frames[.teams] != frames[.zoom])
        #expect(frames[.slack] == nil)
        #expect(gateway.writes.filter { $0.data == otherPhoto }.count == 1)
    }

    @Test func 途中の画像を一枚でも読めなかった組だけ外す() {
        setPhotos(previous: solid(0), next: solid(1))
        gateway.fullSizePhotos[Data([7])] = TransitionPhoto(image: solid(0.5), colorSpace: sRGB)
        gateway.set(MeetingApp.chrome.rawValue, enabled: 1, bookmark: Data([7]))
        var checks = 0
        gateway.fileImage = { [read = gateway.fileImage] in
            checks += 1
            let image = read?($0)
            return checks == 3 ? nil : image
        }
        let frames = prepare()
        #expect(checks == 12 && frames.count == 1 && frames.values.first?.count == 9)
    }

    @Test func 保管場所の直下にある未参照の画像だけ消す() throws {
        try FileManager.default.createDirectory(at: storage, withIntermediateDirectories: true)
        let name = UUID().uuidString + ".jpg"
        let unused = storage.appending(path: name)
        let active = storage.appending(path: UUID().uuidString + ".jpg")
        let disabled = storage.appending(path: UUID().uuidString + ".jpg")
        let preserved = [active, disabled, storage.appending(path: "photo.jpg"), folder.appending(path: name)]
        for url in preserved + [unused] { try Data().write(to: url) }
        let subfolder = storage.appending(path: UUID().uuidString + ".jpg")
        try FileManager.default.createDirectory(at: subfolder, withIntermediateDirectories: true)
        gateway.set(MeetingApp.zoom.rawValue, enabled: 1, bookmark: try active.bookmarkData(options: .withoutImplicitSecurityScope))
        gateway.set(MeetingApp.chrome.rawValue, enabled: 0, bookmark: try disabled.bookmarkData(options: .withoutImplicitSecurityScope))
        #expect(prepare().isEmpty)
        #expect(!FileManager.default.fileExists(atPath: unused.path))
        #expect((preserved + [subfolder]).allSatisfy { FileManager.default.fileExists(atPath: $0.path) })
    }

    @Test(arguments: Permission.allCases)
    func 保存した許可だけを使い開始できたアクセスは失敗時も終える(permission: Permission) throws {
        setPhotos(previous: solid(0), next: solid(1))
        try Data().write(to: storage)
        #expect(prepare(permission).isEmpty)
        let expected = permission == .valid ? ["resolve", "start", "stop"]
            : permission == .denied ? ["resolve", "start"] : ["resolve"]
        #expect(access.log == expected)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == [testAppIdentifier])
    }

    @Test(arguments: [false, true])
    func 対象がなければ許可を復元しない(unexpectedValue: Bool) {
        gateway.set(MeetingApp.zoom.rawValue, enabled: 0, bookmark: otherPhoto)
        gateway.set(MeetingApp.chrome.rawValue, enabled: unexpectedValue ? 2 : nil, bookmark: otherPhoto)
        gateway.set(MeetingApp.teams.rawValue, enabled: 1, bookmark: unexpectedValue ? Data() : nil)
        gateway.set(MeetingApp.slack.rawValue, enabled: 1, bookmark: photo)
        #expect(prepare().isEmpty)
        #expect(access.log.isEmpty && gateway.writes.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: storage.path))
    }
}
