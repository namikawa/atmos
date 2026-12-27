import Foundation
internal import OSBridge

struct BackgroundRegistration: Sendable {
    enum Failure: Error {
        case folderUnavailable, photoUnavailable
    }

    let folder: URL
    let isAvailable: @Sendable () -> Bool
    let resolveFolder: @Sendable (Data) -> URL?
    let startAccess: @Sendable (URL) -> Bool
    let stopAccess: @Sendable (URL) -> Void
    let makeFolderBookmark: @Sendable (URL) throws -> Data
    let addImage: @Sendable (URL) async throws -> URL
    let makePhotoBookmark: @Sendable (URL) throws -> Data

    static let system = Self(
        folder: URL.homeDirectory.appending(
            path: "Library/Group Containers/group.com.apple.portrait.BackgroundReplacement", directoryHint: .isDirectory),
        isAvailable: { OSBackgroundRegistration.isAvailable() },
        resolveFolder: { bookmark in
            var stale = false
            let url = try? URL(
                resolvingBookmarkData: bookmark, options: [.withSecurityScope, .withoutUI],
                relativeTo: nil, bookmarkDataIsStale: &stale)
            return stale ? nil : url
        },
        startAccess: { $0.startAccessingSecurityScopedResource() },
        stopAccess: { $0.stopAccessingSecurityScopedResource() },
        makeFolderBookmark: { try $0.bookmarkData(options: .withSecurityScope) },
        addImage: { try await OSBackgroundRegistration.registerImage($0) },
        makePhotoBookmark: { try $0.bookmarkData(options: .withoutImplicitSecurityScope) })

    func matchesFolder(_ url: URL) -> Bool {
        url.standardizedFileURL.path == folder.standardizedFileURL.path
    }

    @concurrent func checkAvailability() async -> Bool { isAvailable() }

    @concurrent func restoreAccess(_ bookmark: Data) async -> (@Sendable () -> Void)? {
        restoreAccessSynchronously(bookmark)
    }

    func restoreAccessSynchronously(_ bookmark: Data) -> (@Sendable () -> Void)? {
        guard let url = resolveFolder(bookmark), matchesFolder(url), startAccess(url) else { return nil }
        return { stopAccess(url) }
    }

    @concurrent func bookmark(for folder: URL) async -> Data? { try? makeFolderBookmark(folder) }

    @concurrent func register(_ image: URL, endAccess: (@Sendable () -> Void)?) async -> Result<Data, Failure> {
        defer { endAccess?() }
        let registered: URL
        do {
            registered = try await addImage(image)
        } catch {
            return (error as? CocoaError)?.code == .fileWriteNoPermission
                ? .failure(.folderUnavailable) : .failure(.photoUnavailable)
        }
        guard let bookmark = try? makePhotoBookmark(registered) else { return .failure(.photoUnavailable) }
        return .success(bookmark)
    }
}
