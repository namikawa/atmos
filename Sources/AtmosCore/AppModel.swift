import CoreGraphics
import Foundation
import Observation

@MainActor @Observable
public final class AppModel {
    public struct Candidate {
        public let slot: Slot
        public let thumbnail: CGImage
        let bookmark: Data
    }

    public struct Selection {
        public let slot: Slot
        public let prefecture: Prefecture
        public let thumbnail: CGImage
        public let weather: WeatherKind
        public let succeededAt: Date
    }

    private enum CameraHold {
        /// `finished` は、停止から 3 秒を待ち終えて再開の反映を要求した状態。
        case none, waiting, finished
    }

    public private(set) var unavailableReason: String?
    public private(set) var mode: SwitchMode
    public private(set) var prefecture: Prefecture
    public private(set) var customSwitchTimes: SwitchTimes?
    public private(set) var deferWhileCameraInUse: Bool
    public private(set) var slowTransition: Bool
    public private(set) var selection: Selection?
    public private(set) var jmaUnavailable = false
    public private(set) var thumbnails: [Slot: CGImage] = [:]
    public private(set) var unusableSlots: Set<Slot> = []
    public private(set) var results: [MeetingApp: AppResult] = [:]

    public private(set) var isCapturing = false
    public private(set) var registeringSlot: Slot?
    public private(set) var candidate: Candidate?
    public private(set) var captureNotice: (slot: Slot, message: String)?

    private(set) var bookmarks: [Slot: Data]
    private let store: AssignmentStore
    private let service: BackgroundService
    private let registration: BackgroundRegistration
    private let weatherClient: any WeatherFetching
    private let camera: any CameraMonitoring
    private let cameraStopDelay: @MainActor () async -> Void
    private let transitionDelay: @MainActor (ContinuousClock.Instant) async -> Void
    private let prepareTransition: @Sendable (BackgroundService, Data, Data, BackgroundRegistration) -> [MeetingApp: [Data]]
    private let now: @Sendable () -> Date
    private let tracksClock: Bool
    private var lastWeather: SavedWeather?
    private var finishedWeatherFetch = false
    private var warningTime: Date
    @ObservationIgnored private var waitingForOS = false
    private var missedSwitchWhileWaitingForOS = false

    private var cameraHold = CameraHold.none
    @ObservationIgnored private var cameraReview: Task<Void, Never>?
    @ObservationIgnored private var monitorsCamera = false

    @ObservationIgnored private var switchTask: Task<Void, Never>?
    @ObservationIgnored private var pending: SwitchRequest?
    @ObservationIgnored private var permission: SwitchPermission?
    @ObservationIgnored private var transitionTarget: (bookmark: Data, apps: [MeetingApp])?
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private(set) var nextScheduledAt: Date?

    private let osQueue = DispatchQueue(
        label: "atmos.os-settings", qos: .userInitiated, autoreleaseFrequency: .workItem)

    public convenience init(appIdentifier: String) {
        self.init(
            settings: BackgroundSettings(appIdentifier: appIdentifier), defaults: .standard,
            weatherClient: WeatherClient(), tracksClock: true)
    }

    init(
        settings: BackgroundSettings, defaults: UserDefaults, weatherClient: any WeatherFetching,
        now: @escaping @Sendable () -> Date = { .now }, tracksClock: Bool = false,
        registration: BackgroundRegistration = .system, camera: any CameraMonitoring = CameraMonitor(),
        cameraStopDelay: @escaping @MainActor () async -> Void = { try? await Task.sleep(for: .seconds(3)) },
        transitionDelay: @escaping @MainActor (ContinuousClock.Instant) async -> Void = {
            try? await Task.sleep(until: $0 + .milliseconds(800), tolerance: .zero, clock: .continuous)
        },
        prepareTransition: @escaping @Sendable (BackgroundService, Data, Data, BackgroundRegistration) -> [MeetingApp: [Data]] = {
            $0.prepareTransition(to: $1, folderBookmark: $2, registration: $3)
        }
    ) {
        let store = AssignmentStore(defaults: defaults)
        self.store = store
        service = BackgroundService(settings: settings)
        self.registration = registration
        self.weatherClient = weatherClient
        self.camera = camera
        self.cameraStopDelay = cameraStopDelay
        self.transitionDelay = transitionDelay
        self.prepareTransition = prepareTransition
        self.now = now
        self.tracksClock = tracksClock
        bookmarks = store.load()
        mode = store.mode
        prefecture = store.prefecture
        customSwitchTimes = store.customSwitchTimes
        deferWhileCameraInUse = store.deferWhileCameraInUse
        slowTransition = store.slowTransition
        lastWeather = store.lastWeather
        warningTime = now()
    }

    public var requiredPhotosAssigned: Bool {
        Slot.allCases.allSatisfy { $0.timeOfDay == .evening || isAssigned($0) }
    }
    public var isWaitingForCamera: Bool { cameraHold != .none }
    public var weatherUnavailable: Bool { finishedWeatherFetch && lastWeather == nil }
    private var weatherExpiresAt: Date? { lastWeather?.succeededAt.addingTimeInterval(2 * 3600) }

    public var warningMessages: [String] {
        var messages = Slot.allCases.filter { unusableSlots.contains($0) }
            .map { "\($0.name)の写真を取得できません。割り当て直してください" }
        if mode == .auto {
            if !requiredPhotosAssigned { messages.append("昼と夜の空いている枠に写真を割り当ててください") }
            if weatherUnavailable {
                messages.append("天気を取得できません")
            } else if let weatherExpiresAt, warningTime >= weatherExpiresAt {
                messages.append("天気を最後に取得してから 2 時間以上経過しました")
            }
        }
        if MeetingApp.allCases.allSatisfy({ results[$0]?.status == .notConfigured }) {
            messages.append("4 アプリとも背景の設定がありません")
        }
        if missedSwitchWhileWaitingForOS {
            messages.append("macOS の応答を待っています。戻らない場合は Atmos を起動し直してください")
        }
        return messages
    }

    public var hasWarning: Bool {
        !warningMessages.isEmpty
            || results.values.contains {
                if case .failed = $0.status { return true }
                return false
            }
    }

    public func isAssigned(_ slot: Slot) -> Bool {
        bookmarks[slot] != nil
    }

    // 開いたままの画面も定時や時計の変更に合わせて更新する。
    public var scheduleTime: Date { max(now(), warningTime) }

    public func switchTimes(at time: Date) -> SwitchTimes {
        customSwitchTimes ?? SwitchTime.automatic(at: time, in: prefecture)
    }

    public func nextSwitch(after time: Date) -> (at: Date, slot: Slot)? {
        guard mode == .auto, let lastWeather else { return nil }
        let current = slot(for: lastWeather.kind, at: time)
        for at in SwitchTime.boundaries(after: time, timesOn: switchTimes(at:)) {
            let next = slot(for: lastWeather.kind, at: at)
            if next != current { return (at, next) }
        }
        return nil
    }

    public func nextWeatherCheck(after time: Date) -> Date? {
        mode == .auto ? SwitchTime.nextWeatherCheck(after: time) : nil
    }

    public func setPrefecture(_ prefecture: Prefecture) {
        guard prefecture != self.prefecture else { return }
        lastWeather = nil
        store.lastWeather = nil
        self.prefecture = prefecture
        store.prefecture = prefecture
        finishedWeatherFetch = false
        jmaUnavailable = false
        releaseCameraHold()
        clockChanged()
        if mode == .auto { request(.init()) }
    }

    public func startCustomSwitchTimes() {
        guard customSwitchTimes == nil else { return }
        saveSwitchTimes(switchTimes(at: now()), apply: false)
    }

    public func setSwitchTime(_ period: TimeOfDay, minute: Int) {
        guard let times = customSwitchTimes else { return }
        let range = times.range(for: period)
        let value = min(max(minute, range.lowerBound), range.upperBound)
        guard let updated = SwitchTimes(
            day: period == .day ? value : times.day,
            evening: period == .evening ? value : times.evening,
            night: period == .night ? value : times.night)
        else { return }
        saveSwitchTimes(updated, apply: true)
    }

    public func useAutomaticSwitchTimes() {
        saveSwitchTimes(nil, apply: true)
    }

    private func saveSwitchTimes(_ times: SwitchTimes?, apply: Bool) {
        guard times != customSwitchTimes else { return }
        customSwitchTimes = times
        store.customSwitchTimes = times
        guard mode == .auto else { return }
        clockChanged()
        if apply { request(.init(fetchWeather: false)) }
    }

    public func setDeferWhileCameraInUse(_ enabled: Bool) {
        guard enabled != deferWhileCameraInUse else { return }
        deferWhileCameraInUse = enabled
        store.deferWhileCameraInUse = enabled
        updateCameraMonitoring()
        if !enabled, isWaitingForCamera {
            releaseCameraHold()
            request(.init(fetchWeather: false))
        }
    }

    public func setSlowTransition(_ enabled: Bool) {
        slowTransition = enabled
        store.slowTransition = enabled
    }

    public func start() {
        clockChanged()
        updateCameraMonitoring()
        request(.init(useSavedFirst: true, checkAtStartup: true))
    }

    public func enableAutoSwitch() {
        guard mode == .paused, requiredPhotosAssigned else { return }
        mode = .auto
        store.mode = mode
        finishedWeatherFetch = false
        clockChanged()
        updateCameraMonitoring()
        request(.init(isManual: true))
    }

    public func pause() {
        mode = .paused
        store.mode = mode
        pending = nil
        permission?.stop()
        switchTask?.cancel()
        releaseCameraHold()
        updateCameraMonitoring()
        clockChanged()
    }

    public func terminate() {
        let deadline = DispatchTime.now() + .seconds(2)
        pending = nil
        permission?.stop()
        switchTask?.cancel()
        guard permission?.transitionStarted == true, let target = transitionTarget else { return }
        // 終了手続きの間はメインスレッドの処理が進まないので、直列キューに直接積む。
        let finished = DispatchSemaphore(value: 0)
        osQueue.async { [service] in
            defer { finished.signal() }
            for app in target.apps {
                _ = service.apply(target.bookmark, to: app, mayWrite: { true })
            }
        }
        _ = finished.wait(timeout: deadline)
    }

    public func applyNow() {
        guard requiredPhotosAssigned else { return }
        request(.init(isManual: true))
    }

    public func wake() {
        clockChanged()
        if mode == .auto { request(.init(useSavedFirst: true)) }
    }

    public func clockChanged() {
        let time = now()
        nextScheduledAt = mode == .auto ? SwitchTime.next(after: time, custom: customSwitchTimes) : nil
        updateTimer(at: time)
    }

    func scheduled(at time: Date) {
        guard mode == .auto else { return }
        if waitingForOS { missedSwitchWhileWaitingForOS = true }
        request(.init(scheduledAt: time, fetchWeather: SwitchTime.checksWeather(at: time)))
    }

    private func updateTimer(at time: Date) {
        warningTime = time
        timer?.invalidate()
        timer = nil
        guard tracksClock, let scheduledAt = nextScheduledAt else { return }
        let deadline = weatherExpiresAt.flatMap { $0 > time ? min($0, scheduledAt) : nil } ?? scheduledAt
        let timer = Timer(fire: deadline, interval: 0, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.timerFired(deadline: deadline, scheduledAt: scheduledAt) }
        }
        self.timer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    func timerFired(deadline: Date, scheduledAt: Date) {
        var time = now()
        if deadline == scheduledAt || time >= scheduledAt {
            // 予定よりわずかに早く動いても、画面の予定は次へ進める。
            time = max(time, scheduledAt)
            scheduled(at: scheduledAt)
            nextScheduledAt = SwitchTime.next(after: time, custom: customSwitchTimes)
        }
        updateTimer(at: time)
    }

    private func request(_ request: SwitchRequest) {
        if switchTask != nil {
            if pending == nil { pending = request } else { pending?.merge(request) }
            return
        }
        let permission = SwitchPermission()
        self.permission = permission
        switchTask = Task {
            await run(request, permission: permission)
            missedSwitchWhileWaitingForOS = false
            switchTask = nil
            self.permission = nil
            if let next = pending {
                pending = nil
                self.request(next)
            }
        }
    }

    private func run(_ request: SwitchRequest, permission: SwitchPermission) async {
        if request.checkAtStartup {
            waitingForOS = true
            unavailableReason = await onOSQueue { service in
                do {
                    try service.settings.checkAvailability()
                    return nil
                } catch {
                    return error.localizedDescription
                }
            }
            await checkAssignedPhotos()
            waitingForOS = false
            guard mode == .auto else { return }
        }
        guard !Task.isCancelled else { return }

        if request.useSavedFirst || !request.fetchWeather, let lastWeather {
            await apply(
                lastWeather, at: SwitchTime.selection(at: now(), scheduledAt: request.scheduledAt),
                isManual: request.isManual, permission: permission)
            // 反映中に場所を変えた場合、天気は次の回に取り直す。
            guard self.lastWeather != nil else { return }
        }
        guard request.fetchWeather, !Task.isCancelled else { return }
        let prefecture = self.prefecture
        let response = await weatherClient.fetch(for: prefecture, waitForConnectivity: request.useSavedFirst)
        guard !Task.isCancelled, self.prefecture == prefecture else { return }

        let time = now()
        let selectionTime = SwitchTime.selection(at: time, scheduledAt: request.scheduledAt)
        let forecast = response.forecast?.weather(
            at: selectionTime.addingTimeInterval(5 * 60), now: time, areaCode: prefecture.jmaAreaCode)
        jmaUnavailable = forecast == nil
        finishedWeatherFetch = true
        if let observation = response.observation {
            lastWeather = SavedWeather(
                kind: observation.weather.kind(jma: forecast), succeededAt: observation.receivedAt)
            store.lastWeather = lastWeather
        }
        updateTimer(at: selectionTime)
        if let lastWeather, response.observation != nil || !request.useSavedFirst {
            await apply(lastWeather, at: selectionTime, isManual: request.isManual, permission: permission)
        }
    }

    public func checkAssignedPhotos() async {
        for slot in Slot.allCases {
            guard let bookmark = bookmarks[slot] else { continue }
            let thumbnail = await onOSQueue { $0.verify(bookmark) }
            update(slot, checked: bookmark, thumbnail: thumbnail)
        }
    }

    public func capture(for slot: Slot) async {
        guard beginCapture() else { return }
        defer { isCapturing = false }
        switch await onOSQueue({ $0.capture() }) {
        case .candidate(let bookmark, let thumbnail):
            candidate = Candidate(slot: slot, thumbnail: thumbnail, bookmark: bookmark)
        case .noPhoto:
            captureNotice = (slot, "Photo Booth を開き、画面右上のカメラのアイコンから「背景」をオンにして、写真を選んでください")
        case .failed(let reason):
            captureNotice = (slot, reason)
        }
    }

    public func registerPhoto(
        for slot: Slot, chooseImage: @MainActor () async -> URL?, chooseFolder: @MainActor (URL) async -> URL?
    ) async {
        guard beginCapture() else { return }
        defer {
            registeringSlot = nil
            isCapturing = false
        }
        guard await registration.checkAvailability() else {
            captureNotice = (slot, "この Mac では画像ファイルを直接登録できません。Photo Booth から取り込んでください。")
            return
        }
        guard let image = await chooseImage() else { return }
        let folderNotice = "写真の保管フォルダを使えません。もう一度画像を選び、フォルダの窓ではそのまま「許可」を押すか、Photo Booth から取り込んでください。"
        let photoNotice = "この写真を割り当てられません。別の画像を選ぶか、Photo Booth から取り込んでください。"
        var endAccess: (@Sendable () -> Void)?
        if let saved = store.backgroundFolderBookmark {
            endAccess = await registration.restoreAccess(saved)
        }
        if endAccess == nil {
            store.backgroundFolderBookmark = nil
            guard let folder = await chooseFolder(registration.folder) else { return }
            guard registration.matchesFolder(folder) else {
                captureNotice = (slot, folderNotice)
                return
            }
            store.backgroundFolderBookmark = await registration.bookmark(for: folder)
        }

        registeringSlot = slot
        switch await registration.register(image, endAccess: endAccess) {
        case .success(let bookmark):
            guard let thumbnail = await onOSQueue({ $0.verify(bookmark) }) else {
                captureNotice = (slot, photoNotice)
                return
            }
            assign(slot, bookmark: bookmark, thumbnail: thumbnail)
        case .failure(.folderUnavailable):
            store.backgroundFolderBookmark = nil
            captureNotice = (slot, folderNotice)
        case .failure(.photoUnavailable):
            captureNotice = (slot, photoNotice)
        }
    }

    private func beginCapture() -> Bool {
        guard !isCapturing else { return false }
        isCapturing = true
        candidate = nil
        captureNotice = nil
        return true
    }

    public func confirmCandidate() {
        guard let candidate else { return }
        self.candidate = nil
        assign(candidate.slot, bookmark: candidate.bookmark, thumbnail: candidate.thumbnail)
    }

    private func assign(_ slot: Slot, bookmark: Data, thumbnail: CGImage) {
        bookmarks[slot] = bookmark
        store.save(bookmarks)
        update(slot, checked: bookmark, thumbnail: thumbnail)
        if mode == .auto { request(.init()) }
    }

    public func cancelCandidate() {
        candidate = nil
    }

    public func clearEveningPhoto(for slot: Slot) {
        guard !isCapturing, slot.timeOfDay == .evening, bookmarks.removeValue(forKey: slot) != nil else { return }
        store.save(bookmarks)
        thumbnails[slot] = nil
        unusableSlots.remove(slot)
        if captureNotice?.slot == slot { captureNotice = nil }
        if mode == .auto { request(.init()) }
    }

    private func slot(for weather: WeatherKind, at time: Date) -> Slot {
        let preferred = SwitchTime.slot(for: weather, at: time, times: switchTimes(at: time))
        return preferred.timeOfDay == .evening && !isAssigned(preferred) ? Slot(.day, weather) : preferred
    }

    private func updateCameraMonitoring() {
        let enabled = mode == .auto && deferWhileCameraInUse
        guard enabled != monitorsCamera else { return }
        monitorsCamera = enabled
        osQueue.async { [camera, weak self] in
            if enabled {
                camera.start { Task { @MainActor in self?.cameraChanged() } }
            } else {
                camera.stop()
            }
        }
    }

    private func cameraChanged() {
        guard isWaitingForCamera else { return }
        cameraHold = .waiting
        reviewCamera()
    }

    private func reviewCamera() {
        cameraReview?.cancel()
        cameraReview = Task {
            guard !Task.isCancelled else { return }
            let inUse = await onOSQueue { [camera] _ in camera.isInUse() }
            if !inUse, !Task.isCancelled { await cameraStopDelay() }
            guard !Task.isCancelled else { return }
            cameraReview = nil
            if !inUse {
                cameraHold = .finished
                request(.init(fetchWeather: false))
            }
        }
    }

    private func releaseCameraHold() {
        cameraHold = .none
        cameraReview?.cancel()
        cameraReview = nil
    }

    private func holdForCamera() async -> Bool {
        guard monitorsCamera else { return false }
        if cameraHold != .waiting {
            let inUse = await onOSQueue { [camera] _ in camera.isInUse() }
            guard monitorsCamera, !Task.isCancelled else { return false }
            if inUse {
                // 場所が変わって天気がなければ、この回を見送るだけにする。
                guard lastWeather != nil else { return true }
                cameraHold = .waiting
            }
        }
        guard cameraHold == .waiting else { return false }
        // 保留にする前に止まった通知は捨てているので、ここでも見直す。
        if cameraReview == nil { reviewCamera() }
        return true
    }

    private func apply(
        _ weather: SavedWeather, at time: Date, isManual: Bool, permission: SwitchPermission
    ) async {
        let prefecture = self.prefecture
        let slot = slot(for: weather.kind, at: time)
        guard let bookmark = bookmarks[slot] else { return }
        let folderBookmark = slowTransition ? store.backgroundFolderBookmark : nil
        waitingForOS = true
        defer { waitingForOS = false }
        let thumbnail = await onOSQueue { $0.verify(bookmark) }
        update(slot, checked: bookmark, thumbnail: thumbnail)
        // 保留を判断した回は、保留にならなければカメラは使われていない。
        let checksCameraForHold = !isManual && monitorsCamera
        if !isManual, await holdForCamera() { return }
        releaseCameraHold()
        guard let thumbnail else { return }
        let selection = Selection(
            slot: slot, prefecture: prefecture, thumbnail: thumbnail, weather: weather.kind,
            succeededAt: weather.succeededAt)
        var frames: [MeetingApp: [Data]] = [:]
        if let folderBookmark, !checksCameraForHold, !Task.isCancelled,
            await onOSQueue({ [camera] _ in camera.isInUse() }), !Task.isCancelled
        {
            frames = await onOSQueue { [prepareTransition, registration] service in
                prepareTransition(service, bookmark, folderBookmark, registration)
            }
        }
        guard !Task.isCancelled else { return }
        let apps = MeetingApp.allCases.filter { frames[$0] != nil }
        let process = ProcessInfo.processInfo
        let activity = apps.isEmpty ? nil : process.beginActivity(
            options: .userInitiatedAllowingIdleSystemSleep, reason: "背景写真の切替")
        defer {
            if let activity { process.endActivity(activity) }
            transitionTarget = nil
            permission.finishTransition()
        }
        if !apps.isEmpty {
            transitionTarget = (bookmark, apps)
            await applyTransitionSteps(frames, to: apps, permission: permission)
        }

        let transitionStarted = permission.transitionStarted
        let now = self.now
        for app in MeetingApp.allCases {
            // 途中の画像を背景に残さないよう、一時停止の後でも本来の写真を適用する。
            let finishesTransition = transitionStarted && frames[app] != nil
            if Task.isCancelled && !finishesTransition { continue }
            let result = await onOSQueue { service in
                service.apply(bookmark, to: app, mayWrite: { finishesTransition || permission.mayWrite })
                    .map { AppResult(status: $0, checkedAt: now()) }
            }
            if let result {
                self.selection = selection
                results[app] = result
            }
        }
    }

    private func applyTransitionSteps(
        _ frames: [MeetingApp: [Data]], to apps: [MeetingApp], permission: SwitchPermission
    ) async {
        for index in 0..<9 {
            guard !Task.isCancelled else { return }
            let startedAt: ContinuousClock.Instant? = await onOSQueue { service in
                guard permission.beginTransitionStep() else { return nil }
                let startedAt = ContinuousClock.now
                for app in apps {
                    if let frame = frames[app]?[index] {
                        _ = service.apply(frame, to: app, mayWrite: { permission.mayWrite })
                    }
                }
                return startedAt
            }
            guard let startedAt, !Task.isCancelled else { return }
            waitingForOS = false
            await transitionDelay(startedAt)
            waitingForOS = true
        }
    }

    func waitForSwitches() async {
        while let task = switchTask { await task.value }
    }

    func waitForCameraReview() async {
        await cameraReview?.value
    }

    /// 点検を待つ間に割り当てが変わっていたら、古い写真の結果なので捨てる。
    private func update(_ slot: Slot, checked bookmark: Data, thumbnail: CGImage?) {
        guard bookmarks[slot] == bookmark else { return }
        thumbnails[slot] = thumbnail
        if thumbnail == nil {
            unusableSlots.insert(slot)
        } else {
            unusableSlots.remove(slot)
        }
    }

    private func onOSQueue<T: Sendable>(
        _ work: @escaping @Sendable (BackgroundService) -> T
    ) async -> T {
        await withCheckedContinuation { continuation in
            osQueue.async { [service] in continuation.resume(returning: work(service)) }
        }
    }
}
