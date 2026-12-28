import Foundation

/// Checks of the cleanup rules on made-up Macs. Run them with `Scripts/run_checks.sh`.
var failures: [String] = []
var passed = 0

func check(_ name: String, _ isRight: Bool, _ note: @autoclosure () -> String = "") {
    if isRight {
        passed += 1
    } else {
        failures.append(name)
        print("FAIL  \(name)  \(note())")
    }
}

ReleaseNotesChecks.run()
UpdateChecks.run()
LeftoverChecks.run()
ProjectChecks.run()
SessionChecks.run()
Task {
    await WindowChecks.run()
    await NewYearChecks.run()
    await StatusTableChecks.run()
    await CleanupChecks.run()
    print("\(passed) passed, \(failures.count) failed")
    exit(failures.isEmpty ? 0 : 1)
}
RunLoop.main.run()
