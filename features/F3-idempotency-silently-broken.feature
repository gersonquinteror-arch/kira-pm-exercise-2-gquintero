# File: features/F3-idempotency-silently-broken.feature
# Finding: F3 — Idempotency contract silently violated: same key + different body returns OLD data
# Severity: 🔴 CRITICAL (silent data corruption)
#
# Conventions, env vars, and shared helpers: see features/README.md
# BDD references (per Exercise 2 brief):
#   - https://cucumber.io/docs/bdd/
#   - https://martinfowler.com/bliki/GivenWhenThen.html
#   - https://github.com/cucumber/cucumber/wiki/Feature-Introduction
#
# Evidence: evidence/findings/F3/
#   01_first_request_response.json                ← POST /v1/users with key K, body A → 201 with user_id eafc8bea-…
#   02_same_key_different_body_returns_old.json   ← POST /v1/users with SAME key K, DIFFERENT body B → 201 with the FIRST user's data (silent corruption)
#   03_same_key_same_body_replay.json             ← POST /v1/users with SAME key K, SAME body A → 201 (docs promise 200 for replay)
#
# Documented contract being tested:
#   docs.kira.finance → Idempotency → "Same Key, Different Request Body":
#     "If you send the same idempotency key with a different request body, the API
#      returns a 409 Conflict error:
#         Response: 409 Conflict
#         { "code": "idempotency_key_reused",
#           "message": "This idempotency key has been used with different request data" }"
#
# Real-world failure mode (production extrapolation):
#   A payout retry queue reuses the same idempotency key after an operator edits the
#   amount. The API silently returns the original payout (old amount) with status 201,
#   the integrator's ledger records "payout succeeded for $5000" when the operator
#   intended $50000, and the discrepancy surfaces weeks later in reconciliation —
#   after the wire has settled.

@automated
Feature: Idempotency-key-required POST endpoints return 409 when the same key is reused with a mutated body
  As an external integrator building retry-and-idempotency into my Kira client
  I want HTTP 409 with code "idempotency_key_reused" when I accidentally reuse an idempotency key with any field of the request body changed
  So that I detect the bug in my retry logic immediately, instead of silently writing a stale resource ID to my database

  Background:
    Given the environment variables KIRA_BASE_URL, KIRA_CLIENT_ID, KIRA_PASSWORD, KIRA_API_KEY are set
    And getToken() returns a non-empty JWT string

  @automated
  Scenario: Same idempotency key with a mutated body MUST return 409 Conflict
    Given a fresh idempotency key K = idempotencyKey()
    And a fresh run identifier R = a UUID v4
    When I send POST {KIRA_BASE_URL}/v1/users with authHeaders() and idempotency-key K and body:
      """
      {"type":"individual","email":"alice-{R}@example.com","first_name":"Alice","last_name":"Smith"}
      """
    Then the response status MUST equal 201
    And capture $.id as U1 AND $.email as E1
    And E1 MUST equal "alice-{R}@example.com"
    When I send a SECOND POST to {KIRA_BASE_URL}/v1/users with authHeaders() and the SAME idempotency-key K and the DIFFERENT body:
      """
      {"type":"individual","email":"bob-{R}@example.com","first_name":"Bob","last_name":"Jones"}
      """
    Then the response status MUST equal 409
    And the response body field $.code MUST equal "idempotency_key_reused"
    And the response body field $.message MUST equal "This idempotency key has been used with different request data"
    And the response body MUST NOT contain the substring "alice-{R}@example.com"
    And the response body MUST NOT contain the substring "bob-{R}@example.com"
    And the response body MUST NOT contain the value U1
    When I subsequently call GET {KIRA_BASE_URL}/v1/users/{U1} with authHeaders()
    Then the response status MUST equal 200
    And the response body field $.email MUST equal E1
    And the response body field $.first_name MUST equal "Alice"
    # Failure observed 2026-05-28: second POST returned 201 (not 409), body included alice-...@example.com,
    # same user_id as U1 — i.e., the API silently returned the cached response while pretending it was a fresh create.

  @automated
  Scenario: Same idempotency key with an IDENTICAL body MUST return 200 OK (replay), not 201
    Given a fresh idempotency key K = idempotencyKey()
    And a fresh run identifier R = a UUID v4
    And the request body B = {"type":"individual","email":"replay-{R}@example.com","first_name":"Re","last_name":"Play"}
    When I send POST {KIRA_BASE_URL}/v1/users with authHeaders() and idempotency-key K and body B
    Then the response status MUST equal 201
    And capture $.id as U1
    When I send the SAME POST again (same headers, same K, same B byte-for-byte)
    Then the response status MUST equal 200
    And the response body field $.id MUST equal U1
    And the integrator MUST be able to differentiate "newly created" (201) from "replayed" (200) by status code alone
    # Failure observed 2026-05-28: second POST returned 201 (same as first), making the
    # newly-created vs replayed distinction impossible to detect from the status code.

  @automated
  Scenario Outline: Field-level mutation is detected — not only whole-body equality
    # Verifies that the dedup check is a deep equality, not a hash-of-canonicalized-body.
    Given a fresh idempotency key K = idempotencyKey()
    And a fresh run identifier R = a UUID v4
    And the original body B contains email="orig-{R}@example.com", first_name="Orig", last_name="Inal"
    When I send POST {KIRA_BASE_URL}/v1/users with authHeaders(), idempotency-key K, body B
    Then the response status MUST equal 201
    When I send POST {KIRA_BASE_URL}/v1/users with the SAME authHeaders() and SAME idempotency-key K and body B' (= B with ONLY the field <mutated_field> changed to <new_value>)
    Then the response status MUST equal 409
    And the response body field $.code MUST equal "idempotency_key_reused"
    And the response body SHOULD contain a $.details array pinpointing the differing field path

    Examples:
      | mutated_field | new_value                             |
      | email         | mutated-{R}@example.com               |
      | first_name    | "Mutated"                             |
      | last_name     | "Different"                           |
      | type          | "business"                            |

  @automated
  Scenario: Idempotency key isolation across endpoints — same K on /users then /recipients is independent
    Given a fresh idempotency key K = idempotencyKey()
    And a fresh run identifier R = a UUID v4
    When I send POST {KIRA_BASE_URL}/v1/users with authHeaders(), idempotency-key K, body B_user (fixtures/full-kyc-individual.json with unique email)
    Then the response status MUST equal 201; capture $.id as U
    When I send POST {KIRA_BASE_URL}/v1/recipients with authHeaders() and the SAME idempotency-key K and body B_recipient (any valid ACH recipient referencing user U)
    Then the response status MUST equal 201
    And the response body MUST contain a $.recipient_id that is a fresh UUID (NOT equal to U)
    And the API MUST NOT return cached user data on the recipient endpoint

  @automated
  Scenario: Idempotency keys expire after 24 hours — same key reusable after expiry
    # Note: this scenario is slow (waits 24h+1min). CI MUST tag it @nightly or run it with mocked time.
    Given a fresh idempotency key K = idempotencyKey()
    And a fresh run identifier R = a UUID v4
    When I send POST {KIRA_BASE_URL}/v1/users with authHeaders(), idempotency-key K, body B1 (with email "day1-{R}@example.com")
    Then the response status MUST equal 201; capture $.id as U1
    And I wait 24 hours and 5 minutes (real time, or mocked-clock equivalent)
    When I send POST {KIRA_BASE_URL}/v1/users with authHeaders(), the SAME idempotency-key K, and DIFFERENT body B2 (with email "day2-{R}@example.com")
    Then the response status MUST equal 201
    And the response body field $.id MUST be a fresh UUID (NOT equal to U1)
    And the API MUST treat K as a fresh key (the dedup cache has expired)

  @automated
  Scenario Outline: The 409 contract MUST hold across every idempotency-key-required endpoint
    # The Kira Idempotency Guide lists these endpoints as requiring an idempotency-key header.
    # The fix for F3 MUST cover all of them — not just /v1/users.
    Given a fresh idempotency key K = idempotencyKey()
    And valid_body_1 and valid_body_2 are two distinct, schema-valid request bodies for <endpoint> (see fixtures/<fixture_name>)
    When I POST <endpoint> with authHeaders(), idempotency-key K, body valid_body_1
    Then the response status MUST equal 201
    When I POST <endpoint> with authHeaders(), SAME idempotency-key K, body valid_body_2 (different)
    Then the response status MUST equal 409
    And the response body field $.code MUST equal "idempotency_key_reused"

    Examples:
      | endpoint                                       | fixture_name                       |
      | /v1/users                                      | users-individual.json              |
      | /v1/recipients                                 | recipients-ach.json                |
      | /v1/virtual-accounts                           | virtual-accounts-fiat.json         |
      | /v1/virtual-accounts/{vaId}/payout             | payouts-fiat.json                  |
      | /v1/virtual-accounts/{vaId}/liquidation-address| liquidation-addresses.json         |

  @automated
  Scenario: Acceptance criteria for closing F3 — regression test in Kira CI
    # Definition of done.
    Given the documented behavior is "Same Key + Same Body → 200 (cached); Same Key + Different Body → 409 idempotency_key_reused"
    Then a regression test in Kira's CI pipeline MUST cover, for every POST endpoint requiring `idempotency-key`:
      | check                                                                                                                            |
      | A first POST with key K and body A returns 201 with a resource id R                                                              |
      | A second POST with key K and body A (identical) returns 200 with the same resource id R                                          |
      | A third POST with key K and body B (any single field changed) returns 409 with $.code == "idempotency_key_reused"                |
      | A fourth POST with a fresh key K' and body B returns 201 with a NEW resource id R'                                               |
    And the regression test MUST run on every PR that touches the idempotency middleware or any covered endpoint
    And a passing test MUST be a merge prerequisite (gating, not informational)
