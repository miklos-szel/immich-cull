import SwiftUI

struct TagsSettingsView: View {
    @Environment(SettingsStore.self) private var settings
    @State private var tags: [ImmichTag] = []
    @State private var isLoadingTags = true
    @State private var didLoadTags = false

    var body: some View {
        @Bindable var settings = settings
        Form {
            Section {
                Toggle("Offer already-culled photos again", isOn: $settings.reOfferChecked)
            } footer: {
                Text("Tags below mark a photo as already reviewed so it's skipped next run.")
            }

            Section("Treat these tags as already culled") {
                if isLoadingTags {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("Loading tags…").foregroundStyle(.secondary)
                    }
                } else if !didLoadTags {
                    HStack {
                        Text("Couldn't load tags from the server.").foregroundStyle(.secondary)
                        Spacer()
                        Button("Retry") { Task { await loadTags() } }
                    }
                } else if tagNames.isEmpty {
                    Text("No tags on this server yet.").foregroundStyle(.secondary)
                }
                ForEach(tagNames, id: \.self) { name in
                    Button {
                        toggleChecked(name)
                    } label: {
                        HStack {
                            Text(name)
                            Spacer()
                            Image(systemName: settings.checkedTagNames.contains(name) ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(settings.checkedTagNames.contains(name) ? .green : .secondary)
                                .accessibilityHidden(true)
                        }
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(settings.checkedTagNames.contains(name) ? .isSelected : [])
                }
            }

            Section("Mark culled photos with") {
                Picker("Tag", selection: $settings.markTagName) {
                    ForEach(markOptions, id: \.self) { Text($0).tag($0) }
                }
            }
        }
        .formStyle(.grouped)
        .task { await loadTags() }
    }

    /// Full tag values ("Trips/culled"), not leaf names: two nested tags can
    /// share a leaf, and the value is what the session matches and upserts.
    private var tagNames: [String] {
        // Server tags plus any locally-selected values no longer on the server.
        let server = tags.map(\.value)
        let orphans = didLoadTags ? settings.checkedTagNames.filter { !server.contains($0) } : []
        return (server + orphans).sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    private var markOptions: [String] {
        var names = tags.map(\.value)
        if !settings.markTagName.isEmpty && !names.contains(settings.markTagName) {
            names.insert(settings.markTagName, at: 0)
        }
        return names
    }

    private func toggleChecked(_ name: String) {
        if settings.checkedTagNames.contains(name) {
            settings.checkedTagNames.removeAll { $0 == name }
        } else {
            settings.checkedTagNames.append(name)
        }
    }

    private func loadTags() async {
        isLoadingTags = true
        defer { isLoadingTags = false }
        guard let client = settings.client else { didLoadTags = false; return }
        guard let loaded = try? await client.tags() else { didLoadTags = false; return }
        tags = loaded
        didLoadTags = true
    }
}
