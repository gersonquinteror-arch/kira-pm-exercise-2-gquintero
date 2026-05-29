# File: features/F4-duplicate-recipient-detection-broken.feature
# Finding: F4 — Duplicate recipient detection broken (silent reconciliation rot, possible double-payouts)
# Severity: 🔴 HIGH (silent data corruption)
#
# Conventions, env vars, and shared helpers: see features/README.md
# BDD references (per Exercise 2 brief):
#   - https://cucumber.io/docs/bdd/
#   - https://martinfowler.com/bliki/GivenWhenThen.html
#   - https://github.com/cucumber/cucumber/wiki/Feature-Introduction
#
# Evidence: evidence/findings/F4/
#   01_first_recipient_created.json   ← POST /v1/recipients with idempotency-key K1 → 201 with recipient_id d424a641-23f2-4e80-9b9f-5badc5da8d6e
#   02_duplicate_returns_new_id.json  ← POST /v1/recipients with the SAME (user_id, routing_number, account_number) but a FRESH idempotency-key K2 → 201 with recipient_id 166e9f60-e229-4d23-b79b-cf948b2051e9 (NEW; should be 202 with d424a641-...)
#
# Documented contract being tested:
#   docs.kira.finance → Recipient Management → Duplicate Detection:
#     "The system automatically detects duplicate recipients based on:
#        - Account identifier (CLABE for SPEI, account_number for others)
#        - User ID
#      Behavior:
#        - New recipient:     Returns 201 Created
#        - Duplicate detected: Returns 202 Accepted with existing recipient data
#      This prevents creating multiple recipients for the same bank account."
#
# Match-key spec used in these scenarios (derived from the docs above):
#   * For account_type ∈ {ACH, WIRE, INSTANT_PAY}: dedup key = (user_id, routing_number, account_number)
#   * For account_type == SPEI:                    dedup key = (user_id, clabe)
#   * For account_type == SWIFT:                   dedup key = (user_id, swift_code, account_number)
#   * For account_type == WALLET:                  dedup key = (user_id, network, address)
#   * For all LATAM rails (PSE, BRL, CLP, …):      dedup key = (user_id, bank_code, account_number)
#
# Real-world failure mode:
#   The Recipients list grows linearly with retry attempts. A worker that reuses a
#   stale `recipient_id` from cache while a new one is being created can, in the
#   worst case, send the same payout twice to two recipient_ids that point at the
#   same physical bank account. Money is wired twice.

@automated
Feature: Duplicate recipient creation returns 202 Accepted with the existing recipient_id
  As an external integrator building a Kira-backed payout system
  I want HTTP 202 with the existing `recipient_id` when I POST recipient details that match an existing recipient under the same user
  So that I can safely build "list-recipients-and-pick-first" logic, my reconciliation joins stay clean, and retries cannot trigger double-payouts in production

  Background:
    Given the environment variables KIRA_BASE_URL, KIRA_CLIENT_ID, KIRA_PASSWORD, KIRA_API_KEY are set
    And getToken() returns a non-empty JWT string
    And a user U exists that is either VERIFIED or in any pre-verified state
      # Note: per evidence T6a.1, recipient creation does NOT gate on user verification —
      # this scenario can run against an unverified user, so it is NOT blocked by F1.

  @automated
  Scenario: Creating a recipient with novel account details returns 201 Created
    Given a fresh run identifier R = a UUID v4
    And no recipient exists under user U with routing_number=021000021 AND account_number=9999{R[:8]}
    When I send POST {KIRA_BASE_URL}/v1/recipients with authHeaders() and idempotency-key idempotencyKey() and body:
      """
      {
        "user_id": "{U}",
        "type": "individual",
        "first_name": "Novel",
        "last_name": "Recipient-{R}",
        "email": "novel-{R}@example.com",
        "address": {"street_name":"123 Main","city":"SF","state":"CA","postal_code":"94105","country":"US"},
        "account": {
          "account_type": "ACH",
          "routing_number": "021000021",
          "account_number": "9999{R[:8]}",
          "type": "checking",
          "bank_name": "Test Bank",
          "bank_address": "1 Main St, City, ST 12345",
          "doc_type": "passport",
          "doc_number": "AB1234567"
        }
      }
      """
    Then the response status MUST equal 201
    And the response body field $.recipient_id MUST be a non-empty UUID v4 string; capture as R1
    And the response body field $.account_details.account_number MUST equal "9999{R[:8]}"
    When I send GET {KIRA_BASE_URL}/v1/recipients?user_id={U} with authHeaders()
    Then the response status MUST equal 200
    And the response body MUST contain exactly 1 recipient where $.account_details.account_number == "9999{R[:8]}"

  @automated
  Scenario: Duplicate recipient creation MUST return 202 Accepted with the existing recipient_id
    Given a fresh run identifier R = a UUID v4
    And a recipient R1 was created via the previous scenario for user U with routing_number=021000021 AND account_number=9999{R[:8]}
    When I send POST {KIRA_BASE_URL}/v1/recipients with authHeaders() and a FRESH idempotency-key K2 (≠ K1 used for R1) and an IDENTICAL account block:
      """
      {
        "user_id": "{U}",
        "type": "individual",
        "first_name": "Different Name OK",
        "last_name": "Different Surname OK",
        "email": "anything-{R}@example.com",
        "address": {"street_name":"123 Main","city":"SF","state":"CA","postal_code":"94105","country":"US"},
        "account": {
          "account_type": "ACH",
          "routing_number": "021000021",
          "account_number": "9999{R[:8]}",
          "type": "checking",
          "bank_name": "Test Bank",
          "bank_address": "1 Main St, City, ST 12345",
          "doc_type": "passport",
          "doc_number": "AB1234567"
        }
      }
      """
    Then the response status MUST equal 202
    And the response body field $.recipient_id MUST equal R1 (the existing recipient_id)
    And the response body MUST NOT contain a fresh UUID for $.recipient_id
    When I send GET {KIRA_BASE_URL}/v1/recipients?user_id={U} with authHeaders()
    Then the response body MUST still contain exactly 1 recipient where $.account_details.account_number == "9999{R[:8]}"
    # Failure observed 2026-05-28: second POST returned 201 with recipient_id 166e9f60-…
    # (NEW, ≠ R1=d424a641-…). The GET would then show 2 recipients with the same account
    # number under the same user, contradicting the docs' "This prevents creating multiple
    # recipients for the same bank account" guarantee.

  @automated
  Scenario: Dedup is per-user — two different users with the same account number are independent
    # Negative case: confirms the dedup scope is (user_id, account_identifier), not global.
    Given two distinct users U1 and U2 exist
    And a recipient R1 exists under U1 with account_number=999912345678
    When I POST a new recipient under U2 with the SAME account_number=999912345678
    Then the response status MUST equal 201
    And the response body field $.recipient_id MUST be a new UUID (NOT equal to R1)
    And the two recipients MUST remain independent — GET /v1/recipients?user_id=U1 returns exactly 1 row for that account_number, and GET /v1/recipients?user_id=U2 returns exactly 1 row for that account_number

  @automated
  Scenario: Dedup decision MUST NOT depend on idempotency-key reuse
    # The dedup key is (user_id, account_identifier). The idempotency-key is a separate
    # concern — reusing it must not bypass dedup.
    Given a recipient R1 exists under user U with account_number=999912345678 and was created with idempotency-key K1
    When I POST a duplicate recipient under user U with the same account_number=999912345678 and a FRESH idempotency-key K2
    Then the response status MUST equal 202
    And $.recipient_id MUST equal R1
    When I POST another duplicate under user U with same account_number=999912345678 and the SAME idempotency-key K1 used for R1
    Then the response status MUST equal 200 (idempotency replay path) — see F3 for the related contract
    And $.recipient_id MUST equal R1

  @automated
  Scenario Outline: The dedup contract applies to every documented account_type
    # Locks the dedup-key spec per rail. Each row of the Examples table is one independent
    # scenario.
    Given two recipient bodies B_a and B_b that are IDENTICAL in the dedup-key fields for <account_type> (see the match-key spec at top of file) and differ only in name/email
    When I POST B_a to /v1/recipients with authHeaders() and a fresh idempotency-key
    Then the response status MUST equal 201; capture $.recipient_id as R_a
    When I POST B_b to /v1/recipients with authHeaders() and a fresh idempotency-key
    Then the response status MUST equal 202
    And $.recipient_id MUST equal R_a

    Examples:
      | account_type | dedup_key                                       |
      | ACH          | (user_id, routing_number, account_number)       |
      | WIRE         | (user_id, routing_number, account_number)       |
      | INSTANT_PAY  | (user_id, routing_number, account_number)       |
      | SWIFT        | (user_id, swift_code, account_number)           |
      | SPEI         | (user_id, clabe)                                |
      | WALLET       | (user_id, network, address)                     |
      | PSE          | (user_id, bank_code, account_number)            |
      | BRL          | (user_id, account_number, pix_key_type)         |

  @automated
  Scenario: Acceptance criteria for closing F4
    # Definition of done.
    Given the documented dedup contract is "(user_id, account_identifier) → 202 with existing recipient_id"
    Then a regression test in Kira's CI pipeline MUST enforce:
      | check                                                                                                                                       |
      | For every account_type listed in the dedup-key spec, two POSTs to /v1/recipients with the same dedup-key tuple produce exactly one recipient row |
      | The second POST MUST return HTTP 202 (NOT 201) with $.recipient_id equal to the first POST's $.recipient_id                                  |
      | The dedup decision MUST NOT depend on the idempotency-key value                                                                              |
      | The dedup MUST be scoped per user_id (different users with the same account_number get independent records)                                  |
    And the regression test MUST run on every PR touching the Recipients service or any account-type schema
    And a passing test MUST be a merge prerequisite
