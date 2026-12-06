-- Atomic, owner-scoped bulk review for imported FinanceHub transactions.

ALTER TABLE public.financehub_transactions
    ADD COLUMN excluded_from_spending BOOLEAN NOT NULL DEFAULT false;

ALTER TABLE public.financehub_transaction_audit
    ADD COLUMN previous_transaction_type TEXT,
    ADD COLUMN new_transaction_type TEXT,
    ADD COLUMN previous_excluded_from_spending BOOLEAN,
    ADD COLUMN new_excluded_from_spending BOOLEAN,
    ADD COLUMN action TEXT NOT NULL DEFAULT 'review';

CREATE OR REPLACE FUNCTION public.list_financehub_transactions(
    p_page INTEGER DEFAULT 1,
    p_page_size INTEGER DEFAULT 25,
    p_search TEXT DEFAULT NULL,
    p_account_id UUID DEFAULT NULL,
    p_category_id UUID DEFAULT NULL,
    p_payment_rail TEXT DEFAULT NULL,
    p_direction TEXT DEFAULT NULL,
    p_needs_review BOOLEAN DEFAULT NULL,
    p_from_date DATE DEFAULT NULL,
    p_to_date DATE DEFAULT NULL,
    p_import_run_id UUID DEFAULT NULL
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, extensions
AS $function$
DECLARE
    current_user_id UUID := auth.uid();
    page_value INTEGER := greatest(coalesce(p_page, 1), 1);
    page_size_value INTEGER := least(greatest(coalesce(p_page_size, 25), 1), 100);
    offset_value INTEGER;
    total_count_value BIGINT;
    review_count_value BIGINT;
    items_value JSONB;
    accounts_value JSONB;
    rails_value JSONB;
BEGIN
    IF current_user_id IS NULL THEN
        RAISE EXCEPTION 'Authentication is required' USING ERRCODE = '42501';
    END IF;

    IF p_direction IS NOT NULL AND p_direction NOT IN ('debit', 'credit') THEN
        RAISE EXCEPTION 'Direction must be debit or credit' USING ERRCODE = '22023';
    END IF;

    IF p_from_date IS NOT NULL AND p_to_date IS NOT NULL AND p_from_date > p_to_date THEN
        RAISE EXCEPTION 'From date cannot be after to date' USING ERRCODE = '22023';
    END IF;

    offset_value := (page_value - 1) * page_size_value;

    SELECT count(*)
    INTO total_count_value
    FROM public.financehub_transactions transaction_row
    WHERE transaction_row.user_id = current_user_id
      AND transaction_row.deleted_at IS NULL
      AND (p_import_run_id IS NULL OR EXISTS (
          SELECT 1
          FROM public.raw_transactions import_raw
          WHERE import_raw.id = transaction_row.raw_transaction_id
            AND import_raw.import_run_id = p_import_run_id
      ))
      AND (p_search IS NULL OR btrim(p_search) = ''
           OR transaction_row.narration ILIKE '%' || btrim(p_search) || '%'
           OR coalesce(transaction_row.merchant_name, '') ILIKE '%' || btrim(p_search) || '%'
           OR coalesce(transaction_row.external_transaction_ref, '') ILIKE '%' || btrim(p_search) || '%')
      AND (p_account_id IS NULL OR transaction_row.account_id = p_account_id)
      AND (p_category_id IS NULL OR transaction_row.category_id = p_category_id)
      AND (p_payment_rail IS NULL OR p_payment_rail = ''
           OR transaction_row.payment_rail = upper(p_payment_rail))
      AND (p_direction IS NULL OR p_direction = ''
           OR transaction_row.direction = p_direction)
      AND (p_needs_review IS NULL OR transaction_row.needs_review = p_needs_review)
      AND (p_from_date IS NULL OR transaction_row.occurred_at >= (p_from_date::timestamp AT TIME ZONE 'Asia/Kolkata'))
      AND (p_to_date IS NULL OR transaction_row.occurred_at < ((p_to_date + 1)::timestamp AT TIME ZONE 'Asia/Kolkata'));

    SELECT count(*)
    INTO review_count_value
    FROM public.financehub_transactions transaction_row
    WHERE transaction_row.user_id = current_user_id
      AND transaction_row.deleted_at IS NULL
      AND (p_import_run_id IS NULL OR EXISTS (
          SELECT 1
          FROM public.raw_transactions import_raw
          WHERE import_raw.id = transaction_row.raw_transaction_id
            AND import_raw.import_run_id = p_import_run_id
      ))
      AND transaction_row.needs_review;

    SELECT coalesce(jsonb_agg(item ORDER BY item_occurred_at DESC), '[]'::jsonb)
    INTO items_value
    FROM (
        SELECT
            transaction_row.occurred_at AS item_occurred_at,
            jsonb_build_object(
                'id', transaction_row.id,
                'occurredAt', transaction_row.occurred_at,
                'postedAt', transaction_row.posted_at,
                'accountId', transaction_row.account_id,
                'accountName', account_row.display_name,
                'sourceType', account_row.source_type,
                'maskedIdentifier', account_row.masked_identifier,
                'narration', transaction_row.narration,
                'merchantName', transaction_row.merchant_name,
                'amount', transaction_row.amount,
                'currency', transaction_row.currency,
                'direction', transaction_row.direction,
                'transactionType', transaction_row.transaction_type,
                'status', transaction_row.status,
                'paymentRail', transaction_row.payment_rail,
                'externalReference', transaction_row.external_transaction_ref,
                'categoryId', transaction_row.category_id,
                'categoryName', category_row.name,
                'categoryColor', category_row.color,
                'needsReview', transaction_row.needs_review,
                'excludedFromSpending', transaction_row.excluded_from_spending,
                'categorySource', transaction_row.category_source,
                'importRunId', raw_row.import_run_id
            ) AS item
        FROM public.financehub_transactions transaction_row
        JOIN public.financial_accounts account_row
          ON account_row.id = transaction_row.account_id
        LEFT JOIN public.categories category_row
          ON category_row.id = transaction_row.category_id
        LEFT JOIN public.raw_transactions raw_row
          ON raw_row.id = transaction_row.raw_transaction_id
        WHERE transaction_row.user_id = current_user_id
          AND transaction_row.deleted_at IS NULL
          AND (p_import_run_id IS NULL OR raw_row.import_run_id = p_import_run_id)
          AND (p_search IS NULL OR btrim(p_search) = ''
               OR transaction_row.narration ILIKE '%' || btrim(p_search) || '%'
               OR coalesce(transaction_row.merchant_name, '') ILIKE '%' || btrim(p_search) || '%'
               OR coalesce(transaction_row.external_transaction_ref, '') ILIKE '%' || btrim(p_search) || '%')
          AND (p_account_id IS NULL OR transaction_row.account_id = p_account_id)
          AND (p_category_id IS NULL OR transaction_row.category_id = p_category_id)
          AND (p_payment_rail IS NULL OR p_payment_rail = ''
               OR transaction_row.payment_rail = upper(p_payment_rail))
          AND (p_direction IS NULL OR p_direction = ''
               OR transaction_row.direction = p_direction)
          AND (p_needs_review IS NULL OR transaction_row.needs_review = p_needs_review)
          AND (p_from_date IS NULL OR transaction_row.occurred_at >= (p_from_date::timestamp AT TIME ZONE 'Asia/Kolkata'))
          AND (p_to_date IS NULL OR transaction_row.occurred_at < ((p_to_date + 1)::timestamp AT TIME ZONE 'Asia/Kolkata'))
        ORDER BY transaction_row.occurred_at DESC, transaction_row.id
        LIMIT page_size_value
        OFFSET offset_value
    ) page_rows;

    SELECT coalesce(
        jsonb_agg(
            jsonb_build_object(
                'id', account_row.id,
                'name', account_row.display_name,
                'sourceType', account_row.source_type,
                'maskedIdentifier', account_row.masked_identifier
            )
            ORDER BY account_row.display_name
        ),
        '[]'::jsonb
    )
    INTO accounts_value
    FROM public.financial_accounts account_row
    WHERE account_row.user_id = current_user_id
      AND account_row.status = 'active';

    SELECT coalesce(jsonb_agg(rail ORDER BY rail), '[]'::jsonb)
    INTO rails_value
    FROM (
        SELECT DISTINCT transaction_row.payment_rail AS rail
        FROM public.financehub_transactions transaction_row
        WHERE transaction_row.user_id = current_user_id
          AND transaction_row.deleted_at IS NULL
          AND transaction_row.payment_rail IS NOT NULL
    ) payment_rails;

    RETURN jsonb_build_object(
        'items', items_value,
        'page', page_value,
        'pageSize', page_size_value,
        'totalCount', total_count_value,
        'totalPages', CASE
            WHEN total_count_value = 0 THEN 0
            ELSE ceil(total_count_value::numeric / page_size_value)::integer
        END,
        'reviewCount', review_count_value,
        'accounts', accounts_value,
        'paymentRails', rails_value
    );
END
$function$;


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
          AND NOT transaction_row.excluded_from_spending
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


CREATE OR REPLACE FUNCTION public.bulk_review_financehub_transactions(
    p_transaction_ids UUID[],
    p_action TEXT,
    p_category_id UUID DEFAULT NULL
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, extensions
AS $function$
DECLARE
    current_user_id UUID := auth.uid();
    transaction_ids UUID[];
    requested_count INTEGER;
    owned_count INTEGER;
    updated_count INTEGER;
    remaining_review_count BIGINT;
BEGIN
    IF current_user_id IS NULL THEN
        RAISE EXCEPTION 'Authentication is required' USING ERRCODE = '42501';
    END IF;

    SELECT coalesce(array_agg(DISTINCT transaction_id), ARRAY[]::UUID[])
    INTO transaction_ids
    FROM unnest(coalesce(p_transaction_ids, ARRAY[]::UUID[])) AS selected(transaction_id)
    WHERE transaction_id IS NOT NULL;

    requested_count := cardinality(transaction_ids);
    IF requested_count < 1 OR requested_count > 100 THEN
        RAISE EXCEPTION 'Select between 1 and 100 transactions'
            USING ERRCODE = '22023';
    END IF;

    IF p_action NOT IN (
        'set_category',
        'mark_reviewed',
        'mark_transfer',
        'exclude_spending',
        'include_spending'
    ) THEN
        RAISE EXCEPTION 'Unsupported bulk review action'
            USING ERRCODE = '22023';
    END IF;

    IF p_action = 'set_category' AND p_category_id IS NULL THEN
        RAISE EXCEPTION 'A category is required'
            USING ERRCODE = '22023';
    END IF;

    PERFORM 1
    FROM public.financehub_transactions transaction_row
    WHERE transaction_row.id = ANY(transaction_ids)
      AND transaction_row.user_id = current_user_id
      AND transaction_row.deleted_at IS NULL
    FOR UPDATE;

    SELECT count(*)
    INTO owned_count
    FROM public.financehub_transactions transaction_row
    WHERE transaction_row.id = ANY(transaction_ids)
      AND transaction_row.user_id = current_user_id
      AND transaction_row.deleted_at IS NULL;

    IF owned_count <> requested_count THEN
        RAISE EXCEPTION 'One or more transactions are unavailable'
            USING ERRCODE = '42501';
    END IF;

    IF p_action = 'set_category' AND EXISTS (
        SELECT 1
        FROM public.financehub_transactions transaction_row
        WHERE transaction_row.id = ANY(transaction_ids)
          AND NOT EXISTS (
              SELECT 1
              FROM public.categories category_row
              WHERE category_row.id = p_category_id
                AND category_row.family_id = transaction_row.family_id
                AND NOT category_row.is_archived
          )
    ) THEN
        RAISE EXCEPTION 'Category is unavailable for these transactions'
            USING ERRCODE = '22023';
    END IF;

    INSERT INTO public.financehub_transaction_audit (
        transaction_id,
        user_id,
        previous_category_id,
        new_category_id,
        previous_needs_review,
        new_needs_review,
        previous_transaction_type,
        new_transaction_type,
        previous_excluded_from_spending,
        new_excluded_from_spending,
        action
    )
    SELECT
        transaction_row.id,
        current_user_id,
        transaction_row.category_id,
        CASE WHEN p_action = 'set_category' THEN p_category_id ELSE transaction_row.category_id END,
        transaction_row.needs_review,
        CASE
            WHEN p_action IN ('mark_reviewed', 'mark_transfer', 'exclude_spending')
                THEN false
            ELSE transaction_row.needs_review
        END,
        transaction_row.transaction_type,
        CASE WHEN p_action = 'mark_transfer' THEN 'transfer' ELSE transaction_row.transaction_type END,
        transaction_row.excluded_from_spending,
        CASE
            WHEN p_action = 'exclude_spending' THEN true
            WHEN p_action IN ('include_spending', 'mark_transfer') THEN false
            ELSE transaction_row.excluded_from_spending
        END,
        p_action
    FROM public.financehub_transactions transaction_row
    WHERE transaction_row.id = ANY(transaction_ids);

    UPDATE public.financehub_transactions transaction_row
    SET
        category_id = CASE
            WHEN p_action = 'set_category' THEN p_category_id
            ELSE transaction_row.category_id
        END,
        category_source = CASE
            WHEN p_action = 'set_category' THEN 'user'
            ELSE transaction_row.category_source
        END,
        category_confidence = CASE
            WHEN p_action = 'set_category' THEN 1
            ELSE transaction_row.category_confidence
        END,
        needs_review = CASE
            WHEN p_action IN ('mark_reviewed', 'mark_transfer', 'exclude_spending')
                THEN false
            ELSE transaction_row.needs_review
        END,
        transaction_type = CASE
            WHEN p_action = 'mark_transfer' THEN 'transfer'
            ELSE transaction_row.transaction_type
        END,
        excluded_from_spending = CASE
            WHEN p_action = 'exclude_spending' THEN true
            WHEN p_action IN ('include_spending', 'mark_transfer') THEN false
            ELSE transaction_row.excluded_from_spending
        END,
        updated_at = now()
    WHERE transaction_row.id = ANY(transaction_ids);

    GET DIAGNOSTICS updated_count = ROW_COUNT;

    SELECT count(*)
    INTO remaining_review_count
    FROM public.financehub_transactions transaction_row
    WHERE transaction_row.user_id = current_user_id
      AND transaction_row.deleted_at IS NULL
      AND transaction_row.needs_review;

    RETURN jsonb_build_object(
        'action', p_action,
        'requestedCount', requested_count,
        'updatedCount', updated_count,
        'remainingReviewCount', remaining_review_count
    );
END
$function$;

REVOKE ALL ON FUNCTION public.bulk_review_financehub_transactions(
    UUID[], TEXT, UUID
) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION public.bulk_review_financehub_transactions(
    UUID[], TEXT, UUID
) TO authenticated;

COMMENT ON COLUMN public.financehub_transactions.excluded_from_spending IS
    'User-controlled reporting exclusion; source transaction and import lineage remain intact.';

COMMENT ON FUNCTION public.bulk_review_financehub_transactions(UUID[], TEXT, UUID) IS
    'Atomically applies one audited review action to up to 100 owned imported transactions.';
