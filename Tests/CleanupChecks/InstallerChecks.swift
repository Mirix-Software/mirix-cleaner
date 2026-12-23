import Foundation

/// Archives with a program in them. Some are downloads, others are backups of somebody's folders.
extension CleanupChecks {
    static func archivesWithOtherFiles() async {
        let mac = FixtureMac(home: home)
        let program = ["Tool.app/Contents/Info.plist", "Tool.app/Contents/MacOS/Tool"]
        let documents = (0..<3_000).map { "Documents/letters of the year/a letter to a friend \($0).txt" }
        mac.zip("~/Downloads/Tool.zip", program + ["Read Me.txt", "__MACOSX/._Tool.app"])
        mac.zip("~/Downloads/Driver.zip", ["Driver 1.2/Driver.pkg", "Driver 1.2/License.rtf"])
        mac.zip("~/Desktop/old/Backup.zip", ["Documents/plan.txt"] + program.map { "Documents/\($0)" } + documents)
        mac.zip("~/Desktop/old/Late.zip", documents + program)
        mac.zip("~/Desktop/old/Phone.zip", ["Documents/ru.example.app/photo.jpg"] + documents)
        mac.zip("~/Desktop/old/Damaged.zip", program + documents)
        mac.damageList("~/Desktop/old/Damaged.zip")
        let rows = await scan(mac).first { $0.id == "installers" }?.items ?? []
        let found = rows.map { "\($0.name) \($0.otherFiles)" }.sorted()
        check("installers: archives with a program", found == ["Backup.zip 3001", "Driver.zip 0", "Tool.zip 0"], "\(found)")
        let backup = rows.first { $0.name == "Backup.zip" }
        check("installers: other files are mentioned", backup?.detail.hasPrefix("has \(3_001.formatted()) other files · ") == true, backup?.detail ?? "")
        check("installers: nothing is checked", !rows.contains(where: \.isSelected))
    }

    /// An archive with other files in it is checked only after a question.
    static func questionBeforeSelecting() {
        func row(_ otherFiles: [Int]) -> CleanCategory {
            CleanCategory(id: "installers", title: "", subtitle: "", safetyNote: "", iconName: "", items: otherFiles.enumerated().map {
                CleanItem(name: "\($0.offset)", path: "/\($0.offset)", sizeBytes: 1, otherFiles: $0.element, isSelected: false)
            })
        }
        func selected(_ row: CleanCategory) -> [String] { row.items.filter(\.isSelected).map(\.name) }

        var list = row([0, 5, 0])
        let asked = list.toggleAll().map(\.name)
        check("installers: the whole group", asked == ["1"] && selected(list) == ["0", "2"], "\(asked) \(selected(list))")
        let again = list.toggleAll()
        check("installers: the group is cleared", again.isEmpty && selected(list).isEmpty, "\(selected(list))")
        let one = list.toggle(list.items[1].id).map(\.name)
        check("installers: one archive", one == ["1"] && selected(list).isEmpty, "\(one)")
        let plain = list.toggle(list.items[0].id)
        check("installers: a plain installer", plain.isEmpty && selected(list) == ["0"])
        list.items[1].isSelected = true
        let cleared = list.toggle(list.items[1].id)
        check("installers: an agreed archive is cleared", cleared.isEmpty && selected(list) == ["0"])

        var archives = row([5])
        let only = archives.toggleAll()
        check("installers: only archives", only.count == 1 && selected(archives).isEmpty)
        archives.items[0].isSelected = true
        let agreed = archives.toggleAll()
        check("installers: only agreed archives", agreed.isEmpty && selected(archives).isEmpty)
    }
}
