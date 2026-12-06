BEGIN;

CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SET search_path = public, extensions;

SELECT plan(15);

INSERT INTO auth.users (id, email)
VALUES
 ('14000000-0000-0000-0000-000000000001', 'bulk-owner@example.test'),
 ('14000000-0000-0000-0000-000000000002', 'bulk-other@example.test');

INSERT INTO public.families (id, name, head_user_id, invite_code, invite_active)
VALUES ('24000000-0000-0000-0000-000000000001', 'Bulk Family',
 '14000000-0000-0000-0000-000000000001', 'BULK0001', true);

INSERT INTO public.family_members (id, family_id, user_id, display_name, relation, is_dependent)
VALUES ('34000000-0000-0000-0000-000000000001',
 '24000000-0000-0000-0000-000000000001',
 '14000000-0000-0000-0000-000000000001', 'Bulk Owner', 'Head', false);

INSERT INTO public.categories (id, family_id, name, color, is_default, is_archived)
VALUES ('44000000-0000-0000-0000-000000000001',
 '24000000-0000-0000-0000-000000000001', 'Groceries', '#16a34a', false, false);

SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub', '14000000-0000-0000-0000-000000000001', true);

SELECT lives_ok(
 $test$SELECT public.import_financehub_statement(
  'bank', 'csv', 'Bulk Bank', 'xxxx1000', repeat('b', 64),
  '[{"occurredAt":"2026-12-01T04:30:00Z","amount":100,"direction":"debit","narration":"Bulk one","transactionType":"purchase","needsReview":true,"occurrenceIndex":1},
    {"occurredAt":"2026-12-02T04:30:00Z","amount":200,"direction":"debit","narration":"Bulk two","transactionType":"purchase","needsReview":true,"occurrenceIndex":1},
    {"occurredAt":"2026-12-03T04:30:00Z","amount":300,"direction":"debit","narration":"Bulk three","transactionType":"purchase","needsReview":true,"occurrenceIndex":1},
    {"occurredAt":"2026-12-04T04:30:00Z","amount":400,"direction":"debit","narration":"Bulk four","transactionType":"purchase","needsReview":true,"occurrenceIndex":1}]'::jsonb
 )$test$, 'four transactions are imported for bulk review');

SELECT is(
 (public.bulk_review_financehub_transactions(
   ARRAY(SELECT id FROM public.financehub_transactions WHERE narration IN ('Bulk one','Bulk two')),
   'set_category', '44000000-0000-0000-0000-000000000001'
 ) ->> 'updatedCount')::integer,
 2, 'one category is applied atomically to two rows');

SELECT is((SELECT count(*) FROM public.financehub_transactions
 WHERE category_id = '44000000-0000-0000-0000-000000000001'), 2::bigint,
 'both selected rows store the category');

SELECT is((SELECT count(*) FROM public.financehub_transaction_audit
 WHERE action = 'set_category'), 2::bigint, 'category updates are audited per row');

SELECT lives_ok(
 $test$SELECT public.bulk_review_financehub_transactions(
   ARRAY(SELECT id FROM public.financehub_transactions WHERE narration IN ('Bulk one','Bulk two')),
   'mark_reviewed'
 )$test$, 'selected rows can be marked reviewed');

SELECT is((SELECT count(*) FROM public.financehub_transactions
 WHERE narration IN ('Bulk one','Bulk two') AND needs_review), 0::bigint,
 'mark reviewed clears both review flags');

SELECT lives_ok(
 $test$SELECT public.bulk_review_financehub_transactions(
   ARRAY(SELECT id FROM public.financehub_transactions WHERE narration = 'Bulk three'),
   'mark_transfer'
 )$test$, 'a selected row can be classified as a transfer');

SELECT is((SELECT transaction_type FROM public.financehub_transactions
 WHERE narration = 'Bulk three'), 'transfer', 'transfer classification is canonical');

SELECT lives_ok(
 $test$SELECT public.bulk_review_financehub_transactions(
   ARRAY(SELECT id FROM public.financehub_transactions WHERE narration = 'Bulk four'),
   'exclude_spending'
 )$test$, 'a selected row can be excluded from spending');

SELECT ok((SELECT excluded_from_spending FROM public.financehub_transactions
 WHERE narration = 'Bulk four'), 'spending exclusion is stored separately');

SELECT is((SELECT count(*) FROM jsonb_array_elements(
 public.list_unified_spending_ledger() -> 'items') item
 WHERE item ->> 'description' = 'Bulk four'), 0::bigint,
 'excluded transactions are absent from the spending ledger');

SELECT lives_ok(
 $test$SELECT public.bulk_review_financehub_transactions(
   ARRAY(SELECT id FROM public.financehub_transactions WHERE narration = 'Bulk four'),
   'include_spending'
 )$test$, 'spending exclusion is reversible');

SELECT is((SELECT count(*) FROM jsonb_array_elements(
 public.list_unified_spending_ledger() -> 'items') item
 WHERE item ->> 'description' = 'Bulk four'), 1::bigint,
 'included transactions return to the spending ledger');

SELECT throws_ok(
 $test$SELECT public.bulk_review_financehub_transactions(
   ARRAY[
    (SELECT id FROM public.financehub_transactions WHERE narration = 'Bulk one'),
    'ffffffff-ffff-ffff-ffff-ffffffffffff'::uuid
   ], 'mark_reviewed'
 )$test$, '42501', NULL, 'mixed unavailable selections fail atomically');

DO $block$
DECLARE
    transaction_id_value UUID;
BEGIN
    SELECT id INTO transaction_id_value
    FROM public.financehub_transactions
    WHERE narration = 'Bulk one';

    PERFORM set_config('test.bulk_transaction_id', transaction_id_value::text, true);
END
$block$;

RESET ROLE;
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub', '14000000-0000-0000-0000-000000000002', true);

SELECT throws_ok(
 $test$SELECT public.bulk_review_financehub_transactions(
   ARRAY[current_setting('test.bulk_transaction_id')::uuid],
   'mark_reviewed'
 )$test$, '42501', NULL, 'another user cannot bulk review owned transactions');

SELECT * FROM finish();
ROLLBACK;
