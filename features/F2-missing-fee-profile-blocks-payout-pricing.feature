# File: features/F2-missing-fee-profile-blocks-payout-pricing.feature
# Finding: F2 — Missing fee profile blocks progression through the documented payout flow
# Severity: 🔴 HIGH (integration blocker — compounds F1)
#
# Conventions, env vars, and shared helpers: see features/README.md
# BDD references (per Exercise 2 brief):
#   - https://cucumber.io/docs/bdd/
#   - https://martinfowler.com/bliki/GivenWhenThen.html
#   - https://github.com/cucumber/cucumber/wiki/Feature-Introduction
#
# Evidence: evidence/findings/F2/
#   01_no_fee_profile_for_usd_wire.json   ← Quote USD→USD WIRE returned 400 "No fee profile configured for product usa-va-fiat-payout with account type WIRE"
#   02_quote_account_type_enum_limit.json ← Quote SPEI returned 400 "account_type must be WIRE, SWIFT, WALLET, ACH, or INSTANT_PAY"
#
# Documented contract being tested:
#   docs.kira.finance → Quotations → Quick Example:
#     A USD-priced quote against a US bank rail (WIRE/ACH/SWIFT) is shown as the canonical
#     quickstart for the fiat-mode VA payout flow. The /payout/preview endpoint depends on
#     the same pricing service.
#
# Independence from F1:
#   F1 (sandbox cannot reach VERIFIED) and F2 (no fee profile for the documented product)
#   fail at different layers and have different fix owners. Even if F1 were resolved, an
#   integrator would still hit F2 at step 9 of the happy path (POST /payout/preview).

@automated
Feature: A newly-provisioned sandbox tenant can price the documented fiat-payout flow
  As an external integrator who has just received sandbox credentials
  I want POST /v1/quotations and POST /v1/virtual-accounts/{id}/payout/preview to return a priced fee breakdown for the documented USA fiat-payout flow
  So that I can build, demo, and validate my payout integration without contacting Kira's customer-success team to enable per-tenant pricing

  Background:
    Given the environment variables KIRA_BASE_URL, KIRA_CLIENT_ID, KIRA_PASSWORD, KIRA_API_KEY are set
    And getToken() returns a non-empty JWT string
    And the sandbox tenant under test was provisioned via the standard onboarding flow (no manual fee-profile injection by Kira staff)

  @automated
  Scenario: A newly-provisioned sandbox tenant can price a USD WIRE quote
    When I send POST {KIRA_BASE_URL}/v1/quotations with authHeaders() and body:
      """
      {
        "base_currency": "USD",
        "quote_currency": "USD",
        "amount": 1000.00,
        "account_type": "WIRE"
      }
      """
    Then the response status MUST equal 200 OR 201
    And the response body MUST contain a non-empty string at $.data.quote_id (matching UUID v4)
    And the response body MUST contain a number > 0 at $.data.quote_amount
    And the response body MUST contain a number > 0 at $.data.kira_rate
    And the response body MUST contain $.data.account_type == "WIRE"
    And the response body MUST contain a number ≥ 0 at $.data.fees.total_fees
    And the response body MUST NOT contain the substring "No fee profile configured for product"
    # Failure observed 2026-05-28: HTTP 400 {"code":"bad_request","message":"No fee profile
    # configured for product usa-va-fiat-payout with account type WIRE"}

  @automated
  Scenario Outline: A newly-provisioned sandbox tenant can price every documented USD rail
    # Lock the contract for all USD rails the docs claim are supported.
    When I send POST {KIRA_BASE_URL}/v1/quotations with authHeaders() and body:
      """
      {"base_currency":"USD","quote_currency":"USD","amount":1000.00,"account_type":"<rail>"}
      """
    Then the response status MUST equal 200 OR 201
    And the response body MUST NOT contain the substring "No fee profile configured"

    Examples:
      | rail        |
      | ACH         |
      | WIRE        |
      | SWIFT       |
      | INSTANT_PAY |

  @automated @blocked-by-F1
  Scenario: /payout/preview against a sandbox fiat VA returns a priced fee breakdown
    # Cannot pass today because F1 blocks creating the prerequisite verified user + active VA.
    # CI MUST mark this scenario `skip` with reason "blocked by F1" until that finding is closed.
    Given a verified user U exists (skip scenario with reason "blocked by F1" if F1 is open)
    And a fiat-mode US_BANK virtual account VA exists for user U with status "active"
    And a WIRE recipient R exists for user U with valid US bank details
    When I send POST {KIRA_BASE_URL}/v1/virtual-accounts/{VA}/payout/preview with authHeaders() and body:
      """
      {
        "amount": "1000.00",
        "recipient_id": "{R}"
      }
      """
    Then the response status MUST equal 200
    And the response body MUST contain a string at $.fees.base_fees.fixed_fee parseable as a positive decimal
    And the response body MUST contain a string at $.fees.base_fees.percentage_fee parseable as a non-negative decimal
    And the response body MUST contain a string at $.fees.total_fees parseable as a positive decimal
    And the response body MUST contain a string at $.recipient_amount parseable as a positive decimal
    And $.recipient_amount + $.fees.total_fees (decimal arithmetic) MUST equal "1000.00"

  @automated
  Scenario: The fee-profile-missing error is precise enough to be self-diagnosable
    # Defensive scenario: even if F2 is not closed, the error contract MUST be tight.
    Given the sandbox tenant has no fee profile for some product × rail combination
    When I send POST {KIRA_BASE_URL}/v1/quotations with authHeaders() and a payload using that combination
    Then the response status MUST equal 400
    And the response body field $.code MUST equal "bad_request"
    And the response body field $.message MUST match the regex `^No fee profile configured for product [a-z0-9-]+ with account type [A-Z_]+$`
    And the response body SHOULD contain a $.support_url or $.docs_url pointing to remediation instructions
    And the response body SHOULD contain a $.account_manager_email or equivalent contact for the integrator

  @manual @docs-review
  Scenario: Sandbox tenant provisioning is documented
    Given I am a new integrator reading the sandbox quickstart at https://kira-financial-ai.readme.io/docs/kira-api-overview
    Then the docs MUST explicitly list which products and rails ship with a default fee profile in sandbox
    And the docs MUST link to a GET endpoint or an internal admin contact for verifying the fee profile is loaded
    And the docs MUST NOT silently assume that a fee profile exists for every product they market

  @automated
  Scenario: Acceptance criteria for closing F2 — happy-path pricing succeeds in sandbox
    # Definition of done. Today this MUST fail. When it passes, F2 is closed.
    Given a sandbox tenant freshly provisioned via the standard onboarding flow
    When I run the following calls in order with authHeaders():
      | step | request                                                                                                                       | expected                                                       |
      | 1    | POST /v1/quotations {"base_currency":"USD","quote_currency":"USD","amount":1000,"account_type":"WIRE"}                        | 200 with $.data.quote_id and $.data.fees.total_fees > 0        |
      | 2    | POST /v1/quotations {"base_currency":"USD","quote_currency":"USD","amount":1000,"account_type":"ACH"}                         | 200 with $.data.quote_id and $.data.fees.total_fees ≥ 0        |
      | 3    | POST /v1/quotations {"base_currency":"USD","quote_currency":"USD","amount":1000,"account_type":"SWIFT"}                       | 200 with $.data.quote_id and $.data.fees.total_fees > 0        |
      | 4    | POST /v1/quotations {"base_currency":"USD","quote_currency":"USD","amount":1000,"account_type":"INSTANT_PAY"}                 | 200 with $.data.quote_id and $.data.fees.total_fees ≥ 0        |
    Then every step MUST return 2xx and a valid quote
    And NO step MAY return any response containing "No fee profile configured"
