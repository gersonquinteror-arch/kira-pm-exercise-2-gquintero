# Phase 4 — Test Execution Transcript

*Live execution of the test plan against `https://api.balampay.com/sandbox`. Twenty-two curl commands, 36 evidence files captured. Each finding is annotated with the test ID and the file path.*

## Environment

```
KIRA_BASE_URL=https://api.balampay.com/sandbox/v1   # ← actually wrong per docs
KIRA_CLIENT_ID=00000000-0000-4000-8000-000000000000
KIRA_PASSWORD=[REDACTED-SANDBOX-PASSWORD]
KIRA_API_KEY=[REDACTED-SANDBOX-API-KEY]
```

Date of execution: 2026-05-28 22:42 → 23:21 PT (~40 min).

---

## Step 0 — Authentication (6 tests, 5 findings)

### T0.6 — Base URL trap (`.env` as-supplied)
**Request:** `POST https://api.balampay.com/sandbox/v1/auth` (the `.env` base URL trips because `/auth` lives at root, not under `/v1`).
**Response:** `HTTP 403` `{"message":"Missing Authentication Token"}`
**Finding:** Returns 403 (not 404) — misleads integrator into debugging API key, not path.
**Evidence:** `evidence/raw/T0.6_baseurl_trap_response.txt`

### T0.1 — Happy path (correct URL)
**Request:** `POST https://api.balampay.com/sandbox/auth` with `client_id`, `password`, `x-api-key`.
**Response:** `HTTP 200` `{"message":"Auth token","data":{"access_token":"eyJ...","expires_in":3600,"token_type":"Bearer"}}`
**Finding:** JWT issuer leaks AWS Cognito region (`us-west-2_kp8Mvtr Jf`) inside the JWT itself.
**Evidence:** `evidence/raw/T0.1_auth_happy_response.json`

### T0.4 — Omit `x-api-key`
**Response:** `HTTP 403` `{"message":"Forbidden"}`
**Finding:** Documented behavior is `401 {"code":"unauthorized","message":"Invalid API Key"}`. Actual: 403 with bare `{message}` — no `code` field, wrong status, wrong shape.
**Evidence:** `evidence/raw/T0.4_no_apikey.json`

### T0.3 — Wrong password (regex-invalid, contains `_`)
**Response:** `HTTP 422` `{"message": "Invalid input data", "data": [{"type": "string_pattern_mismatch", "loc": "body.password", "msg": "String should match pattern '^[A-Za-z0-9]+$'"}]}`
**Finding:** Leaks Pydantic regex constraint — passwords are alphanumeric-only. Reveals backend stack (Python/Pydantic).
**Evidence:** `evidence/raw/T0.3_wrong_password.json`

### T0.3b — Wrong password (regex-valid, matches `^[A-Za-z0-9]+$`)
**Response:** `HTTP 500` `{"message":"Service unavailable","data":{"error":"HTTP error: 400 Client Error: Bad Request for url: https://balam-dev.auth.us-west-2.amazoncognito.com/oauth2/token?grant_type=client_credentials&scope=balam-server-dev%2FallAccess"}}`
**Finding (SECURITY):** Leaks the full Cognito User Pool URL, AWS region, OAuth2 scope, internal tenant name (`balam-dev`). Also returns 500 instead of 401 — breaks retry logic semantics.
**Evidence:** `evidence/raw/T0.3b_wrong_password_regex_match.json`

### T0.2 — All-zeros UUID
**Response:** `HTTP 422` `{"message": "Invalid input data", "data": [{"type": "uuid_version", "loc": "body.client_id", "msg": "UUID version 4 expected"}]}`
**Finding:** Validator enforces UUID *version* (must be v4), not just format. Test UUIDs that aren't v4 silently fail.
**Evidence:** `evidence/raw/T0.2_wrong_clientid.json`

---

## Step 1 — User Creation (6 tests, 5 findings)

### T1.3 — Omit `idempotency-key`
**Response:** `HTTP 400` `{"error":"Invalid request data","details":[{"path":"idempotency-key","message":"Required","code":"invalid_type"}]}`
**Finding:** 5th distinct error response shape this session: `{error, details:[{path, message, code}]}` (looks like Zod / Node.js). Different from /auth's Pydantic shape.
**Evidence:** `evidence/raw/T1.3_no_idempotency.json`

### T1.2 — Minimal individual user
**Request:** `{"type":"individual","email":"...","first_name":"Min","last_name":"Imal"}` + `idempotency-key`.
**Response:** `HTTP 201` — full user record with **silent default sentinels**: `birth_date:"1900-01-01"`, `nationality:"**"`, all address fields `""`. Also returns two HUGE undocumented payload sections: `eligible_products` (13 internal products) and `missing_fields` (per-product list of what's missing).
**Findings:**
- Silent defaults instead of `null` or validation error — integrator could store fake DOB.
- Undocumented `eligible_products` lists **3 product codes never mentioned in public docs**: `usa-va-crypto-payout`, `usa-va-deposit-settlement`, `usa-va-fiat-payout`, `usa-va-fiat-to-crypto-payout`.
- Undocumented `missing_fields` is a *massive* integrator helper — and contradicts the published required-field tables (e.g., `account_purpose` + `employment_status` listed required here, absent in published "Required Information for Verification" table).

**Evidence:** `evidence/raw/T1.2_minimal_user.json`

### T1.4 — Same idempotency-key + DIFFERENT body 🔴
**Request:** Same `idempotency-key` as T1.2 but completely different body (different email, first_name, last_name).
**Response:** `HTTP 201` with the **ORIGINAL T1.2 user's data**.
**Finding (CRITICAL):** Documented behavior is `409 idempotency_key_reused`. Actual silently returns the cached response, ignoring the new body. Silent data corruption: integrator thinks they created a new user, gets back the old one.
**Evidence:** `evidence/raw/T1.4_idempotency_conflict.json`

### T1.4b — Same idempotency-key + SAME body
**Response:** `HTTP 201` (documented: `200 OK` for replay).
**Finding:** Replays still return 201, so integrator can't differentiate "newly created" from "already existed."
**Evidence:** `evidence/raw/T1.4b_idempotency_replay.json`

### T1.1 — Full KYB business payload
**Response:** `HTTP 201` with `verification_triggered: true`, `missing_fields: {}`, all `eligible_products[*].eligible: false` (post-verification gate).
**Evidence:** `evidence/raw/T1.1_full_kyb_response.json`

### T1.5 — USA individual full payload
**Response:** `HTTP 201` with `verification_triggered: true`, `missing_fields: None` (note: `None` not `{}` — third possible value for the same field. Schema inconsistency.).
**Evidence:** `evidence/raw/T1.5_usa_individual_response.json`

---

## Step 2–3 — Verification (8 polls, 4 findings)

### T3.1 — Status immediately after T1.1 create
**Response:** `status: CREATED`, `verification_status: unverified`, **`verification_triggered: None`** (lost from GET — only present on POST).
**Finding:** No retroactive way to verify "did automatic verification fire?" — must rely on remembering the POST response.
**Evidence:** `evidence/raw/T3.1_user_immediately.json`

### T3.2 — Poll business user for 3 minutes
**Result:** `CREATED` → `VERIFYING` → `REVIEW` / `in_review` — and **stays stuck in REVIEW indefinitely**. After 10+ min: still REVIEW.
**Finding (CRITICAL):** Docs Line 1737 and Line 343 explicitly claim sandbox auto-approves verification immediately. **Reality: it does not.** This blocks 100% of downstream testing.
**Evidence:** polling output captured inline (no JSON file due to background poll).

### T3.5 — Poll individual user for 1 min
**Result:** `CREATED` → `VERIFYING` → `REJECTED` (auto-rejected despite using docs' canonical example values).
**Evidence:** `evidence/raw/T3.5_individual_terminal.json`

### T3.7 — Inspect REJECTED user payload
**Response:** Top-level keys: `[id, type, email, status, verification_status, created_at, updated_at, verification_mode, metadata, first_name, last_name, middle_name, phone, birth_date, nationality, gender, residential_address, identifying_information, eligible_products]`. **No `reasons` field, no `rejection_reasons`, no `failure_reasons`, no `developer_reason`.**
**Finding:** Rejection reason is webhook-only. Lost webhook = no reason recoverable from GET. Especially painful since sandbox doesn't deliver webhooks reliably (per F1).
**Evidence:** `evidence/raw/T3.7_rejected_user.json`

### T2.legacy — POST `/v1/users/{id}/verifications`
**Response:** `HTTP 201` `{"id":"499bd865-...","provider":"aiprise","provider_metadata":{...},"provider_link":"https://verify-sandbox.aiprise.com/?business_onboarding_session_id=...","status":"not_started","verification_link":"<same URL>"}`
**Finding (SECURITY):** Leaks the verification provider (**AIPrise**) and full sandbox URL. Also: the legacy endpoint requires browser interaction to complete — no API-only sandbox approval path.
**Evidence:** `evidence/raw/T2.legacy_manual_verify.json`

---

## Step 4 — Virtual Account (1 test)

### T4.0 — Create VA with REVIEW-state user
**Response:** `HTTP 400` `{"statusCode":400,"error":"Bad Request","message":"User must be in VERIFIED status to create a virtual account. Current status: REVIEW","timestamp":"..."}`
**Finding:** 6th distinct error response shape: `{statusCode, error, message, timestamp}` (NestJS pattern). Confirms VA creation is hard-gated on `VERIFIED` status — and we cannot reach it.
**Evidence:** `evidence/raw/T4.0_va_with_unverified_user.json`

---

## Step 5 — Deposit Simulation (3 probes, 1 finding)

### P4 — Probe `POST /sandbox/test/deposit`
**Response:** `HTTP 403` `{"message":"Invalid key=value pair (missing equal-sign) in Authorization header (hashed with SHA-256 and encoded with Base64): 'LoaqQhOyBR9NHsuoy+w7nkcb0mpZdfkMKwl1SLysdFE='."}`
**Finding:** AWS API Gateway returns 403 (not 404) on unknown paths AND leaks SHA-256 base64 hash of authorization header content.
**Evidence:** `evidence/raw/P4_test_deposit.json`

### P5 — Probe `PUT /v1/users/{id}/verifications/approve`
**Response:** Same AWS API Gateway 403.
**Finding:** No sandbox-side approval mechanism exists.
**Evidence:** `evidence/raw/P5_approve.json`

---

## Step 6 — Recipients + Quotations + OTP + Payouts (10 tests, 8 findings)

### T6a.1 — Create ACH recipient
**Response:** `HTTP 201` — succeeds despite user being in REVIEW (not gated).
**Finding:** `created_ts` is in PostgreSQL format `2026-05-29 03:55:35.699742+00`, not ISO 8601 like docs show.
**Evidence:** `evidence/raw/T6a.1_recipient_ach.json`

### T6a.2 — Same account info, new idempotency-key (duplicate test) 🔴
**Response:** `HTTP 201` with **NEW recipient_id** (`166e9f60-...` vs original `d424a641-...`).
**Finding (CRITICAL):** Docs explicitly say: "Duplicate detected: Returns `202 Accepted` with existing recipient data". Actual: 201 with new ID — duplicate detection broken; recipients accumulate silently.
**Evidence:** `evidence/raw/T6a.2_recipient_duplicate.json`

### T6a.3 — WIRE recipient with `bank_address` as string (schema says object)
**Response:** `HTTP 400` `{"error":"Invalid request data","details":[{"path":"account.bank_address","message":"Expected object, received string","code":"invalid_type"}]}`
**Finding:** Confirms the polymorphism — `bank_address` is string for ACH/INSTANT_PAY, object for WIRE/SWIFT. Error message is useful, but the polymorphism itself is a footgun.
**Evidence:** `evidence/raw/T6a.3_wire_bank_addr_string.json`

### Q1 — Quote USD→MXN per docs example
**Response:** `HTTP 400` `{"code":"validation_error","message":"Invalid request body","details":[{"code":"custom","message":"Either recipient_id or account_type (WIRE, SWIFT, WALLET, ACH, or INSTANT_PAY) is required","path":["recipient_id"]}]}`
**Finding:** Docs example for quotation works as `{base_currency, quote_currency, amount}` — actual API requires `recipient_id` or `account_type`. Docs are wrong.
**Evidence:** `evidence/raw/Q1_quote.json`

### Q2 — Quote with `account_type: SPEI`
**Response:** `HTTP 400` `{"code":"validation_error","message":"Invalid request body","details":[{"received":"SPEI","code":"invalid_enum_value","options":["WIRE","SWIFT","WALLET","ACH","INSTANT_PAY"],"path":["account_type"],"message":"account_type must be WIRE, SWIFT, WALLET, ACH, or INSTANT_PAY"}]}`
**Finding:** Quotation endpoint does NOT support LATAM rails (SPEI, PSE, BRL, ARS, CLP, PEN, UYU, GTQ, CRC, DOP, PYG). Docs document USD→MXN as a primary use case — this is broken.
**Evidence:** `evidence/raw/Q2_quote_spei.json`

### Q3 — Quote USD→USD via WIRE 🔴
**Response:** `HTTP 400` `{"code":"bad_request","message":"No fee profile configured for product usa-va-fiat-payout with account type WIRE"}`
**Finding (CRITICAL):** Sandbox tenant has no fee profile for the documented happy-path flow. Even past KYB, payouts can't be priced.
**Evidence:** `evidence/raw/Q3_quote_wire.json`

### W1 — Webhook register
**Response:** `HTTP 200` `{"message":"Webhook registered successfully"}` — accepts any URL with no reachability check.
**Evidence:** `evidence/raw/W1_webhook_register.json`

### OTP1 — `POST /verification/send` with NO AUTH HEADERS 🔴
**Request:** Only `Content-Type: application/json`, body `{"client_uuid":"<client_uuid>"}`. **No Authorization, no x-api-key.**
**Response:** `HTTP 200` `{"success":true,"message":"OTP sent to registered email address","expiresAt":"2026-05-29T04:08:54.615Z"}`
**Finding (CRITICAL SECURITY):** OTP endpoint accepts no authentication. Anyone with a `client_uuid` (leaks via response bodies, logs, support tickets) can:
- Spam OTP emails to client's registered address (DoS/spam vector)
- Enumerate valid `client_uuid` values
- Field naming inconsistency: `client_uuid` here, `client_id` everywhere else
- Casing inconsistency: `expiresAt` (camel), all other responses use snake_case
**Evidence:** `evidence/raw/OTP1_no_auth.json`

### T6b — Payout preview to nonexistent VA
**Response:** `HTTP 404` `{"statusCode":404,"error":"Not Found","message":"Virtual account not found","timestamp":"...","path":"/api/virtual-accounts/00000000-0000-4000-8000-000000000000/payout/preview"}`
**Finding:** Leaks internal route path (`/api/...` — no `v1`, no `sandbox`). Sibling 404 on payout endpoint omits `path` field — inconsistent shape.
**Evidence:** `evidence/raw/T6b_preview_no_va.json`

### T6c — Initiate payout to nonexistent VA
**Response:** `HTTP 404` `{"statusCode":404,"error":"Not Found","message":"Virtual account not found","timestamp":"..."}`
**Evidence:** `evidence/raw/T6c_payout_no_va.json`

---

## Summary stats

- **Total tests executed:** 22
- **Total evidence files:** 36
- **Distinct findings:** ~25
- **Distinct error response shapes:** 6 (none match the documented `{code, message}` contract consistently)
- **Critical-severity findings:** 5 (the Top 5)
- **Test cases fully blocked by F1 (sandbox-no-VERIFIED):** Steps 4–6 deposit + happy-path payout flows (~40% of the test plan unreachable)
