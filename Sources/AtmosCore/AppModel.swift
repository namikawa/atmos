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

    public private(set) var unavailableReason: String?
    public private(set) var thumbnails: [Slot: CGImage] = [:]
    public private(set) var unusableSlots: Set<Slot> = []
    public private(set) var results: [MeetingApp: AppResult] = [:]
    public private(set) var isApplying = false

    public private(set) var isCapturing = false
    public private(set) var candidate: Candidate?
    public private(set) var captureNotice: (slot: Slot, message: String)?

    private(set) var bookmarks: [Slot: Data]
    private let store: AssignmentStore
    private let service: BackgroundService
    private let osQueue = DispatchQueue(
        label: "atmos.os-settings", qos: .userInitiated, autoreleaseFrequency: .workItem)

    public convenience init(appIdentifier: String) {
        self.init(settings: BackgroundSettings(appIdentifier: appIdentifier), defaults: .standard)
    }

    init(settings: BackgroundSettings, defaults: UserDefaults) {
        store = AssignmentStore(defaults: defaults)
        service = BackgroundService(settings: settings)
        bookmarks = store.load()
    }

    public func isAssigned(_ slot: Slot) -> Bool {
        bookmarks[slot] != nil
    }

    public func start() async {
        unavailableReason = await onOSQueue { service in
            do {
                try service.settings.checkAvailability()
                return nil
            } catch {
                return error.localizedDescription
            }
        }
        await checkAssignedPhotos()
    }

    public func checkAssignedPhotos() async {
        for slot in Slot.allCases {
            guard let bookmark = bookmarks[slot] else { continue }
            let thumbnail = await onOSQueue { $0.verify(bookmark) }
            update(slot, checked: bookmark, thumbnail: thumbnail)
        }
    }

    public func capture(for slot: Slot) async {
        guard !isCapturing else { return }
        isCapturing = true
        defer { isCapturing = false }
        candidate = nil
        captureNotice = nil
        switch await onOSQueue({ $0.capture() }) {
        case .candidate(let bookmark, let thumbnail):
            candidate = Candidate(slot: slot, thumbnail: thumbnail, bookmark: bookmark)
        case .noPhoto:
            captureNotice = (slot, "Photo Booth を開き、画面右上のカメラのアイコンから「背景」をオンにして、写真を選んでください")
        case .failed(let reason):
            captureNotice = (slot, reason)
        }
    }

    public func confirmCandidate() {
        guard let candidate else { return }
        self.candidate = nil
        bookmarks[candidate.slot] = candidate.bookmark
        store.save(bookmarks)
        update(candidate.slot, checked: candidate.bookmark, thumbnail: candidate.thumbnail)
    }

    public func cancelCandidate() {
        candidate = nil
    }

    public func apply(_ slot: Slot) async {
        guard !isApplying, let bookmark = bookmarks[slot] else { return }
        isApplying = true
        defer { isApplying = false }
        let outcome = await onOSQueue { $0.apply(bookmark) }
        update(slot, checked: bookmark, thumbnail: outcome.thumbnail)
        results.merge(outcome.results) { $1 }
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
