# System Pages

Each page describes one subsystem as it exists in source: responsibilities,
encoded invariants, exact timing constants, failure modes, and the tests that
protect it. A system page is a claim about the repository — verify against
source rather than trusting a stale page.

| System | Source root | Page |
| --- | --- | --- |
| Sync engine | `Mississipeer/Sync/Syncthing/` | [sync-engine.md](sync-engine.md) |
| Agent coordination | `Mississipeer/AgentCLI/`, `Sync/Agents/`, `Shared/AgentSyncRevision.swift` | [agent-sync.md](agent-sync.md) |
| Helper / login item | `Mississipeer/SyncAgent/`; `HelperSupervisor` and `SyncthingServiceManager` in `../PeerSyncKit/` | [helper-daemon.md](helper-daemon.md) |
| Trust and manifests | `Mississipeer/Shared/`, `Core/Services/DeviceIdentityStore.swift`, `Sync/Syncthing/SignedManifestRepository.swift` | [trust-and-manifests.md](trust-and-manifests.md) |
| Persistence | `Mississipeer/Core/Persistence/`, `Shared/Configuration*.swift` | [persistence.md](persistence.md) |
| Media library | `Mississipeer/Media/`, `Sync/Transfers/`, `Sync/MediaGateway/` | [media-library.md](media-library.md) |
| Platform and release | `Mississipeer/Scripts/`, `Vendor/Syncthing/` | [platform-and-release.md](platform-and-release.md) |

The change-review checklist that maps source paths to these pages and to tests
is in [`../PROJECT_MAP.md`](../PROJECT_MAP.md).
