# Mississipeer Wiki

This wiki is the project's durable memory. It exists so that a fresh session can
pick up Mississipeer without re-deriving decisions from a chat log, and so that
every claim about behaviour has a source in code, tests, or recorded evidence.

The rule that keeps this useful: **verify against source, not stale memory.**
Every page here is a claim about the repository. When a page and the code
disagree, the code wins and the page is a defect.

## Where the truth lives

| Question | Canonical location |
| --- | --- |
| What are the engineering rules? | [`../AGENTS.md`](../AGENTS.md) |
| What is true right now, and what is next? | [`CURRENT_STATE.md`](CURRENT_STATE.md) |
| Where does source live, and what docs does a file owe? | [`PROJECT_MAP.md`](PROJECT_MAP.md) |
| How is the system structured? | [`architecture/overview.md`](architecture/overview.md) |
| How does a subsystem work? | [`systems/`](systems/) |
| How does a user operate it? | [`manual/`](manual/) |
| What is planned? | [`roadmap/ROADMAP.md`](roadmap/ROADMAP.md) |
| What changed, when? | [`changelog/CHANGELOG.md`](changelog/CHANGELOG.md) |
| Why was a lasting choice made? | [`decisions/`](decisions/) |
| What did we actually verify? | `evidence/` |
| How do we verify a change? | [`../docs/verification/README.md`](../docs/verification/README.md) |

`RELEASE-RUNBOOK.md` at the repository root remains the single operational path
from source to a distributed build.

## The handoff loop

1. **Read the operating context.** `AGENTS.md`, then `CURRENT_STATE.md`,
   `PROJECT_MAP.md`, `architecture/overview.md`, and the relevant system page.
2. **Make a bounded change.** Keep the implemented scope distinct from what is
   deferred or still needs physical-device checks.
3. **Update the paired records.** Current state, changelog, affected system and
   manual pages, decisions for non-obvious choices, and the project map when the
   structure moved.
4. **Verify and report limits.** Run the checks in
   `docs/verification/README.md`, record exact results, and separate automated
   checks from physical-device acceptance.

## Maintenance rules

- One fact, one home. If a claim is needed in two places, state it once and
  link to it. `CURRENT_STATE.md` is an operational handoff, not a history
  lesson: detail belongs in the changelog and evidence pages.
- Every decision that is architectural, compatibility-affecting,
  format-affecting, security-relevant, or user-visible gets a record in
  `decisions/` and a row in its registry.
- Every claim in a system or manual page must be checkable against a cited
  source file, a named test, or an evidence page.
- Date factual snapshots (`Last reviewed: YYYY-MM-DD`) so a reader can tell how
  stale a page is.
- Run `scripts/verify-docs` before committing documentation. It checks links,
  anchors, decision IDs and registry targets, and fixture hashes. It does not
  check that prose matches runtime behaviour — that remains a source-review
  responsibility.
