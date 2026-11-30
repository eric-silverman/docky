//
//  TrashService.swift
//  Docky
//
//  The Dock's trash is the union of several folders: ~/.Trash, iCloud
//  Drive's ~/Library/Mobile Documents/.Trash, and .Trashes/<uid> on each
//  mounted volume. ~/.Trash is TCC-protected: without Full Disk Access (or
//  after a re-sign invalidates the grant) listing it fails, so we poll each
//  folder's mtime with stat() (works without FDA) and, when a listing is
//  blocked, ask Finder for the merged item count instead.
//

import AppKit
import Combine
import Foundation

final class TrashService: ObservableObject {
    static let shared = TrashService()

    @Published private(set) var isEmpty = true

    private var lastSignature: [String] = []
    private var pollTimer: Timer?

    private init() {
        refresh()
        // ponytail: 1s stat poll over a handful of folders; cheap and works without FDA, unlike a vnode watcher.
        pollTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            guard let self, self.signature() != self.lastSignature else { return }
            self.refresh()
        }
    }

    deinit {
        pollTimer?.invalidate()
    }

    func refresh() {
        lastSignature = signature()

        var anyItems = false
        for url in trashURLs() where modificationTime(of: url) != nil {
            guard let contents = try? FileManager.default.contentsOfDirectory(
                at: url,
                includingPropertiesForKeys: nil,
                options: [.skipsHiddenFiles]
            ) else {
                refreshViaFinder()
                return
            }
            anyItems = anyItems || !contents.isEmpty
        }
        isEmpty = !anyItems
    }

    private func refreshViaFinder() {
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let count = try? AppleScriptService.shared.executeDescriptorOnScriptQueue(
                source: "tell application id \"com.apple.finder\" to count items of trash"
            )?.int32Value
            guard let count else { return }
            DispatchQueue.main.async { self?.isEmpty = count == 0 }
        }
    }

    private func trashURLs() -> [URL] {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let volumes = FileManager.default.mountedVolumeURLs(
            includingResourceValuesForKeys: nil,
            options: [.skipHiddenVolumes]
        ) ?? []
        return [
            home.appendingPathComponent(".Trash", isDirectory: true),
            home.appendingPathComponent("Library/Mobile Documents/.Trash", isDirectory: true),
        ] + volumes
            .filter { $0.path != "/" }
            .map { $0.appendingPathComponent(".Trashes/\(getuid())", isDirectory: true) }
    }

    private func signature() -> [String] {
        trashURLs().map { url in
            guard let time = modificationTime(of: url) else { return "\(url.path):-" }
            return "\(url.path):\(time.tv_sec).\(time.tv_nsec)"
        }
    }

    private func modificationTime(of url: URL) -> timespec? {
        var info = stat()
        guard stat(url.path, &info) == 0 else { return nil }
        return info.st_mtimespec
    }
}
