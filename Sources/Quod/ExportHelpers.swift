import AppKit
import Foundation
import UniformTypeIdentifiers

enum ExportHelpers {
    static func copyText(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    @MainActor
    static func saveData(_ data: Data, suggestedName: String, contentType: UTType) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = suggestedName
        panel.allowedContentTypes = [contentType]
        panel.canCreateDirectories = true
        if panel.runModal() == .OK, let url = panel.url {
            do {
                try data.write(to: url, options: .atomic)
            } catch {
                let alert = NSAlert(error: error)
                alert.runModal()
            }
        }
    }

    static func openScript(script: String, prefix: String, fileExtension: String) {
        let dir = FileManager.default.temporaryDirectory.appending(path: "quod-scripts", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withYear, .withMonth, .withDay, .withTime]
        let stamp = formatter.string(from: Date()).replacingOccurrences(of: ":", with: "-")
        let fileURL = dir.appending(path: "\(prefix)-\(stamp).\(fileExtension)")
        do {
            try script.write(to: fileURL, atomically: true, encoding: .utf8)
        } catch {
            NSLog("Quod: failed to write script: %@", error.localizedDescription)
            return
        }
        if fileExtension == "wl" {
            let appCandidates = ["/Applications/Mathematica.app", "/Applications/Wolfram.app"]
            if let appPath = appCandidates.first(where: { FileManager.default.fileExists(atPath: $0) }) {
                let appURL = URL(fileURLWithPath: appPath)
                NSWorkspace.shared.open([fileURL], withApplicationAt: appURL, configuration: NSWorkspace.OpenConfiguration())
                return
            }
        }
        if !NSWorkspace.shared.open(fileURL) {
            NSWorkspace.shared.activateFileViewerSelecting([fileURL])
        }
    }

    static func openInMathematica(script: String, prefix: String) {
        openScript(script: script, prefix: prefix, fileExtension: "wl")
    }
}
