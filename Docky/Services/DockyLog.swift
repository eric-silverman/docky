//
//  DockyLog.swift
//  Docky
//

import Foundation
import os

private let logger = Logger(subsystem: "gt.quintero.Docky", category: "General")

/// Drop-in for NSLog. Current macOS logs NSLog's text as `<private>`, so it
/// never showed in Console or `log show`; this logs it as public text.
func dockyLog(_ format: String, _ args: CVarArg...) {
    let message = args.isEmpty ? format : String(format: format, arguments: args)
    logger.log("\(message, privacy: .public)")
}
