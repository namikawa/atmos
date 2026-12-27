import Foundation
import Synchronization
import Testing

@testable import AtmosCore

private let zoomFrames = (1...9).map { Data([10, UInt8($0)]) }
private let slackFrames = (1...9).map { Data([11, UInt8($0)]) }
private let transitionFrames: [MeetingApp: [Data]] = [.zoom: zoomFrames, .slack: slackFrames]

private struct TransitionGate {
    let arrived = AsyncStream<ContinuousClock.Instant>.makeStream()
    let release = DispatchSemaphore(value: 0)
    private let proceed = AsyncStream<Void>.makeStream()

    func block() {
        arrived.continuation.yield(.now)
        release.wait()
    }

    func wait(from start: ContinuousClock.Instant) async {
        arrived.continuation.yield(start)
        var replies = proceed.stream.makeAsyncIterator()
        _ = await replies.next()
    }

    func resume() {
        proceed.continuation.yield()
    }
}

extension AppModelTests {
    private func transitionModel(
        camera: FakeCamera = FakeCamera(inUse: true),
        weather: any WeatherFetching = TestWeather(), folder: Data? = otherPhoto,
        delay: @escaping @MainActor (ContinuousClock.Instant) async -> Void = { _ in },
        prepare: @escaping @Sendable () -> [MeetingApp: [Data]] = { transitionFrames }
    ) -> AppModel {
        let store = AssignmentStore(defaults: defaults)
        store.mode = .auto
        store.backgroundFolderBookmark = folder
        store.save(completeAssignments.merging([Slot(.day, .snow): otherPhoto]) { _, new in new })
        for app in MeetingApp.allCases { gateway.set(app.rawValue, enabled: 1) }
        return AppModel(
            settings: BackgroundSettings(appIdentifier: testAppIdentifier, gateway: gateway),
            defaults: defaults, weatherClient: weather, now: { date("12:00:00") }, camera: camera,
            transitionDelay: delay, prepareTransition: { _, bookmark, folderBookmark, _ in
                #expect(bookmark == photo && folderBookmark == folder)
                return prepare()
            })
    }

    @Test func ゆっくり切り替える設定は初めはオンで真偽値だけを保存して復元する() {
        #expect(makeModel().slowTransition)
        for invalid: Any in [2, "false", ["on": false]] {
            defaults.set(invalid, forKey: "slowTransition")
            #expect(makeModel().slowTransition)
        }
        let model = makeModel()
        for enabled in [false, true] {
            model.setSlowTransition(enabled)
            #expect(defaults.object(forKey: "slowTransition") as? Bool == enabled)
            #expect(makeModel().slowTransition == enabled)
        }
    }

    enum TransitionCondition: CaseIterable { case disabled, noFolder, idleCamera, noFrames }

    @Test(arguments: TransitionCondition.allCases)
    func 条件がそろわないか画像を用意できなければ一回で適用する(condition: TransitionCondition) async {
        let camera = FakeCamera(inUse: condition != .idleCamera)
        let model = transitionModel(
            camera: camera, folder: condition == .noFolder ? nil : otherPhoto,
            delay: { _ in Issue.record("段階の間の待ちが発生した") },
            prepare: {
                #expect(condition == .noFrames)
                return [:]
            })
        if condition == .disabled { model.setSlowTransition(false) }
        model.applyNow()
        await model.waitForSwitches()
        #expect(camera.reads == (condition == .idleCamera || condition == .noFrames ? 1 : 0))
        #expect(!camera.monitored)
        for app in MeetingApp.allCases { #expect(gateway.writes(to: app) == [photo]) }
    }

    @Test func 監視していないときも通知を登録せずに装置を調べる() {
        let camera = CameraMonitor()
        _ = camera.isInUse()
        #expect(camera.listening.isEmpty)
    }

    @Test(arguments: [true, false])
    func 自動の回がカメラを確認したら読み直さず使用中でも手動ならゆっくり替える(inUse: Bool) async {
        AssignmentStore(defaults: defaults).deferWhileCameraInUse = true
        let camera = FakeCamera(inUse: inUse)
        let model = transitionModel(camera: camera)
        model.start()
        await model.waitForSwitches()
        await model.waitForCameraReview()
        #expect(camera.monitored)
        #expect(model.isWaitingForCamera == inUse)
        #expect(gateway.writes(to: .zoom) == (inUse ? [] : [photo]))
        if inUse {
            let reads = camera.reads
            model.applyNow()
            await model.waitForSwitches()
            #expect(!model.isWaitingForCamera)
            #expect(camera.reads == reads + 1)
            #expect(gateway.writes(to: .zoom) == zoomFrames + [photo])
        } else {
            #expect(camera.reads == 1)
        }
    }

    @Test(arguments: [true, false])
    func アプリごとの九枚を段階の開始から待って適用し最後だけ結果に出す(fails: Bool) async throws {
        let gate = TransitionGate()
        var delays = gate.arrived.stream.makeAsyncIterator()
        let reads = Mutex<[ContinuousClock.Instant]>([])
        gateway.beforeRead = { key in
            if key == SettingKey.enabled(MeetingApp.zoom.rawValue) {
                reads.withLock { $0.append(.now) }
            }
        }
        let model = transitionModel(delay: { await gate.wait(from: $0) })
        if fails { gateway.stuckKeys = [SettingKey.bookmark(MeetingApp.zoom.rawValue)] }

        var previous = ContinuousClock.now
        model.applyNow()
        for index in zoomFrames.indices {
            let start = try #require(await delays.next())
            let read = try #require(reads.withLock { $0.last })
            #expect(previous <= start && start <= read)
            #expect(model.results.isEmpty && model.selection == nil)
            if index == 0, fails { gateway.stuckKeys.removeAll() }
            previous = .now
            gate.resume()
        }
        await model.waitForSwitches()

        #expect(gateway.writes(to: .zoom) == zoomFrames + [photo])
        #expect(gateway.writes(to: .slack) == slackFrames + [photo])
        #expect(gateway.writes(to: .chrome) == [photo] && gateway.writes(to: .teams) == [photo])
        #expect(model.selection?.slot == Slot(.day, .clear))
        #expect(model.results.count == 4)
        #expect(model.results.values.allSatisfy { $0 == AppResult(status: .applied, checkedAt: date("12:00:00")) })
    }

    enum TransitionInterruption: CaseIterable { case preparation, step, delay }

    @Test(arguments: TransitionInterruption.allCases, [false, true])
    func 準備中は書き込まず開始後は残りを飛ばして用意済みのアプリに本来の写真を適用する(
        phase: TransitionInterruption, terminates: Bool
    ) async {
        let gate = TransitionGate()
        var arrivals = gate.arrived.stream.makeAsyncIterator()
        let model = transitionModel(
            delay: { if phase == .delay { await gate.wait(from: $0) } },
            prepare: {
                if phase == .preparation { gate.block() }
                return transitionFrames
            })
        if phase == .step {
            let blocked = Mutex(false)
            gateway.beforeRead = { key in
                if key == SettingKey.enabled(MeetingApp.slack.rawValue),
                    blocked.withLock({ previously in
                        defer { previously = true }
                        return !previously
                    })
                {
                    gate.block()
                }
            }
        }
        model.applyNow()
        _ = await arrivals.next()
        model.applyNow()

        if terminates {
            let start = ContinuousClock.now
            model.terminate()
            if phase == .step {
                #expect(start.duration(to: .now) >= .seconds(2))
                #expect(start.duration(to: .now) < .seconds(3))
                #expect(gateway.writes(to: .zoom) == [zoomFrames[0]])
            } else {
                #expect(start.duration(to: .now) < .seconds(2))
                #expect(gateway.writes(to: .zoom) == (phase == .delay ? [zoomFrames[0], photo] : []))
            }
        } else {
            model.pause()
        }
        gate.release.signal()
        await model.waitForSwitches()
        let probeCount = gateway.writes.count { $0.key == probeKey }
        #expect(probeCount == 2)
        #expect(gateway.writes(to: .zoom) == (phase == .preparation ? [] : [zoomFrames[0], photo]))
        let slack: [Data?] = phase == .delay ? [slackFrames[0], photo] : (phase == .step ? [photo] : [])
        #expect(gateway.writes(to: .slack) == slack)
        #expect(gateway.writes(to: .chrome).isEmpty && gateway.writes(to: .teams).isEmpty)
    }

    @Test(arguments: [true, false])
    func 定時の警告は準備中だけに出し場所や速さの変更は次の一回にまとめる(preparing: Bool) async throws {
        let weather = ControlledWeather()
        var calls = weather.calls.makeAsyncIterator()
        let gate = TransitionGate()
        var arrivals = gate.arrived.stream.makeAsyncIterator()
        let model = transitionModel(
            weather: weather, delay: { if !preparing { await gate.wait(from: $0) } },
            prepare: {
                if preparing { gate.block() }
                return transitionFrames
            })
        model.applyNow()
        try #require(await calls.next()).finish(.clear)
        _ = await arrivals.next()

        model.scheduled(at: date("12:25:00"))
        #expect(model.warningMessages.contains { $0.contains("macOS の応答") } == preparing)
        model.setSlowTransition(false)
        model.setPrefecture(try #require(Prefecture.all.last))
        model.scheduled(at: date("12:55:00"))
        gate.release.signal()
        for _ in zoomFrames { gate.resume() }

        let next = try #require(await calls.next())
        #expect(model.selection?.prefecture == .tokyo)
        #expect(next.prefecture == model.prefecture)
        #expect(gateway.writes(to: .zoom) == zoomFrames + [photo])
        next.finish(.snow)
        await model.waitForSwitches()
        #expect(weather.count == 2)
        #expect(model.selection?.prefecture == next.prefecture)
        #expect(gateway.writes(to: .zoom) == zoomFrames + [photo, otherPhoto])
        #expect(!model.warningMessages.contains { $0.contains("macOS の応答") })
    }
}
