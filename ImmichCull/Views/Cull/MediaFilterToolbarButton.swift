import SwiftUI

/// Switches what the rest of the run offers: photos, videos, or both — and,
/// when `offersCulled` is given, whether already-culled photos are included.
///
/// Lives next to the trash button rather than in Settings because deciding you
/// only want to deal with videos, or want another pass over photos you already
/// culled, is something you realise partway through, not before. Settings still
/// supplies the starting values.
struct MediaFilterToolbarButton: View {
    let filter: MediaTypeFilter
    let select: @MainActor (MediaTypeFilter) -> Void
    /// Nil hides the toggle.
    var offersCulled: Bool?
    var setOffersCulled: @MainActor (Bool) -> Void = { _ in }
    /// While the culled photos are being fetched the toggle can't be flipped back.
    var isUpdatingCulled = false
    /// Optional grid-only filter hiding already-culled thumbnails.
    var hideCulledInGrid: Binding<Bool>?
    /// Optional date sort order picker (e.g. for browse grids & Screenshots).
    var order: Binding<CullOrder>?

    var body: some View {
        Menu {
            Picker("What to cull", selection: selection) {
                ForEach(MediaTypeFilter.allCases) { option in
                    Label(option.label, systemImage: option.systemImage).tag(option)
                }
            }
            .pickerStyle(.inline)
            if let order {
                Section("Sort") {
                    Picker("Sort", selection: order) {
                        ForEach(CullOrder.allCases) { option in
                            Text(option.label).tag(option)
                        }
                    }
                    .pickerStyle(.inline)
                }
            }
            if let hideCulledInGrid {
                Section("Grid") {
                    Toggle(isOn: hideCulledInGrid) {
                        Label("Hide Already-Culled", systemImage: "eye.slash")
                    }
                }
            }
            if let offersCulled {
                Section("Already culled") {
                    Toggle(isOn: Binding(get: { offersCulled }, set: setOffersCulled)) {
                        Label("Offer Already-Culled Photos", systemImage: "checkmark.seal")
                    }
                    .disabled(isUpdatingCulled)
                    .accessibilityIdentifier("offersCulledToggle")
                }
            }
        } label: {
            Image(systemName: filter.systemImage)
                // Visible without opening the menu: active culled filter/offer state.
                .overlay(alignment: .bottomTrailing) {
                    if hideCulledInGrid?.wrappedValue == true {
                        Image(systemName: "eye.slash.fill")
                            .font(.caption2)
                            .scaleEffect(0.75)
                            .offset(x: 4, y: 3)
                    } else if offersCulled == true {
                        Image(systemName: "checkmark.seal.fill")
                            .font(.caption2)
                            .scaleEffect(0.75)
                            .offset(x: 4, y: 3)
                    }
                }
        }
        .accessibilityLabel(accessibilityText)
        .accessibilityIdentifier("mediaFilterButton")
    }

    private var accessibilityText: String {
        offersCulled == true
            ? String(localized: "What to cull, \(filter.label), including already culled")
            : String(localized: "What to cull, \(filter.label)")
    }

    /// The session owns the value, so this is a write-through binding rather
    /// than local state that could drift from it.
    private var selection: Binding<MediaTypeFilter> {
        Binding(get: { filter }, set: select)
    }
}
