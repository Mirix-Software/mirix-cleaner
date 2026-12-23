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
        identifiers()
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
        mac.bundle("/Applications/Flight Setup.app", id: "org.example.flight", resources: ["app.nw/package.json": Data(#"{"name": "betacfg"}"#.utf8)])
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
            "Slack", "Code", "YandexMusic", "betacfg", "Google", "BraveSoftware", "Wavebox Labs", "Mozilla", "Firefox", "Team Cherry",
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
        mac.bundle("~/Games/Old/Dwarves/Glimmerdeep.app", id: nil)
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
        other.bundle("~/Developer/Zorblax.app", id: nil)
        other.hiddenFromSpotlight = "~/Developer"
        other.data("Marblewood")
        check("found by Spotlight only", other.offered().isEmpty)
        other.data("Zorblax")
        check("in a folder that Spotlight skips", other.offered().isEmpty)

        // The app was moved to a disk that is not connected now, a link to it is still here.
        let moved = FixtureMac()
        moved.link("/Applications/Zorblax.app", to: "/Volumes/Big/Zorblax.app")
        moved.webData("Zorblax")
        check("an app on a disk that is not connected", moved.offered().isEmpty && moved.index.owns(identifier: "com.marsh.zorblax"), "\(moved.offered())")

        // Saves are in a folder of the publisher, and the app inside has another name.
        let game = FixtureMac()
        game.bundle("/Applications/Steam.app", id: "com.valvesoftware.steam")
        game.bundle("~/Library/Application Support/Steam/steamapps/common/Manager 2024/mgr.app", id: "com.zorblax.mgr")
        game.data("Interactive Sports/Manager 2024")
        check("saves of a Steam game", game.offered().isEmpty, "\(game.offered())")

        // The launcher is gone, its games are still played.
        let launcher = FixtureMac()
        launcher.bundle("~/Library/Application Support/Zorblax Games/library/quest/mac/Tiny Quest.app", id: "com.quibble.quest")
        check("a removed launcher with a forgotten game", launcher.offered()["Zorblax Games"] == .unknownOwner)
        launcher.file("~/Library/Preferences/com.quibble.quest.plist", daysAgo: 1)
        // A file or a link with such a name must not hide the app next to it.
        for number in 0..<20 { launcher.file("~/Library/Application Support/Zorblax Games/library/quest/mac/\(number).app") }
        check("a removed launcher with a game in use", launcher.offered().isEmpty, "\(launcher.offered())")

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
        // A package manager that nobody here has heard of.
        mac.file("~/.zshrc", text: "export PATH=\"$HOME/tools/bin:$PATH\"\nsource ~/.config/more.zsh\n")
        mac.file("~/.config/more.zsh", text: "path+=(~/more/bin)\n")
        mac.program("~/tools/bin/quokka")
        mac.program("~/more/bin/numbat")
        let folders = [
            "pypoetry", "python", "vercel", "ffmpeg", "atuin", "wrangler", "rocketskates", "Native Instruments", "Wacom", "EPSON", "quokka", "numbat"
        ]
        folders.forEach { mac.data($0) }
        mac.file("~/tools/bin/notes.txt")
        mac.data("notes.txt")
        let offered = mac.offered()
        for folder in folders {
            check("package or plug-in: \(folder)", offered[folder] == nil)
        }
        check("a document next to tools", offered["notes.txt"] == .unknownOwner)
        for id in ["com.vercel.cli", "org.example.atuin"] {
            check("identifier of a tool: \(id)", mac.index.owns(identifier: id))
        }

        // Hosts of plug-ins with folders of their own, and tools of home-manager.
        let hosts = FixtureMac()
        for (folder, name) in [
            ("Application Support/Avid/Audio/Plug-Ins", "Zorblax.aaxplugin"), ("OFX/Plugins", "Quibble.ofx.bundle"), ("Plug-Ins/FxPlug", "Wibbleton.fxplug"),
            ("Application Support/Adobe/Common/Plug-ins/7.0/MediaCore", "Frobnicate.plugin"), ("Filesystems", "Glimmerdeep.fs")
        ] {
            hosts.bundle("/Library/\(folder)/\(name)", id: "com.plugins.\(name.split(separator: ".")[0].lowercased())")
        }
        hosts.program("/etc/profiles/per-user/anna/bin/numbat")
        ["Zorblax", "Quibble", "Wibbleton", "Frobnicate", "Glimmerdeep", "numbat"].forEach { hosts.data($0) }
        check("plug-ins of editors and Pro Tools, tools of home-manager", hosts.offered().isEmpty, "\(hosts.offered())")

        // A service can have no app at all.
        let service = FixtureMac()
        service.program("/opt/acme/syncd")
        for (label, program) in [("com.zorblax.mirror", "/opt/acme/syncd"), ("com.quibble.agent", "/Applications/Quibble.app/Contents/MacOS/agent")] {
            service.job("/Library/LaunchDaemons/\(label).plist", ["Label": label, "ProgramArguments": [service.path(program)]])
        }
        service.data("syncd")
        check("identifier of a service", service.index.owns(identifier: "com.zorblax.mirror"))
        check("data of a service", service.offered().isEmpty)
        check("job of a removed app", !service.index.owns(identifier: "com.quibble.agent"))

        let java = FixtureMac()
        java.bundle("/Applications/DataGrip.app", id: "com.jetbrains.datagrip")
        check("settings of a Java app", java.index.owns(identifier: "jetbrains.db.253"))
        check("settings of a removed Java app", !java.index.owns(identifier: "acme.db.253"))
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

        let dia = FixtureMac()
        dia.data("Dia", daysAgo: 45)
        check("trace of a removed app", dia.offered(traces: ["company.thebrowser.dia"]) == ["Dia": .notInstalled])
        check("no trace, not enough time", dia.offered().isEmpty)
        // It can be the former name of an app that is still here.
        dia.bundle("/Applications/Arc.app", id: "company.thebrowser.Browser")
        check("trace of a present vendor, not enough time", dia.offered(traces: ["company.thebrowser.dia"]).isEmpty)
        dia.data("Dia", daysAgo: 120)
        check("trace of a present vendor", dia.offered(traces: ["company.thebrowser.dia"]) == ["Dia": .unknownOwner])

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
        notes.file("/etc/paths", text: "/usr/local/bin\n/usr/bin\n")
        notes.file("~/.zshrc", text: "export PATH=/usr/bin:$PATH\n")
        notes.program("/usr/bin/open")
        check("removed app named like a tool of macOS", !notes.index.owns(identifier: "com.zorblax.open"))
        check("folder of a tool of macOS", notes.index.isSystem(folder: "open"))

        let similar = FixtureMac()
        similar.bundle("/Applications/Postico.app", id: "com.eggerapps.postico")
        similar.bundle("/Applications/Mirix Cleaner.app", id: "com.mirix.cleaner")
        similar.webData("Postman")
        similar.webData("MacCleaner PRO")
        similar.bundle("/Applications/Fern.app", id: "com.fernlabs.browser")
        similar.webData("Quillbrowser")
        check("a removed browser next to another one", similar.offered()["Quillbrowser"] == .notInstalled)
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

        // The app got another identifier with an update, profiles of its printers are where they were.
        let updated = FixtureMac()
        updated.bundle("/Applications/UltiMaker Cura.app", id: "nl.ultimaker.cura_UltiMaker_Cura", info: ["CFBundleName": "UltiMaker Cura"])
        updated.data("cura")
        check("an installed app left its old identifier", updated.offered(traces: ["nl.ultimaker.cura"]).isEmpty)

        // The app is gone, but its plug-in still loads the presets.
        let plugin = FixtureMac()
        plugin.file("/Library/Audio/Plug-Ins/VST3/Zorblax.vst3/Contents/MacOS/Zorblax")
        plugin.data("Zorblax")
        check("a plug-in of a removed app", plugin.offered(traces: ["com.marsh.zorblax"]).isEmpty)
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
            ("Ledger Live", "app.json"), ("Some Coin", "peers.dat"), ("Glimmerdeep", "mbhd-1/mbhd.wallet.aes"),
            ("Snarkfield", "Default/Local Extension Settings/nkbihfbeogaeaoehlefnkodbefgpgknn/000003.log"),
            ("sops", "age/config"), ("Heather", "repos/novel.git/HEAD"), ("Quill Password Manager", "store.db"), ("Dwarves", "main.psafe3"), ("Secrets", "store.db")
        ] {
            mac.file("~/Library/Application Support/\(folder)/\(file)")
        }
        mac.file("~/Library/Application Support/Fernwood/keys.txt", text: "# created today\nAGE-SECRET-KEY-1QQ\n")
        mac.file("~/Library/Application Support/Fernhill/keys.txt", text: "# created today\nAGE-SECRET-KEY-PQ-1QQ\n")
        mac.file("~/Library/Application Support/Marsh/office.ovpn", text: "client\n<key>\n-----BEGIN PRIVATE KEY-----\nTWFyc2g=\n")
        mac.file("~/Library/Application Support/Harbor/wg0.conf", text: "[Interface]\nPrivateKey = aGFyYm9y\n")
        mac.file("~/Library/Application Support/Tidal/account-key.json", text: #"{"private_key": "-----BEGIN PRIVATE KEY-----\nVGlkYWw=\n"}"#)
        check("wallets, keys and source code", mac.offered().isEmpty, "\(mac.offered())")
        mac.file("~/Library/Application Support/Briar/roots.pem", text: "-----BEGIN CERTIFICATE-----\n")
        mac.file("~/Library/Application Support/Briar/keymap.json", text: "{}")
        mac.file("~/Library/Application Support/Briar/window.conf", text: "width = 900")
        mac.file("~/Library/Application Support/Briar/jre/man/keytool.1", text: "PrivateKeyEntry, -----BEGIN PRIVATE KEY----- and -----END PRIVATE KEY-----")
        check("certificates and manuals are no keys", mac.offered() == ["Briar": .unknownOwner], "\(mac.offered())")

        let used = FixtureMac()
        used.job("~/Library/LaunchAgents/a.plist", ["ProgramArguments": [used.path("~/Library/Application Support/Zorblax/agent"), "run"]])
        used.job("/Library/LaunchDaemons/b.plist", ["Program": "/bin/sh", "WorkingDirectory": used.path("~/Library/Application Support/Quibble")])
        used.file("~/.zshrc", text: "source ~/Library/Application\\ Support/Wibbleton/init.sh\n")
        used.schedule = "0 5 * * * \"$HOME/Library/Application Support/Frobnicate/sync\"\n"
        used.job("~/Library/LaunchAgents/c.plist", ["Program": "/bin/sh", "EnvironmentVariables": ["DATA": used.path("~/Library/Application Support/Snarkfield")]])
        used.job("~/Library/LaunchAgents/d.plist", ["Program": "/bin/sh", "KeepAlive": ["PathState": [used.path("~/Library/Application Support/Dwarves/run"): true]]])
        ["Zorblax", "Quibble", "Wibbleton", "Frobnicate", "Glimmerdeep", "Marblewood", "Snarkfield", "Dwarves"].forEach { used.data($0) }
        let offered = used.offered(inUse: ["~/Library/Application Support/Glimmerdeep/bin/server"])
        check("used by a job, a shell, a schedule or a program", offered == ["Marblewood": .unknownOwner], "\(offered)")

        // Every folder is looked up in everything that profiles and scripts say.
        let long = FixtureMac()
        long.file("~/.zshrc", text: (0..<15_000).map { "alias a\($0)='cd ~/notes && ls -l' # \($0)" }.joined(separator: "\n"))
        let index = long.index, start = Date()
        for number in 0..<300 { _ = index.isReferenced(long.path("~/Library/Caches/com.zorblax.app\(number)")) }
        check("a long profile is searched quickly", Date().timeIntervalSince(start) < 5, "\(Date().timeIntervalSince(start)) s")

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
        mac.file("/Library/Application Support/Zorblax/Codec.plugin/Contents/MacOS/codec")
        let withPlugin = mac.leftovers(traces: ["com.vendor.zorblax"]).supportFolders(in: mac.path("/Library/Application Support"), isShared: true)
        check("shared folder with a plug-in", withPlugin.isEmpty)

        // Named after an identifier.
        mac.bundle("/Applications/Suite.app", id: "com.present.suite")
        for id in ["com.vendor.zorblax", "com.vendor.driver", "com.other.zorblax", "com.present.zorblax"] { mac.file("/Library/Application Support/\(id)/data") }
        mac.file("/Library/Application Support/com.vendor.driver/Driver.kext/Contents/MacOS/driver")
        let scanner = mac.leftovers(traces: ["com.vendor.app", "com.present.gone"])
        func isLeft(_ id: String) -> Bool { scanner.isLeftForAllUsers(identifier: id, at: mac.path("/Library/Application Support/\(id)")) }
        check("shared identifier of a removed app", isLeft("com.vendor.zorblax"))
        check("shared identifier with a driver", !isLeft("com.vendor.driver"))
        check("shared identifier without a trace", !isLeft("com.other.zorblax"))
        check("shared identifier of a present vendor", !isLeft("com.present.zorblax"))

        mac.job("/Library/LaunchDaemons/helper.plist", ["Program": "/Library/PrivilegedHelperTools/com.vendor.helper"])
        check("helper started by a job", mac.index.isReferenced("/Library/PrivilegedHelperTools/com.vendor.helper"))
        check("helper with a similar name", !mac.index.isReferenced("/Library/PrivilegedHelperTools/com.vendor.help"))

        // A package without an app: a plain program and a command that leads to it.
        let command = FixtureMac()
        command.program("/Library/Application Support/Acme Tools/bin/acmectl")
        command.link("/usr/local/bin/acmectl", to: "/Library/Application Support/Acme Tools/bin/acmectl")
        let tools = command.leftovers(traces: ["com.acme.acmetools"]).supportFolders(in: command.path("/Library/Application Support"), isShared: true)
        check("shared folder behind a command", tools.isEmpty)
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
        let spotlight = "/Metadata.framework/Support/mdworker"
        mac.program(spotlight, try! Data(contentsOf: URL(fileURLWithPath: "/bin/sleep")))
        let indexed = FileHandle(forReadingAtPath: mac.path("~/indexed/data"))!
        let programs = [
            start(wait, in: mac.path("~/folder")), start(wait + [mac.path("~/argument/run.js"), "--data=\(mac.path("~/option/db"))"]),
            start(["30"], program: mac.path(spotlight), input: indexed)
        ]
        try! indexed.close()
        let opened = FileHandle(forReadingAtPath: mac.path("~/opened/data"))
        usleep(300_000)
        let containers = ["", #"[{"Mounts": [{"Source": "/host_mnt\#(mac.path("~/desktop"))"}, {"Name": "db"}]}, {"Mounts": [{"Source": "\#(mac.path("~/mounted/app"))"}]}]"#]
        let used = FoldersInUse.current(containers: containers)
        for name in ["folder", "argument", "option", "opened", "desktop", "mounted"] { check("running program: \(name)", used.contains(mac.path("~/\(name)"))) }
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

        // Toolbox has updated the IDE, but nobody opened the new version yet.
        let updated = FixtureMac()
        ide(updated, "PyCharm", "PyCharm2026.3")
        updated.data("JetBrains/PyCharm2026.2")
        check("the only copy of IDE settings", found(updated, "JetBrains").isEmpty)
        updated.data("JetBrains/PyCharm2026.3", daysAgo: 1)
        check("a new version took the settings over", found(updated, "JetBrains") == ["PyCharm2026.2": .oldVersion])

        // Chrome keeps the vendor folder in use, Android Studio in it is gone.
        let google = FixtureMac()
        google.bundle("/Applications/Google Chrome.app", id: "com.google.Chrome", info: ["CrProductDirName": "Google/Chrome"])
        google.data("Google/AndroidStudio2023.1")
        google.data("Google/Chrome")
        check("removed Android Studio next to Chrome", found(google, "Google") == ["AndroidStudio2023.1": .notInstalled])
    }

    /// Folders and settings named after an identifier that nothing installed uses.
    private static func identifiers() {
        let mac = FixtureMac()
        mac.bundle("/Applications/Zorblax.app", id: "com.zorblax.editor")
        mac.bundle("/Applications/Quibble 2.app", id: "org.newname.quibble2")
        mac.bundle("/Applications/Fern.app", id: "io.github.fern.app")
        mac.bundle("/Applications/Tidal Print.app", id: "com.qz.tidalprint")
        func reason(_ id: String, daysAgo: Double) -> LeftoverScanner.Reason? {
            mac.file("~/Library/Caches/\(id)/data", daysAgo: daysAgo)
            return mac.leftovers().leftover(id, at: mac.path("~/Library/Caches/\(id)"), identifier: id)?.reason
        }
        check("identifier of a removed app", reason("com.marsh.painter", daysAgo: 45) == .notInstalled)
        check("another identifier of a present vendor", reason("com.zorblax.shared", daysAgo: 45) == nil)
        check("the same after 90 days", reason("com.zorblax.shared", daysAgo: 120) == .unknownOwner)
        check("a present vendor with a short name", reason("com.qz.scanner", daysAgo: 120) == .unknownOwner)
        check("an identifier similar to an app", reason("com.oldname.QuibbleHelper", daysAgo: 120) == .unknownOwner)
        check("settings of an earlier version", mac.index.owns(identifier: "com.oldname.quibble"))
        // Everybody on GitHub can have such an identifier.
        check("another author on GitHub", reason("io.github.marsh.tool", daysAgo: 45) == .notInstalled)

        // Crash reports of every app are in one folder.
        mac.file("~/Library/Application Support/com.crashes.Reporter/com.zorblax.editor/report")
        let reports = mac.path("~/Library/Application Support/com.crashes.Reporter")
        check("crash reports of an installed app", mac.leftovers().leftover("x", at: reports, identifier: "com.crashes.Reporter") == nil)

        // Every container has a folder called Documents, and so is an app.
        mac.bundle("/Applications/Documents.app", id: "com.fern.reader")
        mac.file("~/Library/Containers/com.marsh.painter/Data/Documents/picture")
        let container = mac.path("~/Library/Containers/com.marsh.painter")
        check("container of a removed app", mac.leftovers().leftover("x", at: container, identifier: "com.marsh.painter") != nil)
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
