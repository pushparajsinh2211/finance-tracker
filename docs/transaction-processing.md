# Transaction processing workflow

## State flow

1. Acquire consent or accept a user-initiated statement upload/manual cash entry.
2. Create an import_runs row with a stable idempotency key.
3. Verify provider webhook signatures or validate file type, size and parser version.
4. Persist the immutable source record in raw_transactions with a checksum.
5. Normalize into the canonical transaction shape.
6. Resolve the source account and payment rail.
7. Deduplicate using external IDs, UTR/RRN and deterministic fingerprints.
8. Link transfers and card-bill payments without double-counting spend.
9. Apply user categorization rules, then optional suggestions.
10. Write the canonical transaction and an audit event in one database transaction.
11. Update import counts/cursor and surface low-confidence items for review.
12. Reconcile later provider updates, reversals and deletions without erasing history.

## Post-import review

A successful statement commit already persists every non-duplicate row in the canonical FinanceHub ledger. The category/review controls edit review metadata; they do not save the transaction a second time.

The client opens the transaction ledger with the returned import-run identifier so users initially see only the rows from that statement. The database applies this scope through the owned raw-transaction lineage. Clearing the scope returns to the complete ledger. Review updates are applied optimistically so a filtered row can leave the review queue without reloading the entire page.

## Unified spending dashboard

The dashboard uses a read model rather than copying imported transactions into the manual `expenses` table. It combines the signed spending effect of:

- owned, active manual expenses;
- owned, posted imported purchases, fees, cash entries and adjustments;
- owned imported refunds as negative spending.

Transactions explicitly classified as transfers are excluded. Transactions participating in a confirmed transfer or card-payment match are also excluded, preventing double-counting. Reversed, deleted, income and unrelated credit rows do not contribute to spending.

Imported rows retain their canonical transaction and raw-import lineage. Dashboard users can open those rows in the audited review queue, while manual rows continue to use the expense editor. Imported account data remains owner-scoped; this read model does not expand financial-data visibility to other family members.

## Transfer and card-payment matching

After each canonical transaction insert, FinanceHub looks for an opposite-direction transaction on another owned account with the same amount and currency within three days. A card payment additionally requires the credit side to belong to a credit-card account and the debit side to a non-card account. Suggestions store their confidence and plain-language reasons but do not change reporting.

Only the owner can confirm or reject a suggestion. Confirmation links both transactions, clears their review flags, excludes both sides from the unified spending ledger, and rejects overlapping suggestions. Confirmed ordinary transfers are also classified as `transfer`; card payments retain their original source type. Every decision and transaction change is audited. Rejection leaves reporting unchanged.

## Transaction lifecycle and EMI conversion

Owned pending transactions can be promoted to posted without replacing their canonical identity. Posted or pending rows can be marked reversed, optionally with an opposite-direction counterpart. Refund linking requires a posted debit and an owned opposite-direction row in the same currency; the credit becomes a refund and both rows retain their import lineage.

A posted purchase debit can create one EMI plan. The plan reuses the existing `emis` model and stores a unique source-transaction reference, keeping the original purchase as the principal event instead of duplicating it. Lifecycle actions write immutable transaction-audit events and never mutate raw imports.

## Categorization rules

Users can create deterministic rules for merchant, narration, UPI handle, exact amount or owned account. A preview shows matching existing rows and explicitly identifies manual category choices that will be preserved. Enabled rules are evaluated in priority and creation order before each new canonical transaction is inserted.

Each rule-applied category stores the rule identifier and a human-readable explanation. Applying a rule to existing rows creates transaction audit records and never overwrites a category whose source is `user`. Disabling a rule stops future application; deleting it keeps existing categories and their stored explanation.

For uncategorized imports that still need review, category suggestions compare a normalized merchant with the owner's earlier manually confirmed categories. A suggestion requires at least two earlier confirmations and at least 75% agreement. The UI shows the evidence and confidence, and never changes a transaction until the user accepts. Acceptance is audited, records `category_source = 'suggestion'`, and completes review; dismissal is reversible. Suggestions never use another user's history and do not call an external AI service.

## Idempotency

The database enforces uniqueness for provider/external references and raw checksums within a connection. Every webhook delivery and scheduled poll must supply or derive an idempotency key. Retrying a failed import resumes from its recorded cursor; it does not create a parallel ledger.

## Canonical amount rules

Store amount as a positive numeric value and direction as debit or credit. A separate transaction_type describes purchase, income, transfer, fee, refund, cash or adjustment. Reporting converts debit/credit into signed values at query time. This avoids inconsistent negative amounts across providers.

## Reconciliation cases

- Pending card item becomes posted: update status through a new source event and retain lineage.
- Reversal/refund: create or link a separate credit rather than mutating the original amount.
- Own-account transfer: link the debit and credit and exclude it from expense/income totals.
- Credit-card bill payment: link to the card account payment and avoid double-counting purchases.
- Duplicate candidate: keep both raw records, mark the canonical candidate for review and record the score/reasons.
- Provider correction: version material canonical changes in audit metadata.

## Failure handling

Classify failures as retryable, user_action_required or terminal. Use exponential backoff with jitter and provider rate limits. Stop retrying revoked or expired consent. Show a user-safe message while keeping redacted diagnostics and correlation IDs for operations.

## Observability

Track sync success rate, freshness lag, imported rows, duplicate rate, review rate, categorization confidence, provider latency and webhook failures. Never log access tokens, account numbers, full narrations containing sensitive data, statement contents or uploaded files.
