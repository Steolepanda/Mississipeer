#if os(macOS)
import AppKit
import SwiftUI

/// What the menu bar can ask of the main window.
enum MainWindowCommand: Equatable, Sendable {
    case show(AppSection), addFolder, enterKey, importFile, pairDevice
}

/// Links the app opens in itself, from a notification or the menu bar icon. They
/// only show something; nothing changes when another app opens one.
enum MainWindowLink: Equatable {
    case folders, recentChanges, settings
    case folder(UUID, conflicts: Bool)

    init?(_ url: URL) {
        guard url.scheme?.lowercased() == "mississipeer" else { return nil }
        switch url.host?.lowercased() {
        case "folders": self = .folders
        case "changes": self = .recentChanges
        case "settings": self = .settings
        case "folder":
            guard let id = UUID(uuidString: url.lastPathComponent) else { return nil }
            self = .folder(id, conflicts: url.query == "conflicts")
        default: return nil
        }
    }

    var url: URL {
        switch self {
        case .folders: URL(string: "mississipeer://folders")!
        case .recentChanges: URL(string: "mississipeer://changes")!
        case .settings: URL(string: "mississipeer://settings")!
        case let .folder(id, conflicts): URL(string: "mississipeer://folder/\(id.uuidString)\(conflicts ? "?conflicts" : "")")!
        }
    }

    /// Opens a window when there is none. Always this copy of the app, not
    /// another one on this Mac that knows the same links.
    @MainActor func open() {
        NSWorkspace.shared.open([url], withApplicationAt: Bundle.main.bundleURL, configuration: NSWorkspace.OpenConfiguration())
    }
}

/// Menu items for the main window. Its sections and the add panel have no window
/// of their own, so an item acts on the window in front and opens one when there
/// is none.
struct MainWindowCommands: Commands {
    let container: AppContainer
    let windowID: String
    @Environment(\.openWindow) private var openWindow
    @FocusedValue(\.mainWindowCommand) private var perform

    var body: some Commands {
        CommandGroup(replacing: .appSettings) {
            item("Settings…", .show(.settings)).keyboardShortcut(",", modifiers: .command)
        }
        CommandGroup(after: .newItem) {
            Divider()
            item("Add Folder…", .addFolder).keyboardShortcut("o", modifiers: .command)
            item("Enter a Key or Link…", .enterKey).keyboardShortcut("k", modifiers: .command)
            item("Import an Export File…", .importFile)
            item("Pair a Device…", .pairDevice)
        }
        CommandGroup(after: .pasteboard) {
            Divider()
            Button("Find") { Self.focusSearchField() }.keyboardShortcut("f", modifiers: .command)
        }
        CommandGroup(before: .sidebar) {
            item("Folders", .show(.folders)).keyboardShortcut("1", modifiers: .command)
            item("Media", .show(.media)).keyboardShortcut("2", modifiers: .command)
            Divider()
        }
    }

    private func item(_ title: String, _ command: MainWindowCommand) -> some View {
        Button(title) {
            if let perform {
                perform(command)
            } else {
                container.commandForNextWindow = command
                openWindow(id: windowID)
            }
        }
    }

    /// SwiftUI can move the focus to a search field only from macOS 15 on.
    @MainActor private static func focusSearchField() {
        let item = NSApp.keyWindow?.toolbar?.items.lazy.compactMap { $0 as? NSSearchToolbarItem }.first
        item?.beginSearchInteraction()
    }
}

private struct MainWindowCommandKey: FocusedValueKey {
    typealias Value = @MainActor (MainWindowCommand) -> Void
}

extension FocusedValues {
    var mainWindowCommand: (@MainActor (MainWindowCommand) -> Void)? {
        get { self[MainWindowCommandKey.self] }
        set { self[MainWindowCommandKey.self] = newValue }
    }
}
#endif
