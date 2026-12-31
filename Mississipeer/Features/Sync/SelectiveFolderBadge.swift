import SwiftUI

/// Marks a folder with selective sync in the folder lists. A folder without it
/// downloads everything.
struct SelectiveFolderBadge: View {
    var body: some View {
        Image(systemName: "icloud.and.arrow.down")
            .font(.caption)
            // Follows the row's text color, so it stays readable on a selected row.
            .foregroundStyle(.primary)
            .opacity(0.75)
            .help("Selective sync is on: some files may be online only")
            .accessibilityLabel("Selective sync")
    }
}
