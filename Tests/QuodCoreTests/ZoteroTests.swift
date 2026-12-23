import SQLite3
import XCTest
@testable import QuodCore

final class ZoteroTests: XCTestCase {
    typealias Item = ZoteroLibrary.Attachment
    typealias Tab = ZoteroLibrary.Tab

    private func match(_ window: String, _ tabs: [Tab], _ items: [Item]) -> Int64? {
        ZoteroLibrary.tabTitle(window).flatMap { ZoteroLibrary.match(title: $0, tabs: tabs, attachments: items)?.itemID }
    }

    func testSavedTabsSettleTheDocument() {
        let items = [Item(itemID: 1, key: "A", path: "storage:a.pdf", title: "World Models"), Item(itemID: 2, key: "B", path: "storage:b.pdf", title: "World Models")]
        let one = "World Models - \u{2068}Ha\u{2069} - 2018"
        XCTAssertEqual(match("World Models - Ha - 2018 - Zotero", [Tab(title: one, itemID: 2)], items), 2)
        XCTAssertEqual(match("World Models - Ha - 2018 - Zotero", [Tab(title: one, itemID: 1), Tab(title: one, itemID: 2, isSelected: true)], items), 2)
        XCTAssertNil(match("World Models - Ha - 2018 - Zotero", [Tab(title: one, itemID: 1), Tab(title: one, itemID: 2)], items), "Two that look the same")
        XCTAssertNil(match("World Models - Zotero", [Tab(title: "World Models", itemID: nil)], [items[0]]), "A collection, not a paper")
    }

    func testLibraryIsSearchedWhenTheTabIsNotSavedYet() {
        let items = [
            Item(itemID: 1, key: "A", path: "storage:a.pdf", title: "Quantum Systems"),
            Item(itemID: 2, key: "B", path: "storage:b.pdf", title: "Learning H<sub>2</sub>O in Quantum Systems"),
            Item(itemID: 3, key: "C", path: "storage:c.html", title: "Learning H<sub>2</sub>O in Quantum Systems", isPDF: false),
            Item(itemID: 4, key: "D", path: "storage:d.pdf", title: "Learning H<sub>2</sub>O in Quantum Systems", isDeleted: true),
        ]
        XCTAssertEqual(match("Learning H2O in Quantum Systems - Huang et al. - 2020 - Zotero", [], items), 2)
        XCTAssertNil(match("Learning H2O in Quantum Systems - Zotero", [], items + [Item(itemID: 5, key: "E", path: "storage:supplement.pdf", title: items[1].title)]), "Paper or supplement?")
        XCTAssertNil(match("Something Else Entirely - Zotero", [], items))
        XCTAssertNil(match("Zotero", [], items))
    }

    func testFilesOfAttachments() {
        let folder = URL(filePath: "/data")
        func path(_ path: String, base: String? = nil) -> String? { ZoteroLibrary.file(of: Item(itemID: 1, key: "KEY", path: path, title: ""), folder: folder, base: base)?.path }
        XCTAssertEqual(path("storage:a b.pdf"), "/data/storage/KEY/a b.pdf")
        XCTAssertEqual(path("/papers/a.pdf"), "/papers/a.pdf")
        XCTAssertEqual(path("attachments:sub/a.pdf", base: "/base"), "/base/sub/a.pdf")
        XCTAssertNil(path("attachments:sub/a.pdf"))
    }

    /// A whole profile and library, with the newest entries still in the log beside a library held open, as Zotero has it.
    func testFindsTheFileWhileTheLibraryIsInUse() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "quod-zotero-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let (support, data) = (root.appending(path: "support"), root.appending(path: "my library"))
        try FileManager.default.createDirectory(at: support.appending(path: "Profiles/x"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
        try "[General]\nVersion=2\n[Profile0]\nIsRelative=1\nPath=Profiles/x\nDefault=1\n".write(to: support.appending(path: "profiles.ini"), atomically: true, encoding: .utf8)
        try "user_pref(\"extensions.zotero.dataDir\", \"\(data.path)\");\nuser_pref(\"extensions.zotero.useDataDir\", true);\n"
            .write(to: support.appending(path: "Profiles/x/prefs.js"), atomically: true, encoding: .utf8)
        try #"{"windows":[{"type":"pane","tabs":[{"type":"library","title":"Mine","data":{}},{"type":"reader","title":"Shadows - Huang - 2020","data":{"itemID":7},"selected":true}]}]}"#
            .write(to: support.appending(path: "Profiles/x/session.json"), atomically: true, encoding: .utf8)
        var database: OpaquePointer?
        XCTAssertEqual(sqlite3_open(data.appending(path: "zotero.sqlite").path, &database), SQLITE_OK)
        defer { sqlite3_close(database) }
        XCTAssertEqual(sqlite3_exec(database, """
            PRAGMA journal_mode=WAL; PRAGMA locking_mode=EXCLUSIVE;
            CREATE TABLE items (itemID INTEGER PRIMARY KEY, key TEXT); CREATE TABLE deletedItems (itemID INTEGER PRIMARY KEY);
            CREATE TABLE itemAttachments (itemID INTEGER PRIMARY KEY, parentItemID INT, contentType TEXT, path TEXT);
            CREATE TABLE fields (fieldID INTEGER PRIMARY KEY, fieldName TEXT); CREATE TABLE itemData (itemID INT, fieldID INT, valueID INT);
            CREATE TABLE itemDataValues (valueID INTEGER PRIMARY KEY, value);
            INSERT INTO fields VALUES (1, 'title'); INSERT INTO items VALUES (6, 'PARENT'), (7, 'CHILD');
            INSERT INTO itemDataValues VALUES (1, 'Shadows of Many States'); INSERT INTO itemData VALUES (6, 1, 1);
            INSERT INTO itemAttachments VALUES (7, 6, 'application/pdf', 'storage:Huang.pdf');
            """, nil, nil, nil), SQLITE_OK)
        let library = ZoteroLibrary(support: support, home: root)
        let expected = data.appending(path: "storage/CHILD/Huang.pdf").path
        XCTAssertEqual(library.document(windowTitle: "Shadows - Huang - 2020 - Zotero")?.path, expected)
        XCTAssertEqual(library.document(windowTitle: "Shadows of Many States - Huang - 2020 - Zotero")?.path, expected, "Not among the saved tabs")
        XCTAssertNil(library.document(windowTitle: "Mine - Zotero"))
    }
}
