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
        public let thumbnail: CGImage
        public let weather: WeatherKind
        public let succeededAt: Date
        public let usesSavedWeather: Bool
    }

    public private(set) var unavailableReason: String?
    public private(set) var mode: SwitchMode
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
    private let now: @Sendable () -> Date
    private let tracksClock: Bool
    private var lastWeather: SavedWeather?
    private var finishedWeatherFetch = false
    private var warningTime: Date
    @ObservationIgnored private var waitingForOS = false
    private var missedSwitchWhileWaitingForOS = false

    @ObservationIgnored private var switchTask: Task<Void, Never>?
    @ObservationIgnored private var pending: SwitchRequest?
    @ObservationIgnored private var permission: SwitchPermission?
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
        registration: BackgroundRegistration = .system
    ) {
        let store = AssignmentStore(defaults: defaults)
        self.store = store
        service = BackgroundService(settings: settings)
        self.registration = registration
        self.weatherClient = weatherClient
        self.now = now
        self.tracksClock = tracksClock
        bookmarks = store.load()
        mode = store.mode
        lastWeather = store.lastWeather
        warningTime = now()
    }

    public var requiredPhotosAssigned: Bool {
        Slot.allCases.allSatisfy { $0.timeOfDay == .evening || isAssigned($0) }
    }
    public var weatherUnavailable: Bool { finishedWeatherFetch && lastWeather == nil }
    private var weatherExpiresAt: Date? { lastWeather?.succeededAt.addingTimeInterval(2 * 3600) }

    public var warningMessages: [String] {
        var messages = Slot.allCases.filter { unusableSlots.contains($0) }
            .map { "\($0.name)の写真を取得できません。割り当て直してください" }
        if mode == .auto {
            if !requiredPhotosAssigned { messages.append("昼と夜の空いている枠に写真を割り当ててください") }
            if weatherUnavailable {
                messages.append("天気を一度も取得できていません")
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

    public func start() {
        clockChanged()
        request(.init(useSavedFirst: true, checkAtStartup: true))
    }

    public func enableAutoSwitch() {
        guard mode == .paused, requiredPhotosAssigned else { return }
        mode = .auto
        store.mode = mode
        finishedWeatherFetch = false
        clockChanged()
        request(.init())
    }

    public func pause() {
        mode = .paused
        store.mode = mode
        pending = nil
        permission?.stop()
        switchTask?.cancel()
        clockChanged()
    }

    public func applyNow() {
        guard requiredPhotosAssigned else { return }
        request(.init())
    }

    public func wake() {
        clockChanged()
        if mode == .auto { request(.init(useSavedFirst: true)) }
    }

    public func clockChanged() {
        let time = now()
        nextScheduledAt = mode == .auto ? SwitchTime.next(after: time) : nil
        updateTimer(at: time)
    }

    func scheduled(at time: Date) {
        guard mode == .auto else { return }
        if waitingForOS { missedSwitchWhileWaitingForOS = true }
        request(.init(scheduledAt: time))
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

    private func timerFired(deadline: Date, scheduledAt: Date) {
        let time = now()
        if deadline == scheduledAt || time >= scheduledAt {
            scheduled(at: scheduledAt)
            nextScheduledAt = SwitchTime.next(after: max(time, scheduledAt))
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

        if request.useSavedFirst, let lastWeather {
            await apply(
                lastWeather, at: SwitchTime.selection(at: now(), scheduledAt: request.scheduledAt),
                saved: true, permission: permission)
        }
        guard !Task.isCancelled else { return }
        let response = await weatherClient.fetch(waitForConnectivity: request.useSavedFirst)
        guard !Task.isCancelled else { return }

        let time = now()
        let selectionTime = SwitchTime.selection(at: time, scheduledAt: request.scheduledAt)
        let forecast = response.forecast?.weather(at: selectionTime, now: time)
        jmaUnavailable = forecast == nil
        finishedWeatherFetch = true
        if let observation = response.observation {
            lastWeather = SavedWeather(
                kind: observation.weather.kind(jma: forecast), succeededAt: observation.receivedAt)
            store.lastWeather = lastWeather
        }
        updateTimer(at: time)
        let useSaved = response.observation == nil
        if let lastWeather, !useSaved || !request.useSavedFirst {
            await apply(lastWeather, at: selectionTime, saved: useSaved, permission: permission)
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

    private func apply(
        _ weather: SavedWeather, at time: Date, saved: Bool, permission: SwitchPermission
    ) async {
        let preferred = SwitchTime.slot(for: weather.kind, at: time)
        let slot = preferred.timeOfDay == .evening && !isAssigned(preferred)
            ? Slot(.day, weather.kind) : preferred
        guard let bookmark = bookmarks[slot] else { return }
        waitingForOS = true
        defer { waitingForOS = false }
        let thumbnail = await onOSQueue { $0.verify(bookmark) }
        update(slot, checked: bookmark, thumbnail: thumbnail)
        guard let thumbnail else { return }
        let selection = Selection(
            slot: slot, thumbnail: thumbnail, weather: weather.kind,
            succeededAt: weather.succeededAt, usesSavedWeather: saved)
        let now = self.now
        for app in MeetingApp.allCases {
            guard !Task.isCancelled else { return }
            let result = await onOSQueue { service in
                service.apply(bookmark, to: app, mayWrite: { permission.mayWrite })
                    .map { AppResult(status: $0, checkedAt: now()) }
            }
            if let result {
                self.selection = selection
                results[app] = result
            }
        }
    }

    func waitForSwitches() async {
        while let task = switchTask { await task.value }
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
