-- Unified dashboard read model for manual expenses and owned imported spending.
-- This function does not copy imported transactions into the expenses table.

CREATE OR REPLACE FUNCTION public.list_unified_spending_ledger(
    p_start_date DATE DEFAULT NULL,
    p_end_date DATE DEFAULT NULL,
    p_category_id UUID DEFAULT NULL,
    p_limit INTEGER DEFAULT 500
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, extensions
AS $function$
DECLARE
    current_user_id UUID := auth.uid();
    current_family_id UUID;
    limit_value INTEGER := least(greatest(coalesce(p_limit, 500), 1), 500);
    result_value JSONB;
BEGIN
    IF current_user_id IS NULL THEN
        RAISE EXCEPTION 'Authentication is required' USING ERRCODE = '42501';
    END IF;

    IF p_start_date IS NOT NULL AND p_end_date IS NOT NULL
       AND p_start_date > p_end_date THEN
        RAISE EXCEPTION 'Start date cannot be after end date'
            USING ERRCODE = '22023';
    END IF;

    SELECT family_id
    INTO current_family_id
    FROM public.family_members
    WHERE user_id = current_user_id
    ORDER BY joined_at
    LIMIT 1;

    IF current_family_id IS NULL THEN
        RAISE EXCEPTION 'A family membership is required'
            USING ERRCODE = '42501';
    END IF;

    WITH ledger_entries AS (
        SELECT
            expense_row.id,
            'manual'::TEXT AS source,
            expense_row.id AS expense_id,
            NULL::UUID AS transaction_id,
            expense_row.date AS occurred_on,
            expense_row.created_at AS created_at,
            expense_row.amount::NUMERIC AS amount,
            expense_row.amount::NUMERIC AS signed_amount,
            'debit'::TEXT AS direction,
            'cash'::TEXT AS transaction_type,
            coalesce(nullif(expense_row.note, ''), 'Manual expense') AS description,
            expense_row.category_id,
            category_row.name AS category_name,
            category_row.color AS category_color,
            false AS needs_review,
            expense_row.is_recurring,
            expense_row.receipt_url,
            NULL::TEXT AS account_name
        FROM public.expenses expense_row
        LEFT JOIN public.categories category_row
          ON category_row.id = expense_row.category_id
        WHERE expense_row.user_id = current_user_id
          AND expense_row.family_id = current_family_id
          AND expense_row.deleted_at IS NULL
          AND (p_start_date IS NULL OR expense_row.date >= p_start_date)
          AND (p_end_date IS NULL OR expense_row.date <= p_end_date)
          AND (p_category_id IS NULL OR expense_row.category_id = p_category_id)

        UNION ALL

        SELECT
            transaction_row.id,
            'imported'::TEXT AS source,
            NULL::UUID AS expense_id,
            transaction_row.id AS transaction_id,
            (transaction_row.occurred_at AT TIME ZONE 'Asia/Kolkata')::DATE AS occurred_on,
            transaction_row.created_at AS created_at,
            transaction_row.amount::NUMERIC AS amount,
            CASE
                WHEN transaction_row.direction = 'credit'
                    THEN -transaction_row.amount
                ELSE transaction_row.amount
            END::NUMERIC AS signed_amount,
            transaction_row.direction,
            transaction_row.transaction_type,
            coalesce(
                nullif(transaction_row.merchant_name, ''),
                nullif(transaction_row.narration, ''),
                'Imported transaction'
            ) AS description,
            transaction_row.category_id,
            category_row.name AS category_name,
            category_row.color AS category_color,
            transaction_row.needs_review,
            false AS is_recurring,
            NULL::TEXT AS receipt_url,
            account_row.display_name AS account_name
        FROM public.financehub_transactions transaction_row
        JOIN public.financial_accounts account_row
          ON account_row.id = transaction_row.account_id
        LEFT JOIN public.categories category_row
          ON category_row.id = transaction_row.category_id
        WHERE transaction_row.user_id = current_user_id
          AND transaction_row.family_id = current_family_id
          AND transaction_row.deleted_at IS NULL
          AND transaction_row.status = 'posted'
          AND (
              (
                  transaction_row.direction = 'debit'
                  AND transaction_row.transaction_type IN (
                      'purchase', 'fee', 'cash', 'adjustment'
                  )
              )
              OR (
                  transaction_row.direction = 'credit'
                  AND transaction_row.transaction_type = 'refund'
              )
          )
          AND NOT EXISTS (
              SELECT 1
              FROM public.transaction_matches match_row
              WHERE match_row.user_id = current_user_id
                AND match_row.status = 'confirmed'
                AND match_row.match_type IN ('transfer', 'card_payment')
                AND (
                    match_row.transaction_id = transaction_row.id
                    OR match_row.candidate_transaction_id = transaction_row.id
                )
          )
          AND (
              p_start_date IS NULL
              OR transaction_row.occurred_at >=
                 (p_start_date::TIMESTAMP AT TIME ZONE 'Asia/Kolkata')
          )
          AND (
              p_end_date IS NULL
              OR transaction_row.occurred_at <
                 ((p_end_date + 1)::TIMESTAMP AT TIME ZONE 'Asia/Kolkata')
          )
          AND (
              p_category_id IS NULL
              OR transaction_row.category_id = p_category_id
          )
    ),
    visible_entries AS (
        SELECT *
        FROM ledger_entries
        ORDER BY occurred_on DESC, created_at DESC, id
        LIMIT limit_value
    )
    SELECT jsonb_build_object(
        'items',
        (
            SELECT coalesce(
                jsonb_agg(
                    jsonb_build_object(
                        'id', entry.id,
                        'source', entry.source,
                        'expenseId', entry.expense_id,
                        'transactionId', entry.transaction_id,
                        'date', entry.occurred_on,
                        'amount', entry.amount,
                        'signedAmount', entry.signed_amount,
                        'direction', entry.direction,
                        'transactionType', entry.transaction_type,
                        'description', entry.description,
                        'note', entry.description,
                        'categoryId', entry.category_id,
                        'categoryName', entry.category_name,
                        'categoryColor', entry.category_color,
                        'needsReview', entry.needs_review,
                        'isRecurring', entry.is_recurring,
                        'receiptUrl', entry.receipt_url,
                        'accountName', entry.account_name
                    )
                    ORDER BY entry.occurred_on DESC, entry.created_at DESC, entry.id
                ),
                '[]'::JSONB
            )
            FROM visible_entries entry
        ),
        'totalCount', (SELECT count(*) FROM ledger_entries),
        'manualCount', (
            SELECT count(*) FROM ledger_entries WHERE source = 'manual'
        ),
        'importedCount', (
            SELECT count(*) FROM ledger_entries WHERE source = 'imported'
        ),
        'reviewCount', (
            SELECT count(*) FROM ledger_entries WHERE needs_review
        ),
        'totalSpent', coalesce(
            (SELECT sum(signed_amount) FROM ledger_entries),
            0
        ),
        'averageExpense', coalesce(
            (
                SELECT
                    sum(signed_amount)
                    / nullif(count(*) FILTER (WHERE signed_amount > 0), 0)
                FROM ledger_entries
            ),
            0
        ),
        'topCategoryId', (
            SELECT category_id
            FROM ledger_entries
            WHERE category_id IS NOT NULL
            GROUP BY category_id
            ORDER BY sum(signed_amount) DESC, category_id
            LIMIT 1
        ),
        'limited', (SELECT count(*) FROM ledger_entries) > limit_value
    )
    INTO result_value;

    RETURN result_value;
END
$function$;

REVOKE ALL ON FUNCTION public.list_unified_spending_ledger(
    DATE, DATE, UUID, INTEGER
) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION public.list_unified_spending_ledger(
    DATE, DATE, UUID, INTEGER
) TO authenticated;

COMMENT ON FUNCTION public.list_unified_spending_ledger(
    DATE, DATE, UUID, INTEGER
) IS
    'Returns owned manual expenses and owned imported spending as one dashboard read model without duplicating source rows.';
