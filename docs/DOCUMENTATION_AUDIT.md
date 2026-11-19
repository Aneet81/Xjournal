# How to review and update Xjournal documentation

**Document purpose:** Shows agents how to find, verify, and update documentation connected to a pull request, including documents outside its diff.

Use this guide before opening or updating a PR. Recheck affected claims when the PR changes or when you refresh it against a newer base. The [development and release workflow](DEVELOPMENT_RELEASE_WORKFLOW.md#branch-and-documentation-gate) owns the merge procedure. The [original documentation audit](history/2026-11-17-documentation-audit.md) preserves the earlier inventory and findings.

## Trace the change

Read the PR diff against its actual base. Explain what changes for the user or maintainer, then follow the affected workflow through its callers and dependencies. Check related behavior such as what is saved, what happens on retry or reopen, who can access it, and which services or release steps are involved. Limit the review to the parts the change can affect.

## Find connected documents

Start with the reading table in [AGENTS.md](../AGENTS.md). Follow links from the owning documents and search tracked docs for the workflow name, its components, older terminology, and claims about the behavior being replaced. The PR diff shows where to start. A connected doc may still describe current behavior even if its file is old or absent from the diff.

For example, a change to what happens after tapping **End** may affect the capture contract, the recovery guide, and the architecture map. Compare their descriptions with what the app saves, when it resumes work, and what a test actually verified. An old build record can still be correct for that build.

## Reconcile claims with evidence

- [Requirements](../REQUIREMENTS.md) owns intended behavior. [Architecture](ARCHITECTURE.md) owns how the current source works. [Decisions](DECISIONS.md) owns the reasons for choices. Feature contracts own the details of their workflows.
- [Status](STATUS.md#current-delivery-baseline) owns current integration, deployment, installation, and physical acceptance. Use GitHub for merge facts and evidence from the actual service or device for later stages. Link to the owning document when another page needs the same fact.
- [Verification](VERIFICATION.md) and dated implementation records preserve what was checked on a specific commit, build, or environment. Correct misleading current guidance and keep accurate historical findings. Record a mismatch between the app and its requirements in Status. Ask the owner when resolving it would change intended behavior.

Update affected living docs in the same PR when the correction fits its scope. If an unrelated stale claim turns up, record the file, the claim, and the evidence so it can be handled separately. If you cannot verify a claim, say which evidence is missing.

## Record the review in the PR

Name the documents changed, the important connected docs reviewed that needed no change, and any remaining gaps. If no doc needs updating, explain what you checked and why. Run the existing documentation checks for links and wording. Verify the factual claims against source, GitHub records, or the relevant test and delivery evidence. After an authorized merge, follow the existing procedure to confirm what landed and record any meaningful delivery change.

The guide draws on [GitHub’s documentation linting approach](https://docs.github.com/en/contributing/collaborating-on-github-docs/using-the-content-linter) and [Kubernetes’ feature documentation review](https://kubernetes.io/docs/contribute/new-content/new-features/).
