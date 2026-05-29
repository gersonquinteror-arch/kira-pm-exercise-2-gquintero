# File: features/F5-otp-endpoint-no-authentication.feature
# Finding: F5 — OTP endpoint accepts no authentication headers (security flaw)
# Severity: 🔴 CRITICAL (security: spam vector + client_uuid enumeration)
#
# Conventions, env vars, and shared helpers: see features/README.md
# BDD references (per Exercise 2 brief):
#   - https://cucumber.io/docs/bdd/
#   - https://martinfowler.com/bliki/GivenWhenThen.html
#   - https://github.com/cucumber/cucumber/wiki/Feature-Introduction
#
# Evidence: evidence/findings/F5/
#   01_otp_endpoint_no_auth_required.json
#     ← Request: POST https://api.balampay.com/sandbox/verification/send
#                   Headers: Content-Type: application/json  (NO Authorization, NO x-api-key)
#                   Body:    {"client_uuid":"<real client_uuid from KIRA_CLIENT_ID env var>"}
#       Response: 200 {"success":true,"message":"OTP sent to registered email address",
#                      "expiresAt":"2026-05-29T04:08:54.615Z"}
#
# Documented contract (from docs.kira.finance → Payouts → OTP Verification):
#   The docs show a curl example WITHOUT Authorization or x-api-key headers, implying
#   the endpoint is unauthenticated. However, every other state-changing endpoint in
#   the Kira API requires both `Authorization: Bearer <jwt>` AND `x-api-key`. This is
#   the only documented endpoint with this asymmetry — and it triggers a side effect
#   (email delivery) on behalf of another tenant.
#
# Attack scenarios this scenario suite defends against:
#   1. SPAM: an attacker with a leaked client_uuid floods the tenant's registered email
#      with OTPs (no documented rate limit on the endpoint).
#   2. ENUMERATION: probing sequential UUIDs reveals which ones are valid (different
#      response shapes for valid vs invalid client_uuid).
#   3. PHISHING PRIMER: generate a real OTP code, then phish the user for the code.
#   4. SUPPORT-TICKET LEAK: client_uuid appears in support tickets, error logs, and
#      even in this repo's evidence/ folder. Any leak becomes an exploit vector.
#
# Rate limit numbers used in these scenarios:
#   - 5 OTP requests per `client_uuid` per 60 seconds (limit chosen to align with the
#     general /auth rate limit of 10 req/s; OTPs are higher-cost so stricter).
#   - 50 OTP requests per source IP per 60 seconds.
#   These are PROPOSED numbers — Kira can choose stricter ones. The scenario asserts
#   that SOME documented limit is enforced; the engineer SHOULD parameterize these.

@security @automated
Feature: The OTP-send endpoint requires authentication
  As a Kira platform operator
  I want POST /verification/send to require both `Authorization: Bearer <jwt>` and `x-api-key` headers, AND to be rate-limited per client_uuid and per source IP
  So that an attacker who has obtained only a `client_uuid` (which leaks via webhook payloads, support tickets, response bodies, and log scrapes) cannot trigger OTP emails to a client's registered address or enumerate valid client_uuids

  Background:
    Given the endpoint under test is the EXACT URL: POST {KIRA_BASE_URL}/verification/send
    And the KIRA_CLIENT_ID env var is a valid UUID v4 belonging to a real Kira tenant
    And KIRA_API_KEY and a valid JWT (via getToken()) are available
    And the test framework MUST verify the registered email INBOX (or a mock-inbox endpoint) at $TEST_INBOX_URL to confirm whether an OTP was actually delivered
      # If a mock inbox is not available in the test environment, scenarios that assert
      # "OTP MUST/MUST NOT be sent" SHOULD be tagged @manual and verified out-of-band.

  @automated @security
  Scenario: An unauthenticated request to /verification/send is rejected
    Given a curl-equivalent HTTP client with NO Authorization header AND NO x-api-key header
    When I send POST {KIRA_BASE_URL}/verification/send with ONLY Content-Type: application/json and body:
      """
      {"client_uuid": "{KIRA_CLIENT_ID}"}
      """
    Then the response status MUST equal 401
    And the response body field $.code MUST equal "unauthorized"
    And the response body field $.message MUST be a non-empty string
    And NO entry MUST appear in the $TEST_INBOX_URL inbox for the registered email within 60 seconds of the request
    # Failure observed 2026-05-28: response status was 200, body
    # {"success":true,"message":"OTP sent to registered email address","expiresAt":"..."} —
    # AND an OTP was actually emailed.

  @automated @security
  Scenario Outline: Each missing auth header independently causes a 401
    Given a curl-equivalent HTTP client with header set <header_set>
    When I send POST {KIRA_BASE_URL}/verification/send with body {"client_uuid": "{KIRA_CLIENT_ID}"}
    Then the response status MUST equal 401
    And the response body field $.code MUST equal "unauthorized"
    And NO OTP email MUST be sent

    Examples:
      | header_set                                                  | description                       |
      | (no auth headers, only Content-Type)                        | both missing                      |
      | Authorization: Bearer {valid_jwt} (no x-api-key)            | only x-api-key missing            |
      | x-api-key: {KIRA_API_KEY} (no Authorization)                | only Authorization missing        |

  @automated
  Scenario: An authenticated request from the SAME tenant succeeds
    Given a curl-equivalent HTTP client with both Authorization: Bearer {getToken()} AND x-api-key: {KIRA_API_KEY}
    When I send POST {KIRA_BASE_URL}/verification/send with body {"client_uuid": "{KIRA_CLIENT_ID}"}
    Then the response status MUST equal 200
    And the response body field $.success MUST equal true
    And the response body field $.message MUST equal "OTP sent to registered email address"
    And the response body MUST contain a field at $.expires_at (snake_case, NOT camelCase $.expiresAt) which is a valid ISO 8601 timestamp ≤ 15 minutes in the future
    And within 60 seconds, exactly 1 OTP email MUST appear in $TEST_INBOX_URL for the tenant's registered email
    # Note: as of 2026-05-28 the API returns $.expiresAt (camelCase); fixing the casing
    # is part of the F5 acceptance criteria (see closing scenario).

  @automated @security
  Scenario: A cross-tenant authenticated request MUST be rejected (403)
    # Defends against authenticated abuse: even a logged-in tenant must not be able to
    # trigger OTPs for a DIFFERENT tenant's client_uuid.
    Given a valid JWT belonging to client C1 (= {KIRA_CLIENT_ID})
    And a different valid UUID v4 C2 ≠ C1 representing a foreign tenant
    When I send POST {KIRA_BASE_URL}/verification/send with Authorization: Bearer <C1's JWT>, x-api-key: <C1's api_key>, and body {"client_uuid": "{C2}"}
    Then the response status MUST equal 403
    And the response body field $.code SHOULD equal "forbidden" OR "client_mismatch"
    And NO OTP email MUST be sent to C2's registered email

  @automated @security
  Scenario: Authenticated requests are rate-limited per client_uuid
    Given a valid JWT and x-api-key for tenant C1
    When I send 5 consecutive POST {KIRA_BASE_URL}/verification/send requests within 60 seconds, all with body {"client_uuid": "{C1}"} and full auth headers
    Then the first 5 responses' status MUST each equal 200
    When I send a 6th request within the same 60-second window
    Then the response status MUST equal 429
    And the response MUST include a Retry-After header whose value is a positive integer (seconds)
    And the documented per-client_uuid OTP rate limit MUST be published in the Kira API docs

  @automated @security
  Scenario: Authenticated requests are rate-limited per source IP
    # Defends against an attacker rotating client_uuids from a single host.
    Given a single source IP
    When I send 50 successful POST {KIRA_BASE_URL}/verification/send requests within 60 seconds from that IP (each with valid auth and a distinct, valid client_uuid the source owns)
    Then the first 50 responses' status MUST each equal 200
    When I send a 51st request from the same IP within the same window
    Then the response status MUST equal 429
    And the response MUST include a Retry-After header

  @automated
  Scenario: Field naming and response casing align with the rest of the Kira API
    # Two secondary fixes baked into the F5 closing contract.
    When I send a successful authenticated POST to /verification/send
    Then the request body schema MUST accept `client_id` (preferred, matching every other Kira endpoint) — `client_uuid` MAY remain as a deprecated alias with a `Deprecation` response header
    And the response body field MUST be `expires_at` (snake_case, matching `created_at`, `updated_at` elsewhere) — `expiresAt` (camelCase) MAY remain as a deprecated alias

  @manual @docs-review
  Scenario: The OTP endpoint documentation is updated to show authenticated examples
    Given I open the Kira API docs at https://kira-financial-ai.readme.io/docs/kira-api-overview
    And I navigate to the section "Payouts → OTP Verification" (or the renamed equivalent)
    Then the published curl example MUST include `-H "Authorization: Bearer $TOKEN"` AND `-H "x-api-key: $API_KEY"`
    And the docs MUST publish the per-client_uuid and per-IP rate limits, including the Retry-After contract
    And the docs MUST NOT show any example of /verification/send being called without authentication

  @automated @security
  Scenario: Acceptance criteria for closing F5
    # Definition of done.
    Given Kira's documented security model requires `Authorization: Bearer <jwt>` AND `x-api-key` on every state-changing endpoint
    Then the regression test suite in Kira's CI pipeline MUST include:
      | check                                                                                                                                      |
      | POST /verification/send with NO auth headers returns 401 with $.code == "unauthorized"                                                     |
      | POST /verification/send with only Authorization (no x-api-key) returns 401                                                                  |
      | POST /verification/send with only x-api-key (no Authorization) returns 401                                                                  |
      | POST /verification/send with valid auth for tenant C1 and body.client_uuid == C2 (different tenant) returns 403                              |
      | POST /verification/send with valid auth for tenant C1 and body.client_uuid == C1 returns 200 and triggers exactly 1 email                   |
      | POST /verification/send 6+ times within 60s for same client_uuid returns 429 with Retry-After                                                |
      | POST /verification/send 51+ times within 60s from same source IP returns 429 with Retry-After                                                |
    And a public security advisory MUST be issued to existing integrators stating: prior behavior allowed unauthenticated OTP triggering; integrators SHOULD rotate any leaked client_uuid
    And the published docs MUST be updated to show only authenticated examples
    And the rate limits MUST be enforced in production AND documented in the public API reference
