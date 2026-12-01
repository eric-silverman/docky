//
//  FileDrag.swift
//  Docky
//
//  Drags a file out of the folder grid, List or fan with AppKit.
//  SwiftUI's `.onDrag` drags a temp copy from ~/Library/Caches/
//  com.apple.SwiftUI.Drag-…, so Finder and the Trash "moved" the copy and
//  left the original behind.
//

import AppKit
import SwiftUI
import UniformTypeIdentifiers

@MainActor
final class FileDragSource: NSObject, NSDraggingSource {
    static let shared = FileDragSource()
    private var isDragging = false

    private override init() {
        super.init()
        // A mouse-down means any earlier drag is over, so a drag whose
        // `endedAt` never arrived can't block file drags until relaunch.
        NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { event in
            MainActor.assumeIsolated { FileDragSource.shared.isDragging = false }
            return event
        }
    }

    /// The dragged item: the file's own URL, so Finder moves the original.
    static func draggingItem(for url: URL, at point: NSPoint) -> NSDraggingItem {
        let item = NSDraggingItem(pasteboardWriter: url as NSURL)
        item.setDraggingFrame(
            NSRect(x: point.x - 24, y: point.y - 24, width: 48, height: 48),
            contents: NSWorkspace.shared.icon(forFile: url.path)
        )
        return item
    }

    /// Starts a drag of `url` from the mouse-dragged `event`. Returns false
    /// when a drag is already running or there's no window to drag from.
    func begin(url: URL, event: NSEvent?) -> Bool {
        guard !isDragging, let event, event.type == .leftMouseDragged,
              let view = event.window?.contentView else { return false }
        let item = Self.draggingItem(for: url, at: view.convert(event.locationInWindow, from: nil))
        isDragging = true
        view.beginDraggingSession(with: [item], event: event, source: self)
        return true
    }

    // Finder then moves within a volume, copies across volumes or with
    // Option, and moves to the Trash. AppKit may ask only once, at drag
    // start with the cursor still over Docky, so don't vary by context.
    func draggingSession(
        _ session: NSDraggingSession,
        sourceOperationMaskFor context: NSDraggingContext
    ) -> NSDragOperation {
        [.copy, .move, .link, .generic, .delete]
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        isDragging = false
    }
}

extension View {
    /// Drag the file at `url` itself (not a copy) out to Finder, the Trash
    /// or another app. `onBegin` runs once the drag has started.
    func fileDrag(_ url: URL, onBegin: @escaping @MainActor () -> Void = {}) -> some View {
        simultaneousGesture(
            DragGesture(minimumDistance: 4).onChanged { _ in
                if FileDragSource.shared.begin(url: url, event: NSApp.currentEvent) {
                    onBegin()
                }
            }
        )
    }
}

/// Drops onto a folder (grid, List, or its dock tile), like Finder: files
/// move in; file promises (an image or file from Safari, Mail attachments)
/// are written there by their source; a link becomes a .webloc and text a
/// .txt file.
enum FileDrop {
    static let acceptedTypes = [UTType.fileURL.identifier, UTType.url.identifier, UTType.plainText.identifier]
        + NSFilePromiseReceiver.readableDraggedTypes

    /// Moves dropped files into `folder`, or saves what the drag carries
    /// there. Call from the drop handler: the drag pasteboard only holds
    /// promises while the drop is handled. `completion` runs once; a promise
    /// written after that reports a failure through `onLateFailure`, so it
    /// can't dismiss or clear a newer drag.
    @MainActor
    static func receive(
        _ providers: [NSItemProvider],
        into folder: URL,
        onLateFailure: @escaping @MainActor @Sendable (_ failure: String) -> Void,
        completion: @escaping @MainActor @Sendable (_ failures: [String]) -> Void
    ) {
        if providers.contains(where: { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }) {
            FolderItemInfo.moveDroppedFiles(providers: providers, into: folder, completion: completion)
            return
        }
        save(from: NSPasteboard(name: .drag), into: folder, onFailure: onLateFailure)
        completion([])
    }

    /// Whether `pasteboard` carries something `save` can turn into a file.
    static func canSave(_ pasteboard: NSPasteboard) -> Bool {
        pasteboard.canReadObject(forClasses: [NSFilePromiseReceiver.self], options: nil)
            || webURL(on: pasteboard) != nil
            || !(pasteboard.string(forType: .string) ?? "").isEmpty
    }

    /// Saves a non-file drag into `folder`: file promises first, else a link,
    /// else text. `onFailure` gets "name: reason" on the main actor.
    @MainActor
    static func save(
        from pasteboard: NSPasteboard,
        into folder: URL,
        onFailure: @escaping @MainActor @Sendable (String) -> Void
    ) {
        let receivers = pasteboard.readObjects(forClasses: [NSFilePromiseReceiver.self]) as? [NSFilePromiseReceiver] ?? []
        if !receivers.isEmpty {
            for receiver in receivers {
                receiver.receivePromisedFiles(atDestination: folder, options: [:], operationQueue: promiseQueue) { url, error in
                    guard let error else { return }
                    let failure = "\(url.lastPathComponent): \(error.localizedDescription)"
                    Task { @MainActor in onFailure(failure) }
                }
            }
            return
        }
        do {
            if let url = webURL(on: pasteboard) {
                let name = pasteboard.string(forType: NSPasteboard.PasteboardType("public.url-name"))
                try writeWebloc(url, named: name, into: folder)
            } else if let text = pasteboard.string(forType: .string), !text.isEmpty {
                try writeText(text, into: folder)
            }
        } catch {
            onFailure(error.localizedDescription)
        }
    }

    private static func webURL(on pasteboard: NSPasteboard) -> URL? {
        guard let string = pasteboard.string(forType: .URL), let url = URL(string: string),
              !url.isFileURL, url.scheme != nil else { return nil }
        return url
    }

    @discardableResult
    static func writeWebloc(_ url: URL, named name: String?, into folder: URL) throws -> URL {
        let data = try PropertyListSerialization.data(
            fromPropertyList: ["URL": url.absoluteString], format: .xml, options: 0
        )
        let base = fileName(from: name ?? "") ?? fileName(from: url.host ?? "") ?? "Link"
        let target = uniqueURL(in: folder, base: base, ext: "webloc")
        try data.write(to: target, options: .withoutOverwriting)
        return target
    }

    @discardableResult
    static func writeText(_ text: String, into folder: URL) throws -> URL {
        let firstLine = text.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        let target = uniqueURL(in: folder, base: fileName(from: firstLine) ?? "Text", ext: "txt")
        try Data(text.utf8).write(to: target, options: .withoutOverwriting)
        return target
    }

    /// A safe, visible file name from free text: no "/" or ":", no leading
    /// "." (hidden in Finder), at most 40 characters.
    static func fileName(from text: String) -> String? {
        let cleaned = text.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .drop(while: { $0 == "." || $0.isWhitespace })
        return cleaned.isEmpty ? nil : String(cleaned.prefix(40)).trimmingCharacters(in: .whitespaces)
    }

    /// "name.ext", or "name 2.ext", "name 3.ext"… if taken, like Finder.
    static func uniqueURL(in folder: URL, base: String, ext: String) -> URL {
        var candidate = folder.appendingPathComponent(base).appendingPathExtension(ext)
        var n = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = folder.appendingPathComponent("\(base) \(n)").appendingPathExtension(ext)
            n += 1
        }
        return candidate
    }

    private static let promiseQueue: OperationQueue = {
        let queue = OperationQueue()
        queue.qualityOfService = .userInitiated
        return queue
    }()
}
