# Prompt 01 — Exercise + API Analysis (Phase 1 + Phase 2)

**User's verbatim message** (translated from the original mixed-language for clarity; technical content unchanged):

> I have uploaded two files:
>
> 1. **Exercise 2** (the brief)
> 2. **Kira API** (Word document — 370 KB docx export of docs.kira.finance)
>
> Please review and thoroughly analyze both documents, identifying all tasks, deliverables, objectives, requirements, constraints, success criteria, and expected outputs.
>
> First, provide a complete breakdown of the exercise itself, including:
> - Overall objective of the exercise
> - Required deliverables
> - Evaluation criteria (explicit and implicit)
> - Expected outcomes
> - Dependencies and prerequisites
> - Recommended execution plan
> - Potential risks and challenges
> - Suggested prioritization of tasks
>
> Then, begin with the following assignment:
>
> ## API Integration Experience Review (External Client Perspective)
>
> Assume the role of an external client integrating with the Kira API for the first time.
>
> Review all available documentation, API references, guides, examples, onboarding materials, Postman collections, and supporting resources provided in both files.
>
> Produce a comprehensive analysis that includes:
> - Product overview
> - Main actors
> - Integration flow
> - Required onboarding steps
> - Critical dependencies
> - Hidden assumptions
> - State transitions
> - Most likely failure points
> - Questions an external integrator would ask
> - Questions a Product Manager should ask Engineering before starting implementation
>
> Output as a structured integration map.

## How Claude approached it

1. **Extracted the `.docx`** with `unzip` + `python` (the document.xml is ~3.8 MB; reading the whole thing as one Read tool call would have exceeded context).
2. **Indexed section headers** with `grep -n "^# \|^## "` to build a table of contents — 318 headings total across the doc.
3. **Read the doc in chunks of ~500–800 lines** focused on the most critical sections (Auth, Users, KYB, Virtual Accounts, Deposits, Payouts, Webhooks, Idempotency, plus the OpenAPI definitions for create-user, create-VA, initiate-payout, and create-liquidation-address).
4. **Cross-referenced** the human-readable docs against the embedded OpenAPI specs — most of the contradictions surfaced in Phase 4 testing came from this step.
5. **Output two artifacts:** `01-exercise-breakdown.md` and `02-integration-map.md`.

The integration map was the most load-bearing output of the whole exercise. It hypothesized 15 likely failure points before any code was run; 11 were confirmed in Phase 4.
