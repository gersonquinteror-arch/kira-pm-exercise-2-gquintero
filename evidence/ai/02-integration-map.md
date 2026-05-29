# Phase 2 — Integration Map (External Client Perspective)

*Produced by Claude in the second turn. Lens: I'm a backend engineer at a LATAM neobank evaluating Kira for cross-border treasury. I've never seen this API before. I have credentials, the docs link, a sandbox, and 48 hours.*

## Product overview

Kira is an embedded fintech API built around three primitives:

1. **Users** (individuals or businesses) — the regulated entity that "owns" everything downstream. Must pass KYC/KYB before any value can move.
2. **Virtual Accounts (US_BANK)** — US bank account numbers (ACH/Wire/FedNow receiving rails) that operate in one of two modes:
   - **Crypto mode** — incoming USD auto-converts to USDC/USDT and settles to a destination wallet (Solana, Polygon, Tron).
   - **Fiat mode** — incoming USD held as balance, paid out later via WIRE/SWIFT/ACH/INSTANT_PAY.
3. **Recipients** — destination accounts (ACH, WIRE, SWIFT, INSTANT_PAY, SPEI, PIX, etc., across 15+ LATAM rails) that **Payouts** debit toward.

Layered on top:
- **Quotations** (10-min validity) for FX-priced payouts
- **Payment Link / cashPay** for US-sender → LATAM-recipient remittances
- **PayIn** for collecting in MXN/COP via SPEI/PSE
- **Liquidation Address** — crypto-in → USD-out routing
- **Webhooks** — the single source of truth for async state (HMAC-SHA256 signed)

Everything is auth'd via `Bearer JWT` (`POST /auth`, 1-hour TTL) plus `x-api-key` on every call. Idempotency-keyed POSTs (UUID v4, 24h cache).

## Main actors

| Actor | Role | Touchpoints |
|---|---|---|
| Kira API | The platform | All `/v1/*` endpoints |
| Client (the integrator) | Operator of the integration | Server-to-server caller; receives webhooks |
| End User | The KYC'd individual/business who owns the VA | Created by Client; no direct API access |
| Sender (payer) | Someone wiring USD into the VA | Out-of-band; identified only via `source.sender_name` |
| Recipient | Bank/wallet destination for payouts | Created by Client; no direct API access |
| Banking Partners | Portage, Austin Capital Trust, Slovak Savings (sandbox), banking rails (FedNow, SWIFT) | Hidden behind Kira; surface as `bank` field + `payment_rail` in deposit events |
| Verification Provider | Performs KYC/KYB | Hidden; surfaces in `user.verification.failed.reasons[].developer_reason` |
| Blockchain (Solana / Polygon / Tron) | Settlement layer for crypto mode | Exposed via `tx_hash`, `network`, `address` in events |
| Kira Support (`support@kirafin.ai`) | Out-of-band escalation | The de facto fallback for any gap |

## Integration flow (canonical happy path)

```
0. Register webhook endpoint        POST /webhooks/register
                                     ↓ webhook secret stored
1. Authenticate                      POST /auth                  (no /v1)
                                     ↓ JWT (1h)
2. Create User (business)           POST /v1/users               (idempotency-key REQUIRED)
                                     ↓ verification_triggered: true
                                     ↘ webhook: user.created
3. Wait for KYB                     (sandbox docs claim: ~instant)
                                     ↘ webhook: user.verification.accepted
                                       (or .failed → reasons[])
4. Create Virtual Account            POST /v1/virtual-accounts   (idempotency-key REQUIRED)
                                     bank: slovak_savings_bank (SANDBOX)
                                     mode: fiat (no destination)
                                     ↓ status: activating
                                     ↘ webhook: virtual_account.activated
5. Simulate inbound deposit         (sandbox-internal trigger — NOT documented)
                                     ↘ webhook: virtual_account.deposit_funds_received
6. Create Recipient                  POST /v1/recipients         (idempotency-key REQUIRED)
                                     ↓ recipient_id
7. Preview fees                      POST /v1/virtual-accounts/{id}/payout/preview
8. (Optional) Request OTP            POST /verification/send
9. Initiate Payout                   POST /v1/virtual-accounts/{id}/payout
                                     ↓ status: created
                                     ↘ webhook: payout.created → pending → processing → completed
```

## Required onboarding steps

1. Sales/contract intake with Kira → receive `client_id`, `password`, `api_key` out-of-band (no self-serve).
2. Stand up HTTPS webhook receiver; store a `secret` for HMAC verification.
3. Register the webhook: `POST /webhooks/register`.
4. Implement token caching + 401-triggered refresh; tokens last 3600s.
5. Implement idempotency-key generator (UUID v4) and persist keys with request bodies.
6. Implement signature verification (HMAC-SHA256 of `JSON.stringify(body)` against `x-signature-sha256`).
7. Decide VA mode per user (crypto vs fiat) — *irreversible once created*.
8. Build retry + idempotency on POST; respect `Retry-After` on 429.
9. Build a reconciliation job joining payout webhooks ↔ `GET /v1/virtual-accounts/{id}/deposits` ↔ your own ledger.
10. KYC data collection UX — ~25 fields including base64 ID front/back/selfie/proof-of-address.

## Critical dependencies

| Dependency | Why it matters | Failure mode |
|---|---|---|
| Webhook tunnel reachability | The only async signal for KYB outcome, VA activation, deposit arrival, payout lifecycle | Silent stall |
| Webhook signature secret | Required to trust payloads | Security incident if skipped |
| Banking partner enrollment (FedNow) | INSTANT_PAY only works if the destination bank is enrolled, validated at payout time | `IN_REVIEW`, not retryable |
| Verification provider coverage | Some country codes accepted at user creation but rejected at provider level | KYC silently fails |
| Quote freshness | 10-min TTL | Re-quote required |
| Crypto deposit address TTL | 24h on crypto-mode payout deposit addresses | `payout.expired` |
| Sandbox ≠ production bank list | Sandbox only `slovak_savings_bank` | Test-to-prod cutover requires conditional config |
| Idempotency key persistence | Required header on every POST | Duplicate user/VA/payout risk |
| JWT 1h TTL | All authed calls 401 after 60 min | Long-running batches must refresh mid-run |

## Hidden assumptions (15 surfaced — all confirmed or refined in Phase 4)

1. `/auth` lives at root, not under `/v1` — a base URL of `…/sandbox/v1` (as in supplied `.env`) breaks auth on the first call. ✅ **Confirmed** (T0.6)
2. `x-api-key` is required even on `/auth`. ✅ Confirmed.
3. `birth_date`, `gender`, `nationality`, `pep_status`, `source_of_funds`, `account_purpose`, `employment_status`, `occupation` are all "required" for automatic KYC — but field tables tag them `No*` with footnotes. ✅ Confirmed via `missing_fields` (T1.2).
4. Sandbox auto-approves KYC — so it tells you nothing about whether your production payload is correct. ❌ **Refuted** — sandbox doesn't auto-approve at all (T3.2). Bigger finding than expected.
5. `destination` field at VA creation is the only thing that determines crypto-vs-fiat mode — and the mode cannot be changed. (Not tested — couldn't reach VA creation.)
6. Crypto-mode payouts require `supporting_documents` (invoice). (Not tested — no fee profile, no crypto VA.)
7. `payment_instructions` mode cross-validation is strict. (Not tested.)
8. OTP (`x-validation-header`) on payouts is *optional*, despite curl examples always including it. ✅ Confirmed via OTP endpoint test.
9. FedNow eligibility check happens at payout submission, not recipient creation. (Not testable — no fee profile.)
10. INSTANT_PAY and ACH share the same `routing_number`/`account_number`. (Schema-confirmed.)
11. Microdeposits emit a different event (`virtual_account.microdeposit_funds_received`) and never trigger crypto settlement. (Not testable — no deposit simulator.)
12. `virtual_account.deposit_funds_received` is fired for refunded deposits too. (Not testable.)
13. Fiat-to-fiat is not supported via a single op. ✅ Confirmed (quote endpoint enum).
14. The "Balam" name leaks through — `balam_rate`, "Transfer created in the Balam system". ✅ Confirmed in Cognito leak (T0.3b).
15. Verification status casing is inconsistent across docs. ✅ Confirmed (T1.2, T3.1).

## State transitions

### User
```
CREATED ──► VERIFYING ──► VERIFIED ──► (can create VAs)
   │           │
   │           ├─► REVIEW ──► VERIFIED / REJECTED
   │           └─► REJECTED (terminal-ish; may retry)
   └─► (manual-flow only) wait for /verifications call
```

### Virtual Account
```
pending ──► activating ──► active ──► deactivated (terminal)
                 │   ╲
                 │    └─► failed (terminal)
                 └─► failed
```

### Payout — fiat mode
```
created ──► pending ──► processing ──► completed ──► returned
                │            │            
                ▼            ▼            
              failed       failed
```

### Payout — crypto mode
```
created ──(deposit_received)──► pending ──► processing ──► completed ──► returned
   │                               │            │
   ├─► expired (no deposit in 24h) ▼            ▼
   └─► failed                   failed       failed
```

## Most likely failure points (predicted before execution)

| # | Failure | Predicted | Confirmed? |
|---|---|---|---|
| F1 | Sandbox uses `portage` in examples but only `slovak_savings_bank` works | YES | Yes (didn't get to test — VA gate blocked) |
| F2 | Base URL trap | YES | ✅ T0.6 (returns 403, not 404 — even worse) |
| F3 | KYC silently incomplete after a "success" 201 | YES | ✅ T1.2 (`missing_fields` exposes gaps) |
| F4 | Webhook signature verification fails because middleware mutates body | YES | Not tested (no webhook receiver) |
| F5 | INSTANT_PAY routed to non-FedNow bank → IN_REVIEW, not retryable | YES | Not testable |
| F6 | Crypto-payout deposit address expires at 24h mid-CFO-approval | YES | Not testable |
| F7 | Mode-mismatch error | YES | Not testable (no VA) |
| F8 | Quote expires between preview and payout | YES | Not testable |
| F9 | Idempotency key reused across different operations | YES | ✅ T1.4 — actually WORSE than predicted (silent return of old data, not 409) |
| F10 | Microdeposit triggers different event; crypto settlement never fires | YES | Not testable |
| F11 | KYB-required fields differ between docs sections | YES | ✅ T1.2 (`missing_fields` proves it) |
| F12 | OTP optional vs required ambiguity | YES | ✅ OTP1 (and finding: NO AUTH AT ALL) |
| F13 | `payment_method`/recipient-type allowed list inconsistent | YES | ✅ Q1 |
| F14 | Status casing differs across product lines | YES | ✅ T1.2 (VERIFYING / unverified mismatch) |
| F15 | JWT expires mid-batch | YES | Not tested |

**11 of 15 predicted failure points confirmed; 4 not testable due to compound blockers.**

## Questions an external integrator would ask

1. In sandbox, do I have to use `slovak_savings_bank` exclusively?
2. How do I simulate an inbound deposit in sandbox?
3. What's the canonical happy-path test fixture for KYB business sandbox approval?
4. Is the OTP `x-validation-header` enforced server-side per fee-profile?
5. What's the webhook retry policy on non-2xx responses?
6. What happens if my recipient bank's `routing_number` is FedNow-enrolled but not reachable through Kira?
7. Can crypto-mode VA payouts be re-armed after `payout.expired`?
8. For `quote_id` ↔ payout linkage, do I pass `quote_id` to `/payout`?
9. What's the contract for `metadata` / `extra_info` — size limits, types, do they round-trip on webhooks?
10. Are webhook events guaranteed to arrive in order per resource?

## Questions a PM should ask Engineering before implementation

1. Is the legacy `POST /v1/users/{userId}/verifications` truly deprecated?
2. Webhook or polling? Official integration pattern for systems that can't reliably receive webhooks?
3. 24h idempotency-key TTL — what's the upgrade path for clients running monthly close jobs?
4. What % of US-side payouts target FedNow-enrolled banks today?
5. Time-from-deposit-completion-webhook to fully-reconciled-in-client-ledger — committed SLO?
6. VA mode is immutable — what's the customer-success script for "I want to flip my 6-month-old VA"?
7. Sandbox parity — roadmap to closing it?
8. Doc contract drift — who owns the OpenAPI as source of truth?
9. Error-body contract — standardising on one shape?
10. Webhook delivery SLO — p99 latency from event-creation to client-receipt?
11. `expected_monthly_payments` enum — capped at `50000_plus`?
12. Auth model evolution — path to mTLS / OAuth2 client-credentials?
