# Architecture decision records (ADR)

Each significant decision is recorded in a separate numbered file: `NNNN-short-name.md`.

- Status: `Proposed`, `Accepted`, `Superseded by NNNN`, or `Refined by NNNN`.
- An accepted ADR's decision text is immutable. To change a decision, write a new ADR and mark the old one as `Superseded by NNNN` or `Refined by NNNN`; the status line and other metadata may be updated without editing the decision.
- An ADR's decision text may be edited only before it is merged to `main`; after merge only status metadata changes. This is the authoring window that lets an ADR added earlier in the same change be corrected before it lands.
- Template: `0000-template.md`.
- ADR-0005 and ADR-0006 are decision-list records that use `## Decisions` and omit `## Alternatives`; they are retained as accepted history, and new ADRs follow `0000-template.md`.
