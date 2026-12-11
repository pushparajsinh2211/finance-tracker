BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SET search_path = public, extensions;
SELECT plan(20);

INSERT INTO auth.users (id,email) VALUES
('17000000-0000-0000-0000-000000000001','life-owner@example.test'),
('17000000-0000-0000-0000-000000000002','life-other@example.test');
INSERT INTO public.families (id,name,head_user_id,invite_code,invite_active) VALUES
('27000000-0000-0000-0000-000000000001','Lifecycle Family','17000000-0000-0000-0000-000000000001','LIFE0001',true);
INSERT INTO public.family_members (id,family_id,user_id,display_name,relation,is_dependent) VALUES
('37000000-0000-0000-0000-000000000001','27000000-0000-0000-0000-000000000001','17000000-0000-0000-0000-000000000001','Lifecycle Owner','Head',false);

SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub','17000000-0000-0000-0000-000000000001',true);

SELECT lives_ok($test$SELECT public.import_financehub_statement(
'credit_card','csv','Lifecycle card','xxxx6000',repeat('1',64),
'[{"occurredAt":"2026-12-01T04:30:00Z","amount":12000,"direction":"debit","narration":"Laptop purchase","transactionType":"purchase","needsReview":true,"occurrenceIndex":1},
{"occurredAt":"2026-12-05T04:30:00Z","amount":2000,"direction":"credit","narration":"Merchant refund","transactionType":"adjustment","needsReview":true,"occurrenceIndex":1}]'::jsonb)$test$,'purchase and refund import');

SELECT is((public.list_financehub_lifecycle_candidates(
(SELECT id FROM public.financehub_transactions WHERE narration='Laptop purchase'))->'items'->0->>'description'),
'Merchant refund','refund candidate is owner-scoped and discoverable');

SELECT lives_ok($test$SELECT public.update_financehub_transaction_lifecycle(
(SELECT id FROM public.financehub_transactions WHERE narration='Laptop purchase'),
'link_refund',
(SELECT id FROM public.financehub_transactions WHERE narration='Merchant refund'))$test$,'refund links successfully');

SELECT is((SELECT transaction_type FROM public.financehub_transactions WHERE narration='Merchant refund'),
'refund','linked credit becomes a refund');

SELECT isnt((SELECT linked_transaction_id FROM public.financehub_transactions WHERE narration='Laptop purchase'),
NULL::uuid,'purchase stores refund link');

SELECT is((SELECT count(*) FROM public.financehub_transaction_audit WHERE action='link_refund'),
2::bigint,'both refund link changes are audited');

SELECT throws_ok($test$SELECT public.update_financehub_transaction_lifecycle(
(SELECT id FROM public.financehub_transactions WHERE narration='Laptop purchase'),
'link_refund',
(SELECT id FROM public.financehub_transactions WHERE narration='Merchant refund'))$test$,
'22023',NULL,'an existing reciprocal link cannot be overwritten');

SELECT lives_ok($test$SELECT public.update_financehub_transaction_lifecycle(
(SELECT id FROM public.financehub_transactions WHERE narration='Laptop purchase'),
'convert_emi',NULL,'Lifecycle Bank',2200,6,'2026-12-10')$test$,'purchase converts to EMI plan');

SELECT is((SELECT principal FROM public.emis),12000::numeric,'EMI principal comes from canonical purchase');

SELECT is((SELECT source_transaction_id FROM public.emis),
(SELECT id FROM public.financehub_transactions WHERE narration='Laptop purchase'),
'EMI plan retains canonical lineage');

SELECT throws_ok($test$SELECT public.update_financehub_transaction_lifecycle(
(SELECT id FROM public.financehub_transactions WHERE narration='Laptop purchase'),
'convert_emi',NULL,'Duplicate',2200,6,'2026-12-10')$test$,'22023',NULL,'duplicate EMI conversion is rejected');

RESET ROLE;
INSERT INTO public.financehub_transactions (
id,user_id,family_id,account_id,narration,amount,currency,direction,transaction_type,status,occurred_at,fingerprint,needs_review
)
SELECT '57000000-0000-0000-0000-000000000001',user_id,family_id,id,'Pending authorization',100,'INR','debit','purchase','pending','2026-12-08T04:30:00Z',repeat('9',64),true
FROM public.financial_accounts WHERE display_name='Lifecycle card';

INSERT INTO public.financehub_transactions (
id,user_id,family_id,account_id,narration,amount,currency,direction,transaction_type,status,occurred_at,fingerprint,needs_review
)
SELECT '57000000-0000-0000-0000-000000000002',user_id,family_id,id,'Reversed purchase',500,'INR','debit','purchase','posted','2026-12-09T04:30:00Z',repeat('8',64),true
FROM public.financial_accounts WHERE display_name='Lifecycle card';

INSERT INTO public.financehub_transactions (
id,user_id,family_id,account_id,narration,amount,currency,direction,transaction_type,status,occurred_at,fingerprint,needs_review
)
SELECT '57000000-0000-0000-0000-000000000003',user_id,family_id,id,'Reversal credit',500,'INR','credit','adjustment','posted','2026-12-10T04:30:00Z',repeat('7',64),true
FROM public.financial_accounts WHERE display_name='Lifecycle card';

SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub','17000000-0000-0000-0000-000000000001',true);

SELECT lives_ok($test$SELECT public.update_financehub_transaction_lifecycle(
'57000000-0000-0000-0000-000000000001','mark_posted')$test$,'pending row posts');

SELECT is((SELECT status FROM public.financehub_transactions WHERE id='57000000-0000-0000-0000-000000000001'),
'posted','posted status is stored');

SELECT lives_ok($test$SELECT public.update_financehub_transaction_lifecycle(
'57000000-0000-0000-0000-000000000001','mark_reversed')$test$,'posted row reverses');

SELECT is((SELECT status FROM public.financehub_transactions WHERE id='57000000-0000-0000-0000-000000000001'),
'reversed','reversed status is stored');

SELECT lives_ok($test$SELECT public.update_financehub_transaction_lifecycle(
'57000000-0000-0000-0000-000000000002','mark_reversed',
'57000000-0000-0000-0000-000000000003')$test$,'a reversal counterpart links atomically');

SELECT is((SELECT status FROM public.financehub_transactions WHERE id='57000000-0000-0000-0000-000000000002'),
'reversed','reversed purchase is excluded once');

SELECT is((SELECT status FROM public.financehub_transactions WHERE id='57000000-0000-0000-0000-000000000003'),
'reversed','reversal credit is excluded with its purchase');

SELECT is((SELECT transaction_type FROM public.financehub_transactions WHERE id='57000000-0000-0000-0000-000000000003'),
'adjustment','reversal credit is not misclassified as a reporting refund');

RESET ROLE;
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub','17000000-0000-0000-0000-000000000002',true);

SELECT throws_ok($test$
INSERT INTO public.emis (
user_id,lender_name,principal,monthly_emi,start_date,tenure_months,source_transaction_id
) VALUES (
auth.uid(),'Foreign source',12000,2200,'2026-12-10',6,
(SELECT id FROM public.financehub_transactions WHERE narration='Laptop purchase')
)$test$,'42501',NULL,'an EMI cannot reference another owner transaction');

SELECT throws_ok($test$SELECT public.update_financehub_transaction_lifecycle(
'57000000-0000-0000-0000-000000000001','mark_posted')$test$,'42501',NULL,'another user cannot update lifecycle');
SELECT * FROM finish();
ROLLBACK;
