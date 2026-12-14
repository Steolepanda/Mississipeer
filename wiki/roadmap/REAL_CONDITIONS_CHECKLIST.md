# Real-conditions checklist (Mac, iPhone, iPad)

> Written 2026-10-15. This is one pass that finishes WP1.2 (two-Mac dogfood) and
> WP3.7 (physical alpha) of the [daily-driver plan](DAILY_DRIVER_PLAN.md).
> Results are **LOCAL TEST — NOT RELEASE EVIDENCE**
> ([DEC-0009](../decisions/DEC-0009-local-test-not-release.md)).

The goal is to answer one question: can you rely on Mississipeer every day
for whole-folder sync between your Macs, iPhone and iPad? Each step gives the
expected result. Tick it, or write what happened instead. Every failure becomes
its own fix session, so a short note ("phone stuck at 63%, Mac said up to
date") is enough.

## Ground rules

- Use **test folders only**, never a folder Resilio also syncs. Make two:
  - **RC Media**: mixed audio, video, PDFs and photos, about 0.5–2 GB. Keep it
    small enough for the phone, because the phone downloads whole folders.
  - **RC Notes**: a few small text and Office files for two-way edits.
- After any surprise, copy **Settings → Copy Redacted Diagnostics** on the
  affected device and paste it into your notes. Never share
  `configuration.json`, `runtime.json`, keys or full device IDs.
- The phone syncs **only while Mississipeer is open**. That is by design, not
  a defect. A transfer that stops when you leave the app passes; one that
  never resumes when you come back fails.
- What has passed and what remains:
  2026-11-05 evidence,
  then 2026-12-10 (sleep, iPad, device uploads and relaunch).

## 0. Setup

- [ ] Package `Mississipeer/.build/Mississipeer-ThreeMac-Test.zip`, built
      on 2026-11-05, SHA-256
      `4006319c467f666466db21b24a00dbac8404020f51050760d6639a2a08ee0916`.
      If you rebuild it, write the new hash here: ______
- [ ] On each Mac, before installing: turn off **Keep syncing after
      Mississipeer quits**, then quit Mississipeer.
- [ ] Install on each Mac per
      [Local Test installation](../manual/local-test-installation.md); the hash
      check prints `OK`. Settings shows `Local Test · not for release`.
- [ ] iPhone and iPad: install from Xcode on this commit with your paid team
      (the install then lasts about a year rather than 7 days). Open the app
      once on each.
- [ ] Choose the **source Mac**. The Mac mini is best, because it is the
      always-on machine you will rely on. Source: ______
- [ ] On every share that already exists, press **Rotate Keys** once
      ([DEC-0026](../decisions/DEC-0026-whole-second-share-timestamps.md)).
      Existing devices stay connected.

## 1. Mac ↔ Mac, at home

The source shares both test folders. The second Mac is the MacBook.

- [ ] Share **RC Media** Read Only. The MacBook joins with the key, and the
      transfer reaches 100%. Spot-check that two files open.
- [ ] Share **RC Notes** and press **Activate Read & Write**. The MacBook joins
      with the Read & Write key.
- [ ] Edit a file on the MacBook. The change reaches the source within about
      a minute.
- [ ] Edit a file on the source. The change reaches the MacBook.
- [ ] Rename a file and move one into a subfolder on the MacBook. Both changes
      appear on the source, with no duplicate left behind.
- [ ] Delete a file on the MacBook (Read & Write). It is removed on the source.
      Note whether it can be recovered there: ______
- [ ] On the MacBook, add or edit a file in **RC Media** (Read Only). It must
      **not** appear on the source.
- [ ] **Conflict:** pause **RC Notes** on both Macs, edit the same file
      differently on each, then resume. Both versions survive, and the folder
      shows **Two versions found**. **Reveal in Finder** opens the conflict
      copy.
- [ ] **Pause All**, then resume. Sync picks up where it stopped.
- [ ] The source's Share sheet lists each destination with a distinct name and
      a short ID ([DEC-0027](../decisions/DEC-0027-share-recipient-labels.md)).

## 2. Mac, away and after restarts

- [ ] **Away from home:** put the MacBook on your iPhone's hotspot with
      Tailscale **off**. Add a file on the source; it arrives. Note the
      connection type if Diagnostics shows one: ______
- [ ] **Sleep:** start a large copy into **RC Media**, close the MacBook lid
      for 5 minutes, then open it. The transfer finishes and the file opens.
- [ ] **Quit:** on the source, turn on **Keep syncing after Mississipeer
      quits** and quit the app. A new file still reaches the MacBook.
- [ ] **Unattended reboot:** with that setting on, restart the Mac mini and do
      not touch it. After automatic login, a new file from the MacBook reaches
      it before you open the app.
- [ ] **App restart:** quit and reopen Mississipeer on both Macs. Folders,
      modes and shares are unchanged, and nothing re-downloads.

## 3. iPhone

- [ ] Open Mississipeer, **Turn On Sync**, and allow **Local Network** when
      asked.
- [ ] **Enter a Key or Link** with the **RC Media** Read Only key. The folder
      reaches 100% with the app open.
- [ ] **Media** lists the files. Play a song, a video, a PDF and a photo.
- [ ] **Offline:** turn on Airplane Mode and play the same items again. They
      still play.
- [ ] **Lock screen:** start a song and lock the phone. Audio keeps playing,
      and the lock-screen controls work.
- [ ] **Files app:** On My iPhone → Mississipeer → RC Media contains the files.
- [ ] **Browse:** tap RC Media in Folders. Subfolders open, files open in Quick Look,
      and no `.stfolder` or other Syncthing file is listed.
- [ ] **QR, Mac to phone:** Folders → Scan a QR Code reads a key from the Mac's Share
      sheet, in light and dark appearance. Allow the camera when asked.
- [ ] **QR, phone to phone or iPad:** share a folder on one device and scan its code on
      the other. Then deny camera access and confirm the app explains and paste works.
- [ ] **QR, phone to Mac:** on a Mac with a camera, Enter a Key or Link → Scan QR Code…
      reads the phone's code.
- [ ] Join **RC Notes** with the Read & Write key. Edit a file from the Files
      app; the change reaches the source Mac while Mississipeer is open.
- [ ] Add a new file to RC Notes through the Files app. It reaches the source.
- [ ] **Cellular:** Wi-Fi **off** and Tailscale **off**. Add a file on the
      source Mac, then open Mississipeer on the phone. The file arrives.
- [ ] **Leaving mid-transfer:** start a large file arriving, then go to the
      Home Screen for 2 minutes. Come back; the transfer resumes and finishes.
- [ ] **Force quit:** swipe the app away, then reopen it. The folders are
      still there, nothing re-downloads, and Resume positions are kept.
- [ ] **Local Network denied:** in iOS Settings → Mississipeer, turn Local
      Network off and reopen the app. Sync still works over the internet, or
      the app explains why it cannot. Turn it back on afterwards.
- [ ] Swipe a folder: **Pause**, then **Resume**, works.

## 4. iPad

The iPad Pro (iOS 17) is the oldest supported system.

- [ ] Turn on sync and join **RC Media**. It reaches 100%.
- [ ] Media plays an item. The layout looks right in portrait and landscape.
- [ ] Join **RC Notes** Read & Write. An edit made on the iPhone reaches the
      iPad via the source Mac, with both apps open.

## 5. Control and safety

- [ ] On the source Mac, **Revoke** the iPhone from **RC Notes**. The phone
      stops receiving changes, and no file is deleted on the Mac or the phone.
- [ ] On the phone, **Disconnect** **RC Media**. Nothing is deleted on the
      source Mac or the other devices.
- [ ] **Rotate Keys** on **RC Media**. The old key no longer joins a new
      device, and the existing devices keep syncing.

## 6. A week of normal use

Keep the test folders running for a week and use them as you would use
Resilio. Note anything that is slow, confusing or wrong, and how often it
happens.

- [ ] Day 1 ______  - [ ] Day 3 ______  - [ ] Day 7 ______
- [ ] Battery or heat on the phone that seems unusual: ______

## Recording the result

Give your notes to a session. It writes
`wiki/evidence/YYYY-MM-DD-real-conditions.md`, with automated and physical
results kept apart, and updates [section 9 of the plan](DAILY_DRIVER_PLAN.md#9-progress).
Each failure gets its own fix session. Once sections 1–5 pass, you can use
whole-folder sync on Mac, iPhone and iPad daily. Selective sync (stage 4) is
the next large piece.
