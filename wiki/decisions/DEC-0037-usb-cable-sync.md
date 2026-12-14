---
id: DEC-0037
status: accepted
date: 2026-11-23
---

# DEC-0037 — Sync over a cable with priority over every network, through usbmuxd

## Context

On 2026-11-23 the owner asked that devices sync over a cable, even with no internet:
when two devices are connected and Mississipeer is open on both, sync should start by
itself. The owner then asked that the cable always win over Wi-Fi, a hotspot or the
internet whenever it is connected.

Syncthing only speaks TCP, QUIC and relays. What a cable gives depends on the pair:

- **Mac ↔ iPhone/iPad.** A cable creates no IP network unless Personal Hotspot is on.
  macOS's `usbmuxd`, which Finder and Xcode use, can open a TCP connection to any port
  on a trusted device over the cable (its `Connect` request). The device side needs
  nothing: iOS Syncthing already listens on TCP port 22000 (the Go bridge loads its
  configuration with port probing skipped, so a new iOS configuration says `default`).
  `usbmuxd` is not a public API, but its socket is open to every user process and its
  plist protocol has been stable for over a decade; the Mac build is not sandboxed and
  ships outside the App Store. Nothing changes in the App Store iOS build.
- **Mac ↔ Mac.** A Thunderbolt or USB4 cable creates the Thunderbolt Bridge network
  with self-assigned 169.254.x.x addresses. The daemon already listens on all
  interfaces and has local discovery on; Syncthing v2.1.2 sends discovery broadcasts on
  every broadcast-capable interface and treats link-local addresses as LAN.
- **iPhone ↔ iPad.** iOS offers apps no way to network two devices over a cable.

## Decision

**The Mac helper bridges each cabled iPhone and iPad.** `USBCableBridge`
(`Mississipeer/Shared/USBCable/`) runs only in the helper that holds the supervisor
lock and owns the daemon. It keeps one `Listen` connection to `/var/run/usbmuxd`. For
each device attached by USB (Wi-Fi-sync devices are ignored) it listens on a
system-chosen port on `127.0.0.1`. It forwards each connection to that port, through a
new `usbmuxd` `Connect`, to the device's port 22000.

**The bridge learns who is behind each cable.** Each pass that the device is not
already connected through the cable, the helper starts a TLS 1.3 handshake through the
cable (`TLS13CertificateProbe`). It reads the peer's certificate, checks the
CertificateVerify signature over the transcript against that certificate's key, and
derives the Syncthing device ID from it. It sends no certificate or Finished, so no
session forms and no data moves. Apple's TLS stack cannot do this: Syncthing
certificates sign with Ed25519, which it does not offer, so the peer refuses the
handshake. The probe is a minimal client built on CryptoKit: X25519; AES-128-GCM or
ChaCha20-Poly1305; Ed25519, ECDSA P-256 or ECDSA P-384 signatures. It times out after
5 s. Mac ↔ Mac uses the same probe on a `169.254.x.x` address that the daemon
discovered for the device, and only while this Mac has a `bridge` interface with a
self-assigned address.

**A verified cable outranks every other network.** Syncthing ranks connections only by
type, and a cable and Wi-Fi are both "TCP LAN", so no priority value can prefer the
cable. While a verified link exists, the helper PATCHes, on its own daemon only:

- the cable address into the device's `addresses`: `tcp://127.0.0.1:<port>` for USB,
  the discovered `169.254` address for Thunderbolt Bridge. Other addresses stay.
- the device's `allowedNetworks` to the cable network alone: `127.0.0.0/8` for USB,
  `169.254.0.0/16` for Thunderbolt Bridge.

The daemon then neither dials nor accepts that device over Wi-Fi, a hotspot, the
internet or a relay. If the device is connected some other way, the helper pauses and
resumes that one device in the daemon. That drops the old connection, and the resume
makes the daemon dial the cable at once. The same check runs every pass, so a
connection that slips in another way is dropped again. A device the user paused is
never resumed.

**The restriction lasts only while the cable works.** When the cable is unplugged, or
the probe stops getting the same device (the phone's app went to the background), the
cable address is removed, `allowedNetworks` returns to empty, and the device is paused
and resumed so it redials over the other networks at once.

**Only the bridge writes cable state.** Mississipeer sets no other static address or
network restriction. So a `127.0.0.1` or `169.254` address, or an `allowedNetworks`
made only of the two cable networks, that no current link explains is removed, including
state left by an earlier helper run. A restriction someone else set is never
overridden. A device is never left with an empty address list (`dynamic` is restored).

Syncthing's own TLS and device-ID check still runs on the real connection through the
tunnel. The probe only decides which device a cable belongs to. It never admits a peer.

**The interface names the cable.** A live connection whose remote address is loopback
shows as **USB cable**, and one on `169.254` as **Thunderbolt Bridge**
(`PairedDevice.cableTransport`). On iPhone and iPad, usbmux delivers the Mac's
connection from loopback too. A connection icon shows how the online peers are reached,
whether paired or joined by share: `cable.connector.horizontal`, `wifi` or `globe`.
It appears per folder and overall (Mac status bar, iPhone/iPad top bar). The overall
icon is built only from the folders the snapshot shows, so a locked private folder
reveals nothing.

## Consequences

- The bridge runs inside the existing 5 s supervision loop, so the cable takes over
  within about 5 to 10 s of plugging in. The new constant is the probe's 5 s timeout,
  recorded here. The `usbmuxd` reconnect after a lost listener reuses the 5 s.
- Taking over costs one short interruption: the device is paused and resumed once.
- The phone must trust the Mac (the **Trust This Computer** prompt on first plug). The
  phone must also be unlocked with Mississipeer open and sync on, because iOS sync runs
  only in the foreground (DEC-0021).
- While the restriction holds, the device cannot use Wi-Fi even if the cable stops
  carrying data without failing the probe. The next pass that finds no cable connection
  probes again and lifts the restriction if the device does not answer.
- Sync over the cable continues after the Mac app quits only while "Keep syncing after
  Mississipeer quits" keeps the helper running.
- If another app on the phone already holds port 22000, the phone's engine cannot listen
  and the cable cannot reach it. The bridge does not search for another port.
- Every socket uses `SO_NOSIGPIPE`. A usbmuxd frame over 1 MiB or with a foreign header
  ends that connection; a TLS record over 16 KiB + 256 bytes ends the probe.
- iPhone ↔ iPad by cable is not offered.

## Verification

`USBCableBridgeTests` covers the usbmux codec, the priority planner, the TLS probe's
parsing, key schedule and record decryption, device-ID derivation, labels, and a real
forwarder against a fake `usbmuxd`. Live on the owner's Mac and iPhone, with Personal
Hotspot on over the same cable:

- the probe read and verified the Mac's own engine and the iPhone's engine;
- the helper dropped the hotspot connection, and every connection to the iPhone then ran
  through the cable bridge.

Unplugging, an iPad, and Mac ↔ Mac are not yet tried. See
the evidence.
