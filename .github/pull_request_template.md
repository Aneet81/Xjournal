**Document purpose:** Prompts reviewers and authors to record the change's scope, documentation impact, base freshness, evidence, and remaining gates. This checklist is not itself approval or proof of a completed check.

## Outcome and scope

Describe the problem and resulting behavior in plain English.

## Documentation and integration

- Affected workflows and owning documents, or why no document change is needed:
- Reviewed head SHA and freshly fetched base SHA:
- Changes merged into the base since work began and how they were reconciled:
- After refreshing the base, check affected documents for claims made stale by this change or an intervening merge. Update the owning document and replace repeated current delivery claims with a link to [Status](../docs/STATUS.md#current-delivery-baseline).
- Remaining intent/source disagreements or product decisions:

## Verification and delivery

- Relevant tests and documentation checks, including failures/skips and limits:
- Independent review findings and disposition, when required:
- Remaining merge, deployment, installation, and physical-acceptance gates:

Record observed delivery changes in Status after the relevant stage has happened. Keep test and release records tied to their exact source and date. Reassess affected checks if head or base advances; do not mark unperformed checks as passed.
