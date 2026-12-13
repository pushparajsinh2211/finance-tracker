# FinanceHub phased development plan

## Phase 0 — foundation (this starter)

- Preserve the existing FamilyLedger features.
- Add canonical PostgreSQL tables, row-level security and idempotency constraints.
- Add authenticated source catalogue API and Angular source screen.
- Document trust boundaries, India-specific integration reality and processing rules.
- Add repeatable frontend/backend CI.

Exit: builds pass, migration is reviewed in a disposable Supabase project, and external sources are visibly labelled planned.

## Phase 1 — unified manual ledger (in progress)

Implemented:
- Generic bank/card CSV and text-PDF parsing with preview before commit.
- Atomic, idempotent imports with deterministic fingerprints and duplicate counts.
- UPI/payment-rail detection from imported bank narration.
- Read-only client policies for import accounts, runs, raw payloads and canonical transactions.
- A provider adapter boundary that remains deliberately unconfigured.
- Unified imported transaction search, filters, paginated review/category correction and import history.
- Unified dashboard spending read model for owned manual expenses and imported purchases/refunds without duplicating source rows.
- Atomic bulk review for up to 100 owned transactions: category assignment, review completion, transfer classification and reversible spending exclusion.
- Deterministic user categorization rules with preview, future-import application, existing-row backfill, explanations, enable/disable and deletion controls.
- Conservative owned-account transfer and card-payment suggestions with confidence reasons, explicit confirmation/rejection, overlap protection and audited double-count prevention.
- Audited pending-to-posted transitions, reversals/refund linking and canonical purchase-to-EMI conversion using the existing EMI plan model.
- Immutable audit events for imported-transaction corrections.

Implemented in the import expansion:
- Initial SBI, HDFC and ICICI bank/card header profiles with synthetic redacted fixtures.
- Local OCR fallback for unprotected scanned PDFs, with every OCR row flagged for review.
- Running-balance reconciliation, variance reporting and explicit mismatch confirmation.
- HDFC/ICICI-compatible credit-card cycle reconciliation using previous balance, purchase, payment and amount-due metadata.
- Spatial Tesseract TSV row segmentation plus conservative multi-line OCR assembly and duplicate-row preservation.
- ICICI-style operative-history PDF rows with serial prefixes, dotted or hyphenated dates, and separate withdrawal/deposit columns, including blank-cell direction inference from header coordinates.
- Optional private original retention for 30 or 90 days with immediate and automatic expiry deletion.
- Export and guarded account deletion workflows.

Remaining:
- Additional institution/version profiles as real export formats change.
- Additional issuer/version cycle-total aliases and targeted fixtures for layouts that still cannot be reconstructed from spatial OCR rows.

## Phase 1 original scope

- Extend cash entry to the canonical transaction model.
- Add unified transaction search, filters, review queue and audit history.
- Implement CSV import for one bank and one card issuer with preview.
- Add deterministic deduplication and user categorization rules.
- Add export and account deletion workflows.

Exit: users can import supported statements without duplicates and reconcile totals against statements.

## Phase 2 — regulated bank sync pilot

- Select and contract an Account Aggregator/provider after legal, security and coverage review.
- Implement sandbox consent, connection lifecycle, encrypted credential references and signed webhooks.
- Add a background worker, retry policy, cursor checkpoints and freshness monitoring.
- Pilot with a small supported institution set.

Exit: consent/revocation works end to end, reconciled accuracy meets the product target, and incident/runbook exercises pass.

## Phase 3 — cards and broader coverage

- Validate card data availability with the selected provider.
- Add issuer statement parsers where automatic coverage is absent.
- Model pending/posted transactions, reversals, refunds, EMI conversion and card-bill transfer linking.
- Expand reconciliation test fixtures across institutions.

Exit: supported card statements reconcile by cycle and double-counting tests pass.

## Phase 4 — intelligence and hardening

- Implemented: explainable category suggestions learned only from the owner's manually confirmed merchant history, with minimum evidence, visible confidence, explicit acceptance, reversible dismissal and an audit trail.
- Implemented: deterministic unusual-amount insights using an owned merchant history baseline, minimum evidence, transparent thresholds, and reversible dismissal.
- Implemented: deterministic recurring-payment/subscription observations with transparent cadence, amount-variation evidence, cost estimates, and user-controlled dismissal.
- In progress: provider-independent threat model, privacy review, browser/API security headers, strict CORS and tracked-source secret checks are implemented.
- Complete independent penetration testing, backup/restore tests and disaster recovery exercises.
- Add SLOs, operational dashboards and provider failover procedures.

Exit: production-readiness review is approved for the exact providers and scopes enabled.

## Testing strategy

- Unit tests for normalization, fingerprinting, transfer detection and rule precedence.
- Contract tests per provider/parser using redacted fixtures.
- Migration tests against a disposable Supabase/PostgreSQL environment.
- API integration tests for authentication, RLS and idempotency.
- Angular component tests and accessibility checks.
- End-to-end consent/import/review/revocation tests.
- Security tests for webhook replay, tenant isolation and secret leakage.
