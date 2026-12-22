import Foundation
import ObjectiveC

/// The whole way from a scan to removed files, in a home folder that exists only for the checks.
enum CleanupChecks {
    private static let home = FileManager.default.homeDirectoryForCurrentUser.path

    static func run() async {
        // Without this folder the service would clean the Mac that runs the checks.
        guard home.contains("/mirix-checks.") else { return check("cleanup: temporary home", false, home) }
        replaceTrash()
        await leftoverWithCaches()
        await changedAfterTheScan()
        await personalDataAndTrash()
        await documentsOfRemovedApp()
        await projects()
        await projectIsUsedAgain()
        await downloads()
        await updatePackages()
        questionBeforeDeleting()
    }

    // MARK: - Checks

    private static func leftoverWithCaches() async {
        let mac = FixtureMac(home: home)
        let folder = "\(home)/Library/Application Support/Zorblax Studio"
        mac.webData("Zorblax Studio")
        mac.file("~/Library/Application Support/Zorblax Studio/Code Cache/js/a", Data(count: 3_000_000))
        mac.file("~/Library/Application Support/Zorblax Studio/IndexedDB/a", Data(count: 2_000_000))
        var found = await scan(mac)
        let item = found.first { $0.id == "app_leftovers" }?.items.first { $0.path == folder }
        check("cleanup: leftover is listed", item != nil)
        check("cleanup: leftover is not selected", item?.isSelected == false)
        check("cleanup: reason and age", item?.detail.hasPrefix("app not installed, untouched 400 days") == true, item?.detail ?? "")

        let inside = found.filter { $0.id != "app_leftovers" }.flatMap(\.items).filter { $0.path.hasPrefix(folder + "/") }
        let size = (item?.sizeBytes ?? 0) + inside.reduce(0) { $0 + $1.sizeBytes }
        check("cleanup: every byte is counted once", !inside.isEmpty && size == FastDiskScanner.directorySizeSingleThread(atPath: folder), "\(size)")

        select(&found) { $0.path.hasPrefix(folder) }
        let result = await clean(found)
        check("cleanup: leftover and caches inside are removed", !exists(folder) && result.freedBytes == size, "\(result)")
    }

    private static func changedAfterTheScan() async {
        let mac = FixtureMac(home: home)
        mac.webData("Zorblax Studio")
        var found = await scan(mac)
        select(&found) { $0.path.hasSuffix("/Zorblax Studio") }
        mac.file("~/Library/Application Support/Zorblax Studio/Cookies", daysAgo: 0)
        _ = await clean(found)
        check("cleanup: data used after the scan stays", exists("\(home)/Library/Application Support/Zorblax Studio/Cookies"))
    }

    private static func personalDataAndTrash() async {
        for keeps in [true, false] {
            let mac = FixtureMac(home: home)
            mac.webData("Zorblax Studio")
            mac.file("~/Library/Caches/com.zorblax.cache/blob", Data(count: 300_000), daysAgo: 0)
            mac.file("~/.Trash/old.txt")
            var found = await scan(mac)
            select(&found) { $0.path.hasSuffix("/Zorblax Studio") || $0.path.hasSuffix("/com.zorblax.cache") || $0.path.contains("/.Trash/") }
            _ = await clean(found, keepsUserData: keeps)
            let trash = (try? FileManager.default.contentsOfDirectory(atPath: "\(home)/.Trash")) ?? []
            let gone = !exists("\(home)/Library/Application Support/Zorblax Studio") && !exists("\(home)/Library/Caches/com.zorblax.cache")
            check("cleanup: \(keeps ? "app data waits in Trash" : "everything is deleted")", gone && trash == (keeps ? ["Zorblax Studio"] : []), "\(trash)")
        }
    }

    private static func documentsOfRemovedApp() async {
        let mac = FixtureMac(home: home)
        mac.file("~/Library/Containers/com.zorblax.notes/Data/Documents/Diary.note")
        mac.file("~/Library/Containers/com.zorblax.timer/Data/Library/state")
        let rows = await scan(mac).first { $0.id == "app_leftovers" }?.items ?? []
        let marked = rows.filter { $0.detail.contains("has documents") }.map(\.name)
        check("cleanup: documents in a container are mentioned", rows.count == 2 && marked == ["Container · com.zorblax.notes"], "\(rows.map(\.detail))")
    }

    private static func projectIsUsedAgain() async {
        for change in ["edited", "opened", "nothing"] {
            let mac = FixtureMac(home: home)
            mac.file("~/code/shop/package.json")
            mac.file("~/code/shop/src/index.js")
            mac.file("~/code/shop/node_modules/a/index.js", Data(count: 12_000_000))
            var found = await scan(mac)
            select(&found) { $0.path.contains("/code/") }
            if change == "edited" { mac.file("~/code/shop/src/index.js", daysAgo: -1) }
            let editor = change == "opened" ? FileHandle(forReadingAtPath: "\(home)/code/shop/src/index.js") : nil
            _ = await clean(found)
            try? editor?.close()
            check("cleanup: project after the scan: \(change)", exists("\(home)/code/shop/node_modules") == (change != "nothing"))
        }
    }

    private static func projects() async {
        let mac = FixtureMac(home: home)
        mac.file("~/code/shop/package.json")
        mac.file("~/code/shop/src/index.js")
        mac.file("~/code/shop/node_modules/a/index.js", Data(count: 12_000_000))
        mac.file("~/code/tiny/package.json")
        mac.file("~/code/tiny/node_modules/a/index.js", Data(count: 1_000))
        var found = await scan(mac)
        let items = found.first { $0.id == "stale_projects" }?.items ?? []
        check("cleanup: old build is listed", items.map(\.name) == ["shop"] && items.allSatisfy { !$0.isSelected }, "\(items.map(\.path))")
        select(&found) { $0.path.contains("/code/") }
        _ = await clean(found)
        check("cleanup: build is removed, sources stay", !exists("\(home)/code/shop/node_modules") && exists("\(home)/code/shop/src/index.js"))
    }

    private static func downloads() async {
        let mac = FixtureMac(home: home)
        let video = Data(count: 1_500_000)
        mac.file("~/Downloads/lecture.mp4", video)
        mac.file("~/Downloads/recent.mp4", video, daysAgo: 40)
        mac.file("~/Downloads/photos/one.jpg", video)
        mac.file("~/Downloads/sources/main.c", video)
        mac.file("~/Downloads/sources/.git/HEAD")
        mac.file("~/Downloads/vault.kdbx", video)
        mac.file("~/Downloads/small.txt")
        mac.file("~/Downloads/Setup.dmg", video)
        // The installer in it is a separate row, and an unchecked row must stay.
        mac.file("~/Downloads/printer/Driver.dmg", video)
        mac.file("~/Downloads/printer/manual.pdf", video)
        mac.file("~/Downloads/platform-tools/adb", video)
        mac.file("~/.zshrc", text: "export PATH=\"$PATH:$HOME/Downloads/platform-tools\"\n")
        // An app does not change when it is launched, only its settings do.
        for (app, launched) in [("Daily", 3.0), ("Forgotten", 200.0)] {
            mac.bundle("~/Downloads/\(app).app", id: "com.zorblax.\(app)")
            mac.file("~/Downloads/\(app).app/Contents/MacOS/\(app)", video)
            mac.file("~/Library/Preferences/com.zorblax.\(app).plist", daysAgo: launched)
        }
        let found = await scan(mac)
        let items = found.first { $0.id == "old_downloads" }?.items ?? []
        check("cleanup: old downloads", Set(items.map(\.name)) == ["lecture.mp4", "photos", "Forgotten.app"], "\(items.map(\.name))")
        check("cleanup: downloads are not selected", items.allSatisfy { !$0.isSelected })
    }

    private static func updatePackages() async {
        let mac = FixtureMac(home: home)
        mac.file("~/Library/Application Support/Caches/old-updater/pending/update.zip", Data(count: 200_000))
        mac.file("~/Library/Application Support/Caches/new-updater/pending/update.zip", Data(count: 200_000), daysAgo: 2)
        mac.file("~/Library/Application Support/Caches/notes/data", Data(count: 200_000))
        let names = await scan(mac).flatMap(\.items).filter { $0.path.contains("/Application Support/Caches/") }.map(\.name)
        check("cleanup: packages of installed updates", names == ["Downloaded Update · old"], "\(names)")
    }

    private static func questionBeforeDeleting() {
        func row(_ id: String, selected: Bool) -> CleanCategory {
            CleanCategory(id: id, title: id, subtitle: "", safetyNote: "", iconName: "", items: [
                CleanItem(name: id, path: "/\(id)", sizeBytes: 1, isSelected: selected)
            ])
        }
        func asks(_ rows: [CleanCategory], moveToTrash: Bool = true) -> [String] {
            rows.userDataDeletedForGood(moveToTrash: moveToTrash).map(\.name)
        }
        let data = [row("app_leftovers", selected: true), row("old_downloads", selected: true), row("stale_projects", selected: true)]
        check("question: Trash is emptied", asks(data + [row("trash", selected: true)]) == ["app_leftovers", "old_downloads"])
        check("question: Trash is kept", asks(data + [row("trash", selected: false)]).isEmpty)
        check("question: direct removal is on", asks(data, moveToTrash: false) == ["app_leftovers", "old_downloads"])
        check("question: only caches", asks([row("app_caches", selected: true), row("app_leftovers", selected: false), row("trash", selected: true)]).isEmpty)
    }

    // MARK: - Helpers

    /// Only rows from the temporary home, so nothing real can get into a cleanup.
    private static func scan(_ mac: FixtureMac) async -> [CleanCategory] {
        await CleanService().scanAllCategories(staleDays: 30, now: mac.now) { _, _, _ in }.map { category in
            var category = category
            category.items.removeAll { $0.action != .removePath || !$0.path.hasPrefix(home + "/") }
            return category
        }
    }

    private static func select(_ categories: inout [CleanCategory], where matches: (CleanItem) -> Bool) {
        for row in categories.indices {
            for item in categories[row].items.indices {
                categories[row].items[item].isSelected = matches(categories[row].items[item])
            }
        }
    }

    private static func clean(_ categories: [CleanCategory], keepsUserData: Bool = false) async -> (freedBytes: Int64, removedCount: Int) {
        await CleanService().executeClean(categories: categories, moveToTrash: true, keepsUserData: keepsUserData) { _, _ in }
    }

    private static func exists(_ path: String) -> Bool {
        var info = stat()
        return lstat(path, &info) == 0
    }

    /// macOS moves files to the real Trash even when the home folder is replaced.
    private static func replaceTrash() {
        let original = class_getInstanceMethod(FileManager.self, #selector(FileManager.trashItem(at:resultingItemURL:)))!
        let replacement = class_getInstanceMethod(FileManager.self, #selector(FileManager.moveToTemporaryTrash(_:resultingItemURL:)))!
        method_exchangeImplementations(original, replacement)
    }
}

extension FileManager {
    @objc fileprivate func moveToTemporaryTrash(_ url: URL, resultingItemURL: AutoreleasingUnsafeMutablePointer<NSURL?>?) throws {
        let trash = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".Trash")
        try createDirectory(at: trash, withIntermediateDirectories: true)
        let target = trash.appendingPathComponent(url.lastPathComponent)
        try moveItem(at: url, to: target)
        resultingItemURL?.pointee = target as NSURL
    }
}
