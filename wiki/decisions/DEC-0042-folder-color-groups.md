---
id: DEC-0042
status: accepted
date: 2026-12-04
---

# DEC-0042 — Color groups organise the Folders list

> Amended by [DEC-0043](DEC-0043-folder-colors-between-devices.md): devices that share a
> folder now agree on its color. [DEC-0048](DEC-0048-several-folders-at-once.md) adds nine
> default colors.

## Context

The owner asked to organise synced folders by color "the same way it works in
Transmission". Transmission has an editable list of named color groups. Each transfer
belongs to one group or none, and the list can be headed by group or filtered to one.
Transmission itself could not be opened for inspection during this work, so the design
follows its known behaviour.

## Decision

- **A folder is in one group or none.** A group is an identifier, a name and an sRGB
  color. A device starts with Red, Orange, Yellow, Green, Blue, Purple and Gray, which
  the owner can rename, recolor, reorder, remove and add to.
- **Each device keeps its groups** in `configuration.json`: `folderGroups` and each
  folder's `groupID`. They never enter a manifest, share payload or ignore pattern, and
  they change nothing about what syncs. DEC-0043 adds how they reach other devices.
- **No schema version bump.** Both keys are optional. A file without `folderGroups` gets
  the defaults, whose identifiers are fixed; an empty list means the owner removed them
  all. The helper keeps both keys as unmodelled ones.
- **Removing a group never touches its folders.** The same save moves them to No Group.
  An unknown `groupID` also counts as No Group.
- **Headings appear once a listed folder has a group**, in the owner's group order with No
  Group last. Groups with nothing to show have no heading. **Group by Color** turns
  headings off. That choice and the folded headings are app preferences.
- Folders that are only on other devices have no local record, so they cannot be given a
  group.

## Not included

Transmission's automatic assignment rules and per-group download locations,
and dragging on iPhone and iPad.

## Consequences

- An app version from before this decision drops the groups when it saves the configuration.
- Group names are not hidden by private mode. A heading is built only from visible
  folders, but the group menu lists every group.
