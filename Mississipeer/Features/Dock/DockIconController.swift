#if os(macOS)
import AppKit
import Combine

/// Keeps the Dock icon (DEC-0052) and the menu bar icon (DEC-0059) up to date
/// while the app is open. Speeds are read only for a Dock icon that is not the
/// normal one, or an open menu bar panel.
@MainActor
final class DockIconController: ObservableObject {
    static let shared = DockIconController()
    /// How often speeds are read and the graph moves.
    static let sampleInterval: Duration = .seconds(2)

    @Published var mode: DockIconMode {
        didSet {
            guard mode != oldValue else { return }
            defaults.set(mode.rawValue, forKey: DockIconMode.defaultsKey)
            restartSampling()
            show()
        }
    }

    /// What the menu bar icon and its panel show (DEC-0059).
    @Published private(set) var shownStatus: DockIconStatus?
    @Published private(set) var shownRate = TransferRate()
    /// Speeds are also read while the menu bar panel is open.
    var isPanelOpen = false {
        didSet { if isPanelOpen != oldValue { restartSampling() } }
    }

    private let defaults: UserDefaults
    private var engine: (any SyncEngineProtocol)?
    private var updatesTask: Task<Void, Never>?
    private var samplingTask: Task<Void, Never>?
    private var volumesTask: Task<Void, Never>?
    private var snapshot: SyncSnapshot?
    private var history = TransferRateHistory()
    private var mountedVolumes: Set<String>?
    private var engineDownSince: Date?
    private var shown: DockIconFrame?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        mode = defaults.string(forKey: DockIconMode.defaultsKey).flatMap(DockIconMode.init) ?? .normal
    }

    /// `engine` is the privacy-filtered one, so a locked private folder never
    /// shows here (DEC-0033).
    func start(engine: any SyncEngineProtocol) {
        // Hosted unit tests run inside the app.
        guard self.engine == nil,
              ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else { return }
        self.engine = engine
        updatesTask = Task { [weak self] in
            for await snapshot in await engine.updates() {
                guard !Task.isCancelled, let self else { return }
                self.receive(snapshot)
            }
        }
        restartSampling()
    }

    private var isSampling: Bool { mode != .normal || isPanelOpen }

    private func restartSampling() {
        samplingTask?.cancel()
        samplingTask = nil
        history = TransferRateHistory()
        shownRate = TransferRate()
        guard isSampling, let engine else { return }
        samplingTask = Task { [weak self] in
            while !Task.isCancelled {
                let totals = await engine.transferTotals()
                let volumes = await Self.readMountedVolumes()
                guard !Task.isCancelled, let self else { return }
                self.history.add(totals)
                self.mountedVolumes = volumes
                self.show()
                try? await Task.sleep(for: Self.sampleInterval)
            }
        }
    }

    /// Without sampling, the connected drives are read when the sync state changes.
    private func readVolumesOnce() {
        guard volumesTask == nil else { return }
        volumesTask = Task { [weak self] in
            let volumes = await Self.readMountedVolumes()
            guard let self else { return }
            self.volumesTask = nil
            self.mountedVolumes = volumes
            self.show()
        }
    }

    private func receive(_ snapshot: SyncSnapshot) {
        self.snapshot = snapshot
        engineDownSince = snapshot.serviceState == .running ? nil : engineDownSince ?? Date()
        if isSampling { show() } else { readVolumesOnce() }
    }

    /// Nil until both the sync state and the connected drives are known.
    var status: DockIconStatus? {
        guard let snapshot, let mountedVolumes else { return nil }
        return .make(
            snapshot: snapshot,
            engineDownFor: engineDownSince.map { Date().timeIntervalSince($0) } ?? 0,
            isSending: history.isSending,
            mountedVolumes: mountedVolumes
        )
    }

    private func show() {
        let status = status?.rounded
        if shownStatus != status { shownStatus = status }
        if shownRate != history.current { shownRate = history.current }
        guard mode != .normal else {
            if NSApp.dockTile.contentView != nil {
                shown = nil
                NSApp.dockTile.contentView = nil
                NSApp.dockTile.display()
            }
            return
        }
        guard let status else { return }
        let frame = DockIconFrame(status: status, history: mode == .activity ? history : nil)
        guard frame != shown else { return }
        shown = frame
        let tile = NSApp.dockTile
        if let view = tile.contentView as? DockIconView {
            view.frameToDraw = frame
        } else {
            tile.contentView = DockIconView(frame: frame, size: tile.size)
        }
        tile.display()
    }

    /// Off the main actor: listing volumes can wait for a network drive.
    private nonisolated static func readMountedVolumes() async -> Set<String> {
        await Task.detached(priority: .utility) {
            Set((FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: nil) ?? []).map(\.path))
        }.value
    }

    /// The state in words, on top of the Dock icon's own menu.
    func menu() -> NSMenu? {
        guard mode != .normal, let status else { return nil }
        let menu = NSMenu()
        var lines = [status.label]
        if history.rates.count > 1 {
            let rate = history.current
            lines.append("↓ \(TransferEstimate.rateText(rate.download))   ↑ \(TransferEstimate.rateText(rate.upload))")
        }
        for line in lines {
            let item = NSMenuItem(title: line, action: nil, keyEquivalent: "")
            item.isEnabled = false
            menu.addItem(item)
        }
        return menu
    }
}

/// Tells sync when a drive is connected or disconnected (DEC-0054).
@MainActor
final class DriveObserver {
    static let shared = DriveObserver()
    private var observers: [any NSObjectProtocol] = []
    private var controller: (any SyncthingControlling)?

    func start(controller: any SyncthingControlling) {
        guard observers.isEmpty, ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else { return }
        self.controller = controller
        let center = NSWorkspace.shared.notificationCenter
        observers = [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification].map { name in
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                let volume = (note.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL)?.path
                let connected = name == NSWorkspace.didMountNotification ? volume : nil
                MainActor.assumeIsolated { self?.drivesChanged(connected: connected) }
            }
        }
    }

    private func drivesChanged(connected volume: String?) {
        guard let controller else { return }
        Task { await controller.drivesChanged(connected: volume) }
    }
}

final class MacAppDelegate: NSObject, NSApplicationDelegate {
    func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
        MainActor.assumeIsolated { DockIconController.shared.menu() }
    }
}
#endif
