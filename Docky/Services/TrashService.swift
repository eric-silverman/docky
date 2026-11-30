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
import os

private let log = Logger(subsystem: "gt.quintero.Docky", category: "Trash")

final class TrashService: ObservableObject {
    static let shared = TrashService()

    @Published private(set) var isEmpty = true

    private var lastSignature: [String] = []
    private var pollTimer: Timer?
    /// Drops Finder answers that arrive after a newer refresh started.
    private var finderQueryGeneration = 0

    private init() {
        refresh()
        // ponytail: 1s stat poll over a handful of folders; cheap and works without FDA, unlike a vnode watcher.
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            guard let self, self.signature() != self.lastSignature else { return }
            self.refresh()
        }
        // .common so it keeps firing during drags and menu tracking.
        RunLoop.main.add(timer, forMode: .common)
        pollTimer = timer
    }

    deinit {
        pollTimer?.invalidate()
    }

    func refresh() {
        lastSignature = signature()
        finderQueryGeneration += 1

        var anyItems = false
        for url in trashURLs() where modificationTime(of: url) != nil {
            guard let contents = try? FileManager.default.contentsOfDirectory(
                at: url,
                includingPropertiesForKeys: nil,
                options: [.skipsHiddenFiles]
            ) else {
                log.debug("listing blocked: \(url.path, privacy: .public); asking Finder")
                refreshViaFinder()
                return
            }
            log.debug("\(url.path, privacy: .public): \(contents.count) items")
            anyItems = anyItems || !contents.isEmpty
        }
        isEmpty = !anyItems
    }

    private func refreshViaFinder() {
        let generation = finderQueryGeneration
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let count = try? AppleScriptService.shared.executeDescriptorOnScriptQueue(
                source: "tell application id \"com.apple.finder\" to count items of trash"
            )?.int32Value
            log.debug("Finder trash count: \(count.map(String.init) ?? "error", privacy: .public)")
            guard let count else { return }
            DispatchQueue.main.async {
                guard let self, self.finderQueryGeneration == generation else { return }
                self.isEmpty = count == 0
            }
        }
    }

    private func trashURLs() -> [URL] {
        let home = FileManager.default.homeDirectoryForCurrentUser
        // Local volumes only: this runs on the main thread every second, and
        // stat() on a hung network mount would freeze the dock.
        let volumes = (FileManager.default.mountedVolumeURLs(
            includingResourceValuesForKeys: [.volumeIsLocalKey],
            options: [.skipHiddenVolumes]
        ) ?? []).filter { (try? $0.resourceValues(forKeys: [.volumeIsLocalKey]))?.volumeIsLocal == true }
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
