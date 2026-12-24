import Foundation
import Synchronization
import Testing

@testable import AtmosCore

private final class RegistrationEvents: Sendable {
    private let events = Mutex<[String]>([])
    var log: [String] { events.withLock { $0 } }

    func record(_ event: String) {
        #expect(!Thread.isMainThread)
        events.withLock { $0.append(event) }
    }
}

extension AppModelTests {
    private var day: Slot { Slot(.day, .clear) }
    private var folder: URL { directory.appending(path: "photos") }
    private var source: URL { directory.appending(path: "source.png") }
    private var store: AssignmentStore { AssignmentStore(defaults: defaults) }

    enum Permission: CaseIterable, Sendable {
        case valid, invalid, wrongFolder, denied, unsaved
    }

    private func registration(
        _ events: RegistrationEvents, available: Bool = true, permission: Permission = .valid,
        photoBookmarkFails: Bool = false, add: @escaping @Sendable () async throws -> Void = {}
    ) -> BackgroundRegistration {
        let folder = self.folder
        let source = self.source
        let restored = folder.appending(path: "../photos")
        let registered = folder.appending(path: "registered.heic")
        return BackgroundRegistration(
            folder: folder,
            isAvailable: {
                events.record("availability")
                return available
            },
            resolveFolder: { bookmark in
                events.record("resolve")
                #expect(bookmark == photo)
                if permission == .invalid { return nil }
                return permission == .wrongFolder ? source.deletingLastPathComponent() : restored
            },
            startAccess: { url in
                events.record("start")
                #expect(url == restored)
                return permission != .denied
            },
            stopAccess: { url in
                events.record("stop")
                #expect(url == restored)
            },
            makeFolderBookmark: { _ in
                events.record("folderBookmark")
                if permission == .unsaved { throw CocoaError(.fileWriteNoPermission) }
                return photo
            },
            addImage: { url in
                events.record("add")
                #expect(url == source)
                try await add()
                return registered
            },
            makePhotoBookmark: { url in
                events.record("photoBookmark")
                #expect(url == registered)
                if photoBookmarkFails { throw CocoaError(.fileWriteNoPermission) }
                return otherPhoto
            })
    }

    @Test(arguments: [false, true])
    func ファイルから確定なしで割り当て自動切替中だけ一回反映する(auto: Bool) async {
        store.mode = auto ? .auto : .paused
        gateway.set(MeetingApp.zoom.rawValue, enabled: 1)
        let events = RegistrationEvents()
        let model = makeModel(completeAssignments, registration: registration(events))
        await model.registerPhoto(
            for: day, chooseImage: { source },
            chooseFolder: { requested in
                #expect(requested == folder)
                return requested.appending(path: "../photos")
            })
        await model.waitForSwitches()
        #expect(model.candidate == nil && model.captureNotice == nil && model.thumbnails[day] != nil)
        #expect(store.load()[day] == otherPhoto && defaults.data(forKey: "backgroundFolderBookmark") == photo)
        #expect(
            gateway.writes.filter { $0.key == probeKey }.map(\.data)
                == (auto ? [otherPhoto, nil, otherPhoto, nil] : [otherPhoto, nil]))
        #expect(gateway.writes(to: .zoom) == (auto ? [otherPhoto] : []))
    }

    @Test(arguments: [false, true])
    func 画像の選択を取り消した場合と窓口が使えない場合は許可を求めない(available: Bool) async {
        store.backgroundFolderBookmark = photo
        gateway.set(photoBooth, enabled: 1, bookmark: photo)
        let events = RegistrationEvents()
        let model = makeModel([day: photo], registration: registration(events, available: available))
        await model.capture(for: day)
        #expect(model.candidate != nil)
        var choseImage = false
        await model.registerPhoto(
            for: day,
            chooseImage: {
                choseImage = true
                return nil
            },
            chooseFolder: { _ in
                Issue.record("保管フォルダの窓を開いた")
                return nil
            })
        #expect(choseImage == available && !model.isCapturing && model.candidate == nil)
        #expect(model.bookmarks == [day: photo] && store.backgroundFolderBookmark == photo)
        #expect(events.log == ["availability"])
        #expect(
            model.captureNotice?.message
                == (available
                    ? nil
                    : "この Mac では画像ファイルを直接登録できません。Photo Booth から取り込んでください。"))
    }

    @Test(arguments: Permission.allCases)
    func 保存した許可が使える間は使い無効なら一度だけ求め直す(permission: Permission) async {
        let events = RegistrationEvents()
        let model = makeModel(registration: registration(events, permission: permission))
        var folderChoices = 0
        for _ in 0..<2 {
            await model.registerPhoto(
                for: day, chooseImage: { source },
                chooseFolder: { requested in
                    #expect(store.backgroundFolderBookmark == nil)
                    folderChoices += 1
                    return requested
                })
        }
        #expect(model.captureNotice == nil && model.bookmarks[day] == otherPhoto)
        #expect(folderChoices == (permission == .valid ? 1 : 2))
        #expect(store.backgroundFolderBookmark == (permission == .unsaved ? nil : photo))
        let first = ["availability", "folderBookmark", "add", "photoBookmark"]
        let second: [String]
        switch permission {
        case .valid: second = ["availability", "resolve", "start", "add", "photoBookmark", "stop"]
        case .invalid, .wrongFolder: second = ["availability", "resolve", "folderBookmark", "add", "photoBookmark"]
        case .denied: second = ["availability", "resolve", "start", "folderBookmark", "add", "photoBookmark"]
        case .unsaved: second = first
        }
        #expect(events.log == first + second)
    }

    enum Failure: CaseIterable, Sendable {
        case cancelFolder, wrongFolder, noPermission, outOfSpace, photoBookmark, verify
    }

    @Test(arguments: Failure.allCases)
    func 失敗時は元の割り当てを保ち案内と許可を原因に応じて扱う(failure: Failure) async {
        let usesSaved = failure != .cancelFolder && failure != .wrongFolder
        if usesSaved { store.backgroundFolderBookmark = photo }
        store.mode = .auto
        let events = RegistrationEvents()
        let model = makeModel(
            completeAssignments,
            registration: registration(
                events, photoBookmarkFails: failure == .photoBookmark,
                add: {
                    if failure == .noPermission { throw CocoaError(.fileWriteNoPermission) }
                    if failure == .outOfSpace { throw CocoaError(.fileWriteOutOfSpace) }
                }))
        gateway.set(MeetingApp.zoom.rawValue, enabled: 1)
        if failure == .verify { gateway.unavailablePhotos = [photo, otherPhoto] }
        await model.checkAssignedPhotos()
        let thumbnail = model.thumbnails[day]
        let warnings = model.unusableSlots
        await model.registerPhoto(
            for: day, chooseImage: { source },
            chooseFolder: { _ in
                #expect(!usesSaved)
                return failure == .cancelFolder ? nil : directory
            })
        await model.waitForSwitches()
        #expect(store.load() == completeAssignments && model.thumbnails[day] === thumbnail)
        #expect(model.unusableSlots == warnings && model.selection == nil && !model.isCapturing)
        #expect(store.lastWeather == nil)
        #expect(store.backgroundFolderBookmark == (usesSaved && failure != .noPermission ? photo : nil))
        #expect(events.log.contains("add") == usesSaved && (events.log.last == "stop") == usesSaved)
        let notice: String?
        switch failure {
        case .cancelFolder: notice = nil
        case .wrongFolder, .noPermission:
            notice = "写真の保管フォルダを使えません。もう一度画像を選び、フォルダの窓ではそのまま「許可」を押すか、Photo Booth から取り込んでください。"
        default:
            notice = "この写真を割り当てられません。別の画像を選ぶか、Photo Booth から取り込んでください。"
        }
        #expect(model.captureNotice?.message == notice)
        #expect(model.captureNotice?.slot == (notice == nil ? nil : day))
        #expect(gateway.writes.allSatisfy { $0.key == probeKey })
    }

    @Test func 登録待ちも点検と定時切替が進み取り込みと夕方の消去は止まる() async throws {
        let evening = Slot(.evening, .clear)
        store.mode = .auto
        gateway.set(MeetingApp.zoom.rawValue, enabled: 1)
        gateway.set(photoBooth, enabled: 1, bookmark: photo)
        let replies = AsyncStream<CheckedContinuation<Void, Never>>.makeStream()
        var iterator = replies.stream.makeAsyncIterator()
        let model = makeModel(
            completeAssignments.merging([evening: photo]) { _, new in new },
            registration: registration(RegistrationEvents()) {
                await withCheckedContinuation { replies.continuation.yield($0) }
            })
        let task = Task { await model.registerPhoto(for: day, chooseImage: { source }, chooseFolder: { $0 }) }
        let reply = try #require(await iterator.next())
        #expect(model.isCapturing && model.registeringSlot == day)
        await model.capture(for: evening)
        await model.registerPhoto(
            for: evening,
            chooseImage: {
                Issue.record("別の画像の窓を開いた")
                return nil
            }, chooseFolder: { _ in nil })
        model.clearEveningPhoto(for: evening)
        await model.checkAssignedPhotos()
        model.scheduled(at: date("12:25:00"))
        await model.waitForSwitches()
        #expect(model.bookmarks[evening] == photo && model.candidate == nil && model.thumbnails.count == 7)
        #expect(gateway.writes(to: .zoom) == [photo] && !model.hasWarning)
        reply.resume()
        await task.value
        await model.waitForSwitches()
        #expect(!model.isCapturing && model.registeringSlot == nil)
        #expect(gateway.writes(to: .zoom) == [photo, otherPhoto])
    }

    @Test func 起動と点検と切替とPhotoBoothでは登録も許可の復元もしない() async {
        store.backgroundFolderBookmark = photo
        gateway.set(photoBooth, enabled: 1, bookmark: otherPhoto)
        let events = RegistrationEvents()
        let model = makeModel(completeAssignments, registration: registration(events))
        model.start()
        await model.waitForSwitches()
        await model.checkAssignedPhotos()
        model.applyNow()
        await model.waitForSwitches()
        await model.capture(for: day)
        model.confirmCandidate()
        #expect(model.bookmarks[day] == otherPhoto && events.log.isEmpty)
    }
}
