import Foundation

/// Folders in Application Support on Macs with different apps, languages, disks and package managers.
enum LeftoverChecks {
    static func run() {
        installedAppsKeepTheirData()
        appsInUnusualPlaces()
        packagesAndPlugins()
        macOSFolders()
        removedApps()
        age()
        neverOffered()
        sharedFolder()
        developmentTools()
        sharedContainers()
        runningPrograms()
    }

    // MARK: - Installed

    private static func installedAppsKeepTheirData() {
        let mac = FixtureMac()
        mac.bundle("/Applications/Slack.app", id: "com.tinyspeck.slackmacgap")
        // The user renamed the app, its data keeps the old name.
        mac.bundle("/Applications/Editor for work.app", id: "com.microsoft.VSCode", resources: [
            "app/product.json": Data(#"{"nameShort": "Code", "applicationName": "code"}"#.utf8)
        ])
        // The name of the data folder is only inside the packed code.
        mac.bundle("/Applications/Яндекс Музыка.app", id: "ru.example.player", resources: [
            "app.asar": FixtureMac.asar(["main.js": "start()", "package.json": #"{"name": "YandexMusic"}"#])
        ])
        mac.bundle("/Applications/Google Chrome.app", id: "com.google.Chrome", info: ["CrProductDirName": "Google/Chrome"])
        mac.bundle("/Applications/Brave Browser.app", id: "com.brave.Browser", info: ["CrProductDirName": "BraveSoftware/Brave-Browser"])
        mac.bundle("/Applications/LibreWolf.app", id: "org.example.wolf", resources: ["application.ini": Data("[App]\nVendor=Mozilla\nName=Firefox\n".utf8)])
        mac.bundle("/Applications/Nova.app", id: "org.example.nova", info: ["CrProductDirName": "Wavebox Labs/Profile"])
        mac.bundle("/Applications/Hollow Knight.app", id: "com.example.game", resources: ["Data/app.info": Data("Team Cherry\nHollow Knight".utf8)])
        mac.bundle("/Applications/Steam.app", id: "com.valvesoftware.steam")
        mac.bundle("/Applications/Epic Games Launcher.app", id: "com.epicgames.EpicGamesLauncher")
        mac.bundle("/Applications/OBS.app", id: "com.obsproject.obs-studio")
        mac.bundle("/Applications/Anki.app", id: "net.ankiweb.dtop")
        mac.bundle("/Applications/DxO PhotoLab 8.app", id: "com.dxo.PhotoLab8")
        mac.bundle("/Applications/DaVinci Resolve/DaVinci Resolve.app", id: "com.blackmagic-design.DaVinciResolve")
        mac.bundle("/Applications/网易云音乐.app", id: "com.netease.163music")
        mac.bundle("/Applications/HP Smart.app", id: "com.hp.SmartMac")
        mac.bundle("/Applications/Discord.app", id: "com.hnc.Discord")
        mac.bundle("/Applications/Snarkfield.app", id: "org.example.snark")
        mac.data("Studio Of Nobody/Snarkfield")
        mac.data("Godot/app_userdata/Snarkfield")

        let folders = [
            "Slack", "Code", "YandexMusic", "Google", "BraveSoftware", "Wavebox Labs", "Mozilla", "Firefox", "Team Cherry",
            "Valve Corporation", "Epic", "obs-studio", "Anki2", "DxO Labs", "Blackmagic Design", "网易云音乐", "HP", "BetterDiscord",
            "Studio Of Nobody", "Godot"
        ]
        folders.forEach { mac.data($0) }
        let offered = mac.offered()
        for folder in folders {
            check("installed: \(folder)", offered[folder] == nil, "\(String(describing: offered[folder]))")
        }
    }

    private static func appsInUnusualPlaces() {
        let mac = FixtureMac()
        mac.spotlight = false
        mac.bundle("/Volumes/Work/Tools/Zorblax.app", id: nil)
        mac.bundle("/Applications/Setapp/Quibble.app", id: nil)
        mac.bundle("~/Applications/Studio/2024/Frobnicate.app", id: nil)
        mac.bundle("~/Games/Dwarves/Glimmerdeep.app", id: nil)
        mac.bundle("/nix/store/abc-wibble/Applications/Wibbleton.app", id: nil)
        mac.link("~/Applications/Home Manager Apps", to: "/nix/store/abc-wibble/Applications")
        mac.bundle("~/Library/Application Support/Steam/steamapps/common/Snarkfield/Snarkfield.app", id: nil)
        mac.file("/Volumes/Work/SteamLibrary/steamapps/common/Marblewood/run.sh")
        let folders = ["Zorblax", "Quibble", "Frobnicate", "Glimmerdeep", "Wibbleton", "Snarkfield", "Marblewood"]
        folders.forEach { mac.data($0) }
        let offered = mac.offered()
        for folder in folders {
            check("without Spotlight: \(folder)", offered[folder] == nil)
        }

        let other = FixtureMac()
        other.bundle("/opt/vendor/deep/inside/Marblewood.app", id: nil)
        other.data("Marblewood")
        check("found by Spotlight only", other.offered().isEmpty)

        // iPhone and iPad apps have no Contents folder.
        let phone = FixtureMac()
        phone.file("/Applications/Tides.app/Wrapper/Tides.app/Info.plist", try! PropertyListSerialization.data(
            fromPropertyList: ["CFBundleIdentifier": "com.harbor.marine"], format: .xml, options: 0
        ))
        phone.link("/Applications/Tides.app/WrappedBundle", to: "/Applications/Tides.app/Wrapper/Tides.app")
        check("iPad app", phone.index.owns(identifier: "com.harbor.marine"))

        let nested = FixtureMac()
        nested.bundle("/Applications/Suite.app", id: "com.vendor.suite")
        nested.bundle("/Applications/Suite.app/Contents/Library/LoginItems/Agent.app", id: "org.other.agent")
        nested.bundle("/Applications/Suite.app/Contents/Library/LoginItems/Agent.app/Contents/PlugIns/Widget.appex", id: "net.third.widget")
        check("helper with its own identifier", nested.index.owns(identifier: "org.other.agent"))
        check("extension of a helper", nested.index.owns(identifier: "net.third.widget"))
        check("extension of the app", nested.index.owns(identifier: "com.vendor.suite.share"))
        check("another app of the vendor", !nested.index.owns(identifier: "com.vendor.gone"))
    }

    private static func packagesAndPlugins() {
        let mac = FixtureMac()
        mac.file("/usr/local/Cellar/poetry/1.8/bin/poetry")
        mac.file("/opt/homebrew/Cellar/python@3.12/3.12.1/bin/python3")
        mac.file("/opt/homebrew/lib/node_modules/vercel/index.js")
        mac.file("/opt/local/var/macports/software/ffmpeg/ffmpeg.tbz2")
        mac.file("~/.cargo/bin/atuin")
        mac.file("~/.nvm/versions/node/v22.1.0/bin/wrangler")
        mac.file("/etc/paths.d/60-acme", text: "/opt/acme/bin\n")
        mac.file("/opt/acme/bin/rocketskates")
        mac.bundle("/Library/Audio/Plug-Ins/Components/Kontakt.component", id: "com.native-instruments.Kontakt.component")
        mac.bundle("/Library/PreferencePanes/TabletPane.prefPane", id: "com.wacom.wacomtablet")
        mac.file("/Library/Printers/EPSON/Fax/readme")
        let folders = ["pypoetry", "python", "com.vercel.cli", "vercel", "ffmpeg", "atuin", "wrangler", "rocketskates", "Native Instruments", "Wacom", "EPSON"]
        folders.forEach { mac.data($0) }
        let offered = mac.offered()
        for folder in folders {
            check("package or plug-in: \(folder)", offered[folder] == nil)
        }
    }

    private static func macOSFolders() {
        let mac = FixtureMac()
        mac.file("/System/Library/PrivateFrameworks/CloudDocs.framework/Info.plist")
        mac.file("/System/Library/LaunchAgents/com.apple.homeenergyd.plist")
        mac.file("/System/Library/CoreServices/ControlCenter.app/Contents/Info.plist")
        let folders = ["CloudDocs", "homeenergyd", "ControlCenter", "CallHistoryDB", "MobileSync", "iCloud", "com.apple.sharedfilelist", "Caches", "2024"]
        folders.forEach { mac.data($0) }
        // Even with a trace that looks like the same name.
        let offered = mac.offered(traces: ["com.vendor.clouddocs", "com.vendor.MobileSync"])
        for folder in folders {
            check("macOS: \(folder)", offered[folder] == nil)
        }
    }

    // MARK: - Removed

    private static func removedApps() {
        let mac = FixtureMac()
        mac.webData("Postman", daysAgo: 45)
        check("removed web app after 30 days", mac.offered() == ["Postman": .notInstalled], "\(mac.offered())")

        // Another app of the vendor is still here, only the product is gone.
        let dia = FixtureMac()
        dia.bundle("/Applications/Arc.app", id: "company.thebrowser.Browser")
        dia.data("Dia", daysAgo: 45)
        check("trace of a removed app", dia.offered(traces: ["company.thebrowser.dia"]) == ["Dia": .notInstalled])
        check("no trace, not enough time", dia.offered().isEmpty)

        let trash = FixtureMac()
        trash.bundle("~/.Trash/Postman.app", id: "com.postmanlabs.mac")
        trash.webData("Postman")
        check("app in Trash is removed", trash.offered()["Postman"] == .notInstalled)

        // The app was dragged to Trash, Homebrew still lists it.
        let brew = FixtureMac()
        brew.link("/opt/homebrew/Caskroom/postman/11.2/Postman.app", to: "/Applications/Postman.app")
        brew.link("/usr/local/bin/ollama", to: "/Applications/Ollama.app/Contents/Resources/ollama")
        brew.webData("Postman")
        brew.webData("Ollama")
        check("Homebrew keeps the name of a removed app", brew.offered()["Postman"] == .notInstalled)
        check("broken command of a removed app", brew.offered()["Ollama"] == .notInstalled)

        let version = FixtureMac()
        version.data("Zorblax 5.2.1")
        check("version in the name", version.offered()["Zorblax 5.2.1"] == .unknownOwner)

        // Apple has an app called Notes too.
        let notes = FixtureMac()
        notes.bundle("/System/Applications/Notes.app", id: "com.apple.Notes")
        notes.bundle("/Applications/Timer.app", id: "com.newvendor.timer")
        check("removed app named like an Apple app", !notes.index.owns(identifier: "com.zorblax.notes"))
        check("installed app with a new identifier", notes.index.owns(identifier: "com.oldvendor.timer"))

        let similar = FixtureMac()
        similar.bundle("/Applications/Postico.app", id: "com.eggerapps.postico")
        similar.bundle("/Applications/Mirix Cleaner.app", id: "com.mirix.cleaner")
        similar.webData("Postman")
        similar.webData("MacCleaner PRO")
        check("an app with a similar name", similar.offered()["Postman"] == .notInstalled)
        check("another cleaner", similar.offered()["MacCleaner PRO"] == .notInstalled)

        // A trace alone is not enough while the app or its vendor is here.
        let installed = FixtureMac()
        installed.bundle("/Applications/Battle.net.app", id: "net.example.launcher")
        installed.bundle("/Applications/Painter.app", id: "com.acme.painter")
        installed.data("Battle.net")
        installed.data("Acme")
        let offered = installed.offered(traces: ["com.blizzard.battlenet", "org.other.acme"])
        check("old identifier of an installed app", offered["Battle.net"] == nil)
        check("a removed app named like an installed vendor", offered["Acme"] == nil)
    }

    private static func age() {
        let mac = FixtureMac()
        mac.data("Zorblax", daysAgo: 60)
        mac.data("Quibble", daysAgo: 120)
        check("unknown owner needs 90 days", mac.offered() == ["Quibble": .unknownOwner], "\(mac.offered())")

        let deep = FixtureMac()
        for number in 0..<2_000 { deep.file("~/Library/Application Support/Zorblax/a/b/c/d/e/f/\(number)") }
        check("many files in deep folders", deep.offered()["Zorblax"] == .unknownOwner)
        deep.file("~/Library/Application Support/Zorblax/a/b/c/d/e/f/g/fresh", daysAgo: 3)
        check("one fresh file is enough", deep.offered().isEmpty)

        // Copied here later than it was changed.
        let copied = FixtureMac()
        copied.webData("Postman", daysAgo: 900)
        let recent = copied.leftovers(staleDays: 500).supportFolders(in: copied.path("~/Library/Application Support"))
        check("the date of copying counts", recent.isEmpty)

        let days = FixtureMac()
        days.webData("Postman", daysAgo: 45)
        let found = days.leftovers(staleDays: 60).supportFolders(in: days.path("~/Library/Application Support"))
        check("the age setting counts", found.isEmpty)
    }

    // MARK: - Never

    private static func neverOffered() {
        let mac = FixtureMac()
        for (folder, file) in [
            ("Zorblax", "wallets/default_wallet"), ("Quibble", "keys/id_ed25519"), ("Wibbleton", "vault.kdbx"),
            ("Frobnicate", "projects/mine/.git/HEAD"), ("Marblewood", "android/release.keystore"), ("Electrum", "config"),
            ("Ledger Live", "app.json"), ("Some Coin", "peers.dat")
        ] {
            mac.file("~/Library/Application Support/\(folder)/\(file)")
        }
        mac.file("~/Library/Application Support/Zorblax/wallets/backup.wallet")
        check("wallets, keys and source code", mac.offered().isEmpty, "\(mac.offered())")

        let used = FixtureMac()
        used.job("~/Library/LaunchAgents/a.plist", ["ProgramArguments": [used.path("~/Library/Application Support/Zorblax/agent"), "run"]])
        used.job("/Library/LaunchDaemons/b.plist", ["Program": "/bin/sh", "WorkingDirectory": used.path("~/Library/Application Support/Quibble")])
        used.file("~/.zshrc", text: "source ~/Library/Application\\ Support/Wibbleton/init.sh\n")
        used.schedule = "0 5 * * * \"$HOME/Library/Application Support/Frobnicate/sync\"\n"
        ["Zorblax", "Quibble", "Wibbleton", "Frobnicate", "Glimmerdeep", "Marblewood"].forEach { used.data($0) }
        let offered = used.offered(inUse: ["~/Library/Application Support/Glimmerdeep/bin/server"])
        check("used by a job, a shell, a schedule or a program", offered == ["Marblewood": .unknownOwner], "\(offered)")

        let linked = FixtureMac()
        linked.file("/Volumes/Big/Zorblax/data")
        linked.link("~/Library/Application Support/Zorblax", to: "/Volumes/Big/Zorblax")
        check("data moved to another disk", linked.offered().isEmpty)

        let closed = FixtureMac()
        closed.data("Zorblax")
        closed.file("~/Library/Application Support/Zorblax/private/file")
        chmod(closed.path("~/Library/Application Support/Zorblax/private"), 0)
        check("a folder that cannot be read", closed.offered().isEmpty)
        chmod(closed.path("~/Library/Application Support/Zorblax/private"), 0o700)
    }

    /// `/Library` belongs to all users and to drivers.
    private static func sharedFolder() {
        let mac = FixtureMac()
        for folder in ["Zorblax", "Quibble", "Wibbleton"] { mac.file("/Library/Application Support/\(folder)/data") }
        mac.file("/Library/Application Support/Quibble/Drivers/Quibble Helper.app/Contents/MacOS/helper")
        let found = mac.leftovers(traces: ["com.vendor.zorblax", "com.vendor.quibble"])
            .supportFolders(in: mac.path("/Library/Application Support"), isShared: true)
        check("shared folder needs a trace and no programs", found.map(\.name) == ["Zorblax"], "\(found.map(\.name))")

        mac.job("/Library/LaunchDaemons/helper.plist", ["Program": "/Library/PrivilegedHelperTools/com.vendor.helper"])
        check("helper started by a job", mac.index.isReferenced("/Library/PrivilegedHelperTools/com.vendor.helper"))
        check("helper with a similar name", !mac.index.isReferenced("/Library/PrivilegedHelperTools/com.vendor.help"))
    }

    /// What a running program works with is found by the program itself, not only by files that change.
    private static func runningPrograms() {
        let mac = FixtureMac()
        for name in ["folder", "argument", "option", "opened", "indexed", "free"] { mac.file("~/\(name)/data") }
        func start(_ arguments: [String], in folder: String = "/", program: String = "/bin/sh", input: Any = Pipe()) -> Process {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: program)
            process.arguments = arguments
            process.currentDirectoryURL = URL(fileURLWithPath: folder)
            process.standardInput = input
            try! process.run()
            return process
        }
        let wait = ["-c", "read line", "sh"]
        let spotlight = mac.path("/Metadata.framework/Support/mdworker")
        mac.file("/Metadata.framework/Support/mdworker", try! Data(contentsOf: URL(fileURLWithPath: "/bin/sleep")))
        try! FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: spotlight)
        let indexed = FileHandle(forReadingAtPath: mac.path("~/indexed/data"))!
        let programs = [
            start(wait, in: mac.path("~/folder")), start(wait + [mac.path("~/argument/run.js"), "--data=\(mac.path("~/option/db"))"]),
            start(["30"], program: spotlight, input: indexed)
        ]
        try! indexed.close()
        let opened = FileHandle(forReadingAtPath: mac.path("~/opened/data"))
        usleep(300_000)
        let used = FoldersInUse.current()
        for name in ["folder", "argument", "option", "opened"] { check("running program: \(name)", used.contains(mac.path("~/\(name)"))) }
        check("running program: nothing else", !used.contains(mac.path("~/free")))
        check("running program: not Spotlight", !used.contains(mac.path("~/indexed")))
        check("running program: of another user", used.contains("/sbin/launchd"))
        check("running program: itself", used.contains((CommandLine.arguments[0] as NSString).deletingLastPathComponent))
        try? opened?.close()
        programs.forEach { $0.terminate() }
    }

    // MARK: - Vendors with many products

    private static func developmentTools() {
        func ide(_ mac: FixtureMac, _ name: String, _ data: String?) {
            mac.bundle("/Applications/\(name).app", id: "com.jetbrains.\(name)", resources: data.map {
                ["product-info.json": Data(#"{"name": "\#(name)", "productVendor": "JetBrains", "dataDirectoryName": "\#($0)"}"#.utf8)]
            } ?? [:])
        }
        func found(_ mac: FixtureMac, _ vendor: String) -> [String: LeftoverScanner.Reason] {
            let folders = mac.leftovers().oldIDEFolders(in: mac.path("~/Library/Application Support/\(vendor)"))
            return Dictionary(uniqueKeysWithValues: folders.map { ($0.name, $0.reason) })
        }
        let mac = FixtureMac()
        ide(mac, "WebStorm", "WebStorm2026.2")
        ide(mac, "PyCharm CE", "PyCharmCE2026.1")
        ide(mac, "Rider", nil)
        for folder in ["WebStorm2026.2", "WebStorm2024.3", "DataGrip2024.3", "PyCharm2025.1", "PyCharmCE2026.1", "Rider2024.1", "consentOptions"] {
            mac.data("JetBrains/\(folder)")
        }
        mac.data("JetBrains/WebStorm2025.3", daysAgo: 5)
        let offered = found(mac, "JetBrains")
        // PyCharm and PyCharm CE are too similar to be sure, the version of Rider is unknown.
        check("old versions of IDEs", offered == ["WebStorm2024.3": .oldVersion, "DataGrip2024.3": .notInstalled], "\(offered)")

        // Chrome keeps the vendor folder in use, Android Studio in it is gone.
        let google = FixtureMac()
        google.bundle("/Applications/Google Chrome.app", id: "com.google.Chrome", info: ["CrProductDirName": "Google/Chrome"])
        google.data("Google/AndroidStudio2023.1")
        google.data("Google/Chrome")
        check("removed Android Studio next to Chrome", found(google, "Google") == ["AndroidStudio2023.1": .notInstalled])
    }

    private static func sharedContainers() {
        let mac = FixtureMac()
        mac.bundle("/Applications/Bear.app", id: "net.shinyfrog.bear")
        for name in [
            "group.net.gone.Chat.shared", "8DKG4XB37M.group.com.gone.Cleaner", "group.net.shinyfrog.sync", "group.com.nobody.App",
            "group.com.apple.notes", "group.is.workflow.shortcuts"
        ] {
            mac.file("~/Library/Group Containers/\(name)/store.db")
        }
        let traces = ["net.gone.Chat", "com.gone.Cleaner.helper", "net.shinyfrog.old", "com.apple.notes", "is.workflow.my.app"]
        let found = mac.leftovers(traces: traces)
            .groupContainers(in: mac.path("~/Library/Group Containers")).map(\.name).sorted()
        check("shared containers need a trace of the vendor", found == ["com.gone.Cleaner", "net.gone.Chat.shared"], "\(found)")
    }
}
