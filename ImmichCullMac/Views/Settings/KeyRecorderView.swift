import SwiftUI

/// A click-to-record control that captures the next key press and stores it as
/// the binding for `action`. Esc cancels; there's no third-party dependency.
struct KeyRecorderView: View {
    let action: MacAction

    @Environment(SettingsStore.self) private var settings
    @State private var recording = false
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 6) {
            Button {
                recording.toggle()
                if recording {
                    Task { @MainActor in focused = true }
                } else {
                    focused = false
                }
            } label: {
                Text(recording ? "Press a key…" : settings.shortcut(for: action).displayString)
                    .font(.body.monospaced())
                    .frame(minWidth: 96)
            }
            .buttonStyle(.bordered)
            .tint(recording ? .accentColor : nil)
            .focusable(recording)
            .focused($focused)
            .onChange(of: focused) { _, isFocused in
                if !isFocused && recording {
                    recording = false
                }
            }
            .onKeyPress(phases: .down) { press in
                guard recording else { return .ignored }
                if press.key == .escape {
                    recording = false
                    return .handled
                }
                if let shortcut = CullShortcut(press: press) {
                    applyShortcut(shortcut)
                }
                recording = false
                return .handled
            }

            if settings.keyBindings[action.rawValue] != nil {
                Button("Reset to default", systemImage: "arrow.uturn.backward") {
                    resetToDefault()
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .help("Reset to default")
            }
        }
    }

    private func applyShortcut(_ shortcut: CullShortcut) {
        var bindings = settings.keyBindings
        let previous = settings.shortcut(for: action)
        // Resolve every same-scope conflict (not just the first — e.g. `.trash`
        // shares scope with both deck and grid actions).
        let conflicts = MacAction.allCases.filter {
            $0 != action && $0.sharesScope(with: action) && settings.shortcut(for: $0) == shortcut
        }
        for conflicting in conflicts {
            let canSwap = !MacAction.allCases.contains {
                $0 != conflicting && $0 != action
                    && $0.sharesScope(with: conflicting)
                    && (bindings[$0.rawValue] ?? $0.defaultShortcut) == previous
            }
            if canSwap {
                bindings[conflicting.rawValue] = previous
            } else {
                bindings.removeValue(forKey: conflicting.rawValue)
            }
        }
        bindings[action.rawValue] = shortcut
        settings.keyBindings = bindings
    }

    private func resetToDefault() {
        var bindings = settings.keyBindings
        let target = action.defaultShortcut
        let previous = settings.shortcut(for: action)
        for conflicting in MacAction.allCases where
            conflicting != action && conflicting.sharesScope(with: action) && settings.shortcut(for: conflicting) == target {
            bindings[conflicting.rawValue] = previous
        }
        bindings.removeValue(forKey: action.rawValue)
        settings.keyBindings = bindings
    }
}
