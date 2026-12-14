import SwiftUI

/// Primary destinations. The Mac sidebar puts the + add control above these;
/// trusted devices live inside Settings, as in Resilio Sync (DEC-0022).
enum AppSection: String, CaseIterable, Identifiable, Hashable {
    case folders = "Folders"
    case media = "Media"
    case settings = "Settings"

    var id: Self { self }

    var symbolName: String {
        switch self {
        case .folders: "folder.fill"
        case .media: "play.rectangle.fill"
        case .settings: "gearshape.fill"
        }
    }

    static var visibleCases: [AppSection] { allCases }
}

/// The Media destination keeps browsing and playback side by side.
enum MediaTab: String, CaseIterable, Identifiable, Hashable {
    case library = "Library"
    case nowPlaying = "Now Playing"

    var id: Self { self }

    var symbolName: String {
        switch self {
        case .library: "rectangle.stack.fill"
        case .nowPlaying: "play.circle.fill"
        }
    }
}
