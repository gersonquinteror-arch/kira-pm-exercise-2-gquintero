# Phase 1 — Exercise Breakdown

*Produced by Claude during the first turn of this exercise. Used as the internal plan for the 48h window.*

## Overall objective

Walk the *external integrator's* path through the Kira sandbox end-to-end (create customer → KYB → virtual account → simulated inbound deposit → initiate payout), surface the **top 5 gaps that would hurt a real client's time-to-production**, and express each finding as a **BDD `.feature` file** sharp enough that an engineer could turn it into a failing test without asking a follow-up question.

The exercise ladders to a single concrete metric: **time-to-first-successful-API-call** and **% of signed integrations reaching production with no rollback**. Findings should plausibly move one of those numbers.

## Required deliverables

A public GitHub repo `kira-pm-exercise-2-<yourname>` containing:

| Artifact | Purpose |
|---|---|
| `README.md` | Top-5 findings ranked + one-line "why this matters to a client" per finding |
| `features/*.feature` | One Gherkin file per finding (`Given / When / Then`) |
| `evidence/` | Raw req/res logs, screenshots, Postman exports for each finding |
| `evidence/ai/` | Prompts, Claude Code transcripts/screenshots — **required, graded** |
| Slack post | Repo link in the channel by EOD Thursday |

Plus implicit deliverable: visible **outreach** to @Nicolle (PD) and @Diego (Eng) for ambiguities — explicitly graded.

## Evaluation criteria

### Explicit (from the brief)

| Weight | Dimension | What "good" looks like |
|---|---|---|
| 40% | Prioritization | Findings ranked by integrator pain (silent breakage > vague errors > cosmetic). Not 5 typos. |
| 30% | Specificity | A backend engineer reads the `.feature`, knows exactly what to build/fix, no clarifications needed. |
| 20% | Integration depth | Real requests executed across the full flow — not skimmed from docs. |
| 10% | Communication | Evidence of Slack outreach. Zero outreach = flag, not feature. |

### Implicit (read between the lines)

- **AI usage is graded on iteration, not output** — copy-paste with one prompt is obvious; back-and-forth with Claude pressure-testing prioritization is the signal.
- **PM thinking, not QA**: framing must be "client impact" / "blocks go-live", not "the docs say X but the API does Y".
- **Bias toward invisible-from-inside-Kira issues**: undocumented fields, missing version headers, vague error bodies, enum mismatches, no idempotency guidance.
- Per CLAUDE.md (Exercise 1 spillover): every finding should ideally read as a *spec an agentic system could execute* — input → decision → output → human handoff.

## Expected outcomes

1. A working integration session against `https://api.balampay.com/sandbox` proving the full flow was traversed.
2. 5 ranked findings, each with reproducible evidence + Gherkin spec.
3. A README that reads like a 1-page PM artifact, not a bug list.
4. AI-evidence folder showing real iteration.

## Dependencies and prerequisites

- **Credentials** (1Password / already in `exercise-2/.env`): `KIRA_CLIENT_ID`, `KIRA_PASSWORD`, `KIRA_API_KEY`.
- **Sandbox base URL**: `https://api.balampay.com/sandbox` — `/auth` lives at root, not under `/v1`; the `.env` has `KIRA_BASE_URL=…/sandbox/v1` which trips on the first call.
- **Webhook endpoint**: ngrok or similar HTTPS tunnel — needed to observe `user.verification.accepted`, `virtual_account.activated`, deposit, and payout lifecycle events.
- **Sandbox is fully isolated, KYC auto-approves (per docs), only `slovak_savings_bank` bank provider works** — examples in the docs use `portage`, which fails in sandbox.
- **Slack channel access** for the outreach checkpoint.

## Recommended execution plan

| Day | Block | What to do |
|---|---|---|
| Wed AM | Doc scan + integration map | Read docs end-to-end, produce integration map |
| Wed midday | First touch | Auth → create user (business KYB) → poll/listen for verification. Confirm sandbox auto-approves |
| Wed PM | Full happy path | VA creation → deposit → recipient → payout preview → payout. Capture every req/res to `evidence/raw/` |
| Wed EOD | Outreach #1 | First Slack message to @Nicolle/@Diego with 2–3 concrete ambiguities |
| Thu AM | Sad paths | Error injection: wrong idempotency key, expired quote, OTP missing, INSTANT_PAY to non-FedNow bank, mode mismatch, microdeposit, refunded deposit, expired crypto-payout deposit address |
| Thu midday | Rank + write | Score each gap by `(integrator hours wasted × silent-failure risk × go-live blocker)`. Pick top 5. Write `.feature` files |
| Thu PM | Outreach #2 + polish | Second Slack message with sharper questions. Polish README. Save AI transcripts |
| Thu 11:59pm CST | Ship | Push public repo, post link in channel |

## Risks and challenges

| Risk | Likelihood | Mitigation |
|---|---|---|
| Sandbox examples use `portage` bank → first creation call 400s | **High** | Override to `slovak_savings_bank` in sandbox; treat the discrepancy as a finding |
| KYB documents required as base64 — fabricating valid base64 PDFs eats time | Medium | Sandbox examples use `"data:application/pdf;base64,..."` placeholders that the API accepts |
| Webhook delivery races with polling | Medium | Stand up the webhook listener before the deposit step; log every event |
| Findings drift toward cosmetic typos | High | Filter every candidate: "Would this cost a real client > 4 hours OR cause silent money loss?" Drop if no. |
| OTP / `x-validation-header` flow confusion | Medium | Read the OTP section twice — docs send mixed signals |

## Suggested finding prioritization rubric

```
priority = silent_failure_risk × dollar_or_compliance_blast_radius × hours_to_self_diagnose
```

Anything above 12 (each dimension scored 0–3) is a Top-5 candidate.

The brief explicitly devalues quantity ("Quantity is not the point — sharpness of prioritization is"), so **5 sharp > 10 shallow**.
