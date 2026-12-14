---
id: DEC-0023
status: accepted
date: 2026-10-07
---

# DEC-0023 — Mac sync runs whenever the app is open

## Context

Before this decision, the Mac synced only through the `SMAppService` login item
("background sync"). If the login item was off or still waiting for approval in
System Settings, nothing synced, even with Mississipeer open. Folders showed
"Waiting for Background Sync", share keys queued, and onboarding registered the
login item so that setup could work at all. The owner found this annoying and
asked for sync to always work while the app is open. Resilio Sync works the same
way: the open app syncs, and starting at login is a separate choice.

## Decision

- **The open app always syncs.** On macOS, `SyncthingServiceManager` (in PeerSyncKit since 2026-12-05) launches
  the bundled `MississipeerSyncAgent` executable as a child process with
  `--app-session-parent <app pid>`. In this app-session mode the helper ignores
  `backgroundSyncEnabled`. It supervises the daemon only while its parent is
  alive: `getppid()` must equal the given pid, and a process-exit dispatch
  source stops it promptly when the app quits or crashes. The coordinator calls
  `ensureAppSessionRuntime()` at bootstrap and on every refresh, so a helper
  that dies is relaunched.
- **One supervisor at a time.** Every helper must hold an exclusive,
  non-blocking `flock` on `Sync/agent.lock` (`SyncAgentSupervisorLock`) before
  it touches the daemon or its runtime files. A helper that cannot get the lock
  retries on the existing 5 s supervision interval. The holder deletes
  `runtime.json` and `heartbeat.json` before releasing the lock, so the next
  holder's runtime is never deleted. The kernel releases the lock if its holder
  dies.
- **Legacy guard.** Helpers built before this decision supervise without the
  lock. After acquiring the lock, a helper that finds a heartbeat younger than
  the existing 20 s gate checks it on the 5 s interval for up to 20 s. If the
  heartbeat advances, another helper is live, so this one releases the lock
  and waits. A crashed supervisor's heartbeat stops moving and ages out.
- **The login item is optional.** "Keep syncing after Mississipeer quits" in
  Settings is the only thing that registers it. Onboarding no longer does.
  Turning it off unregisters the login item only. It no longer shuts the
  daemon down over REST or deletes `runtime.json`; the app-session helper takes
  over within one supervision pass.
- **Product state.** A valid runtime is `.running` whichever helper serves it.
  A live app-session helper without a runtime yet is `.starting`. Login-item
  approval is reported separately as `SyncSnapshot.backgroundApprovalRequired`.
  The coordinator starts its event loop while the session helper is starting;
  the existing event backoff refreshes until the daemon answers.
- **Control folder.** The hidden control folder used to be created when
  background sync was enabled. It is now also created at bootstrap when an
  app-session runtime exists, so pairing and manifests work without the login
  item.
- **Tests never start the real engine.** The production factory passes no
  helper URL when `XCTestConfigurationFilePath` is set, because unit tests are
  hosted inside the app.

## Consequences

- Mac sync works on first launch with no System Settings approval and no
  "Background Items Added" notification unless the owner opts in.
- With background sync off, quitting the app stops sync. This is intended:
  users who want sync after quit, or after login, turn the toggle on.
- No new timing intervals. The lock wait and legacy guard reuse the 5 s
  supervision interval and the 20 s heartbeat gate, and the event loop reuses
  the existing backoff.
- No configuration-format, signed-payload, Syncthing-pin, or daemon-home
  change. `agent.lock` is a new, empty lock file in the existing `Sync/`
  directory.
- The app's process now has a child helper. The helper binary, its signature,
  and its entitlements are unchanged. Release validation (arm64, Developer ID,
  Hardened Runtime, notarization) still covers it as before. Physical
  acceptance on a signed build is still pending.
- iOS is unchanged. It already runs the engine in-process only in the
  foreground (DEC-0020/DEC-0021), and production pairing there is still
  unimplemented.
