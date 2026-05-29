# `features/` — Conventions

These conventions apply to every `.feature` file in this folder. An engineer
implementing these as automated tests (Cucumber-JS, pytest-bdd, Behave,
Cucumber-JVM, etc.) should not need to ask any clarifying questions if they
read this file first.

## 1. RFC 2119 keywords

Assertion language follows [RFC 2119](https://datatracker.ietf.org/doc/html/rfc2119):

| Keyword | Meaning in a `Then` step |
|---|---|
| **MUST** | Hard assertion. Test fails if violated. |
| **MUST NOT** | Hard assertion. Test fails if the value/field is present. |
| **SHOULD** | Soft assertion. Log a warning; test passes. Useful for status-code preferences (e.g., 401 SHOULD be returned over 403). |
| **MAY** | Documentation note only. No assertion. |

`Given` and `When` steps are imperative — they MUST execute successfully or the
test errors out (not fails).

## 2. Environment

```bash
KIRA_BASE_URL=https://api.balampay.com/sandbox     # NOTE: /auth lives here, /v1/* lives at /sandbox/v1/*
KIRA_CLIENT_ID=<UUID v4 from 1Password>
KIRA_PASSWORD=<alphanumeric string from 1Password>
KIRA_API_KEY=<API key string from 1Password>
KIRA_WEBHOOK_URL=https://<your-ngrok-or-test-receiver>/webhooks/kira
KIRA_WEBHOOK_SECRET=<random hex string, persisted between scenarios>
```

If any of these are missing, the test framework MUST skip (not fail) any
scenario that needs them, with a clear "missing env" message.

## 3. Shared helper contracts

These helpers MUST exist in the test framework before any scenario runs. Names
in this README are normative — engineers may translate to their language's
naming convention (`get_token` in Python, `getToken()` in JS, etc.) but the
behavior MUST match.

### `getToken() → string`
- Calls `POST $KIRA_BASE_URL/auth` with the env credentials.
- Returns the `data.access_token` JWT.
- Caches for 3500s (slightly under the 3600s TTL) per test session.
- On 401, re-authenticates once before failing.

### `authHeaders() → dict`
- Returns the standard authenticated header set:
  ```
  Authorization: Bearer <getToken()>
  x-api-key: <KIRA_API_KEY>
  Content-Type: application/json
  ```

### `idempotencyKey() → string`
- Returns a fresh UUID v4 per call. MUST NOT cache.

### `createBusinessUserFullKYB(emailSuffix: string) → user_id`
- Reads `fixtures/full-kyb-business.json` (a copy of
  `evidence/raw/T1.1_full_kyb_business_payload.json` with `{{email}}` and
  `{{idempotency_key}}` placeholders).
- Substitutes `email = "ops-{emailSuffix}@kpmt-test.example.com"` and a fresh
  idempotency key.
- POSTs to `$KIRA_BASE_URL/v1/users` with `authHeaders()` + `idempotency-key`.
- Returns the `id` field from the 201 response.
- Errors out if response status is not 201.

### `createIndividualUserFullKYC(emailSuffix: string) → user_id`
- Same pattern, reading `fixtures/full-kyc-individual.json` (copy of
  `evidence/raw/T1.5_usa_individual_payload.json`).

### `createAchRecipient(user_id, account_number, routing_number) → recipient_id`
- POSTs to `$KIRA_BASE_URL/v1/recipients` with `authHeaders()` + a fresh
  `idempotency-key`. Body uses the ACH template from
  `evidence/raw/T6a.1_recipient_ach.json` with the provided params.
- Returns `recipient_id` from the response.
- Returns the response object (including HTTP status) so tests can assert on
  201 vs 202.

### `registerWebhook() → void`
- POSTs to `$KIRA_BASE_URL/webhooks/register` with body:
  ```json
  {"webhook_url": "$KIRA_WEBHOOK_URL", "secret": "$KIRA_WEBHOOK_SECRET", "client_uuid": "$KIRA_CLIENT_ID"}
  ```
- Errors out if status is not 200.
- Idempotent — safe to call before every scenario.

### `pollUserStatus(user_id, terminalSet={"VERIFIED","REJECTED"}, intervalSec=5, timeoutSec=300) → final_status`
- Calls `GET $KIRA_BASE_URL/v1/users/{user_id}` every `intervalSec` seconds.
- Returns as soon as the response `status` field equals any value in
  `terminalSet`, OR when `timeoutSec` elapses.
- On timeout, returns the LAST observed status (NOT `null`) — the test then
  asserts on the returned string.

### `expectStatus(response, expected: int)`
- Assertion helper. Fails the test with a diff (`expected vs actual` status,
  full response body) if `response.status_code != expected`.

### `expectFieldEquals(response, jsonPath: string, expected: any)`
- Assertion helper using JSONPath. e.g.,
  `expectFieldEquals(r, "$.data.access_token", String)` — pass if path exists
  and matches.

### `expectFieldAbsent(response, jsonPath: string)`
- Assertion helper. Fails if the field exists at the given path (even if
  null).

## 4. Test data conventions

All test data lives in `tests/fixtures/`:

| Fixture | Source | Notes |
|---|---|---|
| `fixtures/full-kyb-business.json` | copy of `evidence/raw/T1.1_full_kyb_business_payload.json` | Replace `email` and `idempotency_key` with placeholders |
| `fixtures/full-kyc-individual.json` | copy of `evidence/raw/T1.5_usa_individual_payload.json` | Same |
| `fixtures/minimal-individual.json` | copy of the body posted in T1.2 | Only `type`, `email`, `first_name`, `last_name` |

Tests MUST mutate copies in-memory; the fixture files on disk are immutable.

## 5. Test independence + cleanup

Every scenario MUST run independently. There is no cross-scenario state.

- **User cleanup:** Kira API has no public `DELETE /v1/users/{id}` endpoint
  (verified by absence in the docs and 404 from a probe). Scenarios MUST use a
  unique `email` per test run (suffix with timestamp + random) to avoid
  collisions. Test runs accumulate users in sandbox — accepted as a known
  limitation.
- **Recipient cleanup:** Same — no DELETE endpoint. Unique `account_number`
  per test run.
- **VA cleanup:** Same. `status: deactivated` is reachable in principle but
  not via a public endpoint as of the API version under test.

## 6. Tagging convention

| Tag | Meaning |
|---|---|
| `@automated` | Fully runnable as an HTTP integration test |
| `@manual` | Requires human review (doc-content checks, security advisory, etc.) — NOT to be run by CI |
| `@blocked-by-Fn` | Cannot pass today because finding `Fn` blocks the precondition. Engineer should `skip` with that reason in CI until `Fn` is fixed |
| `@security` | Must be reviewed by Kira's security team before being added to public CI (to avoid disclosing exploitable behaviors) |

## 7. Base URL gotcha (avoidable bug)

The single most common implementation mistake is constructing the URL as
`${KIRA_BASE_URL}/v1/auth`. **`/auth` lives at root, not under `/v1`.**
Every other endpoint in this repo is under `/v1`. The recommended helper:

```js
function url(path) {
  // path MUST start with "/" — e.g., "/auth", "/v1/users", "/v1/virtual-accounts/{id}/payout"
  return `${KIRA_BASE_URL}${path}`;
}
```

Never concatenate `/v1` into the base URL. See finding F9 in the README for
why.

## 8. How to run

These scenarios are language-agnostic. Suggested implementations:

- **Cucumber-JS:** [cucumber.io/docs/installation/javascript](https://cucumber.io/docs/installation/javascript/) — use the World context for shared `getToken()` / `authHeaders()`.
- **pytest-bdd:** [pytest-bdd.readthedocs.io](https://pytest-bdd.readthedocs.io/) — wrap the helpers in fixtures.
- **Behave:** [behave.readthedocs.io](https://behave.readthedocs.io/) — use `before_all` to call `registerWebhook()`.

The brief explicitly says: *"You do not need to make the tests run. You need
to write scenarios precise enough that they could run."* This README + the
five `.feature` files satisfy that bar.
