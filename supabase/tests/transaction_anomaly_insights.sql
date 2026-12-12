BEGIN;

CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SET search_path = public, extensions;

SELECT plan(13);

INSERT INTO auth.users (id, email)
VALUES
 ('19000000-0000-0000-0000-000000000001', 'anomaly-owner@example.test'),
 ('19000000-0000-0000-0000-000000000002', 'anomaly-other@example.test');

INSERT INTO public.families (id, name, head_user_id, invite_code, invite_active)
VALUES (
 '29000000-0000-0000-0000-000000000001',
 'Anomaly Family',
 '19000000-0000-0000-0000-000000000001',
 'ANOM0001',
 true
);

INSERT INTO public.family_members (
 id, family_id, user_id, display_name, relation, is_dependent
) VALUES (
 '39000000-0000-0000-0000-000000000001',
 '29000000-0000-0000-0000-000000000001',
 '19000000-0000-0000-0000-000000000001',
 'Anomaly Owner',
 'Head',
 false
);

SET LOCAL ROLE authenticated;
SELECT set_config(
 'request.jwt.claim.sub',
 '19000000-0000-0000-0000-000000000001',
 true
);

SELECT lives_ok(
 format(
  $sql$SELECT public.import_financehub_statement(
   'bank', 'csv', 'Anomaly bank', 'xxxx8000', repeat('4', 64), %L::jsonb
  )$sql$,
  jsonb_build_array(
   jsonb_build_object(
    'occurredAt', (current_date - 200)::timestamptz,
    'amount', 1000, 'direction', 'debit', 'narration', 'Everyday Market',
    'transactionType', 'purchase', 'needsReview', false, 'occurrenceIndex', 1
   ),
   jsonb_build_object(
    'occurredAt', (current_date - 170)::timestamptz,
    'amount', 1050, 'direction', 'debit', 'narration', 'Everyday Market',
    'transactionType', 'purchase', 'needsReview', false, 'occurrenceIndex', 1
   ),
   jsonb_build_object(
    'occurredAt', (current_date - 140)::timestamptz,
    'amount', 950, 'direction', 'debit', 'narration', 'Everyday Market',
    'transactionType', 'purchase', 'needsReview', false, 'occurrenceIndex', 1
   ),
   jsonb_build_object(
    'occurredAt', (current_date - 110)::timestamptz,
    'amount', 1025, 'direction', 'debit', 'narration', 'Everyday Market',
    'transactionType', 'purchase', 'needsReview', false, 'occurrenceIndex', 1
   ),
   jsonb_build_object(
    'occurredAt', (current_date - 80)::timestamptz,
    'amount', 975, 'direction', 'debit', 'narration', 'Everyday Market',
    'transactionType', 'purchase', 'needsReview', false, 'occurrenceIndex', 1
   ),
   jsonb_build_object(
    'occurredAt', (current_date - 5)::timestamptz,
    'amount', 3000, 'direction', 'debit', 'narration', 'Everyday Market',
    'transactionType', 'purchase', 'needsReview', false, 'occurrenceIndex', 1
   )
  )::text
 ),
 'merchant history and unusual debit import'
);

SELECT is(
 jsonb_array_length(public.list_financehub_anomaly_insights('active')->'items'),
 1,
 'one unusual recent amount is detected'
);

SELECT is(
 (public.list_financehub_anomaly_insights('active')->'items'->0->>'amount')::numeric,
 3000::numeric,
 'the large debit is returned'
);

SELECT is(
 (public.list_financehub_anomaly_insights('active')->'items'->0->>'baselineCount')::integer,
 5,
 'only earlier transactions form the baseline'
);

SELECT is(
 (public.list_financehub_anomaly_insights('active')->'items'->0->>'typicalAmount')::numeric,
 1000::numeric,
 'median represents the typical amount'
);

SELECT is(
 (public.list_financehub_anomaly_insights('active')->'items'->0->>'thresholdAmount')::numeric,
 2000::numeric,
 'conservative threshold is exposed'
);

SELECT is(
 position(
  '5 earlier similar debits' IN
  public.list_financehub_anomaly_insights('active')->'items'->0->>'explanation'
 ) > 0,
 true,
 'baseline evidence is explained'
);

DO $block$
BEGIN
 PERFORM set_config(
  'test.anomaly_transaction_id',
  public.list_financehub_anomaly_insights('active')
    ->'items'->0->>'transactionId',
  true
 );
END
$block$;

SELECT lives_ok(
 $test$SELECT public.set_financehub_anomaly_insight_status(
  current_setting('test.anomaly_transaction_id')::uuid, 'dismissed'
 )$test$,
 'owner can dismiss an anomaly insight'
);

SELECT is(
 jsonb_array_length(public.list_financehub_anomaly_insights('active')->'items'),
 0,
 'dismissed anomaly leaves the active list'
);

SELECT is(
 jsonb_array_length(public.list_financehub_anomaly_insights('dismissed')->'items'),
 1,
 'dismissed anomaly remains recoverable'
);

SELECT lives_ok(
 $test$SELECT public.set_financehub_anomaly_insight_status(
  current_setting('test.anomaly_transaction_id')::uuid, 'active'
 )$test$,
 'owner can restore an anomaly insight'
);

RESET ROLE;
SET LOCAL ROLE authenticated;
SELECT set_config(
 'request.jwt.claim.sub',
 '19000000-0000-0000-0000-000000000002',
 true
);

SELECT is(
 jsonb_array_length(public.list_financehub_anomaly_insights('all')->'items'),
 0,
 'another user cannot see owner anomaly insights'
);

SELECT throws_ok(
 $test$SELECT public.set_financehub_anomaly_insight_status(
  current_setting('test.anomaly_transaction_id')::uuid, 'dismissed'
 )$test$,
 '42501',
 NULL,
 'another user cannot alter owner insight preferences'
);

SELECT * FROM finish();
ROLLBACK;
