import Foundation
import Synchronization
import Testing

@testable import AtmosCore

final class FakeCamera: CameraMonitoring {
    private struct State {
        var inUse: Bool
        var monitored = false
        var reads = 0
        var onChange: (@Sendable () -> Void)?
    }
    private let state: Mutex<State>
    private let duringFirstRead: @Sendable (FakeCamera) -> Void

    init(inUse: Bool = false, duringFirstRead: @escaping @Sendable (FakeCamera) -> Void = { _ in }) {
        state = Mutex(State(inUse: inUse))
        self.duringFirstRead = duringFirstRead
    }

    var monitored: Bool { state.withLock { $0.monitored } }
    var reads: Int { state.withLock { $0.reads } }

    func start(onChange: @escaping @Sendable () -> Void) {
        #expect(!Thread.isMainThread)
        state.withLock {
            $0.monitored = true
            $0.onChange = onChange
        }
    }

    func stop() { state.withLock { $0.monitored = false } }

    func isInUse() -> Bool {
        #expect(!Thread.isMainThread)
        let (inUse, reads) = state.withLock {
            #expect($0.monitored)
            $0.reads += 1
            return ($0.inUse, $0.reads)
        }
        if reads == 1 { duringFirstRead(self) }
        return inUse
    }

    /// 監視を終えた後も、行き違いで届く通知を試せるように知らせる。
    func change(inUse: Bool, notifies: Bool = true) {
        let onChange = state.withLock {
            $0.inUse = inUse
            return $0.onChange
        }
        if notifies { onChange?() }
    }
}

@MainActor
private final class StopDelay {
    private(set) var count = 0
    private var replies: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        count += 1
        await withCheckedContinuation { replies.append($0) }
    }

    func finish() {
        for reply in replies { reply.resume() }
        replies = []
    }
}

extension AppModelTests {
    enum Trigger: CaseIterable { case startup, wake, scheduled, assign, clearEvening, switchTime }
    enum Manual: CaseIterable { case enable, now, thenAuto, afterAuto }
    enum Phase: CaseIterable { case reading, inUse, stopped }

    private func until(_ condition: () -> Bool, sourceLocation: SourceLocation = #_sourceLocation) async {
        let deadline = ContinuousClock.now + .seconds(10)
        while !condition() {
            guard ContinuousClock.now < deadline else {
                Issue.record("待っていた状態にならない", sourceLocation: sourceLocation)
                return
            }
            await Task.yield()
        }
    }

    /// 届いた通知や終えた待ちの処理と、使用中かの見直しを済ませる。3 秒を数えている間は呼ばない。
    private func settle(_ model: AppModel) async {
        await Task {}.value
        await model.waitForSwitches()
        await model.waitForCameraReview()
    }

    private func verifications() -> Int { gateway.writes.filter { $0.key == probeKey && $0.data != nil }.count }

    private func prepareDeferring(mode: SwitchMode = .auto) {
        let store = AssignmentStore(defaults: defaults)
        store.mode = mode
        store.deferWhileCameraInUse = true
        store.lastWeather = .init(kind: .clear, succeededAt: date("12:00:00"))
        gateway.set(MeetingApp.zoom.rawValue, enabled: 1)
    }

    @Test func カメラの設定は初めはオフで保存と復元ができ不正な値はオフになる() {
        #expect(!makeModel().deferWhileCameraInUse)
        for invalid: Any in ["true", 2, ["on": true]] {
            defaults.set(invalid, forKey: "deferWhileCameraInUse")
            #expect(!makeModel().deferWhileCameraInUse)
        }
        for enabled in [true, false] {
            makeModel().setDeferWhileCameraInUse(!enabled)
            makeModel().setDeferWhileCameraInUse(enabled)
            #expect(makeModel().deferWhileCameraInUse == enabled)
        }
    }

    @Test(arguments: [true, false])
    func 設定がオフか一時停止中ならカメラに触れない(paused: Bool) async {
        prepareDeferring(mode: paused ? .paused : .auto)
        AssignmentStore(defaults: defaults).deferWhileCameraInUse = paused
        let camera = FakeCamera(inUse: true)
        let model = makeModel(completeAssignments, camera: camera)
        model.start()
        model.wake()
        model.applyNow()
        await model.waitForSwitches()
        #expect(gateway.writes(to: .zoom) == [photo])
        #expect(!camera.monitored && camera.reads == 0)
    }

    @Test(arguments: Trigger.allCases)
    func 使用中は自動の反映だけを見送り止まれば一度だけ反映する(trigger: Trigger) async throws {
        prepareDeferring()
        let evening = Slot(.evening, .clear)
        let clock = TestClock(date("12:00:00"))
        let camera = FakeCamera()
        let weather = ControlledWeather()
        var calls = weather.calls.makeAsyncIterator()
        let model = makeModel(
            completeAssignments.merging([evening: photo]) { $1 }, weather: weather, now: { clock.now }, camera: camera)
        if trigger != .startup {
            model.start()
            try #require(await calls.next()).finish(.clear)
            await model.waitForSwitches()
            gateway.set(photoBooth, enabled: 1, bookmark: photo)
            if trigger == .assign { await model.capture(for: evening) }
            if trigger == .switchTime { model.startCustomSwitchTimes() }
        }
        let shown = model.selection?.slot
        let results = model.results
        let written = gateway.writes(to: .zoom)
        let checked = verifications()
        let fetched = weather.count
        clock.now = date("17:25:00")
        camera.change(inUse: true)

        switch trigger {
        case .startup: model.start()
        case .wake: model.wake()
        case .scheduled: model.scheduled(at: clock.now)
        case .assign: model.confirmCandidate()
        case .clearEvening: model.clearEveningPhoto(for: evening)
        case .switchTime: model.setSwitchTime(.night, minute: 17 * 60)
        }
        let fetches = trigger != .switchTime
        if fetches { try #require(await calls.next()).finish(.snow, at: clock.now) }
        await settle(model)

        #expect(model.isWaitingForCamera)
        #expect(gateway.writes(to: .zoom) == written)
        #expect(model.selection?.slot == shown)
        #expect(model.results == results)
        #expect(verifications() - checked == [.startup: 9, .wake: 2][trigger, default: 1])
        #expect(weather.count - fetched == (fetches ? 1 : 0))
        #expect(AssignmentStore(defaults: defaults).lastWeather?.kind == (fetches ? .snow : .clear))

        camera.change(inUse: false)
        await until { !model.isWaitingForCamera }
        await model.waitForSwitches()
        #expect(gateway.writes(to: .zoom) == written + [otherPhoto])
        #expect(model.selection?.slot == Slot(.night, fetches ? .snow : .clear))
        #expect(verifications() - checked == [.startup: 10, .wake: 3][trigger, default: 2])
        #expect(weather.count - fetched == (fetches ? 1 : 0))
    }

    @Test(arguments: Manual.allCases)
    func 使用中でも手動か手動とまとまった回なら反映して保留を解く(manual: Manual) async {
        prepareDeferring(mode: manual == .enable ? .paused : .auto)
        let camera = FakeCamera(inUse: true)
        let model = makeModel(completeAssignments, camera: camera)
        model.start()
        await model.waitForSwitches()
        #expect(model.isWaitingForCamera == (manual != .enable))
        #expect(gateway.writes(to: .zoom).isEmpty)

        // 実行中の回を作り、続くきっかけを次の 1 回にまとめる。
        if manual == .thenAuto || manual == .afterAuto { model.scheduled(at: date("12:25:00")) }
        if manual == .afterAuto { model.scheduled(at: date("12:55:00")) }
        if manual == .enable { model.enableAutoSwitch() } else { model.applyNow() }
        if manual == .thenAuto { model.scheduled(at: date("12:55:00")) }
        await model.waitForSwitches()
        #expect(gateway.writes(to: .zoom) == [photo])
        #expect(!model.isWaitingForCamera)

        let checked = verifications()
        camera.change(inUse: false)
        await settle(model)
        #expect(verifications() == checked)
    }

    @Test func 停止から三秒待ってその時点の枠を反映し再び使い始めたら計り直す() async {
        prepareDeferring()
        let clock = TestClock(date("12:00:00"))
        let camera = FakeCamera(inUse: true)
        let delay = StopDelay()
        let model = makeModel(
            completeAssignments, now: { clock.now }, camera: camera, cameraStopDelay: { await delay.wait() })
        model.start()
        await settle(model)

        // 停止の通知を取りこぼしても、次の定時で見直す。
        camera.change(inUse: false, notifies: false)
        model.scheduled(at: date("12:25:00"))
        await until { delay.count == 1 }
        model.scheduled(at: date("12:55:00"))
        await model.waitForSwitches()
        #expect(delay.count == 1)

        camera.change(inUse: true)
        await settle(model)
        delay.finish()
        await settle(model)
        #expect(model.isWaitingForCamera)
        camera.change(inUse: false)
        await until { delay.count == 2 }

        // 待ち終えたときに使用中なら、通知がなくても反映しない。
        camera.change(inUse: true, notifies: false)
        let reads = camera.reads
        delay.finish()
        await until { camera.reads > reads }
        await settle(model)
        #expect(model.isWaitingForCamera)
        #expect(gateway.writes(to: .zoom).isEmpty)

        camera.change(inUse: false)
        await until { delay.count == 3 }
        clock.now = date("17:00:00")
        let checked = verifications()
        delay.finish()
        await until { !model.isWaitingForCamera }
        await model.waitForSwitches()
        #expect(gateway.writes(to: .zoom) == [otherPhoto])
        #expect(model.selection?.slot == Slot(.night, .clear))
        #expect(verifications() == checked + 1)
        #expect(delay.count == 3)
    }

    @Test(arguments: [true, false], Phase.allCases)
    func 設定をオフにすれば保留を一度反映し一時停止なら捨てる(pauses: Bool, phase: Phase) async {
        prepareDeferring()
        let delay = StopDelay()
        let release = DispatchSemaphore(value: phase == .reading ? 0 : 1)
        let camera = FakeCamera(inUse: true) { _ in release.wait() }
        let model = makeModel(completeAssignments, camera: camera, cameraStopDelay: { await delay.wait() })
        model.start()
        await until { phase == .reading ? camera.reads == 1 : model.isWaitingForCamera }
        if phase != .reading { await settle(model) }
        if phase == .stopped {
            camera.change(inUse: false)
            await until { delay.count == 1 }
        }

        if pauses { model.pause() } else { model.setDeferWhileCameraInUse(false) }
        #expect(!model.isWaitingForCamera)
        release.signal()
        await model.waitForSwitches()
        await until { !camera.monitored }
        #expect(gateway.writes(to: .zoom) == (pauses ? [] : [photo]))

        let checked = verifications()
        let reads = camera.reads
        camera.change(inUse: false)
        delay.finish()
        await settle(model)
        #expect(verifications() == checked && camera.reads == reads)
        #expect(!model.isWaitingForCamera)
    }

    @Test func 使用状況を読んでから保留にするまでに止まっても再開する() async {
        prepareDeferring()
        let camera = FakeCamera(inUse: true) { $0.change(inUse: false) }
        let model = makeModel(completeAssignments, weather: TestWeather(current: nil), camera: camera)
        model.start()
        await until { model.selection != nil }
        await model.waitForSwitches()
        #expect(!model.isWaitingForCamera)
        #expect(gateway.writes(to: .zoom) == [photo])
    }
}
