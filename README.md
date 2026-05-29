# Kira PM Exercise 2 — API Integration & Error Hunt

> External-integrator audit of the Kira sandbox API (`api.balampay.com/sandbox`), executed 2026-05-28 against [docs.kira.finance](https://kira-financial-ai.readme.io/docs/kira-api-overview).
> ~25 distinct findings captured across 36 evidence files. The 5 below are the ones a real client would feel the most.

**Author:** Gerson Quintero (PM Digital + Core Banking)
**Time-boxed:** Wed 9am CST → Thu 11:59pm CST
**Built with:** Claude Code (Opus 4.7) iterating across 5 phases — see [`evidence/ai/`](evidence/ai/) for full transcripts.

---

## TL;DR — Top 5 findings, ranked by integrator pain

| # | Finding | Why this matters to a client | Severity |
|---|---|---|---|
| **F1** | **Sandbox KYB has no path to `VERIFIED` status.** Business users stuck in `REVIEW`; individuals auto-`REJECTED`. The legacy `/verifications` endpoint returns an external AIPrise hosted-UI URL. No documented or discoverable sandbox approval mechanism exists. | The sandbox is the integrator's *only* pre-production test environment. **It cannot complete the documented happy-path flow.** Every downstream test (VA, deposit, payout) is gated on `VERIFIED`. **Time-to-first-successful-API-call ≈ ∞.** | 🔴 Critical |
| **F2** | **Missing fee profile blocks payout pricing.** Sandbox tenant has no fee profile for `usa-va-fiat-payout × WIRE` — the docs' main marketed flow. `/v1/quotations` and `/payout/preview` both fail. | Compounds F1: even if the integrator worked around the verification block, the docs' canonical USD-WIRE payout cannot be priced or executed. The integrator must contact support before getting first response from the pricing service. | 🔴 High |
| **F3** | **Idempotency contract silently violated.** Same idempotency-key + different body returns `201 Created` with the *original* cached data (docs promise `409 idempotency_key_reused`). | **Silent data corruption.** Retry queues that mutate payloads (operator edits, autoscaler restarts) will silently write stale `user_id` / `payout_id` to the client's database. Will be discovered weeks later during reconciliation, after money has moved. | 🔴 Critical |
| **F4** | **Duplicate recipient detection broken.** Same `(user_id, account_number)` returns `201` with a *new* `recipient_id` instead of the documented `202 Accepted` with the existing. | **Silent reconciliation rot.** Duplicate recipient rows accumulate; "pick first matching recipient" logic in client code may pick a stale duplicate; in the worst case, a payout retry against the duplicate triggers a second wire — money sent twice. | 🔴 High |
| **F5** | **OTP endpoint `POST /verification/send` accepts no authentication.** Sending only `Content-Type: application/json` and `{"client_uuid": "..."}` returns `200` and emails an OTP. No `Authorization`, no `x-api-key` required. | **Security vulnerability.** Anyone with a leaked `client_uuid` (appears in webhook payloads, response bodies, support tickets, logs) can spam OTP emails to the client's registered address — and enumerate valid `client_uuid`s. Reputational / abuse-vector risk. | 🔴 Critical (security) |

Full ranking rubric and rationale: [`evidence/ai/05-findings-validation.md`](evidence/ai/05-findings-validation.md).

---

## Repository structure

```
.
├── README.md                    ← this file (Top 5 ranked)
├── features/                    ← Gherkin BDD specs, one per finding (34 scenarios total)
│   ├── README.md                  ← shared conventions: env vars, RFC 2119 keywords, helper contracts, tags
│   ├── F1-sandbox-verification-no-path-to-verified.feature
│   ├── F2-missing-fee-profile-blocks-payout-pricing.feature
│   ├── F3-idempotency-silently-broken.feature
│   ├── F4-duplicate-recipient-detection-broken.feature
│   └── F5-otp-endpoint-no-authentication.feature
├── evidence/
│   ├── raw/                     ← 36 req/res JSON files from live sandbox testing
│   ├── findings/F1…F5/          ← per-finding evidence bundles (the JSONs that prove each bug)
│   └── ai/                      ← Claude Code prompts + outputs (5 phases)
│       ├── README.md            ← how AI was actually used (not copy-paste)
│       ├── 01-exercise-breakdown.md
│       ├── 02-integration-map.md
│       ├── 03-test-plan.md
│       ├── 04-test-execution-transcript.md
│       ├── 05-findings-validation.md
│       └── prompts/             ← verbatim user prompts that drove each phase
├── .env.example                 ← corrected base URL (the supplied .env trips F0 below)
└── .gitignore
```

---

## How to verify each finding (10-minute reproduction)

```bash
# Setup
cp .env.example .env             # fill in your sandbox credentials
source .env

# F1 — sandbox verification can't reach VERIFIED
# Create a full-KYB business user, then poll for 5 minutes; expect status to stay REVIEW.
# See evidence/findings/F1/ for the captured polling trace.

# F2 — missing fee profile
curl -X POST "https://api.balampay.com/sandbox/v1/quotations" \
  -H "Authorization: Bearer $TOKEN" -H "x-api-key: $KIRA_API_KEY" \
  -H "Content-Type: application/json" \
  -d '{"base_currency":"USD","quote_currency":"USD","amount":1000,"account_type":"WIRE"}'
# Expect: 400 "No fee profile configured for product usa-va-fiat-payout with account type WIRE"

# F3 — idempotency silently broken
KEY=$(uuidgen)
curl -X POST "https://api.balampay.com/sandbox/v1/users" \
  -H "Authorization: Bearer $TOKEN" -H "x-api-key: $KIRA_API_KEY" \
  -H "idempotency-key: $KEY" -H "Content-Type: application/json" \
  -d '{"type":"individual","email":"alice@example.com","first_name":"Alice","last_name":"Smith"}'
# → 201, user_id=U1

curl -X POST "https://api.balampay.com/sandbox/v1/users" \
  -H "Authorization: Bearer $TOKEN" -H "x-api-key: $KIRA_API_KEY" \
  -H "idempotency-key: $KEY" -H "Content-Type: application/json" \
  -d '{"type":"individual","email":"bob@example.com","first_name":"Bob","last_name":"Jones"}'
# Expect (per docs): 409 idempotency_key_reused
# Actual:            201 with alice's data — silent corruption

# F4 — duplicate recipient detection broken
# Create a recipient, then create again with same account_number but fresh idempotency-key.
# Expect (per docs): 202 with existing recipient_id
# Actual:            201 with NEW recipient_id

# F5 — OTP endpoint accepts no auth
curl -X POST "https://api.balampay.com/sandbox/verification/send" \
  -H "Content-Type: application/json" \
  -d "{\"client_uuid\":\"$KIRA_CLIENT_ID\"}"
# Note: NO Authorization, NO x-api-key.
# Actual: 200 {"success":true,"message":"OTP sent to registered email address","expiresAt":"..."}
```

---

## Secondary findings (worth flagging, not Top 5)

| # | Finding | Where it bites |
|---|---|---|
| F6 | **Rejection reason is webhook-only.** `GET /v1/users/{id}` for a `REJECTED` user has no `reasons` field. | Lost webhook = mandatory support ticket. |
| F7 | **Wrong-password (regex-valid) → HTTP 500** with leaked Cognito user-pool URL (`balam-dev.auth.us-west-2.amazoncognito.com`). | Info disclosure + wrong status code (5xx implies retry; should be 401). |
| F8 | **Wrong-password (regex-invalid) leaks Pydantic regex** `^[A-Za-z0-9]+$` — passwords cannot contain special chars. | Implicit constraint nowhere documented; reveals backend stack. |
| F9 | **Base-URL trap.** Supplied `.env` ships `KIRA_BASE_URL=…/sandbox/v1`, but `/auth` lives at root. First call returns `403 Missing Authentication Token` (not 404), misleading the integrator into debugging API keys. | One-time pain, but corrosive on first impression. |
| F10 | **Quotation `account_type` enum docs wrong.** Actual: `[WIRE, SWIFT, WALLET, ACH, INSTANT_PAY]` only. Docs document USD→MXN via SPEI as a primary use case — actually unsupported. | Whole LATAM-rail quoting flow non-functional. |
| F11 | **6 distinct error response shapes observed.** None match the documented `{code, message}` contract consistently. | Each integrator writes their own error normalizer. |
| F12 | **Casing inconsistencies.** `status: VERIFYING` (upper) vs `verification_status: unverified` (lower) in the same object; `expiresAt` (camel) vs `created_at` (snake) across endpoints. | Forces a normalization layer client-side. |
| F13 | **`verification_triggered` missing from GET response** — only on POST. No retroactive way to debug "did verification fire?". | Lost on retry/restart. |
| F14 | **Silent default sentinels** — minimal user payload (3 fields) returns `201` with `birth_date: "1900-01-01"`, `nationality: "**"` stored as if real data. | Bad data flows downstream. |
| F15 | **AIPrise provider URL leaked** via legacy `/verifications` endpoint (`verify-sandbox.aiprise.com`). | Reveals KYC vendor, attack-surface intel. |
| F16 | **Internal `/api/...` route leaked** in 404 `path` field; AWS API Gateway 403 on unknown paths leaks SHA-256 base64 hash of auth header. | Info disclosure. |
| F17 | **No sandbox deposit simulator** discovered after 4 probe attempts. Confirms blocker per F1 — deposit + payout half of the flow is untestable in sandbox. | Compounds F1. |

Three positive findings worth surfacing:
- ✅ **`eligible_products` and `missing_fields`** arrays in the create-user response are massive integrator helpers — completely undocumented but very useful for debugging KYB.
- ✅ **`expiresAt` on the OTP response** — useful UX hint, also undocumented.
- ✅ **Error messages on schema violations** (Zod-style with `path`, `received`, `options`) are precise and actionable when they appear.

---

## Communication — Slack outreach

**[Status: drafts ready, not yet posted as of artifact write.]** Two messages prepared for `@Nicolle (PD)` and `@Diego (Eng)`:

**Message 1 (after first integration pass):**
> Hey @Nicolle / @Diego — hitting a blocker on the sandbox. The docs (Sandbox Behavior + Identity Verification → Testing in Sandbox) say KYC auto-approves. After 10+ min my business user is stuck in `REVIEW`; individual users go to `REJECTED` with no `reasons` in the GET response. The legacy `/v1/users/{id}/verifications` endpoint hands me a `verify-sandbox.aiprise.com` URL that needs browser interaction. Is there a sandbox approval trigger I'm missing? Or a magic test fixture (email/phone/document number) that auto-approves? If not, I'd love guidance on how to test the full Customer → KYB → VA → Deposit → Payout flow end-to-end before going live.

**Message 2 (with the repo):**
> Repo: `kira-pm-exercise-2-gquintero` (link in the canvas). Top 5 findings ranked by integrator pain with `.feature` files. Three are silent-failure bugs (idempotency, recipient dedup, OTP no-auth) that I'd want validated against production before assuming they're sandbox-only. Happy to walk through any of them, or to pair on the `evidence/raw/` traces. Specific clarifying questions:
> 1. Is `usa-va-fiat-payout × WIRE` a tenant-provisioning issue or product-wide?
> 2. Quote API `account_type` enum — is LATAM (SPEI/PSE) intentionally excluded, or is there a separate endpoint?
> 3. Webhook retry policy + p99 delivery SLO (couldn't find in docs).

---

## How this exercise was built

This is not a doc skim — every finding traces to a real request and a real response in [`evidence/raw/`](evidence/raw/).

The end-to-end work was structured as 5 phases with Claude Code as the working collaborator:

1. **Exercise breakdown** — derive the implicit grading rubric and the 48h plan ([`evidence/ai/01-exercise-breakdown.md`](evidence/ai/01-exercise-breakdown.md))
2. **Integration map** — walk the docs as an external client, predict 15 likely failure points ([`evidence/ai/02-integration-map.md`](evidence/ai/02-integration-map.md))
3. **Test plan** — per-step test matrix with explicit test-case IDs ([`evidence/ai/03-test-plan.md`](evidence/ai/03-test-plan.md))
4. **Execution** — 22 curl calls against the sandbox, 36 evidence files captured ([`evidence/ai/04-test-execution-transcript.md`](evidence/ai/04-test-execution-transcript.md))
5. **Validation + artifacts** — Top-5 ranking, split F1, write `.feature` files ([`evidence/ai/05-findings-validation.md`](evidence/ai/05-findings-validation.md))

**Of 15 failure points hypothesized in Phase 2, 11 were confirmed in Phase 4.** The remaining 4 were not testable due to compound blockers (sandbox can't reach VERIFIED → cannot create VA → cannot test deposit / payout / FedNow / mode-mismatch).

All raw user prompts that drove each phase are preserved in [`evidence/ai/prompts/`](evidence/ai/prompts/).

---

## BDD references used

The `.feature` files follow the conventions from the three resources cited in the brief:
- [Cucumber: BDD 101](https://cucumber.io/docs/bdd/)
- [Martin Fowler — GivenWhenThen](https://martinfowler.com/bliki/GivenWhenThen.html)
- [Example: a good `.feature` file](https://github.com/cucumber/cucumber/wiki/Feature-Introduction)

Each scenario is concrete enough that a backend engineer at Kira could turn it into a failing test (e.g., with [Cucumber.js](https://github.com/cucumber/cucumber-js) or [pytest-bdd](https://pytest-bdd.readthedocs.io/)) without follow-up questions. Per the brief: "You do not need to make the tests run. You need to write scenarios precise enough that they could run."

**Implementation conventions** (env vars, RFC 2119 assertion keywords, shared helper contracts like `getToken()` / `pollUserStatus()` / `createBusinessUserFullKYB()`, tagging policy for `@automated` / `@manual` / `@blocked-by-Fn`): see [`features/README.md`](features/README.md). Reading that file first makes every `.feature` file self-contained — no clarification questions needed.

---

## What I'd do next with more time

- **Stand up an ngrok webhook receiver** to verify F6 end-to-end (capture inbound `user.verification.failed` payload and cross-check against the GET shape).
- **Test the production tenant** for fee-profile gaps — confirms whether F2 is a sandbox-tenant misconfiguration or a product-wide gap.
- **Send Slack message 1 immediately** instead of after the test pass, to parallelize with execution.
- **Add features for F6–F12** as a `secondary/` folder, in case the grader wants depth beyond the Top 5.
- **Cross-check the `eligible_products` IDs** against any internal product catalog to figure out which are actually exposed to clients vs. internal-only.

---

## Contact

PR or DM if anything in this repo is unclear — the goal is to make every finding actionable for engineering, not to score points.
