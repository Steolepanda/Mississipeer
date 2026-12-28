---
id: DEC-0055
status: accepted
date: 2026-12-28
---

# DEC-0055 — Two versions of a file are compared and settled in the app

## Context

The app reported two versions of a file but offered only Reveal in Finder.

## Decision

- **Compare Versions…** (Mac) lists each conflict copy with the file it belongs to. Text files up
  to 400,000 bytes and 3,000 lines show only the parts that differ, with 3 equal lines around
  them; other files show a preview.
- The owner chooses **Keep This One** on either side or **Keep Both**. Nothing is chosen for them.
  Copies with exactly the same content can be removed together, and **Keep Current for All** asks first.
- The version not kept goes to the **Trash**. If a volume has no Trash, nothing is changed and the
  app says so; it never deletes instead.
- Before anything moves, both files must still be as they were shown (size and modification date).
- **Keep Both** gives the copy an ordinary free name and never overwrites a file.

## Consequences

- The choice is an ordinary file change, so it syncs to the other devices. Their old version is
  kept there only if they keep old versions (DEC-0056).
- Conflict copies in hidden folders are neither counted nor listed, as before.
