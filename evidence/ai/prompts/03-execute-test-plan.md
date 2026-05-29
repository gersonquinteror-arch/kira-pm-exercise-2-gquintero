# Prompt 03 — Execute Test Plan (Phase 4)

**User's verbatim message:**

> Yes, now I want to start executing this test plan against the sandbox.

## How Claude approached it

Twenty-two curl commands, executed in priority order from the test plan. Every request/response pair saved to `evidence/raw/<test_id>_<short_name>.json`. Each test result was annotated with a finding-level observation:

- **Authentication phase (T0.1–T0.6):** 5 findings — base URL trap, leaked Cognito URL on 500, leaked Pydantic regex, UUID v4 enforcement, 4 distinct error response shapes.
- **User creation phase (T1.1–T1.5):** 5 findings — silent defaults, undocumented `eligible_products`/`missing_fields`, idempotency contract broken, `verification_triggered` lost on GET, contradiction between published required fields vs API-reported required fields.
- **Verification phase (T3.*):** 4 findings — sandbox auto-approval is false, individual auto-rejects with no reason, AIPrise provider leak, status/verification_status casing+value mismatch.
- **Resource creation (T6a.*):** 3 findings — recipient creation not gated on verification, PostgreSQL date format leak, duplicate detection broken.
- **Quotations + payouts (Q1–Q4, T6b–T6c):** 4 findings — docs example fails, account_type enum wrong, no fee profile, 404 path leaks internal route.
- **OTP (OTP1):** 1 finding — endpoint accepts no auth headers.
- **Endpoint probing (P1–P5):** 2 findings — list endpoint shape inconsistency, AWS API Gateway 403-with-hash on unknown paths.

Total: ~25 distinct findings across 36 evidence files.

## Why this phase was AI-driven, not just AI-narrated

The test execution itself is shell commands — easy to automate. The value of the AI in this phase was:

1. **Recognizing findings in flight.** Each tool result was scanned for "does this match the docs?" — most findings (e.g., 6 error response shapes, casing mismatches, broken idempotency) only emerge when you compare actual response against what the spec promised in a different section.
2. **Re-planning when blocked.** When Step 5 (deposit simulation) had no documented trigger, Claude pivoted to: (a) probe 5 plausible endpoint paths, (b) confirm "no path" rather than give up, (c) move on to OTP and payout-error testing instead of stalling.
3. **Aborting cheap experiments fast.** The OTP probe initially hung on a 151s timeout; Claude immediately retried with `--max-time 10` rather than waiting again.

## Subsequent user direction

After this phase, the user asked Claude to:
> "Please review all findings again and validate the Top 5 based on customer impact and integration severity."
> "Split F1 into two separate findings: sandbox verification path missing + missing fee profile."
> "Save this conversation, the test plan, and all AI-generated analysis under evidence/ai/."

That triggered Phase 5 (this document, plus the README and `.feature` files).
