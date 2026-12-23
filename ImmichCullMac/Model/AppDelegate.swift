import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let work = QuitGuard.shared
        let marks = work.unsentMarks()
        if marks > 0 {
            let alert = NSAlert()
            alert.messageText = marks == 1
                ? String(localized: "1 photo is marked for deletion but not deleted yet.")
                : String(localized: "\(marks) photos are marked for deletion but not deleted yet.")
            alert.informativeText = String(localized: "If you quit now, the marks are forgotten and the photos stay on the server.")
            alert.addButton(withTitle: String(localized: "Cancel"))
            alert.addButton(withTitle: String(localized: "Quit Anyway"))
            guard alert.runModal() == .alertSecondButtonReturn else { return .terminateCancel }
        }
        guard work.hasWork else { return .terminateNow }
        Task { @MainActor in
            await work.finishWork()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}
