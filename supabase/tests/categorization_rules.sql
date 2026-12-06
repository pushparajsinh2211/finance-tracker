BEGIN;

CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SET search_path = public, extensions;

SELECT plan(17);

INSERT INTO auth.users (id, email)
VALUES
 ('15000000-0000-0000-0000-000000000001', 'rule-owner@example.test'),
 ('15000000-0000-0000-0000-000000000002', 'rule-other@example.test');

INSERT INTO public.families (id, name, head_user_id, invite_code, invite_active)
VALUES ('25000000-0000-0000-0000-000000000001', 'Rule Family',
 '15000000-0000-0000-0000-000000000001', 'RULE0001', true);

INSERT INTO public.family_members (id, family_id, user_id, display_name, relation, is_dependent)
VALUES ('35000000-0000-0000-0000-000000000001',
 '25000000-0000-0000-0000-000000000001',
 '15000000-0000-0000-0000-000000000001', 'Rule Owner', 'Head', false);

INSERT INTO public.categories (id, family_id, name, color, is_default, is_archived)
VALUES
 ('45000000-0000-0000-0000-000000000001',
  '25000000-0000-0000-0000-000000000001', 'Food', '#16a34a', false, false),
 ('45000000-0000-0000-0000-000000000002',
  '25000000-0000-0000-0000-000000000001', 'Manual choice', '#2563eb', false, false);

SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub', '15000000-0000-0000-0000-000000000001', true);

SELECT lives_ok(
 $test$SELECT public.import_financehub_statement(
  'bank', 'csv', 'Rule Bank', 'xxxx2000', repeat('c', 64),
  '[{"occurredAt":"2026-12-01T04:30:00Z","amount":120,"direction":"debit","narration":"UPI SWIGGY dinner","merchantName":"Swiggy","transactionType":"purchase","needsReview":true,"occurrenceIndex":1},
    {"occurredAt":"2026-12-02T04:30:00Z","amount":250,"direction":"debit","narration":"UPI SWIGGY lunch","merchantName":"Swiggy","transactionType":"purchase","needsReview":true,"occurrenceIndex":1}]'::jsonb
 )$test$, 'existing transactions are imported');

SELECT is(
 (public.preview_categorization_rule(
   '{"field":"merchant","operator":"contains","value":"swiggy"}'::jsonb
 ) ->> 'totalCount')::integer,
 2, 'preview reports every matching transaction');

SELECT lives_ok(
 $test$SELECT public.review_financehub_transaction(
   (SELECT id FROM public.financehub_transactions WHERE narration LIKE '%dinner%'),
   '45000000-0000-0000-0000-000000000002', false
 )$test$, 'one matching row receives a manual category');

SELECT is(
 (public.preview_categorization_rule(
   '{"field":"merchant","operator":"contains","value":"swiggy"}'::jsonb
 ) ->> 'eligibleCount')::integer,
 1, 'preview protects manual categorization');

SELECT lives_ok(
 $test$SELECT public.create_categorization_rule(
   'Swiggy food',
   '{"field":"merchant","operator":"contains","value":"swiggy"}'::jsonb,
   '45000000-0000-0000-0000-000000000001',
   true
 )$test$, 'a valid rule is created and applied');

SELECT is((SELECT count(*) FROM public.categorization_rules), 1::bigint,
 'the owner rule is stored');

SELECT is((SELECT category_id FROM public.financehub_transactions WHERE narration LIKE '%lunch%'),
 '45000000-0000-0000-0000-000000000001'::uuid,
 'eligible existing transaction receives the rule category');

SELECT is((SELECT category_id FROM public.financehub_transactions WHERE narration LIKE '%dinner%'),
 '45000000-0000-0000-0000-000000000002'::uuid,
 'manual category is not overwritten');

SELECT is((SELECT count(*) FROM public.financehub_transaction_audit WHERE action = 'rule_apply'),
 1::bigint, 'existing rule application is audited');

SELECT lives_ok(
 $test$SELECT public.import_financehub_statement(
  'bank', 'csv', 'Rule Bank', 'xxxx2000', repeat('d', 64),
  '[{"occurredAt":"2026-12-03T04:30:00Z","amount":300,"direction":"debit","narration":"UPI SWIGGY snack","merchantName":"Swiggy","transactionType":"purchase","needsReview":false,"occurrenceIndex":1}]'::jsonb
 )$test$, 'a future matching import succeeds');

SELECT is((SELECT category_source FROM public.financehub_transactions WHERE narration LIKE '%snack%'),
 'rule', 'enabled rule categorizes future imports');

SELECT matches((SELECT category_rule_explanation FROM public.financehub_transactions WHERE narration LIKE '%snack%'),
 '^Rule "Swiggy food"', 'future application stores an explanation');

SELECT lives_ok(
 $test$SELECT public.set_categorization_rule_enabled(
   (SELECT id FROM public.categorization_rules WHERE name = 'Swiggy food'), false
 )$test$, 'the owner can disable the rule');

SELECT lives_ok(
 $test$SELECT public.delete_categorization_rule(
   (SELECT id FROM public.categorization_rules WHERE name = 'Swiggy food')
 )$test$, 'the owner can delete the rule');

SELECT is((SELECT count(*) FROM public.categorization_rules), 0::bigint,
 'the rule is deleted');

SELECT isnt((SELECT category_rule_explanation FROM public.financehub_transactions WHERE narration LIKE '%snack%'),
 NULL::text, 'deleting a rule preserves the applied explanation');

RESET ROLE;
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub', '15000000-0000-0000-0000-000000000002', true);

SELECT is((SELECT count(*) FROM public.categorization_rule_audit), 0::bigint,
 'another user cannot read the owner rule audit history');

SELECT * FROM finish();
ROLLBACK;
