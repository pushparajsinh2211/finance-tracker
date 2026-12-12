BEGIN;

CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SET search_path = public, extensions;

SELECT plan(15);

INSERT INTO auth.users (id, email) VALUES
 ('1a000000-0000-0000-0000-000000000001', 'suggestion-owner@example.test'),
 ('1a000000-0000-0000-0000-000000000002', 'suggestion-other@example.test');

INSERT INTO public.families (id, name, head_user_id, invite_code, invite_active)
VALUES (
 '2a000000-0000-0000-0000-000000000001', 'Suggestion Family',
 '1a000000-0000-0000-0000-000000000001', 'CATG0001', true
);

INSERT INTO public.family_members (
 id, family_id, user_id, display_name, relation, is_dependent
) VALUES (
 '3a000000-0000-0000-0000-000000000001',
 '2a000000-0000-0000-0000-000000000001',
 '1a000000-0000-0000-0000-000000000001', 'Suggestion Owner', 'Head', false
);

INSERT INTO public.categories (id, family_id, name, color)
VALUES (
 '4a000000-0000-0000-0000-000000000001',
 '2a000000-0000-0000-0000-000000000001', 'Groceries', '#22c55e'
), (
 '4a000000-0000-0000-0000-000000000002',
 '2a000000-0000-0000-0000-000000000001', 'Dining', '#f97316'
);

INSERT INTO public.financial_accounts (
 id, user_id, family_id, source_type, display_name, currency
) VALUES (
 '5a000000-0000-0000-0000-000000000001',
 '1a000000-0000-0000-0000-000000000001',
 '2a000000-0000-0000-0000-000000000001', 'bank', 'Suggestion bank', 'INR'
);

INSERT INTO public.financehub_transactions (
 id, user_id, family_id, account_id, category_id, merchant_name, narration,
 amount, currency, direction, transaction_type, status, occurred_at,
 fingerprint, category_source, category_confidence, needs_review
) VALUES
 ('6a000000-0000-0000-0000-000000000001',
  '1a000000-0000-0000-0000-000000000001',
  '2a000000-0000-0000-0000-000000000001',
  '5a000000-0000-0000-0000-000000000001',
  '4a000000-0000-0000-0000-000000000001', 'Fresh Mart 9911', 'Fresh Mart',
  900, 'INR', 'debit', 'purchase', 'posted', now() - interval '90 days',
  'suggestion-history-1', 'user', 1, false),
 ('6a000000-0000-0000-0000-000000000002',
  '1a000000-0000-0000-0000-000000000001',
  '2a000000-0000-0000-0000-000000000001',
  '5a000000-0000-0000-0000-000000000001',
  '4a000000-0000-0000-0000-000000000001', 'Fresh Mart 8822', 'Fresh Mart',
  1100, 'INR', 'debit', 'purchase', 'posted', now() - interval '60 days',
  'suggestion-history-2', 'user', 1, false),
 ('6a000000-0000-0000-0000-000000000003',
  '1a000000-0000-0000-0000-000000000001',
  '2a000000-0000-0000-0000-000000000001',
  '5a000000-0000-0000-0000-000000000001',
  NULL, 'Fresh Mart 7733', 'Fresh Mart',
  1000, 'INR', 'debit', 'purchase', 'posted', now() - interval '2 days',
  'suggestion-candidate', NULL, NULL, true),
 ('6a000000-0000-0000-0000-000000000004',
  '1a000000-0000-0000-0000-000000000001',
  '2a000000-0000-0000-0000-000000000001',
  '5a000000-0000-0000-0000-000000000001',
  NULL, 'Only Once', 'Only Once',
  500, 'INR', 'debit', 'purchase', 'posted', now() - interval '1 day',
  'suggestion-no-history', NULL, NULL, true);

SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub', '1a000000-0000-0000-0000-000000000001', true);

SELECT is(
 jsonb_array_length(public.list_financehub_category_suggestions('active')->'items'),
 1, 'one supported category suggestion is returned'
);

SELECT is(
 public.list_financehub_category_suggestions('active')->'items'->0->>'categoryName',
 'Groceries', 'the prior confirmed category is suggested'
);

SELECT is(
 (public.list_financehub_category_suggestions('active')->'items'->0->>'evidenceCount')::integer,
 2, 'the supporting confirmation count is exposed'
);

SELECT is(
 (public.list_financehub_category_suggestions('active')->'items'->0->>'confidence')::numeric,
 1.00::numeric, 'agreement confidence is explainable'
);

SELECT lives_ok(
 $test$SELECT public.set_financehub_category_suggestion_status(
  '6a000000-0000-0000-0000-000000000003', 'dismissed'
 )$test$, 'owner can dismiss a suggestion'
);

SELECT is(
 jsonb_array_length(public.list_financehub_category_suggestions('active')->'items'),
 0, 'dismissed suggestion leaves the active list'
);

SELECT is(
 jsonb_array_length(public.list_financehub_category_suggestions('dismissed')->'items'),
 1, 'dismissed suggestion remains recoverable'
);

SELECT lives_ok(
 $test$SELECT public.set_financehub_category_suggestion_status(
  '6a000000-0000-0000-0000-000000000003', 'active'
 )$test$, 'owner can restore a suggestion'
);

SELECT throws_ok(
 $test$SELECT public.accept_financehub_category_suggestion(
  '6a000000-0000-0000-0000-000000000003',
  '4a000000-0000-0000-0000-000000000002'
 )$test$,
 '22023',
 'The category suggestion changed. Refresh and review it again.',
 'a stale or mismatched displayed category is rejected'
);

SELECT is(
 (SELECT category_id FROM public.financehub_transactions
  WHERE id = '6a000000-0000-0000-0000-000000000003'),
 NULL::uuid, 'rejected stale acceptance does not mutate the transaction'
);

SELECT lives_ok(
 $test$SELECT public.accept_financehub_category_suggestion(
  '6a000000-0000-0000-0000-000000000003',
  '4a000000-0000-0000-0000-000000000001'
 )$test$, 'owner can accept a supported suggestion'
);

SELECT is(
 (SELECT category_source FROM public.financehub_transactions
  WHERE id = '6a000000-0000-0000-0000-000000000003'),
 'suggestion', 'accepted category records its source'
);

SELECT is(
 (SELECT needs_review FROM public.financehub_transactions
  WHERE id = '6a000000-0000-0000-0000-000000000003'),
 false, 'acceptance completes transaction review'
);

SELECT is(
 (SELECT action FROM public.financehub_transaction_audit
  WHERE transaction_id = '6a000000-0000-0000-0000-000000000003'
  ORDER BY changed_at DESC LIMIT 1),
 'suggestion_accept', 'acceptance is audited'
);

RESET ROLE;
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub', '1a000000-0000-0000-0000-000000000002', true);

SELECT is(
 jsonb_array_length(public.list_financehub_category_suggestions('all')->'items'),
 0, 'another user cannot see owner suggestions'
);

SELECT * FROM finish();
ROLLBACK;
