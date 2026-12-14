import SwiftUI

enum LibrarySetupAction { case addFolder, joinLibrary, skip }

struct OnboardingView: View {
    let onComplete: (LibrarySetupAction) -> Void

    var body: some View {
        VStack(spacing: 22) {
            Image(systemName: "water.waves").font(.system(size: 64)).foregroundStyle(AppTheme.accent)
            Text("Set Up Your Library").font(.largeTitle.bold())
            Text("Add a folder to sync and open its media, or join a folder someone has shared with you.")
                .multilineTextAlignment(.center).foregroundStyle(.secondary)
            VStack(spacing: 12) {
                setupButton("Add a Library", detail: "Choose a folder on this Mac. It becomes a synced library; you decide which devices receive it.", symbol: "folder.badge.plus", action: .addFolder)
                setupButton("Join with a Share Key", detail: "Paste a shared-folder key, review access, and choose its destination.", symbol: "key.fill", action: .joinLibrary)
                Button("Set Up Later") { onComplete(.skip) }.buttonStyle(.borderless)
            }.frame(maxWidth: 540)
            Text("Sync runs whenever Mississipeer is open. To keep syncing after you quit, turn it on in Settings. You can run setup again or add folders with the + button.")
                .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }
        .padding(40).frame(maxWidth: .infinity, maxHeight: .infinity)
    }
    private func setupButton(_ title: String, detail: String, symbol: String, action: LibrarySetupAction) -> some View {
        Button { onComplete(action) } label: {
            HStack(spacing: 14) {
                Image(systemName: symbol).font(.title2).frame(width: 32)
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).font(.headline)
                    Text(detail).font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.leading)
                }
                Spacer()
            }.padding(14)
        }.buttonStyle(.bordered).accessibilityHint(detail)
    }
}
