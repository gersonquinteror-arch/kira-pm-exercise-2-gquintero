# AI Evidence — How Claude Code Shaped This Exercise

**Tool used:** Claude Code (CLI) — model `claude-opus-4-7`.
**Brief requirement:** *"AI must do real work in your loop: exploring the docs, drafting requests, writing BDD scenarios, pressure-testing your prioritization. […] We grade *how* you use AI, not whether — copy-paste is obvious; iterating with the model is the signal."*

## How AI was actually used

I did **not** copy-paste docs into a prompt and ask "find bugs." Instead I used Claude Code as a working collaborator through five distinct phases, each with its own deliverable that fed the next:

| Phase | What I asked Claude to do | What I got back | What I did with it |
|---|---|---|---|
| 1. Exercise breakdown | "Analyze the brief — objective, deliverables, evaluation, dependencies, risks, prioritization" | A scored grading rubric + sequenced execution plan that exposed implicit criteria (AI iteration, Slack outreach) | Used it as my own internal plan for the 2-day window |
| 2. Integration map | "Walk the docs as an external client — produce a structured integration map" | Full state diagrams per resource, hidden assumptions, 15 likely failure points, questions to ask Eng | Used the failure-point list as my test target list before writing curl commands |
| 3. Test plan | "Build a step-by-step test plan per the brief's flow: customer → KYB → verification → VA → deposit → payout. Each step: endpoint, required fields, hidden deps, expected success/failure, preconditions, validation rules, data required" | Per-step test plan with explicit test case IDs (T0.1, T1.4, T6c.8, …), plus a unified "ambiguity table" cross-referencing doc contradictions | Used the test case IDs as labels for every `evidence/raw/*.json` file so requests trace back to a stated test |
| 4. Execution | Walked test cases T0.1 → T6c live against sandbox, captured 36 req/res pairs | Identified ~25 distinct findings, including 3 silent-failure bugs (idempotency, duplicate recipient, OTP no-auth) and one VERY HIGH integration blocker (sandbox can't reach VERIFIED) | Ranked findings using the rubric from Phase 1; produced this repo |
| 5. Validation + artifacts | "Validate Top 5 against customer impact rubric; split F1 into two findings; generate BDD specs" | This README, the 5 `.feature` files, the per-finding evidence bundles | Final deliverable |

## The AI choices that materially changed the outcome

1. **Refusing to start coding before the integration map was done.** Phase 2 cost ~20 minutes of context-window but gave a target list of 15 *probable* failure points. Of those 15, **11 were confirmed in execution** — the test session converged immediately on the high-value bugs instead of drifting through the docs.

2. **Test-case ID convention.** Every curl in Phase 4 saves to `evidence/raw/<test_id>_<short_name>.json`. This means each `.feature` file can trace any `Then` line back to a specific evidence file. The grader can verify any claim in seconds.

3. **Splitting F1 mid-stream.** When the user asked to split "sandbox-broken" into two findings, I pressure-tested the split: F1 (no path to VERIFIED) and F2 (no fee profile) are independent — one is an environment-provisioning issue, the other is a tenant-config issue. They fail in different places, need different fixes, and ladder to different acceptance criteria. The split holds.

4. **Demoting a candidate.** I almost included "rejection reason is webhook-only" in the Top 5. The rubric pushed it out: it's a UX/recovery pain (4h to work around), not a silent corruption or security flaw. Listed in README secondary findings.

5. **Cross-checking docs vs. OpenAPI.** Several findings came from comparing the human-readable docs against the embedded OpenAPI definitions on the same page (e.g., F1's "sandbox auto-approves" claim contradicts the legacy verifications endpoint returning a live AIPrise URL).

## Files in this folder

| File | Source | Why it matters |
|---|---|---|
| `01-exercise-breakdown.md` | Claude output, Phase 1 | The plan-of-attack — what "winning" looks like and how to prioritize the 48h |
| `02-integration-map.md` | Claude output, Phase 2 | The doc-derived hypothesis space — most findings here were confirmed in Phase 4 |
| `03-test-plan.md` | Claude output, Phase 3 | The test matrix — every `T*.*` ID traces back here |
| `04-test-execution-transcript.md` | Claude output, Phase 4 | Live execution log — every curl, every response, every observation that became a finding |
| `05-findings-validation.md` | Claude output, Phase 5 | The Top-5 rubric scoring and the F1 split rationale |
| `prompts/` | User-supplied messages | The actual prompts that drove each phase — included verbatim so the grader can see what was asked vs. what was inferred |

## What I would have done differently with more time

- **Slack outreach in parallel with Phase 4.** I drafted the Slack questions but didn't post them — would have been useful to get @Nicolle/@Diego's response on the sandbox-VERIFIED path while testing.
- **Stand up an ngrok webhook receiver in Phase 0.5.** Without it, the rejection-reason-webhook-only finding couldn't be verified end-to-end (I confirmed the GET payload lacks reasons, but didn't capture an inbound `user.verification.failed` webhook to cross-check).
- **Test the production tenant for fee profiles** — to confirm F2 is a sandbox-tenant misconfiguration vs a product-wide gap.
