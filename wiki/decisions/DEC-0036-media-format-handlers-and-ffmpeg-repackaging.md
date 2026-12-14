---
id: DEC-0036
status: accepted
date: 2026-11-21
---

# DEC-0036 — One format-handler registry; FFmpeg repackages what Apple's player refuses

## Context

Mississipeer opens any kind of media, not only video. Until now each format was
wired in where it was used: the indexer decided kinds with UTType and
AVFoundation (DEC-0017), the player used AVPlayer, images used ImageIO or Quick
Look, and SVG was a special case in the image viewer (DEC-0028). Each new format
meant touching the indexer, player, folder browser and thumbnails separately.

On 2026-11-21 the owner asked for VLC-like playback (MKV, AVI and similar) and for
new formats to be cheap to add later. VLCKit was considered and not chosen: it
only covers audio and video, it would replace the AVPlayer path that already
provides picture in picture, AirPlay, Now Playing, tracks and resume, and its
picture-in-picture support exists only in its 4.x line, which has no official
Swift Package release.

## Decision

**Registry.** `MediaFormatRegistry` (`Mississipeer/Media/Formats/`) is the one
place that answers, for a file: whether Mississipeer recognises it, what kind it
is, how to index it, which viewer shows it, and which URL the player opens.
Handlers are tried in order; the first that recognises a file and succeeds wins.
The indexer, the player, the image viewer and the iPhone/iPad folder browser ask
the registry instead of deciding on their own. Media kinds still come from UTType
and track layout (DEC-0017), never from filenames or content analysis.

Handlers, most specific first:

1. **SVG** — the DEC-0028 WebKit viewer, unchanged.
2. **Apple native** — AVFoundation audio/video; ImageIO images; PDF, 3D and
   documents through Quick Look.
3. **FFmpeg repackaging** — audio/video in containers Apple's player refuses.

Apple's handler always comes before FFmpeg: when Apple's player can play a file
it keeps doing so, and a file only one handler recognises never touches another.
When both recognise a time-based file, Apple's handler wins if AVFoundation says
the file is playable.

**FFmpeg repackaging.** For a file AVFoundation refuses, the FFmpeg handler copies
compatible streams, without re-encoding, into an MP4 that AVPlayer plays. The
player is unchanged, so picture in picture, AirPlay, Now Playing, track choice and
resume position keep working.

- Containers: Matroska/WebM, AVI, MPEG-TS, FLV.
- Video copied: H.264, HEVC (written as `hvc1`). Audio copied: AAC, AC-3, E-AC-3,
  MP3, ALAC, FLAC. A file whose video is something else (VP9, MPEG-4 Part 2,
  WMV…) is not playable yet and is not indexed; the folder browser says so.
- The MP4 is written to `Caches/Mississipeer/RepackagedMedia/` under a name derived from the
  file's path, size and modification date, through a temporary file renamed on
  completion. Only the two most recently used copies are kept. The original file
  is never modified or deleted; the copy is a cache and never syncs.
- Text subtitles, audio conversion (DTS, TrueHD), streaming without a full copy,
  thumbnails and decoding older codecs are later handlers or capabilities.

**FFmpeg provenance and licensing.** FFmpeg `9.1` is pinned and built only from
the official release tarball, verified with its detached GPG signature against the
FFmpeg release key, fingerprint `FCF9 86EA 15E6 E293 A564 4F10 B432 2F04 D676 58D8`,
imported into an isolated keyring, and then against a pinned SHA-256.
`Scripts/build-ffmpeg.sh` configures LGPL-only (`--disable-gpl`,
`--disable-nonfree`, no network, no programs), enables only the demuxers, muxer,
parsers and decoders the handler needs, and links them with a small C shim into
one dynamic framework, `MississipeerFFmpeg.xcframework` (arm64 for iOS device, iOS
Simulator and macOS, per DEC-0002). The app embeds and signs it; being a separate
dynamic library satisfies the LGPL relinking condition. The notice is in
`ThirdPartyNotices.txt` and the full text ships as `LGPL-2.1.txt`;
`Scripts/validate-release.sh` refuses a Mac release missing either or with a
non-arm64 framework. The framework is gitignored and rebuilt by the script. The
build exports only the shim's three `mpf_` functions.

**Untrusted input.** A file can come from any peer, so FFmpeg's parsers are attack
surface. Only the components listed above are compiled in; upgrading FFmpeg means
changing the pin and shipping a new signed release.

## Consequences

- MKV and similar files with H.264/HEVC video appear in Media and play in the
  normal player with its features. Opening one first copies it; a large file takes
  a few seconds and temporarily needs free space equal to its size.
- A fresh checkout must run `Scripts/build-ffmpeg.sh` before any build, as it
  already must run the Syncthing bridge script before an iOS build.
- New formats are added as handlers without changing the indexer, player or
  browser.
- Picture in picture, AirPlay and background playback of repackaged files need
  physical-device acceptance like any other video.
