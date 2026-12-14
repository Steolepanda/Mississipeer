import SwiftUI

/// A row of filter chips that scrolls sideways, in place of a filter menu
/// behind a button. "Downloaded" is a separate toggle that combines with the
/// kind chips; the kind chips pick one. Finder tag chips follow, one per color
/// used at this level; any number can be on, and an item shows if it has one.
struct FolderBrowserFilterBar: View {
    @Binding var filter: FolderBrowserFilter
    @Binding var downloadedOnly: Bool
    @Binding var tags: Set<FinderTagColor>
    /// Tag colors used by items at this level.
    var availableTags: [FinderTagColor] = []
    /// Whether the folder has anything that is not on this device. Without it
    /// "Downloaded" would change nothing, so it is left out.
    var showsDownloadedToggle = true

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                if showsDownloadedToggle || downloadedOnly {
                    chip(
                        "Downloaded",
                        systemImage: "arrow.down.circle",
                        isOn: downloadedOnly,
                        hint: "Shows only items on this device"
                    ) {
                        downloadedOnly.toggle()
                    }
                    Divider().frame(height: 20)
                }
                ForEach(FolderBrowserFilter.allCases) { option in
                    chip(
                        option == .all ? "All" : option.label,
                        systemImage: option.symbolName,
                        isOn: filter == option,
                        hint: nil
                    ) {
                        filter = option
                    }
                }
                let tagChoices = FinderTagColor.finderOrder.filter { availableTags.contains($0) || tags.contains($0) }
                if !tagChoices.isEmpty {
                    Divider().frame(height: 20)
                    ForEach(tagChoices, id: \.self) { color in
                        tagChip(color)
                    }
                }
            }
            .padding(.horizontal, 16)
        }
        // Sideways only. With the vertical padding inside, the content could
        // come out a fraction of a point taller than the bar, and the bar then
        // also dragged up and down. The bar takes exactly the chips' height and
        // never bounces vertically.
        .fixedSize(horizontal: false, vertical: true)
        .modifier(HorizontalOnlyBounce())
        .padding(.vertical, 8)
    }

    private func tagChip(_ color: FinderTagColor) -> some View {
        let isOn = tags.contains(color)
        return Button {
            if isOn { tags.remove(color) } else { tags.insert(color) }
        } label: {
            HStack(spacing: 6) {
                Circle()
                    .fill(color.swiftUIColor)
                    .frame(width: 10, height: 10)
                    .overlay(Circle().stroke(Color.white.opacity(isOn ? 0.9 : 0), lineWidth: 1))
                Text(color.name)
            }
            .font(.subheadline.weight(isOn ? .semibold : .regular))
            .lineLimit(1)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .foregroundStyle(isOn ? Color.white : Color.primary)
            .background(
                Capsule().fill(isOn ? Color.accentColor : Color.secondary.opacity(0.15))
            )
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(color.name) tag")
        .accessibilityAddTraits(isOn ? .isSelected : [])
        .accessibilityHint("Shows only items with this Finder tag")
    }

    private func chip(
        _ title: String,
        systemImage: String,
        isOn: Bool,
        hint: String?,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Label(title, systemImage: systemImage)
                .font(.subheadline.weight(isOn ? .semibold : .regular))
                .lineLimit(1)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .foregroundStyle(isOn ? Color.white : Color.primary)
                .background(
                    Capsule().fill(isOn ? Color.accentColor : Color.secondary.opacity(0.15))
                )
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isOn ? .isSelected : [])
        .accessibilityHint(hint ?? "")
    }
}

/// Turns off vertical bounce where the system offers the control (iOS 16.4,
/// macOS 13.3); the Mac's minimum is macOS 13.
private struct HorizontalOnlyBounce: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 16.4, macOS 13.3, *) {
            content.scrollBounceBehavior(.basedOnSize, axes: .vertical)
        } else {
            content
        }
    }
}
