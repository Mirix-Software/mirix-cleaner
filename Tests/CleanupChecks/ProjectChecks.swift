import Foundation

enum ProjectChecks {
    static func run() {
        everyKindOfProject()
        withoutProof()
        activity()
        usage()
        repositories()
        cargo()
        anyAge()
    }

    /// Cargo puts a tag into its build folder, so it is found under any name and away from the project.
    private static func cargo() {
        let mac = FixtureMac()
        let signature = "Signature: 8a477f597d28d172789f06886806bc55\n"
        func build(_ folder: String, tag: String = "# This file is a cache directory tag created by cargo.\n", daysAgo: Double = 60) {
            mac.file("\(folder)/CACHEDIR.TAG", text: signature + tag, daysAgo: daysAgo)
            mac.file("\(folder)/release/app", daysAgo: daysAgo)
            for name in ["", "/release"] { mac.change(folder + name, daysAgo: daysAgo) }
        }
        build("~/builds/shared")
        mac.file("~/builds/notes.txt", daysAgo: 1)
        for folder in ["~/rust-builds", "~/.cargo-target", "~/.cache/target", "~/.cargo/build", "~/.agent/tmp/501/task/scratch/target"] { build(folder) }
        // Agents keep a worktree in a hidden folder of the project.
        mac.file("~/code/site/.git/HEAD")
        build("~/code/site/.claude/worktrees/fix/target")
        // Plug-ins run from their build folder, also when the settings around them are a repository.
        mac.file("~/.tmux/.git/HEAD")
        for plugin in ["~/.tmux/plugins/thumbs", "~/.local/share/nvim/lazy/blink"] {
            mac.file("\(plugin)/.git/HEAD")
            mac.file("\(plugin)/Cargo.toml")
            build("\(plugin)/target")
        }
        mac.file("~/.agent/worktrees/shop/.git", text: "gitdir: \(mac.path("~/code/shop/.git/worktrees/shop"))\n")
        build("~/.agent/worktrees/shop/plugins/pay/target")
        // The downloads of Cargo have its tag, Trash has a row of its own.
        mac.file("~/.cargo/registry/CACHEDIR.TAG", text: signature + "# This file is a cache directory tag created by cargo.\n")
        mac.file("~/.cargo/registry/src/crate/lib.rs")
        build("~/.Trash/old/target")
        build("~/builds/fresh", daysAgo: 3)
        // Next to its project it is as old as the project.
        build("~/code/quiet/target-mac")
        mac.file("~/code/quiet/Cargo.toml", daysAgo: 60)
        build("~/code/busy/target-mac")
        mac.file("~/code/busy/Cargo.toml", daysAgo: 1)
        // People and other programs mark folders too.
        build("~/disks", tag: "")
        build("~/tests", tag: "# This file is a cache directory tag created by pytest.\n")
        build("~/builds/vms", tag: "")
        mac.file("~/fake/CACHEDIR.TAG", text: "created by cargo")
        mac.file("~/fake/release/app")
        // Keys of a Solana program are next to the binary.
        build("~/builds/solana")
        mac.file("~/builds/solana/deploy/app-keypair.json", daysAgo: 60)
        let found = mac.builds()
        check("project: builds with the tag of Cargo", found == [
            ".agent/tmp/501/task/scratch/target", ".agent/worktrees/shop/plugins/pay/target", ".cache/target", ".cargo-target", ".cargo/build",
            "builds/shared", "code/quiet/target-mac", "code/site/.claude/worktrees/fix/target", "rust-builds"
        ], "\(found)")
        let all = mac.builds(staleDays: 0)
        check("project: fresh builds of Cargo", Set(all).subtracting(found) == ["builds/fresh", "code/busy/target-mac"] && all.count == found.count + 2, "\(all)")

        // A package manager can fill a hidden folder with more folders than all projects have.
        let cache = FixtureMac()
        project(cache, "~/code/team/app")
        project(cache, "~/code/team/app/.cache/tool")
        for number in 0..<60 {
            cache.file("~/.npm/\(number)/a")
            cache.file("~/code/.store\(number)/a")
        }
        check("project: a large cache does not end the search", cache.builds(maxFolders: 20) == ["code/team/app/node_modules"], "\(cache.builds(maxFolders: 20))")
    }

    /// The project may be in work, but what no build creates again stays all the same.
    private static func anyAge() {
        let mac = FixtureMac()
        for name in ["edited", "opened", "running", "job", "kept", "clone"] { project(mac, "~/code/\(name)", daysAgo: 0) }
        mac.job("~/Library/LaunchAgents/bot.plist", ["ProgramArguments": ["/bin/sh", "-c", "cd ~/code/job && node src/index.js"]])
        mac.file("~/code/kept/.git/index", gitIndex(version: 2, ["node_modules/a/index.js"]))
        mac.file("~/code/clone/node_modules/@acme/ui/.git/HEAD")
        mac.file("~/code/tool/Cargo.toml", daysAgo: 0)
        mac.bundle("~/code/tool/target/release/bundle/macos/Tool.app", id: "com.me.tool")
        mac.file("~/Library/Preferences/com.me.tool.plist", daysAgo: 2)
        let inUse = ["~/code/opened/src/index.js", "~/code/running/node_modules/a/index.js"]
        let found = mac.builds(inUse: inUse, staleDays: 0)
        check("builds of any age", found == [
            "code/edited/node_modules", "code/opened/node_modules", "code/running/node_modules in use", "code/tool/target"
        ], "\(found)")
        check("the same projects with an age limit", mac.builds(inUse: inUse, staleDays: 1).isEmpty)
    }

    private static func everyKindOfProject() {
        // folder, file next to it, file that has to be inside
        let kinds: [(String, String, String)] = [
            ("node_modules", "package.json", "left-pad/index.js"), (".next", "package.json", "trace"), (".angular", "package.json", "cache/a"),
            (".nx", "nx.json", "cache/a"), ("target", "Cargo.toml", "debug/app"), ("target", "pom.xml", "classes/A.class"),
            ("build", "build.gradle.kts", "outputs/a.apk"), (".gradle", "settings.gradle", "8.1/a"), (".venv", "requirements.txt", "pyvenv.cfg"),
            ("venv", "pyproject.toml", "pyvenv.cfg"), (".build", "Package.swift", "debug/app"), ("DerivedData", "App.xcodeproj/project.pbxproj", "Build/a"),
            ("Pods", "Podfile", "Manifest.lock"), (".dart_tool", "pubspec.yaml", "version"), ("build", "CMakeLists.txt", "CMakeCache.txt"),
            ("cmake-build-relwithdebinfo", "CMakeLists.txt", "CMakeCache.txt"), ("obj", "Shop.csproj", "project.assets.json"),
            ("vendor", "composer.lock", "autoload.php"), ("_build", "mix.exs", "dev/a"), ("Library", "ProjectSettings/ProjectVersion.txt", "PackageCache/a"),
            (".godot", "project.godot", "imported/a"), ("Intermediate", "Game.uproject", "Build/a")
        ]
        let mac = FixtureMac()
        for (number, kind) in kinds.enumerated() {
            mac.file("~/code/p\(number)/\(kind.1)")
            mac.file("~/code/p\(number)/\(kind.0)/\(kind.2)")
        }
        let found = Set(mac.builds())
        for (number, kind) in kinds.enumerated() {
            check("project: \(kind.0) next to \(kind.1)", found.contains("code/p\(number)/\(kind.0)"))
        }
        check("project: nothing else", found.count == kinds.count, "\(found.count) of \(kinds.count)")
    }

    private static func withoutProof() {
        let mac = FixtureMac()
        mac.file("~/photos/build/holiday.jpg")
        mac.file("~/notes/target/plan.txt")
        mac.file("~/notes/vendor/contract.pdf")
        mac.file("~/py/requirements.txt")
        mac.file("~/py/env/production.txt")
        mac.file("~/cpp/CMakeLists.txt")
        mac.file("~/cpp/build/release-notes.txt")
        mac.file("~/unity/ProjectSettings/a")
        mac.file("~/unity/Library/books.txt")
        check("folders with a common name", mac.builds().isEmpty, "\(mac.builds())")

        for folder in ["Library/app", ".config/app", "Downloads/app", "Applications/App.app/Contents/Resources", "miniconda3/share/app"] {
            mac.file("~/\(folder)/package.json")
            mac.file("~/\(folder)/node_modules/a/index.js")
        }
        mac.file("~/miniconda3/conda-meta/history")
        // Packages that npm and Go downloaded, Go keeps them read-only.
        mac.file("~/node_modules/tool/package.json")
        mac.file("~/node_modules/tool/node_modules/a/index.js")
        let module = "~/go/pkg/mod/github.com/acme/tool@v1.2.0/ide"
        mac.file("\(module)/build.gradle")
        mac.file("\(module)/build/lib.jar")
        chmod(mac.path(module), 0o555)
        check("programs are not projects", mac.builds().isEmpty, "\(mac.builds())")
        chmod(mac.path(module), 0o755)
    }

    private static func project(_ mac: FixtureMac, _ path: String = "~/code/app", daysAgo: Double = 60) {
        mac.file("\(path)/package.json", daysAgo: daysAgo)
        mac.file("\(path)/src/index.js", daysAgo: daysAgo)
        mac.file("\(path)/node_modules/a/index.js", daysAgo: daysAgo)
    }

    private static func activity() {
        let old = FixtureMac()
        project(old)
        check("quiet for 60 days", old.builds() == ["code/app/node_modules"], "\(old.builds())")
        check("the age setting counts", old.builds(staleDays: 90).isEmpty)

        let edited = FixtureMac()
        project(edited)
        edited.file("~/code/app/src/deep/er/new.js", daysAgo: 2)
        check("source changed", edited.builds().isEmpty)

        let committed = FixtureMac()
        project(committed)
        committed.file("~/code/app/.git/logs/HEAD", daysAgo: 2)
        check("new commit", committed.builds().isEmpty)

        let fetched = FixtureMac()
        project(fetched)
        fetched.file("~/code/app/.git/HEAD")
        fetched.file("~/code/app/.git/FETCH_HEAD", daysAgo: 1)
        fetched.file("~/code/app/.git/index", gitIndex(version: 2, ["package.json"]), daysAgo: 1)
        check("an editor refreshed git", fetched.builds() == ["code/app/node_modules"])

        let copied = FixtureMac()
        project(copied, daysAgo: 900)
        for folder in ["a", ""] { copied.change("~/code/app/node_modules/\(folder)", daysAgo: 900) }
        check("the date of copying counts for a project", copied.builds(staleDays: 500).isEmpty && !copied.builds(staleDays: 300).isEmpty)

        let launched = FixtureMac()
        launched.file("~/code/tool/Cargo.toml")
        launched.bundle("~/code/tool/target/release/bundle/macos/Tool.app", id: "com.me.tool")
        check("an app nobody launches from its build folder", launched.builds() == ["code/tool/target"], "\(launched.builds())")
        launched.file("~/Library/Preferences/com.me.tool.plist", daysAgo: 2)
        check("an app launched from its build folder", launched.builds().isEmpty)

        let installed = FixtureMac()
        project(installed)
        installed.file("~/code/app/node_modules/.package-lock.json", daysAgo: 2)
        check("packages were just installed", installed.builds().isEmpty)

        let closed = FixtureMac()
        project(closed)
        closed.file("~/code/app/database/base/1")
        chmod(closed.path("~/code/app/database"), 0)
        check("a project with a folder that cannot be read", closed.builds().isEmpty)
        chmod(closed.path("~/code/app/database"), 0o700)
    }

    private static func usage() {
        let mac = FixtureMac()
        let names = [
            "job", "shell", "quoted", "loaded", "fish", "cron", "command", "own", "terminal", "free", "free2", "nightly", "weekly", "wrapper",
            "loop", "framework", "moved", "braces"
        ]
        names.forEach { project(mac, "~/code/\($0)") }
        mac.job("~/Library/LaunchAgents/bot.plist", ["ProgramArguments": ["/bin/sh", "-c", "cd ~/code/job && node src/index.js"]])
        mac.file("~/.zprofile", text: "export PATH=\"$HOME/code/shell/node_modules/.bin:$PATH\"\n. ~/.config/aliases\n")
        mac.file("~/.config/zsh/.zshrc", text: "PATH=\"$HOME\"/code/quoted/node_modules/.bin:$PATH\n")
        mac.file("~/.config/aliases", text: "alias run='node ~/code/loaded/src/index.js'\n")
        mac.file("~/.config/fish/conf.d/paths.fish", text: "fish_add_path ~/code/fish/node_modules/.bin\n")
        mac.schedule = "*/5 * * * * node \(mac.path("~/code/cron/src/index.js"))\n0 3 * * * $HOME/scripts/nightly.sh >> $HOME/logs/current.log\n"
        // A large file is not a script, also when it is behind a link.
        mac.file("~/logs/2026.log", text: String(repeating: "copied ~/code/free/src/index.js\n", count: 3_000))
        mac.link("~/logs/current.log", to: "~/logs/2026.log")
        // Only the script between a job or a command and the project names the project.
        mac.file("~/scripts/nightly.sh", text: "cd ~/code/nightly && node src/index.js\n")
        mac.file("~/scripts/weekly.sh", text: "cd \"$HOME/code/weekly\" && node src/index.js\n")
        mac.job("~/Library/LaunchAgents/weekly.plist", ["ProgramArguments": [mac.path("~/scripts/weekly.sh")]])
        mac.program("~/.local/bin/wrapper", Data("#!/bin/sh\nexec node ~/code/wrapper/src/index.js\n".utf8))
        // Files that a profile loads in a loop, that Oh My Zsh loads, and a profile in another folder.
        mac.file("~/.zshrc", text: "for file in ~/.zsh/*.zsh; do source $file; done\nexport ZSH=\"$HOME/.oh-my-zsh\"\nsource $ZSH/oh-my-zsh.sh\n")
        mac.file("~/.zsh/path.zsh", text: "path+=~/code/loop/node_modules/.bin\n")
        mac.file("~/.oh-my-zsh/custom/path.zsh", text: "path+=~/code/framework/node_modules/.bin\n")
        mac.file("~/.zshenv", text: "export ZDOTDIR=\"$HOME/.config/z\"\n")
        mac.file("~/.config/z/.zshrc", text: "path+=~/code/moved/node_modules/.bin\n")
        mac.file("~/.bash_profile", text: "for file in ~/.{path,exports}; do source \"$file\"; done\n")
        mac.file("~/.path", text: "export PATH=\"$HOME/code/braces/node_modules/.bin:$PATH\"\n")
        mac.link("/usr/local/bin/mytool", to: "~/code/command/src/index.js")
        mac.file("~/.bashrc", text: "PATH=$PATH:~/tools\n")
        mac.link("~/tools/mytool", to: "~/code/own/src/index.js")
        mac.program("~/code/own/src/index.js")
        let found = mac.builds(inUse: ["~/code/terminal/src"])
        check("used by a job, a shell, a schedule, a command or a terminal", found == ["code/free/node_modules", "code/free2/node_modules"], "\(found)")
    }

    /// A header, then entries with paths.
    private static func gitIndex(version: UInt8, _ paths: [String]) -> Data {
        paths.reduce(Data("DIRC".utf8) + Data([0, 0, 0, version, 0, 0, 0, 1])) { $0 + Data(count: 62) + Data($1.utf8) + Data([0]) }
    }

    private static func repositories() {
        let mono = FixtureMac()
        mono.file("~/code/mono/.git/HEAD")
        project(mono, "~/code/mono/packages/old")
        project(mono, "~/code/mono/packages/fresh", daysAgo: 2)
        check("one busy package keeps the repository", mono.builds().isEmpty, "\(mono.builds())")

        let tracked = FixtureMac()
        for name in ["own", "nested", "new", "split"] {
            project(tracked, "~/code/\(name)")
            tracked.file("~/code/\(name)/.git/HEAD")
        }
        tracked.file("~/code/own/.git/index", gitIndex(version: 2, ["node_modules/a/index.js"]))
        tracked.file("~/code/nested/.git/index", gitIndex(version: 2, ["test/fixtures/node_modules/a/index.js"]))
        tracked.file("~/code/new/.git/index", gitIndex(version: 4, ["package.json"]))
        tracked.file("~/code/split/.git/index", gitIndex(version: 2, ["package.json"]))
        tracked.file("~/code/split/.git/sharedindex.1", gitIndex(version: 2, ["node_modules/a/index.js"]))
        check("folders kept in git stay", tracked.builds() == ["code/nested/node_modules"], "\(tracked.builds())")

        let submodule = FixtureMac()
        submodule.file("~/code/app/.git/HEAD", daysAgo: 2)
        project(submodule, "~/code/app/vendor-ui")
        submodule.file("~/code/app/vendor-ui/.git", text: "gitdir: ../.git/modules/vendor-ui")
        check("a submodule follows its repository", submodule.builds().isEmpty)

        // People change the code of a dependency right where the package manager cloned it.
        let clones = FixtureMac()
        for (file, build, clone) in [
            ("requirements.txt", ".venv", "src/mylib"), ("composer.lock", "vendor", "acme/billing"), ("mix.exs", "deps", "mylib"),
            ("package.json", "node_modules", "@acme/ui")
        ] {
            clones.file("~/code/\(build)/\(file)")
            clones.file("~/code/\(build)/\(build)/\(build == "vendor" ? "autoload.php" : "pyvenv.cfg")")
            clones.file("~/code/\(build)/\(build)/\(clone)/.git/HEAD")
        }
        check("builds with a repository inside", clones.builds().isEmpty, "\(clones.builds())")
        clones.file("~/code/swift/Package.swift")
        clones.file("~/code/swift/.build/checkouts/Yams/.git/HEAD")
        check("SwiftPM keeps clones for itself", clones.builds() == ["code/swift/.build"], "\(clones.builds())")

        // Tools and people keep these in the build folder, and no build creates them again.
        let secrets = FixtureMac()
        secrets.file("~/code/game/project.godot")
        secrets.file("~/code/game/.godot/export_credentials.cfg")
        secrets.file("~/code/program/Cargo.toml")
        secrets.file("~/code/program/target/deploy/program-keypair.json")
        for (name, script, daysAgo) in [("own", "activate", 200.0), ("fish", "activate.fish", 200), ("soon", "activate", 400 - 10.0 / 1_440), ("plain", "activate", 400)] {
            secrets.file("~/code/\(name)/requirements.txt")
            secrets.file("~/code/\(name)/.venv/pyvenv.cfg")
            secrets.file("~/code/\(name)/.venv/bin/\(script)", daysAgo: daysAgo)
        }
        check("passwords, keys and tokens inside a build", secrets.builds() == ["code/plain/.venv"], "\(secrets.builds())")
        secrets.file("~/code/plain/.venv/shop/manage.py")
        check("a project kept inside its environment", secrets.builds().isEmpty)

        // Finder writes "ü" as two characters, git as one.
        let finder = FixtureMac()
        finder.file("~/code/site/.git/index", gitIndex(version: 2, ["M\u{fc}ller/node_modules/a/index.js"]))
        project(finder, "~/code/site/Mu\u{308}ller")
        check("folders kept in git under a name with an accent", finder.builds().isEmpty)

        // A worktree and a submodule keep their index in another folder.
        let linked = FixtureMac()
        linked.file("~/code/main/.git/worktrees/branch/index", gitIndex(version: 2, ["node_modules/a/index.js"]))
        project(linked, "~/code/branch")
        linked.file("~/code/branch/.git", text: "gitdir: \(linked.path("~/code/main/.git/worktrees/branch"))\n")
        linked.file("~/code/app/.git/HEAD")
        linked.file("~/code/app/.git/modules/ui/index", gitIndex(version: 2, ["node_modules/a/index.js"]))
        project(linked, "~/code/app/ui")
        linked.file("~/code/app/ui/.git", text: "gitdir: ../.git/modules/ui\n")
        check("folders kept in a worktree or a submodule stay", linked.builds().isEmpty, "\(linked.builds())")
        linked.file("~/code/main/.git/worktrees/branch/index", gitIndex(version: 2, ["package.json"]))
        check("a quiet worktree", linked.builds() == ["code/branch/node_modules"], "\(linked.builds())")
        linked.file("~/code/main/.git/worktrees/branch/logs/HEAD", daysAgo: 1)
        check("new commit in a worktree", linked.builds().isEmpty)
    }
}
