# File: features/F1-sandbox-verification-no-path-to-verified.feature
# Finding: F1 — Sandbox KYB has no path to VERIFIED status
# Severity: 🔴 CRITICAL (integration blocker — blocks ~40% of the test plan downstream)
#
# Conventions, env vars, and shared helpers: see features/README.md
# BDD references (per Exercise 2 brief):
#   - https://cucumber.io/docs/bdd/
#   - https://martinfowler.com/bliki/GivenWhenThen.html
#   - https://github.com/cucumber/cucumber/wiki/Feature-Introduction
#
# Evidence for this finding: evidence/findings/F1/
#   01_user_created_verification_triggered.json   ← POST /v1/users returned 201 with verification_triggered:true
#   02_status_after_create.json                    ← GET /v1/users/{id} immediately after: CREATED/unverified
#   03_individual_rejected_no_reason.json          ← GET on auto-rejected user: REJECTED but NO `reasons` field
#   04_legacy_endpoint_leaks_aiprise.json          ← POST /v1/users/{id}/verifications returned AIPrise hosted-UI URL
#   05_va_gate_blocks_review_user.json             ← POST /v1/virtual-accounts with REVIEW user: 400 "User must be in VERIFIED status. Current status: REVIEW"
#   06_no_approve_endpoint_exists.json             ← Probed /v1/users/{id}/verifications/approve: 403 AWS API Gateway (path does not exist)
#
# Documented contract being tested:
#   docs.kira.finance → Getting Started → Sandbox Environment, paragraph "Sandbox Behavior":
#     "User verification is automatically approved (no real KYC processing).
#      Webhooks fire immediately for user creation and verification events."
#   docs.kira.finance → Identity Verification (KYC/KYB) → Testing in Sandbox:
#     "In sandbox/test environments, verification completes automatically.
#      This allows you to test the complete user flow without waiting for real verification."
#
# SLO chosen for assertions: 60 seconds.
#   Rationale: the docs use the word "immediately" (no number). 60 seconds is the largest
#   value any reasonable integrator UX could tolerate while still calling sandbox
#   verification "instant". A stricter SLO (e.g., 10s) would also satisfy the docs'
#   "immediately" claim and is recommended in CI.

@automated
Feature: Sandbox KYB verification reaches a terminal VERIFIED status within an SLO
  As an external integrator following the Kira sandbox onboarding docs
  I want a business user created with a complete KYB payload to reach status:"VERIFIED" within 60 seconds
  So that I can exercise the documented Customer → KYB → VA → Deposit → Payout flow end-to-end in sandbox before going to production

  Background:
    Given the environment variables KIRA_BASE_URL, KIRA_CLIENT_ID, KIRA_PASSWORD, KIRA_API_KEY, KIRA_WEBHOOK_URL, KIRA_WEBHOOK_SECRET are all set
    And the helper getToken() returns a non-empty JWT string
    And the helper registerWebhook() has been invoked once and returned HTTP 200
    And no user with email matching the pattern "ops-{{run_id}}-*@kpmt-test.example.com" exists in the sandbox tenant

  @automated
  Scenario: A business user with a complete KYB payload reaches VERIFIED within 60 seconds
    Given a fresh idempotency key K = idempotencyKey()
    And a fresh run identifier R = a UUID v4
    When I send POST {KIRA_BASE_URL}/v1/users with:
      | header              | value                                                                                             |
      | Authorization       | Bearer {getToken()}                                                                               |
      | x-api-key           | {KIRA_API_KEY}                                                                                    |
      | Content-Type        | application/json                                                                                  |
      | idempotency-key     | {K}                                                                                               |
    And the request body is the contents of fixtures/full-kyb-business.json, with `email` set to "ops-{R}@kpmt-test.example.com"
    Then the response status MUST equal 201
    And the response body field $.id MUST be a non-empty UUID v4 string; capture it as U
    And the response body field $.verification_triggered MUST equal the boolean true
    And the response body field $.missing_fields MUST equal the empty object {}
    When I invoke pollUserStatus(U, terminalSet={"VERIFIED","REJECTED"}, intervalSec=5, timeoutSec=60)
    Then the returned final_status MUST equal the string "VERIFIED"
    And the response body of the final poll MUST have $.status == "VERIFIED" AND $.verification_status == "verified"
    And within an additional 30 seconds the webhook receiver at KIRA_WEBHOOK_URL MUST have received exactly one POST request whose body field $.event == "user.verification.accepted" AND $.data.user_id == U
    # Failure observed 2026-05-28 in sandbox: pollUserStatus returned "REVIEW" after 60s — does not reach VERIFIED

  @automated
  Scenario: An individual user with the canonical USA-individual docs example reaches VERIFIED, not REJECTED
    Given a fresh idempotency key K = idempotencyKey()
    And a fresh run identifier R = a UUID v4
    When I send POST {KIRA_BASE_URL}/v1/users with the standard authHeaders() and idempotency-key K
    And the request body is the contents of fixtures/full-kyc-individual.json, with `email` set to "jdoe-{R}@example.com"
    Then the response status MUST equal 201
    And the response body field $.verification_triggered MUST equal true; capture $.id as U
    When I invoke pollUserStatus(U, terminalSet={"VERIFIED","REJECTED"}, intervalSec=5, timeoutSec=60)
    Then the returned final_status MUST equal "VERIFIED" AND MUST NOT equal "REJECTED"
    # Failure observed 2026-05-28: returned "REJECTED" with no `reasons` field on the subsequent GET (see evidence/findings/F1/03)

  @automated
  Scenario: Rejection reason is recoverable via REST when a sandbox-rejected webhook delivery is missed
    Given a user U has been auto-rejected by sandbox KYB (status == "REJECTED" after pollUserStatus completes)
    And the test webhook receiver was offline at the moment the `user.verification.failed` event would have fired
    When I send GET {KIRA_BASE_URL}/v1/users/{U} with authHeaders()
    Then the response status MUST equal 200
    And the response body field $.status MUST equal "REJECTED"
    And the response body MUST contain a field at $.reasons which is a non-empty array
    And each element of $.reasons MUST contain BOTH a string field `reason` AND a string field `developer_reason`
    And no human support ticket SHOULD be required to learn the rejection cause
    # Failure observed 2026-05-28: $.reasons is entirely absent. Top-level keys are
    # [id, type, email, status, verification_status, created_at, updated_at, verification_mode,
    #  metadata, first_name, last_name, middle_name, phone, birth_date, nationality, gender,
    #  residential_address, identifying_information, eligible_products]

  @automated
  Scenario: The VA-creation gate rejects users not in VERIFIED status with a precise error message
    # This scenario locks the current observed behavior — passes today. It exists so the
    # contract for the gate error doesn't drift while the upstream fix (F1) is in flight.
    Given a user U exists in status "REVIEW" or "REJECTED" (created via createBusinessUserFullKYB(...) and polled to terminal)
    When I send POST {KIRA_BASE_URL}/v1/virtual-accounts with authHeaders() and idempotency-key idempotencyKey() and body:
      """
      {"user_id": "{U}", "type": "US_BANK", "bank": "slovak_savings_bank"}
      """
    Then the response status MUST equal 400
    And the response body field $.statusCode MUST equal 400
    And the response body field $.error MUST equal "Bad Request"
    And the response body field $.message MUST match the regex `^User must be in VERIFIED status to create a virtual account\. Current status: (REVIEW|REJECTED|CREATED|VERIFYING)$`
    And the response body field $.timestamp MUST be a valid ISO 8601 timestamp

  @manual @docs-review
  Scenario: A sandbox-side approval mechanism is documented in the public API docs
    # NOT automatable by HTTP — this is a documentation acceptance check.
    # Engineers MUST verify by reading the public docs and asserting at least one of A/B/C below is present.
    Given a user is stuck in `status: REVIEW` after KYB submission
    When I open https://kira-financial-ai.readme.io/docs/kira-api-overview and search for "sandbox" + "approve"
    Then the public documentation MUST contain at least one of:
      | option | requirement |
      | A      | A documented endpoint that immediately transitions a sandbox user to VERIFIED (e.g., POST /sandbox/v1/users/{userId}/verifications/approve). The doc MUST show the request, the response, and an example curl. |
      | B      | A documented set of sandbox "magic" fixtures (email patterns, phone numbers, document numbers) that trigger automatic approval. The doc MUST list the exact fixture values and which fields they apply to. |
      | C      | A documented webhook-replay tool that allows an integrator to fire `user.verification.accepted` against their registered URL. The doc MUST include the request shape and how to obtain a valid `user_id` to replay against. |
    And the documentation MUST NOT redirect the integrator to "contact support" as the sole path to a VERIFIED user

  @automated
  Scenario: Acceptance criteria for closing F1 — end-to-end sandbox happy path completes within 30 minutes
    # This is the "definition of done" scenario. Today it MUST fail. When it passes, F1 is closed.
    Given a freshly provisioned sandbox client (with the seeded fee profile from F2 also in place)
    When an integrator executes, in order:
      | step | action                                                                                                  | expected_outcome                                                       |
      | 1    | POST /auth                                                                                              | 200 with non-empty access_token                                        |
      | 2    | POST /v1/users (full KYB business)                                                                      | 201 with verification_triggered: true                                  |
      | 3    | pollUserStatus(U, {"VERIFIED"}, 5, 60)                                                                  | returns "VERIFIED" within 60s                                          |
      | 4    | POST /v1/virtual-accounts (fiat mode, slovak_savings_bank)                                              | 201 with status: "activating"                                          |
      | 5    | wait for `virtual_account.activated` webhook                                                            | webhook arrives within 60s                                             |
      | 6    | trigger documented sandbox deposit simulator                                                            | 200 / 202 from the simulator endpoint                                  |
      | 7    | wait for `virtual_account.deposit_funds_received` webhook                                               | webhook arrives within 30s                                             |
      | 8    | POST /v1/recipients (WIRE)                                                                              | 201 with recipient_id                                                  |
      | 9    | POST /v1/virtual-accounts/{vaId}/payout/preview                                                         | 200 with priced fee breakdown                                          |
      | 10   | POST /v1/virtual-accounts/{vaId}/payout                                                                 | 201 with status: "created"                                             |
      | 11   | wait for `payout.completed` webhook                                                                     | webhook arrives within the documented payout SLO                       |
    Then every step MUST succeed without contacting Kira Support
    And NO step MAY require visiting an external provider's hosted UI (e.g., verify-sandbox.aiprise.com)
    And the total wall-clock time from step 1 to step 11 MUST be ≤ 30 minutes
