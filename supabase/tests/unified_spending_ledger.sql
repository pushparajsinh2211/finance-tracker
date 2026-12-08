BEGIN;

CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SET search_path = public, extensions;

SELECT plan(11);

INSERT INTO auth.users (id, email)
VALUES
    ('16000000-0000-0000-0000-000000000001', 'ledger-owner@example.test'),
    ('16000000-0000-0000-0000-000000000002', 'ledger-other@example.test');

INSERT INTO public.families (
    id, name, head_user_id, invite_code, invite_active
)
VALUES
    (
        '26000000-0000-0000-0000-000000000001',
        'Ledger Owner Family',
        '16000000-0000-0000-0000-000000000001',
        'LEDGER01',
        true
    ),
    (
        '26000000-0000-0000-0000-000000000002',
        'Ledger Other Family',
        '16000000-0000-0000-0000-000000000002',
        'LEDGER02',
        true
    );

INSERT INTO public.family_members (
    id, family_id, user_id, display_name, relation, is_dependent
)
VALUES
    (
        '36000000-0000-0000-0000-000000000001',
        '26000000-0000-0000-0000-000000000001',
        '16000000-0000-0000-0000-000000000001',
        'Ledger Owner',
        'Head',
        false
    ),
    (
        '36000000-0000-0000-0000-000000000002',
        '26000000-0000-0000-0000-000000000002',
        '16000000-0000-0000-0000-000000000002',
        'Ledger Other',
        'Head',
        false
    );

INSERT INTO public.categories (
    id, family_id, name, color, is_default, is_archived
)
VALUES (
    '46000000-0000-0000-0000-000000000001',
    '26000000-0000-0000-0000-000000000001',
    'Food',
    '#22c55e',
    false,
    false
);

INSERT INTO public.expenses (
    id, user_id, family_id, category_id, amount, date, note
)
VALUES (
    '56000000-0000-0000-0000-000000000001',
    '16000000-0000-0000-0000-000000000001',
    '26000000-0000-0000-0000-000000000001',
    '46000000-0000-0000-0000-000000000001',
    100.00,
    '2026-12-01',
    'Manual lunch'
);

SET LOCAL ROLE authenticated;
SELECT set_config(
    'request.jwt.claim.sub',
    '16000000-0000-0000-0000-000000000001',
    true
);

SELECT lives_ok(
    $test$SELECT public.import_financehub_statement(
        'bank',
        'csv',
        'Ledger Bank',
        'xxxx9876',
        repeat('f', 64),
        '[
          {
            "occurredAt": "2026-12-02T04:30:00Z",
            "amount": 200.00,
            "direction": "debit",
            "narration": "Imported groceries",
            "externalReference": "LEDGER-001",
            "paymentRail": "UPI",
            "transactionType": "purchase",
            "needsReview": true,
            "occurrenceIndex": 1
          },
          {
            "occurredAt": "2026-12-03T04:30:00Z",
            "amount": 50.00,
            "direction": "credit",
            "narration": "Merchant refund",
            "externalReference": "LEDGER-002",
            "paymentRail": "UPI",
            "transactionType": "refund",
            "needsReview": false,
            "occurrenceIndex": 1
          },
          {
            "occurredAt": "2026-12-04T04:30:00Z",
            "amount": 500.00,
            "direction": "debit",
            "narration": "Own account transfer",
            "externalReference": "LEDGER-003",
            "paymentRail": "IMPS",
            "transactionType": "transfer",
            "needsReview": false,
            "occurrenceIndex": 1
          },
          {
            "occurredAt": "2026-12-05T04:30:00Z",
            "amount": 300.00,
            "direction": "debit",
            "narration": "Card bill payment",
            "externalReference": "LEDGER-004",
            "paymentRail": "NEFT",
            "transactionType": "purchase",
            "needsReview": false,
            "occurrenceIndex": 1
          },
          {
            "occurredAt": "2026-12-05T04:31:00Z",
            "amount": 300.00,
            "direction": "credit",
            "narration": "Card payment counterpart",
            "externalReference": "LEDGER-005",
            "paymentRail": "NEFT",
            "transactionType": "adjustment",
            "needsReview": false,
            "occurrenceIndex": 1
          }
        ]'::jsonb
    )$test$,
    'statement rows are available to the unified ledger'
);

RESET ROLE;

INSERT INTO public.transaction_matches (
    user_id,
    transaction_id,
    candidate_transaction_id,
    match_type,
    score,
    reasons,
    status
)
SELECT
    '16000000-0000-0000-0000-000000000001',
    payment.id,
    counterpart.id,
    'card_payment',
    1,
    '["synthetic confirmed card payment"]'::jsonb,
    'confirmed'
FROM public.financehub_transactions payment
CROSS JOIN public.financehub_transactions counterpart
WHERE payment.narration = 'Card bill payment'
  AND counterpart.narration = 'Card payment counterpart';

SET LOCAL ROLE authenticated;
SELECT set_config(
    'request.jwt.claim.sub',
    '16000000-0000-0000-0000-000000000001',
    true
);

SELECT is(
    (public.list_unified_spending_ledger() ->> 'totalCount')::INTEGER,
    3,
    'manual expense, purchase and refund are visible'
);

SELECT is(
    (public.list_unified_spending_ledger() ->> 'manualCount')::INTEGER,
    1,
    'manual count is reported'
);

SELECT is(
    (public.list_unified_spending_ledger() ->> 'importedCount')::INTEGER,
    2,
    'imported purchase and refund count is reported'
);

SELECT is(
    (public.list_unified_spending_ledger() ->> 'reviewCount')::INTEGER,
    1,
    'unreviewed imported spending is reported'
);

SELECT is(
    (public.list_unified_spending_ledger() ->> 'totalSpent')::NUMERIC,
    250.00::NUMERIC,
    'refunds reduce net spending'
);

SELECT is(
    (
        SELECT count(*)
        FROM jsonb_array_elements(
            public.list_unified_spending_ledger() -> 'items'
        ) item
        WHERE item ->> 'description' = 'Card bill payment'
    ),
    0::BIGINT,
    'confirmed card payments are excluded'
);

SELECT is(
    (
        SELECT count(*)
        FROM jsonb_array_elements(
            public.list_unified_spending_ledger() -> 'items'
        ) item
        WHERE item ->> 'description' = 'Own account transfer'
    ),
    0::BIGINT,
    'transfers are excluded'
);

SELECT is(
    (
        public.list_unified_spending_ledger(
            p_category_id => '46000000-0000-0000-0000-000000000001'
        ) ->> 'totalCount'
    )::INTEGER,
    1,
    'category filtering applies to the unified read model'
);

SELECT is(
    (
        SELECT count(*)
        FROM jsonb_array_elements(
            public.list_unified_spending_ledger() -> 'items'
        ) item
        WHERE item ->> 'source' = 'imported'
    ),
    2::BIGINT,
    'source lineage is returned for imported rows'
);

SELECT set_config(
    'request.jwt.claim.sub',
    '16000000-0000-0000-0000-000000000002',
    true
);

SELECT is(
    (public.list_unified_spending_ledger() ->> 'totalCount')::INTEGER,
    0,
    'another user cannot read the owner ledger'
);

SELECT * FROM finish();
ROLLBACK;
