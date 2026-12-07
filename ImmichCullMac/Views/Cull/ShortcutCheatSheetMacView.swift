import SwiftUI

/// Translucent keyboard shortcut reference sheet (`?`) reflecting the user's
/// active custom bindings alongside built-in deck utilities.
struct ShortcutCheatSheetMacView: View {
    let onDismiss: () -> Void

    @Environment(SettingsStore.self) private var settings

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label("Keyboard Shortcuts", systemImage: "keyboard")
                    .font(.headline)
                Spacer()
                Button("Close", systemImage: "xmark.circle.fill", action: onDismiss)
                    .labelStyle(.iconOnly)
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
            }

            Divider()

            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 16, verticalSpacing: 6) {
                sectionHeader("Culling Actions")
                ForEach(MacAction.deckActions) { action in
                    row(settings.shortcut(for: action).displayString, action.label)
                }
                row("⇧A", String(localized: "Quick Album Picker (any album)"))
                row(settings.shortcut(for: .openGrid).displayString, String(localized: "Overview Grid"))
                row(settings.shortcut(for: .showTrash).displayString, String(localized: "Trash Bin"))

                sectionHeader("Inspect & Compare")
                row("Z", String(localized: "Toggle 2.5× Full-Res Zoom"))
                row("I", String(localized: "Photo Info & EXIF"))
                row("F", String(localized: "Toggle Filmstrip"))
                row("C", String(localized: "Toggle 2-Up Compare"))
                row("1 / 2", String(localized: "Keep Left / Right (in Compare)"))
                row("Space", String(localized: "Play / Pause Video or Live Photo"))
                row("?", String(localized: "Toggle This Cheat Sheet"))
            }
            .font(.callout)
        }
        .padding(18)
        .frame(width: 340)
        .background(.regularMaterial, in: .rect(cornerRadius: 14))
        .shadow(radius: 16)
    }

    private func sectionHeader(_ title: String) -> some View {
        GridRow {
            Text(title)
                .font(.caption.bold())
                .foregroundStyle(.secondary)
                .padding(.top, 4)
                .gridCellColumns(2)
        }
    }

    private func row(_ key: String, _ title: String) -> some View {
        GridRow {
            Text(key)
                .font(.caption.monospaced().bold())
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(.quaternary, in: .rect(cornerRadius: 4))
                .gridColumnAlignment(.trailing)
            Text(title)
        }
    }
}
