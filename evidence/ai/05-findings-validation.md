# Phase 5 — Findings Validation & Top-5 Selection

*Produced by Claude after Phase 4 execution. Documents how the Top 5 were ranked, why F1 was split into two findings, and which candidates were demoted.*

## The rubric

```
priority = silent_failure_risk × dollar_or_compliance_blast_radius × hours_to_self_diagnose
```

Each dimension scored 0–3. Anything ≥12 is a Top-5 candidate. The brief explicitly devalues quantity ("Quantity is not the point — sharpness of prioritization is"), so 5 sharp > 10 shallow.

## All findings scored

| # | Finding | Silent (0–3) | Blast (0–3) | Hours (0–3) | Score | Verdict |
|---|---|---|---|---|---|---|
| **F1** | Sandbox KYB has no path to VERIFIED | 1 (visible: REVIEW stuck) | 3 (blocks 100% of testing) | 3 (2–4h to diagnose) | **9 + integration-criticality multiplier** | 🔴 **TOP-5 #1** |
| **F2** | Missing fee profile for `usa-va-fiat-payout` + WIRE | 1 (clear error) | 3 (blocks docs' main payout flow) | 2 (1h, precise error) | **6 + multiplier** | 🔴 **TOP-5 #2** |
| **F3** | Idempotency: same key + diff body returns OLD data | 3 (silent) | 3 (silent data corruption) | 3 (8–20h to discover) | **27** | 🔴 **TOP-5 #3** |
| **F4** | Duplicate recipient detection broken | 3 (silent) | 2 (reconciliation rot, possible double-payouts) | 2 (4–8h via audit) | **12** | 🔴 **TOP-5 #4** |
| **F5** | OTP endpoint accepts no auth | 2 (security-flaw, hidden) | 3 (spam/enumeration vector) | N/A (security not typically tested) | **6 + security multiplier** | 🔴 **TOP-5 #5** |
| --- | --- | --- | --- | --- | --- | --- |
| F6 | Rejection reason webhook-only | 0 | 1 (support ticket) | 1 (1h) | 0 | Demoted → README secondary |
| F7 | Wrong-password 500 + leaked Cognito URL | 1 (visible 500) | 2 (info disclosure) | 1 | 2 | Demoted → README secondary |
| F8 | Quote `account_type` enum docs wrong | 0 | 1 (one missing rail family) | 1 | 0 | Demoted → README secondary |
| F9 | Base URL trap | 0 (loud 403) | 1 (one-time onboarding pain) | 1 | 0 | Demoted → README secondary |
| F10 | KYB required-fields disagreement | 1 (visible via `missing_fields`) | 1 | 1 | 1 | Demoted |
| F11 | 6 distinct error response shapes | 0 | 1 (per-endpoint normalizer) | 1 | 0 | Demoted (cosmetic) |
| F12 | Casing inconsistencies | 0 | 1 | 0 | 0 | Demoted (cosmetic) |
| F13 | `verification_triggered` missing from GET | 0 | 1 (lose retroactive debug) | 1 | 0 | Demoted |
| F14 | Silent default sentinels | 1 | 1 | 1 | 1 | Demoted (caught by `missing_fields`) |
| F15 | No sandbox deposit simulator | 1 | 2 (blocks one test path) | 2 | 4 | Folded into F1 |
| F16 | AIPrise provider URL leak | 0 (visible if you call legacy endpoint) | 1 (info disclosure) | 0 | 0 | Demoted (low value) |
| F17 | Internal `/api/...` route leaked in 404 path | 0 | 1 | 0 | 0 | Demoted (info disclosure, low value) |

## Why F1 was split

The original "F1: sandbox is broken end-to-end" lumped two independent problems together. User correctly asked for a split. Validating:

| Independence test | F1 (no VERIFIED path) | F2 (no fee profile) |
|---|---|---|
| **Root cause** | Verification provider (AIPrise) has no sandbox auto-approve hook wired up | Tenant `9cb8460e-…` has no pricing config for `usa-va-fiat-payout` × `WIRE` |
| **Layer** | KYC/KYB pipeline (Diameter/AIPrise integration) | Pricing service (fee profiles per client × product × rail) |
| **Fix owner** | Verification provider integration team | Customer-success / tenant-provisioning team |
| **Acceptance criteria** | Sandbox returns `VERIFIED` within X seconds OR provides a documented trigger | Tenant has a sane default fee profile for the documented happy-path flow |
| **Order of failure** | Hits the integrator at step 3 (verification poll) | Hits the integrator at step 7 (payout preview) — only IF they get past step 3 |

**The split holds.** They're additive blockers: an integrator who somehow worked around F1 would still hit F2 at the next step. Each warrants its own fix and its own BDD spec.

## Why F5 (OTP no-auth) made Top 5 despite low "hours_to_self_diagnose"

Most findings are graded on the hours an integrator wastes. Security flaws are graded differently:

- The integrator might **never discover** F5 — it just works for them.
- The harm is to the **client** (whose `client_uuid` leaks → whose email gets spammed) and to **Kira's reputation** (CVE-track if disclosed externally).
- Severity comes from blast radius (anyone with a leaked `client_uuid` can attack) × silent-vulnerability (no error, no log signal until users complain about spam).
- Security multiplier applied; finding promoted.

## Why F6 (rejection-reason webhook-only) was demoted

It's a real pain — but:
- Recoverable: integrator can re-trigger by re-submitting the same payload
- Not silent: status clearly reads `REJECTED`
- Workaround exists: support ticket
- Blast radius limited to UX/support cost, not to data integrity or security

In a Top-10 list it would make the cut. In a Top-5 with three silent-corruption findings competing, it doesn't.

## Why the base-URL trap was demoted

It looks bad in the moment (the `.env` shipped to the integrator is wrong), but:
- One-time pain — happens on the first call, never again
- Loud failure (403 with explicit "Missing Authentication Token") — visible immediately
- Workaround obvious once you've debugged it (1–2 hour cost max)
- Cosmetic compared to silent data corruption

Listed in README's secondary findings because it's annoying enough to mention but doesn't move the metric the brief ladders to (time-to-first-API-call: this is the *first* API call, so it does add latency, but trivially recoverable).

## Final Top 5 (locked)

1. **F1 — Sandbox cannot reach VERIFIED status** (sandbox-provisioning blocker, blocks 100% of downstream)
2. **F2 — Missing fee profile blocks payout pricing** (tenant-config blocker, blocks the documented happy-path payout)
3. **F3 — Idempotency contract silently violated** (silent data corruption, hardest to diagnose)
4. **F4 — Duplicate recipient detection broken** (silent reconciliation rot, possible double-payouts in prod)
5. **F5 — OTP endpoint accepts no authentication** (critical security flaw, spam/enumeration vector)
