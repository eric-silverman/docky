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
