BEGIN;

CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SET search_path = public, extensions;

SELECT plan(14);

INSERT INTO auth.users (id, email)
VALUES
 ('18000000-0000-0000-0000-000000000001', 'insight-owner@example.test'),
 ('18000000-0000-0000-0000-000000000002', 'insight-other@example.test');

INSERT INTO public.families (id, name, head_user_id, invite_code, invite_active)
VALUES (
 '28000000-0000-0000-0000-000000000001',
 'Insight Family',
 '18000000-0000-0000-0000-000000000001',
 'INSI0001',
 true
);

INSERT INTO public.family_members (
 id, family_id, user_id, display_name, relation, is_dependent
) VALUES (
 '38000000-0000-0000-0000-000000000001',
 '28000000-0000-0000-0000-000000000001',
 '18000000-0000-0000-0000-000000000001',
 'Insight Owner',
 'Head',
 false
);

SET LOCAL ROLE authenticated;
SELECT set_config(
 'request.jwt.claim.sub',
 '18000000-0000-0000-0000-000000000001',
 true
);

SELECT lives_ok(
 format(
  $sql$SELECT public.import_financehub_statement(
   'bank', 'csv', 'Insight bank', 'xxxx7000', repeat('6', 64), %L::jsonb
  )$sql$,
  jsonb_build_array(
   jsonb_build_object(
    'occurredAt', (current_date - 65)::timestamptz,
    'amount', 1000, 'direction', 'debit',
    'narration', 'Stream Box', 'transactionType', 'purchase',
    'needsReview', false, 'occurrenceIndex', 1
   ),
   jsonb_build_object(
    'occurredAt', (current_date - 35)::timestamptz,
    'amount', 1010, 'direction', 'debit',
    'narration', 'Stream Box', 'transactionType', 'purchase',
    'needsReview', false, 'occurrenceIndex', 1
   ),
   jsonb_build_object(
    'occurredAt', (current_date - 5)::timestamptz,
    'amount', 990, 'direction', 'debit',
    'narration', 'Stream Box', 'transactionType', 'purchase',
    'needsReview', false, 'occurrenceIndex', 1
   )
  )::text
 ),
 'three stable monthly debits import'
);

SELECT lives_ok(
 format(
  $sql$SELECT public.import_financehub_statement(
   'bank', 'csv', 'Irregular bank', 'xxxx7100', repeat('5', 64), %L::jsonb
  )$sql$,
  jsonb_build_array(
   jsonb_build_object(
    'occurredAt', (current_date - 65)::timestamptz,
    'amount', 500, 'direction', 'debit',
    'narration', 'Ad hoc shop', 'transactionType', 'purchase',
    'needsReview', false, 'occurrenceIndex', 1
   ),
   jsonb_build_object(
    'occurredAt', (current_date - 64)::timestamptz,
    'amount', 500, 'direction', 'debit',
    'narration', 'Ad hoc shop', 'transactionType', 'purchase',
    'needsReview', false, 'occurrenceIndex', 1
   ),
   jsonb_build_object(
    'occurredAt', (current_date - 5)::timestamptz,
    'amount', 500, 'direction', 'debit',
    'narration', 'Ad hoc shop', 'transactionType', 'purchase',
    'needsReview', false, 'occurrenceIndex', 1
   )
  )::text
 ),
 'irregular same-merchant debits import'
);

SELECT is(
 jsonb_array_length(public.list_financehub_recurring_insights('active')->'items'),
 1,
 'one recurring pattern is detected'
);

SELECT is(
 jsonb_array_length(
  jsonb_path_query_array(
   public.list_financehub_recurring_insights('all')->'items',
   '$[*] ? (@.merchantKey == "ad hoc shop")'
  )
 ),
 0,
 'unstable intervals are not presented as recurring'
);

SELECT is(
 public.list_financehub_recurring_insights('active')->'items'->0->>'cadence',
 'monthly',
 'thirty-day pattern is monthly'
);

SELECT is(
 (public.list_financehub_recurring_insights('active')->'items'->0->>'annualEstimate')::numeric,
 12000::numeric,
 'annual estimate is transparent and deterministic'
);

SELECT cmp_ok(
 (public.list_financehub_recurring_insights('active')->'items'->0->>'confidence')::numeric,
 '>=',
 0.90::numeric,
 'stable pattern has high confidence'
);

SELECT is(
 position(
  '3 similar debits' IN
  public.list_financehub_recurring_insights('active')->'items'->0->>'explanation'
 ) > 0,
 true,
 'evidence is explained'
);

SELECT lives_ok(
 $test$SELECT public.set_financehub_recurring_insight_status(
  'stream box', 'dismissed'
 )$test$,
 'owner can dismiss an insight'
);

SELECT is(
 jsonb_array_length(public.list_financehub_recurring_insights('active')->'items'),
 0,
 'dismissed insight leaves the active list'
);

SELECT is(
 jsonb_array_length(public.list_financehub_recurring_insights('dismissed')->'items'),
 1,
 'dismissed insight remains recoverable'
);

SELECT lives_ok(
 $test$SELECT public.set_financehub_recurring_insight_status(
  'stream box', 'active'
 )$test$,
 'owner can restore an insight'
);

SELECT is(
 jsonb_array_length(public.list_financehub_recurring_insights('active')->'items'),
 1,
 'restored insight returns to the active list'
);

RESET ROLE;
SET LOCAL ROLE authenticated;
SELECT set_config(
 'request.jwt.claim.sub',
 '18000000-0000-0000-0000-000000000002',
 true
);

SELECT is(
 jsonb_array_length(public.list_financehub_recurring_insights('all')->'items'),
 0,
 'another user cannot see owner transaction patterns'
);

SELECT * FROM finish();
ROLLBACK;
