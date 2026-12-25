import Foundation
import ObjectiveC

/// The whole way from a scan to removed files, in a home folder that exists only for the checks.
enum CleanupChecks {
    static let home = FileManager.default.homeDirectoryForCurrentUser.path

    static func run() async {
        // Without this folder the service would clean the Mac that runs the checks.
        guard home.contains("/mirix-checks.") else { return check("cleanup: temporary home", false, home) }
        replaceTrash()
        await leftoverWithCaches()
        await changedAfterTheScan()
        await launchedAfterTheScan()
        await personalDataAndTrash()
        await keptDataSurvivesTheNextCleanup()
        await protectedCaches()
        await cacheUsedAfterTheScan()
        await notesAboutContent()
        await projects()
        await projectIsUsedAgain()
        await buildsOfAnyAge()
        await downloadsAreLeftAlone()
        await updatePackages()
        questionBeforeDeleting()
        await archivesWithOtherFiles()
        questionBeforeSelecting()
        await browserCaches()
        await browserSparkleCaches()
        await openBrowsers()
        await openSiblingBrowserChannel()
        await openFirefox()
        await homebrewPasswordManagerArchive()
        await systemCoreSimulatorCache()
        await containerTempFiles()
        await batchedTrashRollback()
        await claudeTmpSubfolders()
        await claudeSessionCompanionDirs()
        await antigravityBrainCaches()
        await geminiFolder()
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

    /// The launcher is gone, but somebody plays its game between the scan and the cleanup. Nothing changes in the folder.
    private static func launchedAfterTheScan() async {
        for isPlayed in [true, false] {
            let mac = FixtureMac(home: home)
            mac.bundle("~/Library/Application Support/Zorblax Games/library/quest/mac/Tiny Quest.app", id: "com.quibble.quest")
            mac.file("~/Library/Preferences/com.quibble.quest.plist", daysAgo: 200)
            mac.file("~/code/tool/Cargo.toml")
            mac.bundle("~/code/tool/target/release/bundle/macos/Tool.app", id: "com.quibble.tool")
            mac.file("~/code/tool/target/release/tool", Data(count: 12_000_000))
            var found = await scan(mac)
            select(&found) { $0.path.hasSuffix("/Zorblax Games") || $0.path.hasSuffix("/target") }
            let days = found.flatMap(\.items).first { $0.path.hasSuffix("/Zorblax Games") }?.detail ?? ""
            check("cleanup: a launch counts as activity", days.contains("untouched 200 days"), days)
            if isPlayed {
                for id in ["quest", "tool"] { mac.file("~/Library/Preferences/com.quibble.\(id).plist", daysAgo: -1) }
            }
            _ = await clean(found)
            let left = ["\(home)/Library/Application Support/Zorblax Games", "\(home)/code/tool/target"].filter(exists)
            check("cleanup: apps launched after the scan: \(isPlayed)", left.count == (isPlayed ? 2 : 0), "\(left)")
        }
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

    /// The list on the screen is used again after a cleanup.
    private static func keptDataSurvivesTheNextCleanup() async {
        let mac = FixtureMac(home: home)
        mac.webData("Zorblax Studio")
        mac.file("~/Library/Caches/com.zorblax.cache/blob", Data(count: 300_000), daysAgo: 0)
        var found = await scan(mac)
        select(&found) { $0.path.hasSuffix("/Zorblax Studio") }
        _ = await clean(found, keepsUserData: true)
        found.showInTrash(await CleanService().itemsInTrash())
        let row = found.first { $0.id == "trash" }
        check("cleanup: kept data is shown in Trash", row?.items.map(\.name) == ["Zorblax Studio"] && row?.allSelected == false)
        for index in found.indices where found[index].id != "trash" {
            for item in found[index].items.indices { found[index].items[item].isSelected = found[index].items[item].path.hasSuffix("/com.zorblax.cache") }
        }
        _ = await CleanService().executeClean(categories: found, moveToTrash: false) { _, _ in }
        check("cleanup: kept data survives the next cleanup", exists("\(home)/.Trash/Zorblax Studio") && !exists("\(home)/Library/Caches/com.zorblax.cache"))
    }

    /// Caches are checked by default, so a folder that has to stay must not become one of them.
    private static func protectedCaches() async {
        let mac = FixtureMac(home: home)
        for root in ["Caches", "Logs"] {
            for name in ["com.zorblax.plain", "com.zorblax.wallet", "com.zorblax.agent", "com.zorblax.server", "Zorblax Sync"] {
                mac.file("~/Library/\(root)/\(name)/data", Data(count: 200_000))
            }
            mac.file("~/Library/\(root)/com.zorblax.wallet/main.wallet")
            // A job is often named like its folder, and then the folder belongs to installed software.
            for name in ["com.zorblax.agent", "Zorblax Sync"] {
                mac.job("~/Library/LaunchAgents/\(root) \(name).plist", ["Label": name, "ProgramArguments": ["\(home)/Library/\(root)/\(name)/data"]])
            }
        }
        let opened = ["Caches", "Logs"].map { FileHandle(forReadingAtPath: "\(home)/Library/\($0)/com.zorblax.server/data") }
        let found = await scan(mac)
        opened.forEach { try? $0?.close() }
        let rows = found.flatMap { row in
            row.items.filter { $0.path.lowercased().contains("zorblax") }.map { "\(row.id) \($0.name) \($0.isSelected)" }
        }.sorted()
        check("cleanup: caches that have to stay", rows == ["app_leftovers com.zorblax.plain Logs false", "app_leftovers com.zorblax.plain false"], "\(rows)")

        // Not certain who owns it, but quiet, so it is not checked either.
        mac.bundle("~/Applications/Quibble.app", id: "com.quibble.editor")
        mac.file("~/Library/Caches/com.quibble.old/data", Data(count: 200_000), daysAgo: 45)
        let old = await scan(mac).flatMap { row in row.items.filter { $0.path.hasSuffix("/com.quibble.old") }.map { "\(row.id) \($0.isSelected) \($0.detail)" } }
        check("cleanup: quiet cache of a present vendor", old.count == 1 && old[0].hasPrefix("app_leftovers false owner unknown, untouched 45 days"), "\(old)")
    }

    private static func cacheUsedAfterTheScan() async {
        let mac = FixtureMac(home: home)
        for name in ["Zorblax Sync", "com.zorblax.free"] { mac.file("~/Library/Caches/\(name)/data", Data(count: 200_000), daysAgo: 1) }
        let found = await scan(mac)
        let opened = FileHandle(forReadingAtPath: "\(home)/Library/Caches/Zorblax Sync/data")
        _ = await clean(found)
        try? opened?.close()
        let left = ["Zorblax Sync", "com.zorblax.free"].filter { exists("\(home)/Library/Caches/\($0)") }
        check("cleanup: a cache that a program opened after the scan", left == ["Zorblax Sync"], "\(left)")
    }

    private static func notesAboutContent() async {
        let mac = FixtureMac(home: home)
        mac.file("~/Library/Containers/com.zorblax.notes/Data/Documents/Diary.note")
        mac.file("~/Library/Containers/com.zorblax.timer/Data/Library/state")
        mac.file("~/Library/Application Support/Zorbrowser/Default/Login Data")
        mac.file("~/Library/Application Support/Snarkfox/Profiles/a.default/key4.db")
        let rows = await scan(mac).first { $0.id == "app_leftovers" }?.items ?? []
        // The start of the line is visible in a window of any width.
        func marked(_ note: String) -> Set<String> { Set(rows.filter { $0.detail.hasPrefix(note) }.map(\.name)) }
        check("cleanup: documents in a container are mentioned", marked("has documents") == ["Container · com.zorblax.notes"], "\(rows.map(\.detail))")
        check("cleanup: passwords are mentioned", rows.count == 4 && marked("may hold passwords") == ["Zorbrowser", "Snarkfox"], "\(rows.map(\.detail))")
    }

    private static func projectIsUsedAgain() async {
        // The path of a socket is limited to 103 characters, so in a very deep folder nobody can play Docker.
        for change in ["edited", "opened", "mounted", "refreshed", "nothing"] where change != "mounted" || home.utf8.count < 80 {
            let mac = FixtureMac(home: home)
            mac.file("~/code/shop/package.json")
            mac.file("~/code/shop/src/index.js")
            mac.file("~/code/shop/node_modules/a/index.js", Data(count: 12_000_000))
            var found = await scan(mac)
            select(&found) { $0.path.contains("/code/") }
            if change == "edited" { mac.file("~/code/shop/src/index.js", daysAgo: -1) }
            // An open editor asks git for changes every few minutes.
            if change == "refreshed" { mac.file("~/code/shop/.git/FETCH_HEAD", daysAgo: -1) }
            let editor = change == "opened" ? FileHandle(forReadingAtPath: "\(home)/code/shop/src/index.js") : nil
            let docker = change == "mounted" ? startDocker(withContainerIn: "\(home)/code/shop") : nil
            _ = await clean(found)
            try? editor?.close()
            docker?.terminate()
            check("cleanup: project after the scan: \(change)", exists("\(home)/code/shop/node_modules") == ["edited", "opened", "mounted"].contains(change))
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

    /// Somebody works on the project, its build may go all the same. Only a program that works with the build keeps it.
    private static func buildsOfAnyAge() async {
        let mac = FixtureMac(home: home)
        for (name, daysAgo) in [("shop", 0.5), ("blog", 1.5), ("game", 3)] {
            mac.file("~/code/\(name)/Cargo.toml", daysAgo: 0)
            mac.file("~/code/\(name)/target/debug/app", Data(count: 12_000_000), daysAgo: daysAgo)
            for folder in ["target", "target/debug"] { mac.change("~/code/\(name)/\(folder)", daysAgo: daysAgo) }
        }
        // Left behind by a tool of the build, no program has it open.
        for name in ["cache.db", "cache.db-wal"] { mac.file("~/code/shop/target/debug/\(name)", daysAgo: 0.5) }
        mac.change("~/code/shop/target/debug", daysAgo: 0.5)
        // Folders of an agent are protected, all the more while it is open, except for the builds inside.
        mac.program("~/bin/t3code", try! Data(contentsOf: URL(fileURLWithPath: "/bin/sleep")))
        let agent = try! Process.run(URL(fileURLWithPath: "\(home)/bin/t3code"), arguments: ["60"])
        defer { agent.terminate() }
        let worktree = "~/.t3/worktrees/shop/fix/target"
        mac.file("\(worktree)/CACHEDIR.TAG", text: "Signature: 8a477f597d28d172789f06886806bc55\n# This file is a cache directory tag created by cargo.\n")
        mac.file("\(worktree)/debug/app", Data(count: 12_000_000))
        let busy = await scan(mac)
        check("cleanup: with an age limit projects in work are left out", !busy.contains { $0.items.contains { $0.path.contains("/code/") } })
        let age = await MainActor.run { AppState().projectBuildsAgeDays }
        check("cleanup: builds of any age are listed until the person chooses one", age == 0, "\(age)")

        let opened = FileHandle(forReadingAtPath: "\(home)/code/game/target/debug/app")
        var found = await scan(mac, buildDays: 0)
        let rows = found.first { $0.id == "stale_projects" }?.items ?? []
        let notes = Dictionary(uniqueKeysWithValues: rows.map { ($0.name, $0.detail.components(separatedBy: " · ")[0]) })
        check("cleanup: builds of any age", notes["shop"] == "changed less than a day ago" && notes["blog"] == "changed 1 day ago"
            && notes["game"] == "in use now" && notes.count == 4 && rows.allSatisfy { !$0.isSelected }, "\(notes)")

        // Between the scan and the cleanup one program is closed, another one is started, and somebody edits a project.
        try? opened?.close()
        let started = FileHandle(forReadingAtPath: "\(home)/code/blog/target/debug/app")
        mac.file("~/code/shop/src/main.rs", daysAgo: -1)
        select(&found) { $0.path.hasSuffix("/target") }
        let result = await CleanService().executeClean(categories: found, moveToTrash: true) { _, _ in }
        try? started?.close()
        let left = ["code/shop", "code/blog", "code/game", ".t3/worktrees/shop/fix"].filter { exists("\(home)/\($0)/target") }
        check("cleanup: only a build in use stays", left == ["code/blog"] && result.usedBuilds == ["blog"], "\(left) \(result.usedBuilds)")
        check("cleanup: sources of a project in work stay", exists("\(home)/code/shop/src/main.rs") && exists("\(home)/.t3/worktrees/shop/fix"))
    }

    /// People keep their own files here, so only installers and unfinished downloads are offered.
    private static func downloadsAreLeftAlone() async {
        let mac = FixtureMac(home: home)
        for name in ["lecture.mp4", "photos/one.jpg", "shop/node_modules/lib.js", "Tool.app/Contents/MacOS/Tool", "Setup.dmg"] {
            mac.file("~/Downloads/\(name)", Data(count: 1_500_000))
        }
        mac.file("~/Downloads/shop/package.json")
        let found = await scan(mac).flatMap(\.items).filter { $0.path.contains("/Downloads/") }
        check("cleanup: downloads are left alone", found.map(\.name) == ["Setup.dmg"], "\(found.map(\.path))")
    }

    private static func updatePackages() async {
        let mac = FixtureMac(home: home)
        mac.file("~/Library/Application Support/Caches/old-updater/pending/update.zip", Data(count: 200_000))
        mac.file("~/Library/Application Support/Caches/new-updater/pending/update.zip", Data(count: 200_000), daysAgo: 2)
        mac.file("~/Library/Application Support/Caches/notes/data", Data(count: 200_000))
        let names = await scan(mac).flatMap(\.items).filter { $0.path.contains("/Application Support/Caches/") }.map(\.name)
        check("cleanup: packages of installed updates", names == ["Downloaded Update · old"], "\(names)")
    }

    private static func homebrewPasswordManagerArchive() async {
        let mac = FixtureMac(home: home)
        mac.file("~/Library/Caches/Homebrew/downloads/abc--Bitwarden-2026.11.2.dmg", Data(count: 250_000), daysAgo: 5)
        mac.file("~/Library/Caches/Homebrew/downloads/def--1Password.dmg.incomplete", Data(count: 250_000), daysAgo: 5)
        mac.file("~/Library/Application Support/Bitwarden/data.json", Data(count: 250_000), daysAgo: 400)
        mac.file("~/Library/Caches/com.bitwarden.desktop/cache.bin", Data(count: 250_000), daysAgo: 400)
        var found = await scan(mac)
        let devItems = found.first { $0.id == "developer_tools" }?.items ?? []
        let allPaths = found.flatMap(\.items).map(\.path)
        check("cleanup: Homebrew download with password manager name is listed",
              devItems.contains { $0.path.hasSuffix("/abc--Bitwarden-2026.11.2.dmg") }
              && !allPaths.contains { $0.hasSuffix(".incomplete") }
              && !allPaths.contains { $0.contains("/Application Support/Bitwarden") }
              && !allPaths.contains { $0.contains("/com.bitwarden.desktop") },
              "\(allPaths)")
        select(&found) { $0.path.hasSuffix("/abc--Bitwarden-2026.11.2.dmg") }
        _ = await clean(found, now: mac.now)
        check("cleanup: Homebrew download archive removed, vault untouched",
              !exists("\(home)/Library/Caches/Homebrew/downloads/abc--Bitwarden-2026.11.2.dmg")
              && exists("\(home)/Library/Application Support/Bitwarden/data.json"))
    }

    private static func systemCoreSimulatorCache() async {
        let mac = FixtureMac(home: home)
        let fakeSysSim = "\(home)/fake-system-coresimulator-caches"
        mac.file("~/fake-system-coresimulator-caches/dyld/runtime.map", Data(count: 300_000), daysAgo: 10)
        let found = await CleanService().scanAllCategories(
            staleDays: 30,
            buildDays: 30,
            now: mac.now,
            systemCoreSimulatorCachesPath: fakeSysSim
        ) { _, _, _ in }
        let devItems = found.first { $0.id == "developer_tools" }?.items.filter { $0.path.hasPrefix(fakeSysSim) } ?? []
        check("cleanup: system CoreSimulator cache is listed",
              devItems.map(\.name) == ["System CoreSimulator Cache · dyld"], "\(devItems.map(\.name))")
        check("cleanup: system CoreSimulator cache owner check detects running Simulator",
              CleanService.isPathOwnedByRunningProcess(
                  path: "/Library/Developer/CoreSimulator/Caches/dyld",
                  home: home,
                  runningProcessNames: ["Simulator"]
              )
              && !CleanService.isPathOwnedByRunningProcess(
                  path: "/Library/Developer/CoreSimulator/Caches/dyld",
                  home: home,
                  runningProcessNames: []
              ))
    }

    private static func containerTempFiles() async {
        for useTrash in [false, true] {
            let mac = FixtureMac(home: home)
            let base = "~/Library/Containers/com.zorblax.chat/Data/tmp"
            mac.file("\(base)/old_image.png", Data(count: 1_400_000), daysAgo: 5)
            mac.file("\(base)/old_dir/blob", Data(count: 600_000), daysAgo: 5)
            mac.change("\(base)/old_dir", daysAgo: 5)
            mac.file("\(base)/fresh.png", Data(count: 500_000), daysAgo: 0.2)
            mac.file("\(base)/TemporaryItems/keep.dat", Data(count: 500_000), daysAgo: 10)
            mac.file("\(base)/active.sqlite", Data(count: 100_000), daysAgo: 10)
            mac.file("\(base)/active.sqlite-wal", Data(count: 100_000), daysAgo: 10)
            // Protected containers must never appear.
            mac.file("~/Library/Containers/com.apple.mail/Data/tmp/old.dat", Data(count: 2_000_000), daysAgo: 10)
            mac.file("~/Library/Containers/com.bitwarden.desktop/Data/tmp/old.dat", Data(count: 2_000_000), daysAgo: 10)
            var found = await scan(mac)
            let tmpItems = found.first { $0.id == "app_caches" }?.items.filter { $0.path.hasSuffix("/Data/tmp") } ?? []
            check("cleanup: container Data/tmp stale items listed (trash=\(useTrash))",
                  tmpItems.map(\.name) == ["com.zorblax.chat · Temp Files"] && (tmpItems.first?.sizeBytes ?? 0) >= 1_900_000,
                  "\(tmpItems.map { "\($0.name)=\($0.sizeBytes)" })")
            select(&found) { $0.path.hasSuffix("/com.zorblax.chat/Data/tmp") }
            let result = await CleanService().executeClean(categories: found, moveToTrash: useTrash, now: mac.now) { _, _ in }
            check("cleanup: container Data/tmp removes only stale children (trash=\(useTrash))",
                  result.freedBytes >= 1_900_000
                  && exists("\(home)/Library/Containers/com.zorblax.chat/Data/tmp")
                  && !exists("\(home)/Library/Containers/com.zorblax.chat/Data/tmp/old_image.png")
                  && !exists("\(home)/Library/Containers/com.zorblax.chat/Data/tmp/old_dir")
                  && exists("\(home)/Library/Containers/com.zorblax.chat/Data/tmp/fresh.png")
                  && exists("\(home)/Library/Containers/com.zorblax.chat/Data/tmp/TemporaryItems/keep.dat")
                  && exists("\(home)/Library/Containers/com.zorblax.chat/Data/tmp/active.sqlite")
                  && exists("\(home)/Library/Containers/com.apple.mail/Data/tmp/old.dat")
                  && exists("\(home)/Library/Containers/com.bitwarden.desktop/Data/tmp/old.dat"),
                  "\(result)")
        }
    }

    private static func batchedTrashRollback() async {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("mirix-batch-rollback-\(UUID().uuidString)", isDirectory: true)
        let origDir = root.appendingPathComponent("orig", isDirectory: true)
        let batchDir = root.appendingPathComponent("batch", isDirectory: true)
        try! fm.createDirectory(at: origDir, withIntermediateDirectories: true)
        try! fm.createDirectory(at: batchDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        let src = origDir.appendingPathComponent("keep.dat").path
        let dst = batchDir.appendingPathComponent("keep.dat").path
        try! Data(count: 4_096).write(to: URL(fileURLWithPath: dst))

        struct FakeTrashError: Error {}
        let failed = CleanService.trashStagedBatch(
            [(src: src, dst: dst, size: 4_096)],
            batchDir: batchDir,
            trash: { _ in throw FakeTrashError() }
        )
        check("cleanup: failed batched trash rolls back staged files and reports zero freed",
              failed.freedBytes == 0 && failed.removedCount == 0
              && exists(src) && !exists(batchDir.path),
              "result=\(failed) srcExists=\(exists(src)) batchExists=\(exists(batchDir.path))")
    }

    private static func claudeTmpSubfolders() async {
        let mac = FixtureMac(home: home)
        let fakeTmp = "\(home)/fake-sys-tmp"
        let claudeRoot = "~/fake-sys-tmp/claude-\(geteuid())"
        mac.file("\(claudeRoot)/old-project/s1/out.log", Data(count: 250_000), daysAgo: 3)
        mac.change("\(claudeRoot)/old-project/s1", daysAgo: 3)
        mac.change("\(claudeRoot)/old-project", daysAgo: 3)
        mac.file("\(claudeRoot)/active-project/old-session/out.log", Data(count: 250_000), daysAgo: 2)
        mac.change("\(claudeRoot)/active-project/old-session", daysAgo: 2)
        mac.file("\(claudeRoot)/active-project/live-session/out.log", Data(count: 250_000), daysAgo: 0)
        mac.change("\(claudeRoot)/active-project/live-session", daysAgo: 0)
        mac.change("\(claudeRoot)/active-project", daysAgo: 0)
        mac.change(claudeRoot, daysAgo: 0)

        let found = await CleanService().scanAllCategories(
            staleDays: 30,
            buildDays: 30,
            now: mac.now,
            systemTmpPath: fakeTmp
        ) { _, _, _ in }
        let tmpItems = found.first { $0.id == "temp_files" }?.items.filter { $0.path.hasPrefix(fakeTmp) } ?? []
        let names = tmpItems.map(\.name).sorted()
        check("cleanup: stale Claude /tmp projects and sessions are listed while active stays",
              names == ["Claude Session Temp · old-session", "Claude Temp · old-project"]
              && tmpItems.allSatisfy { !$0.isSelected },
              "\(names)")
    }

    private static func claudeSessionCompanionDirs() async {
        let mac = FixtureMac(home: home)
        let oldID = "11111111-2222-4333-8444-555555555555"
        let activeSubID = "22222222-3333-4444-8555-666666666666"
        let orphanID = "33333333-4444-4555-8666-777777777777"
        let proj = "~/.claude/projects/-shop"

        // Old session with large companion subagents/tool-results directory.
        mac.file("\(proj)/\(oldID).jsonl", text: #"{"type":"custom-title","customTitle":"Old talk"}"# + "\n" + String(repeating: "a", count: 20_000), daysAgo: 45)
        mac.file("\(proj)/\(oldID)/subagents/agent-1.jsonl", Data(count: 300_000), daysAgo: 45)
        mac.change("\(proj)/\(oldID)/subagents", daysAgo: 45)
        mac.change("\(proj)/\(oldID)", daysAgo: 45)

        // Old .jsonl whose subagent was touched recently must NOT be offered.
        mac.file("\(proj)/\(activeSubID).jsonl", text: #"{"type":"custom-title","customTitle":"Active subagent"}"# + "\n" + String(repeating: "b", count: 20_000), daysAgo: 45)
        mac.file("\(proj)/\(activeSubID)/subagents/agent-2.jsonl", Data(count: 300_000), daysAgo: 2)
        mac.change("\(proj)/\(activeSubID)/subagents", daysAgo: 2)
        mac.change("\(proj)/\(activeSubID)", daysAgo: 2)

        // Orphaned UUID folder whose .jsonl is already gone.
        mac.file("\(proj)/\(orphanID)/tool-results/out.txt", Data(count: 250_000), daysAgo: 45)
        mac.change("\(proj)/\(orphanID)/tool-results", daysAgo: 45)
        mac.change("\(proj)/\(orphanID)", daysAgo: 45)

        // Memory folder must never be touched.
        mac.file("\(proj)/memory/MEMORY.md", Data(count: 50_000), daysAgo: 400)

        let groups = await CleanService().scanAICleanup(olderThanDays: 30, now: mac.now).groups
        let entries = groups.first { $0.id == "ai_old_sessions" }?.entries.filter { $0.path.hasPrefix(home) } ?? []
        let byName = Dictionary(uniqueKeysWithValues: entries.map { ($0.name, $0) })
        let oldEntry = byName["Claude · Old talk"]
        let orphanEntry = byName["Claude · orphan session (\(orphanID.prefix(8)))"]
        check("agents: Claude session includes companion dir size and skips active subagent",
              oldEntry != nil && (oldEntry?.sizeBytes ?? 0) >= 310_000
              && oldEntry?.extraPaths == [mac.path("\(proj)/\(oldID)")]
              && byName["Claude · Active subagent"] == nil
              && orphanEntry != nil,
              "\(entries.map { "\($0.name)=\($0.sizeBytes) extras=\($0.extraPaths.count)" })")

        let res = await CleanService().cleanAIEntries(entries, moveToTrash: false, now: mac.now) { _, _ in }
        check("agents: cleaning Claude session removes jsonl, companion dir, and orphan while keeping memory",
              res.removedCount == 2
              && !exists(mac.path("\(proj)/\(oldID).jsonl"))
              && !exists(mac.path("\(proj)/\(oldID)"))
              && !exists(mac.path("\(proj)/\(orphanID)"))
              && exists(mac.path("\(proj)/\(activeSubID).jsonl"))
              && exists(mac.path("\(proj)/memory/MEMORY.md")),
              "\(res)")
    }

    private static func antigravityBrainCaches() async {
        let mac = FixtureMac(home: home)
        let oldConv = "aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee"
        let freshConv = "bbbbbbbb-cccc-4ddd-8eee-ffffffffffff"
        let t3Brain = "~/.t3/userdata/providers/antigravity/profile1/antigravity-acp/brain"
        let t3Convs = "~/.t3/userdata/providers/antigravity/profile1/antigravity-acp/conversations"

        // Simulate running T3 Code: idle brain logs (24h+) must still be cleanable.
        mac.program("~/bin/t3code", try! Data(contentsOf: URL(fileURLWithPath: "/bin/sleep")))
        let t3Proc = try! Process.run(URL(fileURLWithPath: "\(home)/bin/t3code"), arguments: ["60"])
        defer { t3Proc.terminate() }

        // Old conversation (3 days idle)
        mac.file("\(t3Brain)/\(oldConv)/.system_generated/steps/1/output.txt", Data(count: 700_000), daysAgo: 3)
        mac.change("\(t3Brain)/\(oldConv)/.system_generated/steps/1", daysAgo: 3)
        mac.change("\(t3Brain)/\(oldConv)/.system_generated/steps", daysAgo: 3)
        mac.file("\(t3Brain)/\(oldConv)/.system_generated/tasks/task-1.log", Data(count: 700_000), daysAgo: 3)
        mac.change("\(t3Brain)/\(oldConv)/.system_generated/tasks", daysAgo: 3)
        mac.change("\(t3Brain)/\(oldConv)/.system_generated", daysAgo: 3)
        mac.file("\(t3Brain)/\(oldConv)/.tempmediaStorage/clip.mp4", Data(count: 1_200_000), daysAgo: 3)
        mac.change("\(t3Brain)/\(oldConv)/.tempmediaStorage", daysAgo: 3)
        mac.file("\(t3Brain)/\(oldConv)/plan.md", text: "keep me", daysAgo: 3)
        mac.change("\(t3Brain)/\(oldConv)", daysAgo: 3)

        // Protected sibling files
        mac.file("\(t3Convs)/\(oldConv).pb", Data(count: 200_000), daysAgo: 3)
        mac.file("~/.t3/userdata/statev2.sqlite", Data(count: 200_000), daysAgo: 3)

        // Fresh conversation (<24h idle) must be left alone
        mac.file("\(t3Brain)/\(freshConv)/.system_generated/tasks/task-2.log", Data(count: 1_500_000), daysAgo: 0.2)
        mac.change("\(t3Brain)/\(freshConv)/.system_generated/tasks", daysAgo: 0.2)
        mac.change("\(t3Brain)/\(freshConv)/.system_generated", daysAgo: 0.2)
        mac.change("\(t3Brain)/\(freshConv)", daysAgo: 0.2)

        let groups = await CleanService().scanAICleanup(olderThanDays: 30, now: mac.now).groups
        let cacheEntries = groups.first { $0.id == "ai_caches" }?.entries.filter { $0.name.hasPrefix("Antigravity ") } ?? []
        let byName = Dictionary(uniqueKeysWithValues: cacheEntries.map { ($0.name, $0) })
        check("agents: Antigravity brain logs and temp media are listed unchecked",
              byName["Antigravity Command Output Logs"]?.isSelected == false
              && (byName["Antigravity Command Output Logs"]?.sizeBytes ?? 0) >= 1_300_000
              && !(byName["Antigravity Command Output Logs"]?.allPaths.contains { $0.contains(freshConv) } ?? false)
              && byName["Antigravity Temp Media"]?.isSelected == false
              && (byName["Antigravity Temp Media"]?.sizeBytes ?? 0) >= 1_100_000,
              "\(cacheEntries.map { "\($0.name)=\($0.sizeBytes) paths=\($0.allPaths)" })")

        // Protected paths must be rejected even if passed directly (using mac.now so age checks don't mask the guard).
        let forbidden = [
            AICleanupEntry(name: "conv", path: mac.path("\(t3Convs)/\(oldConv).pb"), sizeBytes: 1, isSelected: true),
            AICleanupEntry(name: "db", path: mac.path("~/.t3/userdata/statev2.sqlite"), sizeBytes: 1, isSelected: true),
            AICleanupEntry(name: "plan", path: mac.path("\(t3Brain)/\(oldConv)/plan.md"), sizeBytes: 1, isSelected: true),
            AICleanupEntry(name: "whole", path: mac.path("\(t3Brain)/\(oldConv)"), sizeBytes: 1, isSelected: true)
        ]
        let blocked = await CleanService().cleanAIEntries(forbidden, moveToTrash: false, now: mac.now) { _, _ in }
        check("agents: Antigravity chats, plans, and state db cannot be removed", blocked.removedCount == 0, "\(blocked)")

        // Cleaning listed entries removes only old steps/tasks/.tempmediaStorage, preserving plan.md and freshConv.
        let cleaned = await CleanService().cleanAIEntries(cacheEntries, moveToTrash: false, now: mac.now) { _, _ in }
        check("agents: Antigravity brain cleanup removes logs/media and keeps artifacts and fresh conv",
              cleaned.removedCount == 2
              && !exists(mac.path("\(t3Brain)/\(oldConv)/.system_generated/steps"))
              && !exists(mac.path("\(t3Brain)/\(oldConv)/.system_generated/tasks"))
              && !exists(mac.path("\(t3Brain)/\(oldConv)/.tempmediaStorage"))
              && exists(mac.path("\(t3Brain)/\(oldConv)/plan.md"))
              && exists(mac.path("\(t3Convs)/\(oldConv).pb"))
              && exists(mac.path("~/.t3/userdata/statev2.sqlite"))
              && exists(mac.path("\(t3Brain)/\(freshConv)/.system_generated/tasks/task-2.log")),
              "\(cleaned)")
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
        let data = [row("app_leftovers", selected: true), row("stale_projects", selected: true)]
        check("question: Trash is emptied", asks(data + [row("trash", selected: true)]) == ["app_leftovers"])
        check("question: Trash is kept", asks(data + [row("trash", selected: false)]).isEmpty)
        check("question: direct removal is on", asks(data, moveToTrash: false) == ["app_leftovers"])
        check("question: only caches", asks([row("app_caches", selected: true), row("app_leftovers", selected: false), row("trash", selected: true)]).isEmpty)
    }

    // MARK: - Helpers

    /// Only rows from the temporary home, so nothing real can get into a cleanup.
    static func scan(_ mac: FixtureMac, buildDays: Int = 30) async -> [CleanCategory] {
        await CleanService().scanAllCategories(staleDays: 30, buildDays: buildDays, now: mac.now) { _, _, _ in }.map { category in
            var category = category
            category.items.removeAll { item in
                let isSupportedAction: Bool
                switch item.action {
                case .removePath, .removeStaleChildren: isSupportedAction = true
                default: isSupportedAction = false
                }
                return !isSupportedAction || !item.path.hasPrefix(home + "/")
            }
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

    private static func clean(_ categories: [CleanCategory], keepsUserData: Bool = false, now: Date = Date()) async -> (freedBytes: Int64, removedCount: Int) {
        let result = await CleanService().executeClean(categories: categories, moveToTrash: true, keepsUserData: keepsUserData, now: now) { _, _ in }
        return (result.freedBytes, result.removedCount)
    }

    static func exists(_ path: String) -> Bool {
        var info = stat()
        return lstat(path, &info) == 0
    }

    /// Answers one question like Docker does.
    private static func startDocker(withContainerIn folder: String) -> Process {
        let answer = #"HTTP/1.0 200 OK\r\n\r\n[{"Mounts": [{"Source": "/host_mnt%s"}]}]"#
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", "mkdir -p ~/.docker/run && cd ~/.docker/run && printf '\(answer)' \"$0\" | nc -lU docker.sock", folder]
        process.standardOutput = FileHandle.nullDevice
        try! process.run()
        repeat { usleep(100_000) } while process.isRunning && !exists("\(home)/.docker/run/docker.sock")
        return process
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
