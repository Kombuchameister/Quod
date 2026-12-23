import Foundation
import SQLite3

/// Finds the PDF that a Zotero window shows. Zotero tells accessibility tools nothing but the window's title, so the title is looked
/// up in the tabs Zotero has saved, then in its library. Zotero's own files are only read, and nothing is asked of Zotero itself.
struct ZoteroLibrary: Sendable {
    var support: URL = FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library/Application Support/Zotero")
    var home: URL = FileManager.default.homeDirectoryForCurrentUser

    struct Attachment: Sendable, Equatable {
        var itemID: Int64
        var key: String
        var path: String
        /// The title of the item it belongs to, or its own when it stands alone.
        var title: String
        var isPDF = true
        var isDeleted = false
    }

    struct Tab: Sendable, Equatable {
        var title: String
        /// nil for a tab that shows no document, such as the library.
        var itemID: Int64?
        var isSelected = false
    }

    /// nil when no document, or more than one, fits the title: the wrong paper would be worse than none.
    func document(windowTitle: String) -> URL? {
        guard let profile, let title = Self.tabTitle(windowTitle) else { return nil }
        let settings = Self.settings((try? String(contentsOf: profile.appending(path: "prefs.js"), encoding: .utf8)) ?? "")
        let named = settings["extensions.zotero.dataDir"].map { URL(filePath: $0) }
        let folder = [named, home.appending(path: "Zotero")].compactMap { $0 }
            .first { FileManager.default.fileExists(atPath: $0.appending(path: "zotero.sqlite").path) }
        guard let folder else { return nil }
        let tabs = (try? Data(contentsOf: profile.appending(path: "session.json"))).map(Self.tabs) ?? []
        guard let found = Self.match(title: title, tabs: tabs, attachments: Self.attachments(in: folder.appending(path: "zotero.sqlite"))) else { return nil }
        return Self.file(of: found, folder: folder, base: settings["extensions.zotero.baseAttachmentPath"])
    }

    /// The profile Zotero opens by itself.
    private var profile: URL? {
        guard let text = try? String(contentsOf: support.appending(path: "profiles.ini"), encoding: .utf8) else { return nil }
        var sections: [[String: String]] = []
        for line in text.split(whereSeparator: \.isNewline) {
            if line.hasPrefix("[") { sections.append([:]); continue }
            let parts = line.split(separator: "=", maxSplits: 1).map(String.init)
            if parts.count == 2, !sections.isEmpty { sections[sections.count - 1][parts[0]] = parts[1] }
        }
        let profiles = sections.filter { $0["Path"] != nil }
        guard let chosen = profiles.first(where: { $0["Default"] == "1" }) ?? profiles.first, let path = chosen["Path"] else { return nil }
        return chosen["IsRelative"] == "0" ? URL(filePath: path) : support.appending(path: path)
    }

    /// The text settings in a `prefs.js`.
    static func settings(_ text: String) -> [String: String] {
        var found: [String: String] = [:]
        for line in text.split(whereSeparator: \.isNewline) where line.hasPrefix("user_pref(") && line.hasSuffix(");") {
            let pair = "[" + line.dropFirst("user_pref(".count).dropLast(2) + "]"
            if let values = try? JSONSerialization.jsonObject(with: Data(pair.utf8)) as? [Any], values.count == 2,
               let name = values[0] as? String, let value = values[1] as? String { found[name] = value }
        }
        return found
    }

    /// The tabs in a `session.json`, and the documents open in windows of their own.
    static func tabs(_ data: Data) -> [Tab] {
        guard let session = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [] }
        return (session["windows"] as? [[String: Any]] ?? []).flatMap { window in
            (window["tabs"] as? [[String: Any]] ?? [window]).compactMap { tab in
                guard let title = tab["title"] as? String else { return nil }
                let item = (tab["data"] as? [String: Any])?["itemID"] ?? tab["itemID"]
                return Tab(title: title, itemID: (item as? NSNumber)?.int64Value, isSelected: tab["selected"] as? Bool ?? false)
            }
        }
    }

    /// The window's title without the program's name, or nil when nothing else is in it.
    static func tabTitle(_ windowTitle: String) -> String? {
        var title = plain(windowTitle)
        if title.hasSuffix(" - zotero") { title.removeLast(" - zotero".count) }
        return title.isEmpty || title == "zotero" ? nil : title
    }

    /// Lowercased, without markup, marks of writing direction and uneven spacing, which differ between a title and its tab.
    static func plain(_ text: String) -> String {
        text.replacingOccurrences(of: #"</?(i|b|sub|sup|sc|span)\b[^>]*>"#, with: "", options: [.regularExpression, .caseInsensitive])
            .replacingOccurrences(of: #"[\x{200E}\x{200F}\x{202A}-\x{202E}\x{2066}-\x{2069}]"#, with: "", options: .regularExpression)
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
            .precomposedStringWithCanonicalMapping.lowercased()
    }

    /// `title` is one that `tabTitle` gave.
    static func match(title: String, tabs: [Tab], attachments: [Attachment]) -> Attachment? {
        let same = tabs.filter { plain($0.title) == title }
        if !same.isEmpty {
            let documents = Set(same.compactMap(\.itemID))
            let selected = Set(same.filter(\.isSelected).compactMap(\.itemID))
            guard let item = documents.count == 1 ? documents.first : selected.count == 1 ? selected.first : nil else { return nil }
            return attachments.first { $0.itemID == item }
        }
        // Zotero saves its tabs with a delay, so a paper opened just now is looked for in the library.
        let scored = attachments.filter { $0.isPDF && !$0.isDeleted }.map { item in
            let file = plain((item.path as NSString).lastPathComponent.replacingOccurrences(of: "storage:", with: ""))
            let names = [plain(item.title), file, (file as NSString).deletingPathExtension]
            return (item, names.filter { $0.count >= 8 && PaperFinder.stands($0, in: title) }.map(\.count).max() ?? 0)
        }
        guard let best = scored.map(\.1).max(), best > 0 else { return nil }
        let fitting = scored.filter { $0.1 == best }
        return fitting.count == 1 ? fitting[0].0 : nil
    }

    static func file(of item: Attachment, folder: URL, base: String?) -> URL? {
        if item.path.hasPrefix("storage:") {
            return folder.appending(path: "storage").appending(path: item.key).appending(path: String(item.path.dropFirst("storage:".count)))
        }
        if item.path.hasPrefix("attachments:") {
            return base.map { URL(filePath: $0).appending(path: String(item.path.dropFirst("attachments:".count))) }
        }
        return item.path.hasPrefix("/") ? URL(filePath: item.path) : nil
    }

    /// Zotero keeps its library locked while it runs, so a copy is read and then deleted.
    static func attachments(in library: URL) -> [Attachment] {
        let files = FileManager.default
        let folder = files.temporaryDirectory.appending(path: "quod-zotero-\(UUID().uuidString)")
        defer { try? files.removeItem(at: folder) }
        let copy = folder.appending(path: "zotero.sqlite")
        do {
            try files.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            // The changes not yet merged go first: should Zotero merge them in between, the library copied next has them too.
            for suffix in ["-wal", "-journal"] where files.fileExists(atPath: library.path + suffix) {
                try files.copyItem(atPath: library.path + suffix, toPath: copy.path + suffix)
            }
            try files.copyItem(at: library, to: copy)
        } catch {
            NSLog("Quod: could not copy the Zotero library: %@", error.localizedDescription)
            return []
        }
        var database: OpaquePointer?
        defer { sqlite3_close(database) }
        guard sqlite3_open_v2(copy.path, &database, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK else { return [] }
        let query = """
            SELECT a.itemID, i.key, a.path, a.contentType = 'application/pdf',
                   a.itemID IN (SELECT itemID FROM deletedItems) OR ifnull(a.parentItemID IN (SELECT itemID FROM deletedItems), 0),
                   (SELECT v.value FROM itemData d JOIN itemDataValues v ON v.valueID = d.valueID JOIN fields f ON f.fieldID = d.fieldID
                    WHERE d.itemID = ifnull(a.parentItemID, a.itemID) AND f.fieldName = 'title')
            FROM itemAttachments a JOIN items i ON i.itemID = a.itemID WHERE a.path IS NOT NULL
            """
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }
        guard sqlite3_prepare_v2(database, query, -1, &statement, nil) == SQLITE_OK else {
            NSLog("Quod: could not read the Zotero library: %@", String(cString: sqlite3_errmsg(database)))
            return []
        }
        func text(_ column: Int32) -> String { sqlite3_column_text(statement, column).map { String(cString: $0) } ?? "" }
        var found: [Attachment] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            found.append(Attachment(itemID: sqlite3_column_int64(statement, 0), key: text(1), path: text(2), title: text(5),
                                    isPDF: sqlite3_column_int(statement, 3) != 0, isDeleted: sqlite3_column_int(statement, 4) != 0))
        }
        return found
    }
}
