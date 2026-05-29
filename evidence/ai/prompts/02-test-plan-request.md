# Prompt 02 — Test Plan Request (Phase 3)

**User's verbatim message:**

> Using the API documentation and website url: https://kira-financial-ai.readme.io/docs/kira-api-overview, create a complete test plan for the following flow:
>
> Customer Creation
> → KYB Submission
> → Verification
> → Virtual Account Creation
> → Deposit Simulation
> → Payout Creation
>
> For each step provide:
> - Endpoint
> - Required fields
> - Hidden dependencies
> - Expected success response
> - Expected failure responses
> - Preconditions
> - Validation rules
> - Data required
>
> Also identify:
> - Unknown behaviors
> - Areas where documentation is ambiguous
> - Areas where integration blockers may exist

## How Claude approached it

1. **Pulled additional spec details** I hadn't read yet — the OpenAPI for `POST /v1/users`, `POST /v1/virtual-accounts`, `POST /v1/virtual-accounts/{id}/payout`, and `POST /v1/virtual-accounts/{id}/liquidation-address`.
2. **Surfaced 17 distinct documentation ambiguities** (A1–A17 in the test plan) — every one was rooted in a direct quote from the docs cross-referenced against another quote that contradicted it.
3. **Generated test case IDs (T0.1 … T6d.4)** that map 1:1 to the test plan's expected/failure responses. These IDs became the filenames in `evidence/raw/` during Phase 4.
4. **Output as `03-test-plan.md`**.

The Top-5 picks at the end of Phase 5 all came from the test plan's "Integration blockers" table — they were predicted in Phase 3 and confirmed in Phase 4.
