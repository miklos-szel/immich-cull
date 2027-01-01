import SwiftUI

struct SettingsView: View {
    @Environment(SettingsStore.self) private var settings
    @Environment(\.dismiss) private var dismiss

    @State private var albums: [ImmichAlbum] = []
    @State private var tagNames: [String] = []
    @State private var isShowingSignOutConfirm = false

    var body: some View {
        @Bindable var settings = settings
        NavigationStack {
            Form {
                Section {
                    Picker(selection: $settings.swipeUpAction) {
                        SwipeActionOptionsView()
                    } label: {
                        Label("Up", systemImage: "arrow.up")
                    }
                    Picker(selection: $settings.swipeDownAction) {
                        SwipeActionOptionsView()
                    } label: {
                        Label("Down", systemImage: "arrow.down")
                    }
                    Picker(selection: $settings.swipeLeftAction) {
                        SwipeActionOptionsView()
                    } label: {
                        Label("Left", systemImage: "arrow.left")
                    }
                    Picker(selection: $settings.swipeRightAction) {
                        SwipeActionOptionsView()
                    } label: {
                        Label("Right", systemImage: "arrow.right")
                    }
                } header: {
                    Text("Swipe gestures")
                } footer: {
                    Text("Choose what each swipe direction does while culling.")
                }

                Section {
                    Picker("Order", selection: $settings.order) {
                        ForEach(CullOrder.allCases) { order in
                            Text(order.label).tag(order)
                        }
                    }
                } header: {
                    Text("Review order")
                }

                Section {
                    Toggle("Photos", isOn: $settings.includePhotos)
                    Toggle("Videos", isOn: $settings.includeVideos)
                } header: {
                    Text("What to include")
                } footer: {
                    if !settings.includePhotos && !settings.includeVideos {
                        Text("With both off there'd be nothing to review, so everything is offered.")
                    } else {
                        Text("Applies to the next culling run.")
                    }
                }

                Section {
                    Picker("Appearance", selection: $settings.appearance) {
                        ForEach(AppTheme.allCases) { theme in
                            Text(theme.label).tag(theme)
                        }
                    }
                    .pickerStyle(.segmented)
                } header: {
                    Text("Appearance")
                }

                Section {
                    Toggle("Show file name and date", isOn: $settings.showCardInfo)
                    Toggle("Also delete from iPhone Photos", isOn: $settings.alsoDeleteFromPhotos)
                    Toggle("Skip confirmation when moving to trash", isOn: $settings.skipTrashConfirmation)
                } header: {
                    Text("Culling")
                } footer: {
                    Text("When enabled, trashing a photo also removes the matching item from this iPhone's photo library (if present). Skipping confirmation only applies when moving items to trash; permanent deletes in the Trash Bin always confirm.")
                }

                Section {
                    Toggle("Offer already-culled photos again", isOn: $settings.reOfferChecked)
                    NavigationLink {
                        TagSelectionView()
                    } label: {
                        LabeledContent("Tags", value: checkedTagsSummary)
                    }
                    .accessibilityIdentifier("checkedTagsLink")
                    Picker("Mark culled with", selection: $settings.markTagName) {
                        // The chosen tag need not exist yet — it is created on
                        // demand when the first asset is marked.
                        ForEach(markTagOptions, id: \.self) { name in
                            Text(name).tag(name)
                        }
                    }
                    .pickerStyle(.navigationLink)
                    .accessibilityIdentifier("markTagPicker")
                } header: {
                    Text("Already culled")
                } footer: {
                    Text("Photos carrying any of these tags aren't offered again. Culled photos are tagged with the one you mark with.")
                }

                Section {
                    Picker("Album", selection: $settings.destinationAlbumID) {
                        Text("None").tag("")
                        if !settings.destinationAlbumID.isEmpty,
                           !sortedAlbums.contains(where: { $0.id == settings.destinationAlbumID }) {
                            Text(settings.destinationAlbumName.isEmpty ? settings.destinationAlbumID : settings.destinationAlbumName)
                                .tag(settings.destinationAlbumID)
                        }
                        ForEach(sortedAlbums) { album in
                            Text(album.displayName).tag(album.id)
                        }
                    }
                    .pickerStyle(.navigationLink)
                    .accessibilityIdentifier("destinationAlbumPicker")
                } header: {
                    Text("Destination album")
                } footer: {
                    Text("The “Add to Album” swipe action files photos and videos into this album.")
                }

                Section {
                    Picker("Screenshots album", selection: $settings.screenshotsAlbumID) {
                        Text("None").tag("")
                        if !settings.screenshotsAlbumID.isEmpty,
                           !sortedAlbums.contains(where: { $0.id == settings.screenshotsAlbumID }) {
                            Text(settings.screenshotsAlbumName.isEmpty ? settings.screenshotsAlbumID : settings.screenshotsAlbumName)
                                .tag(settings.screenshotsAlbumID)
                        }
                        ForEach(sortedAlbums) { album in
                            Text(album.displayName).tag(album.id)
                        }
                    }
                    .pickerStyle(.navigationLink)

                    Picker("Invoices album", selection: $settings.invoicesAlbumID) {
                        Text("None").tag("")
                        if !settings.invoicesAlbumID.isEmpty,
                           !sortedAlbums.contains(where: { $0.id == settings.invoicesAlbumID }) {
                            Text(settings.invoicesAlbumName.isEmpty ? settings.invoicesAlbumID : settings.invoicesAlbumName)
                                .tag(settings.invoicesAlbumID)
                        }
                        ForEach(sortedAlbums) { album in
                            Text(album.displayName).tag(album.id)
                        }
                    }
                    .pickerStyle(.navigationLink)
                } header: {
                    Text("Tool albums")
                } footer: {
                    Text("Screenshots and Bills & Invoices offer one-tap Move to these albums.")
                }

                Section {
                    LabeledContent("Similar & Duplicates") {
                        TextField("similar-reviewed", text: $settings.similarReviewTagName)
                            .multilineTextAlignment(.trailing)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    }
                    LabeledContent("Bad Photos") {
                        TextField("bad-reviewed", text: $settings.badReviewTagName)
                            .multilineTextAlignment(.trailing)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    }
                    LabeledContent("Bills & Invoices") {
                        TextField("bills-reviewed", text: $settings.billsReviewTagName)
                            .multilineTextAlignment(.trailing)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    }
                } header: {
                    Text("Tool review tags")
                } footer: {
                    Text("Kept items in each tool receive these tags so they stay hidden unless “Offer Already-Reviewed” is turned on.")
                }

                StatsSectionView()

                Section {
                    LabeledContent("Server", value: settings.serverURLString)
                    Button("Sign Out", role: .destructive, action: confirmSignOut)
                        .confirmationDialog(
                            "Sign out and forget this server?",
                            isPresented: $isShowingSignOutConfirm,
                            titleVisibility: .visible
                        ) {
                            Button("Sign Out", role: .destructive, action: signOut)
                        }
                } header: {
                    Text("Server")
                }

                Section {
                } footer: {
                    Text("immich-cull is an unofficial, independent app and is not affiliated with, endorsed by, or sponsored by the Immich project or its maintainers.")
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done", action: close)
                }
            }
            .onChange(of: settings.destinationAlbumID) {
                if let match = albums.first(where: { $0.id == settings.destinationAlbumID }) {
                    settings.destinationAlbumName = match.displayName
                } else if settings.destinationAlbumID.isEmpty {
                    settings.destinationAlbumName = ""
                }
            }
            .onChange(of: settings.screenshotsAlbumID) {
                if let match = albums.first(where: { $0.id == settings.screenshotsAlbumID }) {
                    settings.screenshotsAlbumName = match.displayName
                } else if settings.screenshotsAlbumID.isEmpty {
                    settings.screenshotsAlbumName = ""
                }
            }
            .onChange(of: settings.invoicesAlbumID) {
                if let match = albums.first(where: { $0.id == settings.invoicesAlbumID }) {
                    settings.invoicesAlbumName = match.displayName
                } else if settings.invoicesAlbumID.isEmpty {
                    settings.invoicesAlbumName = ""
                }
            }
            .task {
                async let albumsTask: Void = loadAlbums()
                async let tagsTask: Void = loadTags()
                _ = await (albumsTask, tagsTask)
            }
        }
    }

    private var checkedTagsSummary: String {
        switch settings.checkedTagNames.count {
        case 0: String(localized: "None")
        case 1: settings.checkedTagNames[0]
        default: String(localized: "\(settings.checkedTagNames.count) selected")
        }
    }

    /// The write tag is offered from the same list you excluded by, plus
    /// whatever is currently set — otherwise picking a tag the server hasn't
    /// heard of yet would silently reset the selection.
    private var markTagOptions: [String] {
        var options = tagNames
        if !options.contains(settings.markTagName) {
            options.insert(settings.markTagName, at: 0)
        }
        return options
    }

    /// Sorted at render using the user's album sort order.
    private var sortedAlbums: [ImmichAlbum] {
        albums.sorted(by: settings.albumSortOrder)
    }

    private func loadAlbums() async {
        guard let client = settings.client else { return }
        albums = (try? await client.albums()) ?? []
    }

    private func loadTags() async {
        guard let client = settings.client else { return }
        let tags = (try? await client.tags()) ?? []
        // Full values: the mark tag is upserted by value, so offering a nested
        // tag's leaf name would create a new root tag instead of using it.
        tagNames = tags.map(\.value).sorted {
            $0.localizedStandardCompare($1) == .orderedAscending
        }
    }

    private func confirmSignOut() {
        isShowingSignOutConfirm = true
    }

    private func signOut() {
        settings.signOut()
        dismiss()
    }

    private func close() {
        dismiss()
    }
}

#Preview {
    SettingsView()
        .environment(SettingsStore())
}
