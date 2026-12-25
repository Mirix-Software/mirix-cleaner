import Foundation
import os

/// Caches of browsers, also of browsers that are open. Real browsers are never started, quit or cleaned here.
extension CleanupChecks {
    static func browserCaches() async {
        let mac = FixtureMac(home: home)
        // A real cache has thousands of files in one folder.
        mac.browser("Zorblax/Zorbrowser", files: 1_500)
        mac.browser("com.quibble.ZorbrowserNext")
        // A crash leaves the lock behind, no process has this number.
        try! FileManager.default.createSymbolicLink(
            atPath: "\(home)/Library/Application Support/com.quibble.ZorbrowserNext/SingletonLock", withDestinationPath: "some-mac.local-99999999"
        )
        mac.file("~/Library/Application Support/Snarkfox/profiles.ini")
        mac.file("~/Library/Application Support/Snarkfox/Profiles/a.default/key4.db")
        mac.file("~/Library/Caches/Snarkfox/Profiles/a.default/cache2/entries/A", Data(count: 300_000))
        mac.file("~/Library/Caches/Snarkfox/Profiles/a.default/startupCache/script.bin", Data(count: 150_000))
        // SQLite sidecars in remote-settings must stay untouched and must not block cache2/startupCache.
        mac.file("~/Library/Caches/Snarkfox/Profiles/a.default/remote-settings/quicksuggest.sql", Data(count: 40_000))
        mac.file("~/Library/Caches/Snarkfox/Profiles/a.default/remote-settings/quicksuggest.sql-wal", Data(count: 10_000))
        mac.file("~/Library/Caches/Snarkfox/Profiles/a.default/remote-settings/quicksuggest.sql-shm", Data(count: 10_000))
        mac.file("~/Library/Containers/com.apple.Safari/Data/Library/Caches/com.apple.Safari/WebKitCache/Version 17/Blobs/a", Data(count: 300_000))
        // A program with a web view inside is not a browser.
        mac.file("~/Library/Application Support/Quibble/Local State")
        mac.file("~/Library/Application Support/Quibble/Preferences")
        let found = await scan(mac)
        let items = found.first { $0.id == "browsers" }?.items ?? []
        let names = items.map(\.name).sorted()
        check("browsers: found by their folders", names == [
            "Safari · WebKitCache", "Snarkfox (default) cache2", "Snarkfox (default) startupCache",
            "Zorbrowser (Default) GPUCache", "Zorbrowser · Default",
            "ZorbrowserNext (Default) GPUCache", "ZorbrowserNext · Default"
        ], "\(names)")
        // The Safari of this Mac may be open.
        let closed = items.filter { !$0.name.hasPrefix("Safari") }
        check("browsers: closed ones", closed.allSatisfy { $0.isSelected && !$0.detail.hasPrefix("open now") }, "\(closed.map(\.detail))")
        // Cleaning Snarkfox clears cache2/startupCache while leaving remote-settings intact.
        let snarkOnly = found.map { cat -> CleanCategory in
            var c = cat
            c.items = c.items.filter { $0.name.hasPrefix("Snarkfox") }
            return c
        }
        _ = await CleanService().executeClean(categories: snarkOnly, moveToTrash: false, now: mac.now) { _, _ in }
        check("browsers: Firefox cache2 cleaned despite remote-settings sqlite sidecars",
              !exists("\(home)/Library/Caches/Snarkfox/Profiles/a.default/cache2")
              && !exists("\(home)/Library/Caches/Snarkfox/Profiles/a.default/startupCache")
              && exists("\(home)/Library/Caches/Snarkfox/Profiles/a.default/remote-settings/quicksuggest.sql-wal"))
    }

    static func browserSparkleCaches() async {
        // Stale Sparkle cache in claimed parent cache folder (both listed Ardia and an unlisted Chromium browser)
        // is offered; a fresh one (<1h) is left alone. Removal is verified on the closed fixture browser.
        for isFresh in [false, true] {
            let mac = FixtureMac(home: home)
            let days = isFresh ? 0.0 : 2.0
            // 1. Listed browser (Ardia may be running on the host Mac, so verify discovery only).
            mac.file("~/Library/Caches/com.ardia.browser/Chromium/Default/Cache/Cache_Data/a", Data(count: 200_000), daysAgo: days)
            mac.file("~/Library/Caches/com.ardia.browser/org.sparkle-project.Sparkle/Installation/pkg.zip", Data(count: 400_000), daysAgo: days)
            mac.change("~/Library/Caches/com.ardia.browser/org.sparkle-project.Sparkle/Installation", daysAgo: days)
            mac.change("~/Library/Caches/com.ardia.browser/org.sparkle-project.Sparkle", daysAgo: days)
            // 2. Closed fixture Chromium browser with nested Chromium/ folder.
            mac.browser("com.quibble.SparkleBrowser/Chromium")
            mac.file("~/Library/Caches/com.quibble.SparkleBrowser/org.sparkle-project.Sparkle/Installation/pkg.zip", Data(count: 400_000), daysAgo: days)
            mac.change("~/Library/Caches/com.quibble.SparkleBrowser/org.sparkle-project.Sparkle/Installation", daysAgo: days)
            mac.change("~/Library/Caches/com.quibble.SparkleBrowser/org.sparkle-project.Sparkle", daysAgo: days)

            let found = await scan(mac)
            let browserNames = found.first { $0.id == "browsers" }?.items.map(\.name) ?? []
            check("browsers: Ardia Sparkle cache (fresh=\(isFresh))",
                  browserNames.contains("Ardia · Sparkle Update Cache") == !isFresh, "\(browserNames)")
            check("browsers: unlisted Chromium Sparkle cache (fresh=\(isFresh))",
                  browserNames.contains("SparkleBrowser · Sparkle Update Cache") == !isFresh, "\(browserNames)")
            if !isFresh {
                let sparkleOnly = found.map { cat -> CleanCategory in
                    var c = cat
                    c.items = c.items.filter { $0.path.contains("/com.quibble.SparkleBrowser/org.sparkle-project.Sparkle") }
                    return c
                }
                _ = await CleanService().executeClean(categories: sparkleOnly, moveToTrash: false, now: mac.now) { _, _ in }
                check("browsers: stale Sparkle cache is removed",
                      !exists("\(home)/Library/Caches/com.quibble.SparkleBrowser/org.sparkle-project.Sparkle"))
            }
        }
    }

    static func openBrowsers() async {
        // What the browser does when it is asked to quit.
        for answer in ["not asked", "quits", "stays"] {
            let mac = FixtureMac(home: home)
            let cache = "\(home)/Library/Caches/Zorblax/Zorbrowser/Default", other = "\(home)/Library/Caches/com.zorblax.free"
            let lock = "\(home)/Library/Application Support/Zorblax/Zorbrowser/SingletonLock"
            mac.browser("Zorblax/Zorbrowser")
            mac.file("~/Library/Caches/com.zorblax.free/data", Data(count: 200_000), daysAgo: 1)
            try! FileManager.default.createSymbolicLink(atPath: lock, withDestinationPath: "some-mac.local-\(getpid())")
            let found = await scan(mac)
            let row = found.flatMap(\.items).first { $0.path == cache }
            check("browsers: an open one is listed", row?.isSelected == true && row?.detail.hasPrefix("open now · ") == true, row?.detail ?? "")

            let app = URL(fileURLWithPath: "/Applications/Zorbrowser.app")
            let log = OSAllocatedUnfairLock(initialState: [String]())
            let service = CleanService(browserRestarter: BrowserRestarter(
                quit: { processes, _ in
                    log.withLock { $0.append("quit \(processes == [getpid()])") }
                    guard answer == "quits" else { return [] }
                    try? FileManager.default.removeItem(atPath: lock)
                    return [app]
                },
                open: { app, arguments in
                    log.withLock { $0.append("open \(app.lastPathComponent) \(arguments) \(exists(cache)) \(exists(other))") }
                    // The browser starts a new cache at once.
                    mac.file("~/Library/Caches/Zorblax/Zorbrowser/Default/Cache/Cache_Data/index")
                }
            ))
            let asked = await service.openBrowsers(in: found)
            check("browsers: the question", asked.map(\.name) == ["Zorbrowser"] && asked[0].sizeBytes > 300_000, "\(asked)")
            let result = await service.executeClean(
                categories: found, moveToTrash: true, quitting: answer == "not asked" ? [] : ["Zorbrowser"]
            ) { _, _ in }
            let steps = log.withLock { $0 }
            if answer == "quits" {
                check("browsers: quit, cleaned and opened again",
                      steps == ["quit true", #"open Zorbrowser.app ["--restore-last-session"] false true"#], "\(steps)")
                check("browsers: the old cache is reported as removed although a new one exists",
                      result.removedPaths.contains(cache) && exists(cache) && result.openBrowsers.isEmpty && !exists(other), "\(result)")
            } else {
                check("browsers: \(answer), the cache is left",
                      steps == (answer == "stays" ? ["quit true"] : []) && result.openBrowsers == ["Zorbrowser"]
                      && !result.removedPaths.contains(cache) && exists("\(cache)/Cache/Cache_Data/f_0") && !exists(other), "\(steps) \(result)")
            }
        }
    }

    /// Firefox has no argument for old tabs. A preference that it clears by itself brings them back.
    static func openFirefox() async {
        let mac = FixtureMac(home: home)
        let support = "~/Library/Application Support/Snarkfox"
        mac.file("\(support)/profiles.ini")
        for profile in ["open", "other"] {
            mac.file("\(support)/Profiles/\(profile)/.parentlock")
            mac.file("\(support)/Profiles/\(profile)/prefs.js", text: "user_pref(\"a\", 1);")
        }
        mac.file("~/Library/Caches/Snarkfox/Profiles/open/cache2/entries/A", Data(count: 300_000))
        let found = await scan(mac)

        // Another process has to hold the lock, a process does not see its own ones.
        let firefox = Process(), output = Pipe()
        firefox.executableURL = URL(fileURLWithPath: "/usr/bin/perl")
        firefox.arguments = [
            "-e", "use Fcntl; $| = 1; open(F, '+<', $ARGV[0]); $l = pack('qqiss', 0, 0, 0, F_WRLCK, 0); fcntl(F, F_SETLK, $l) or die; print 'ok'; sleep 60;",
            mac.path("\(support)/Profiles/open/.parentlock")
        ]
        firefox.standardOutput = output
        try! firefox.run()
        _ = output.fileHandleForReading.readData(ofLength: 2)
        let process = firefox.processIdentifier
        let service = CleanService(browserRestarter: BrowserRestarter(
            quit: { processes, _ in
                guard processes == [process] else { return [] }
                firefox.terminate()
                firefox.waitUntilExit()
                return [URL(fileURLWithPath: "/Applications/Snarkfox.app")]
            },
            open: { _, arguments in mac.file("~/opened", text: "\(arguments)") }
        ))
        let asked = await service.openBrowsers(in: found)
        check("browsers: an open Firefox", asked.map(\.name) == ["Snarkfox"], "\(asked)")
        _ = await service.executeClean(categories: found, moveToTrash: true, quitting: ["Snarkfox"]) { _, _ in }
        firefox.terminate()
        func read(_ path: String) -> String { (try? String(contentsOfFile: mac.path(path), encoding: .utf8)) ?? "" }
        let preferences = ["open", "other"].map { read("\(support)/Profiles/\($0)/prefs.js") }
        check("browsers: Firefox opens with its tabs", read("~/opened") == "[]" && !exists("\(home)/Library/Caches/Snarkfox/Profiles/open/cache2")
            && preferences == ["user_pref(\"a\", 1);\nuser_pref(\"browser.sessionstore.resume_session_once\", true);\n", "user_pref(\"a\", 1);"],
              "\(read("~/opened")) \(preferences)")
    }

    static func openSiblingBrowserChannel() async {
        // Closed Brave Stable must not shadow open Brave-Browser-Beta via vendor claimCacheParents (BraveSoftware).
        let mac = FixtureMac(home: home)
        mac.browser("BraveSoftware/Brave-Browser")
        mac.browser("BraveSoftware/Brave-Browser-Beta")
        let betaLock = "\(home)/Library/Application Support/BraveSoftware/Brave-Browser-Beta/SingletonLock"
        try! FileManager.default.createSymbolicLink(atPath: betaLock, withDestinationPath: "some-mac.local-\(getpid())")

        let found = await scan(mac)
        let service = CleanService()
        let asked = await service.openBrowsers(in: found)
        check("browsers: open sibling channel is identified as itself, not stable",
              asked.map(\.name) == ["Brave-Browser-Beta"], "\(asked)")

        let result = await service.executeClean(categories: found, moveToTrash: false, quitting: [], now: mac.now) { _, _ in }
        check("browsers: open Brave-Browser-Beta cache survives Skip while closed Brave Stable cleans",
              result.openBrowsers == ["Brave-Browser-Beta"]
              && exists("\(home)/Library/Caches/BraveSoftware/Brave-Browser-Beta/Default/Cache/Cache_Data/f_0")
              && !exists("\(home)/Library/Caches/BraveSoftware/Brave-Browser/Default"),
              "\(result)")

        // Reverse: open Brave Stable must not claim closed Brave-Browser-Beta's cache.
        try? FileManager.default.removeItem(atPath: betaLock)
        mac.browser("BraveSoftware/Brave-Browser")
        mac.browser("BraveSoftware/Brave-Browser-Beta")
        let stableLock = "\(home)/Library/Application Support/BraveSoftware/Brave-Browser/SingletonLock"
        try! FileManager.default.createSymbolicLink(atPath: stableLock, withDestinationPath: "some-mac.local-\(getpid())")
        let found2 = await scan(mac)
        let betaOnly = found2.map { cat -> CleanCategory in
            var c = cat
            c.items = c.items.filter { $0.path.contains("/Brave-Browser-Beta/") }
            return c
        }
        let asked2 = await service.openBrowsers(in: betaOnly)
        check("browsers: open Brave Stable does not claim closed Brave-Browser-Beta cache",
              asked2.isEmpty, "\(asked2)")
        try? FileManager.default.removeItem(atPath: stableLock)
    }
}
