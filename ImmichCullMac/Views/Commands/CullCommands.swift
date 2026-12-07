import SwiftUI

/// Menu-bar commands. Culling shortcuts are handled in-view (and configured in
/// Settings → Shortcuts), so here we drop the default "New" item this app has
/// no use for, point at where shortcuts live, and offer "Move to Trash" for
/// mouse users.
///
/// The menu item deliberately has no key equivalent: the configured trash key
/// is a bare letter by default, and as a menu shortcut it would fire while
/// typing in the album search field.
struct CullCommands: Commands {
    @FocusedValue(\.trashCommand) private var trash

    var body: some Commands {
        CommandMenu("Image") {
            Button(trash?.title ?? String(localized: "Move to Trash")) {
                trash?.perform()
            }
            .disabled(!(trash?.isEnabled ?? false))
        }
        CommandGroup(replacing: .newItem) {}
        CommandGroup(replacing: .help) {
            SettingsLink {
                Text("Keyboard Shortcuts…")
            }
        }
    }
}
