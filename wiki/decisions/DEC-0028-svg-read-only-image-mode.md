---
id: DEC-0028
status: accepted
date: 2026-11-05
---

# DEC-0028 — SVGs are shown read-only through image mode

## Context

SVG files classify as images, but the owner reported on 2026-11-05 that they cannot
be opened in the player. Its image path relies on ImageIO on iOS and Quick Look on
the Mac. Drawing an SVG reliably needs a browser engine, and an SVG is markup: it can
carry scripts and references to other files or servers. A folder's contents can come
from any peer, so an SVG is untrusted input.

## Decision

The player shows SVGs in a `WKWebView` using a generated page that holds the file as
a base64 `data:` URL in an `<img>`. WebKit runs no scripts and loads nothing else for
an image in that mode. Further limits apply:

- The page's Content Security Policy is `default-src 'none'`, plus inline images and styles.
- JavaScript is off, the data store is non-persistent, and navigation away from the
  page is cancelled.
- SVG markup is never placed in the page itself.
- Files over 20 MB, or without `<svg` near the start, show an error instead.

The image sits on a mid-grey checkerboard, because a white or black background would
hide light or dark artwork. iOS hides **Full screen** for SVGs, because that button hands the file to Quick Look.

## Consequences

- SVGs are view-only. Script-driven animation and external images do not appear, by
  design.
- `.svgz` compressed files show the error state.
- The Library has no SVG thumbnails.
- Automated checks cover the generated page. A person must still confirm the drawing
  on Mac and iOS.
