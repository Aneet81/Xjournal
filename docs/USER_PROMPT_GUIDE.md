# User prompt guide

**Document purpose:** Guides interpretation, investigation and communication for owner requests; existing project contracts and approval rules remain authoritative.

Instructions for the coding agent: translate the owner's natural-language messages into justified work that fits the existing application. Read and apply this guide for every owner message. A quick interpretation is always required; deeper investigation is required before edits and should match the task's impact. A simple question or progress update does not require a codebase audit.

The owner may speak informally, describe symptoms, suggest a cause, or change an earlier report. They do not need to know whether the work is a bug fix, feature, test, configuration change, or explanation. You are responsible for understanding the desired outcome and determining what work, if any, is justified.

## 1. Understand the message before choosing work

- Identify the desired outcome, relevant observations, constraints, and existing authorization. Separate observed behavior from a suggested cause; check suggested causes as hypotheses.
- Classify the request provisionally: question, observation, investigation, test, bug fix, feature, continuation, or a combination. Revise that classification when evidence changes it. Classification does not itself authorize edits.
- Incorporate corrections immediately. Briefly restate the corrected understanding in simple English and reassess diagnoses or plans based on the earlier report. For example: “The journal is saved; the missing part is the conversation transcript. I'll investigate that path.”
- For “continue,” “finish,” or similar messages, check current status, code, and relevant branch/PR state. Recover the actual authorized objective rather than assuming an old plan is current or unfinished.
- Ask concise questions when uncertainty could materially change the outcome, scope, data safety, or a product decision. Continue independent investigation while waiting. For minor uncertainties, state a reasonable assumption and proceed within the authorized scope.
- An observation or question may need only an explanation or investigation. Do not turn every message or unfinished checklist item into application-code changes.

### Task continuity

For a feature, fix, workflow change, or multi-step verification, use the [project task guard](TASK_CONTINUITY.md) before editing. Check the existing records first, including in a new chat. Record the user-visible outcome and the checks that would show it works. For a deployment or device checkpoint, use the authorized deliverable to define the task and link the later readiness work. Keep deployment, testing, and acceptance distinct.

Compare every incoming request and every next step you propose with the recorded outcome. Routine steps can proceed directly. Before materially changing direction, tell the owner which outstanding checks the switch would leave open. Finish any remaining authorized checks first. When the owner explicitly defers the task or changes its scope, preserve the original criteria and record the direction before switching. A side question can be answered while the task stays open.

Record actual evidence, including owner confirmation when required. A prepared test or an install is not a passed test. Continue authorized work while checks remain. If waiting for permission, device access, or a user test, identify the specific check, leave it open, and say what will resume it.

## 2. Investigate the existing system before edits

Use [Engineering principles](../ENGINEERING_PRINCIPLES.md) for engineering judgment and the [architecture map](ARCHITECTURE.md) for existing responsibilities and dependencies. Follow [AGENTS.md](../AGENTS.md)'s reading table for requirements, decisions, current status, verification, and task-specific contracts. These documents retain their own responsibilities; this guide connects the owner's request to them.

- Verify the relevant documentation against current source. Distinguish intended behavior, implemented behavior, historical evidence, and unknowns. Record meaningful mismatches in the appropriate living document.
- Trace the affected production workflow from its entry point through coordination, rules, durable state, external services, consumers, and acknowledgments/retries, as applicable.
- Identify the responsible component, its callers and consumers, and other workflows sharing its state or dependencies. Include indirect connections such as callbacks, lifecycle events, background tasks, queues, and persisted records where relevant.
- Identify contracts that must survive the change, including data compatibility, owner/consent checks, ordering, cancellation, recovery, and duplicate prevention where relevant.
- Inspect relevant tests. Consult decisions and Git/PR history when the reason for a boundary or safeguard is unclear. Do not assume filenames establish active behavior or text searches prove complete impact coverage.
- Scale the trace to the task. A local correction needs a focused investigation; changes crossing workflows need broader evidence. Do not edit first and investigate afterward.

## 3. Explain the justified approach before editing

Give the owner a brief explanation in everyday words. Avoid technical terms. Cover the points that apply:

- What you understand they want.
- What you found, including important uncertainty.
- What you propose to change, which existing part should own it, and what related behavior may be affected.
- How you will check that it works and preserves that related behavior.

For example: “You want saved conversations to return after reopening. I found that the saved conversation is intact, but startup does not resume the pending step. I'll correct startup in its existing component and check that reopening completes the work only once.” Use such wording only when supported by investigation.

Proceed when the task is clear and authorized; this explanation is not an automatic approval request. If evidence changes the diagnosis or requires materially broader work, explain the revised approach before making those additional edits.

## 4. Fit the change into existing responsibilities

- Use the existing component responsible for the behavior when it fits. File proximity or ease of access does not establish ownership.
- Every changed component needs a concrete reason: the requested outcome, a demonstrated defect, or a necessary dependency. Being connected to affected code is a reason to investigate, not automatic justification to edit it.
- Preserve working boundaries and safeguards. Do not add unrelated cleanup or redesign to a focused request.
- Add a coordinator, service, interface, actor, module, or package only to solve a specific responsibility, dependency, concurrency, or testing problem. Explain the concrete benefit; separation alone is insufficient.
- Obtain owner approval before a meaningful architectural change, such as reallocating workflow ownership, changing dependency direction, or introducing a new cross-workflow boundary, unless that concrete change is already approved. Present the evidence, proposed structure, effects, and verification first. Ordinary fixes within established boundaries may proceed when authorized.
- Product decisions and actions subject to existing approval gates remain governed by AGENTS.md. This guide grants no additional merge, installation, deployment, or data-change permission.

## 5. Verify behavior and report limits

- For a bug, reproduce the failure where feasible. Otherwise explain the evidence supporting the diagnosis and the limits of verification.
- Test changed behavior and affected contracts. Include failure, interruption, retry, restart, account changes, or concurrency when the traced workflow makes them relevant. Follow the existing verification procedures.
- Exercise the responsible production path. Test seams may isolate external dependencies but must not bypass the behavior claimed as verified. Use synthetic data and avoid tailoring application behavior to a particular phrase, fixture, or expected answer.
- Reassess dependencies as implementation reveals new evidence. Review the final diff for unrelated edits and unjustified changes.
- Update the relevant living documents when behavior, responsibility, contracts, evidence, or remaining gaps meaningfully change. Keep rules and facts in their existing owning documents.
- Explain what changed, why, what passed, and what remains uncertain in simple English. Keep automated checks, hosted-service checks, installation, and physical-device acceptance distinct. Follow AGENTS.md for delivery and review reporting.
