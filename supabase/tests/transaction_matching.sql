BEGIN;

CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SET search_path = public, extensions;

SELECT plan(16);

INSERT INTO auth.users (id, email)
VALUES
 ('16000000-0000-0000-0000-000000000001', 'match-owner@example.test'),
 ('16000000-0000-0000-0000-000000000002', 'match-other@example.test');

INSERT INTO public.families (id, name, head_user_id, invite_code, invite_active)
VALUES ('26000000-0000-0000-0000-000000000001', 'Match Family',
 '16000000-0000-0000-0000-000000000001', 'MATCH001', true);

INSERT INTO public.family_members (id, family_id, user_id, display_name, relation, is_dependent)
VALUES ('36000000-0000-0000-0000-000000000001',
 '26000000-0000-0000-0000-000000000001',
 '16000000-0000-0000-0000-000000000001', 'Match Owner', 'Head', false);

SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub', '16000000-0000-0000-0000-000000000001', true);

SELECT lives_ok(
 $test$SELECT public.import_financehub_statement(
  'bank', 'csv', 'Salary bank', 'xxxx3000', repeat('e', 64),
  '[{"occurredAt":"2026-12-01T04:30:00Z","amount":5000,"direction":"debit","narration":"Credit card payment","transactionType":"purchase","needsReview":true,"occurrenceIndex":1}]'::jsonb
 )$test$, 'bank payment side imports');

SELECT lives_ok(
 $test$SELECT public.import_financehub_statement(
  'credit_card', 'csv', 'Rewards card', 'xxxx4000', repeat('f', 64),
  '[{"occurredAt":"2026-12-01T06:30:00Z","amount":5000,"direction":"credit","narration":"Payment received","transactionType":"purchase","needsReview":true,"occurrenceIndex":1}]'::jsonb
 )$test$, 'card payment side imports');

SELECT is((SELECT count(*) FROM public.transaction_matches WHERE status = 'suggested'),
 1::bigint, 'import trigger creates one suggestion');

SELECT is((SELECT match_type FROM public.transaction_matches LIMIT 1),
 'card_payment', 'credit-card credit and bank debit classify as a card payment');

SELECT cmp_ok((SELECT score FROM public.transaction_matches LIMIT 1),
 '>=', 0.90::numeric, 'suggestion includes a conservative confidence score');

SELECT is((public.list_financehub_transaction_matches() ->> 'suggestedCount')::integer,
 1, 'owner sees the suggested match');

DO $block$
DECLARE match_id_value UUID;
BEGIN
 SELECT id INTO match_id_value FROM public.transaction_matches LIMIT 1;
 PERFORM set_config('test.match_id', match_id_value::text, true);
END
$block$;

SELECT lives_ok(
 $test$SELECT public.review_financehub_transaction_match(
  current_setting('test.match_id')::uuid, 'confirmed'
 )$test$, 'owner confirms the card payment');

SELECT is((SELECT status FROM public.transaction_matches
 WHERE id = current_setting('test.match_id')::uuid),
 'confirmed', 'confirmed status is stored');

SELECT is((SELECT count(*) FROM public.transaction_match_audit
 WHERE action = 'confirmed'), 1::bigint, 'match decision is audited');

SELECT is((SELECT count(*) FROM public.financehub_transaction_audit
 WHERE action = 'match_confirm'), 2::bigint, 'both transaction changes are audited');

SELECT is((public.list_unified_spending_ledger() ->> 'totalCount')::integer,
 0, 'confirmed pair is excluded from spending');

SELECT lives_ok(
 $test$SELECT public.import_financehub_statement(
  'bank', 'csv', 'Second bank', 'xxxx5000', repeat('a', 64),
  '[{"occurredAt":"2026-12-03T04:30:00Z","amount":700,"direction":"credit","narration":"Own transfer in","transactionType":"purchase","needsReview":true,"occurrenceIndex":1},
    {"occurredAt":"2026-12-03T05:30:00Z","amount":700,"direction":"debit","narration":"Own transfer out","transactionType":"purchase","needsReview":true,"occurrenceIndex":1}]'::jsonb
 )$test$, 'same-account rows do not create a match');

SELECT is((SELECT count(*) FROM public.transaction_matches WHERE status = 'suggested'),
 0::bigint, 'same account is never suggested as a transfer');

SELECT lives_ok(
 $test$SELECT public.review_financehub_transaction_match(
  current_setting('test.match_id')::uuid, 'confirmed'
 )$test$, 'confirm decision is idempotent');

RESET ROLE;
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub', '16000000-0000-0000-0000-000000000002', true);

SELECT is((public.list_financehub_transaction_matches() ->> 'totalCount')::integer,
 0, 'another user cannot list owner matches');

SELECT throws_ok(
 $test$SELECT public.review_financehub_transaction_match(
  current_setting('test.match_id')::uuid, 'rejected'
 )$test$, '42501', NULL, 'another user cannot review the owner match');

SELECT * FROM finish();
ROLLBACK;
