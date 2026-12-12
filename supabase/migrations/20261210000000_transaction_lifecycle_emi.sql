-- Audited transaction lifecycle and canonical-to-EMI lineage.

ALTER TABLE public.emis
    ADD COLUMN source_transaction_id UUID
        REFERENCES public.financehub_transactions(id) ON DELETE SET NULL;

CREATE UNIQUE INDEX ux_emis_source_transaction
    ON public.emis (source_transaction_id)
    WHERE source_transaction_id IS NOT NULL;

CREATE OR REPLACE FUNCTION public.enforce_emi_source_transaction_owner()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $function$
BEGIN
    IF NEW.source_transaction_id IS NULL THEN
        RETURN NEW;
    END IF;

    PERFORM 1
    FROM public.financehub_transactions transaction_row
    WHERE transaction_row.id = NEW.source_transaction_id
      AND transaction_row.user_id = NEW.user_id
      AND transaction_row.deleted_at IS NULL;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'The EMI source transaction must belong to the EMI owner'
            USING ERRCODE = '42501';
    END IF;

    RETURN NEW;
END
$function$;

CREATE TRIGGER enforce_emi_source_transaction_owner
BEFORE INSERT OR UPDATE OF source_transaction_id, user_id ON public.emis
FOR EACH ROW
EXECUTE FUNCTION public.enforce_emi_source_transaction_owner();

ALTER TABLE public.financehub_transaction_audit
    ADD COLUMN previous_status TEXT,
    ADD COLUMN new_status TEXT,
    ADD COLUMN previous_linked_transaction_id UUID,
    ADD COLUMN new_linked_transaction_id UUID;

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
                'categorizationRuleId', transaction_row.categorization_rule_id,
                'categoryExplanation', transaction_row.category_rule_explanation,
                'importRunId', raw_row.import_run_id,
                'linkedTransactionId', transaction_row.linked_transaction_id,
                'emiId', emi_row.id,
                'emiMonthlyAmount', emi_row.monthly_emi,
                'emiTenureMonths', emi_row.tenure_months
            ) AS item
        FROM public.financehub_transactions transaction_row
        JOIN public.financial_accounts account_row
          ON account_row.id = transaction_row.account_id
        LEFT JOIN public.categories category_row
          ON category_row.id = transaction_row.category_id
        LEFT JOIN public.raw_transactions raw_row
          ON raw_row.id = transaction_row.raw_transaction_id
        LEFT JOIN public.emis emi_row
          ON emi_row.source_transaction_id = transaction_row.id
         AND emi_row.user_id = transaction_row.user_id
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




CREATE OR REPLACE FUNCTION public.list_financehub_lifecycle_candidates(
    p_transaction_id UUID
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, extensions
AS $function$
DECLARE
    current_user_id UUID := auth.uid();
    source_row public.financehub_transactions%ROWTYPE;
    items_value JSONB;
BEGIN
    IF current_user_id IS NULL THEN
        RAISE EXCEPTION 'Authentication is required' USING ERRCODE = '42501';
    END IF;

    SELECT * INTO source_row
    FROM public.financehub_transactions
    WHERE id = p_transaction_id
      AND user_id = current_user_id
      AND deleted_at IS NULL;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Transaction not found' USING ERRCODE = '42501';
    END IF;

    SELECT coalesce(jsonb_agg(item ORDER BY occurred_value DESC), '[]'::JSONB)
    INTO items_value
    FROM (
        SELECT
            candidate.occurred_at AS occurred_value,
            jsonb_build_object(
                'id', candidate.id,
                'occurredAt', candidate.occurred_at,
                'description', coalesce(
                    nullif(candidate.merchant_name, ''),
                    candidate.narration,
                    'Credit transaction'
                ),
                'amount', candidate.amount,
                'currency', candidate.currency,
                'accountName', account_row.display_name,
                'transactionType', candidate.transaction_type
            ) AS item
        FROM public.financehub_transactions candidate
        JOIN public.financial_accounts account_row ON account_row.id = candidate.account_id
        WHERE candidate.user_id = current_user_id
          AND candidate.id <> source_row.id
          AND candidate.deleted_at IS NULL
          AND candidate.status = 'posted'
          AND candidate.direction <> source_row.direction
          AND candidate.currency = source_row.currency
          AND candidate.amount <= source_row.amount
          AND candidate.linked_transaction_id IS NULL
          AND abs(candidate.occurred_at::DATE - source_row.occurred_at::DATE) <= 90
        ORDER BY candidate.occurred_at DESC, candidate.id
        LIMIT 50
    ) candidates;

    RETURN jsonb_build_object('items', items_value);
END
$function$;

CREATE OR REPLACE FUNCTION public.update_financehub_transaction_lifecycle(
    p_transaction_id UUID,
    p_action TEXT,
    p_linked_transaction_id UUID DEFAULT NULL,
    p_lender_name TEXT DEFAULT NULL,
    p_monthly_emi NUMERIC DEFAULT NULL,
    p_tenure_months INTEGER DEFAULT NULL,
    p_start_date DATE DEFAULT NULL
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, extensions
AS $function$
DECLARE
    current_user_id UUID := auth.uid();
    transaction_row public.financehub_transactions%ROWTYPE;
    linked_row public.financehub_transactions%ROWTYPE;
    action_value TEXT := lower(coalesce(p_action, ''));
    emi_id_value UUID;
    resulting_status TEXT;
    resulting_link UUID;
BEGIN
    IF current_user_id IS NULL THEN
        RAISE EXCEPTION 'Authentication is required' USING ERRCODE = '42501';
    END IF;
    IF action_value NOT IN ('mark_posted', 'mark_reversed', 'link_refund', 'convert_emi') THEN
        RAISE EXCEPTION 'Unsupported lifecycle action' USING ERRCODE = '22023';
    END IF;

    SELECT * INTO transaction_row
    FROM public.financehub_transactions
    WHERE id = p_transaction_id
      AND user_id = current_user_id
      AND deleted_at IS NULL
    FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Transaction not found' USING ERRCODE = '42501';
    END IF;

    IF action_value = 'mark_posted' THEN
        IF transaction_row.status <> 'pending' THEN
            RAISE EXCEPTION 'Only pending transactions can be posted' USING ERRCODE = '22023';
        END IF;

        INSERT INTO public.financehub_transaction_audit (
            transaction_id, user_id, previous_category_id, new_category_id,
            previous_needs_review, new_needs_review,
            previous_transaction_type, new_transaction_type,
            previous_excluded_from_spending, new_excluded_from_spending,
            previous_status, new_status,
            previous_linked_transaction_id, new_linked_transaction_id, action
        ) VALUES (
            transaction_row.id, current_user_id,
            transaction_row.category_id, transaction_row.category_id,
            transaction_row.needs_review, false,
            transaction_row.transaction_type, transaction_row.transaction_type,
            transaction_row.excluded_from_spending, transaction_row.excluded_from_spending,
            transaction_row.status, 'posted',
            transaction_row.linked_transaction_id, transaction_row.linked_transaction_id,
            'mark_posted'
        );

        UPDATE public.financehub_transactions
        SET status = 'posted', posted_at = coalesce(posted_at, now()),
            needs_review = false, updated_at = now()
        WHERE id = transaction_row.id;

    ELSIF action_value IN ('mark_reversed', 'link_refund') THEN
        IF action_value = 'link_refund'
           AND (transaction_row.status <> 'posted' OR transaction_row.direction <> 'debit') THEN
            RAISE EXCEPTION 'Refunds can only be linked to posted debit transactions'
                USING ERRCODE = '22023';
        END IF;
        IF action_value = 'mark_reversed'
           AND transaction_row.status NOT IN ('pending', 'posted') THEN
            RAISE EXCEPTION 'Only pending or posted transactions can be reversed'
                USING ERRCODE = '22023';
        END IF;

        IF transaction_row.linked_transaction_id IS NOT NULL THEN
            RAISE EXCEPTION 'This transaction already has a linked counterpart'
                USING ERRCODE = '22023';
        END IF;

        IF p_linked_transaction_id IS NOT NULL THEN
            SELECT * INTO linked_row
            FROM public.financehub_transactions
            WHERE id = p_linked_transaction_id
              AND user_id = current_user_id
              AND deleted_at IS NULL
            FOR UPDATE;

            IF NOT FOUND
               OR linked_row.id = transaction_row.id
               OR linked_row.direction = transaction_row.direction
               OR linked_row.currency <> transaction_row.currency
               OR linked_row.amount > transaction_row.amount
               OR linked_row.linked_transaction_id IS NOT NULL THEN
                RAISE EXCEPTION 'The selected linked transaction is unavailable'
                    USING ERRCODE = '22023';
            END IF;
        ELSIF action_value = 'link_refund' THEN
            RAISE EXCEPTION 'Choose the refund transaction' USING ERRCODE = '22023';
        END IF;

        INSERT INTO public.financehub_transaction_audit (
            transaction_id, user_id, previous_category_id, new_category_id,
            previous_needs_review, new_needs_review,
            previous_transaction_type, new_transaction_type,
            previous_excluded_from_spending, new_excluded_from_spending,
            previous_status, new_status,
            previous_linked_transaction_id, new_linked_transaction_id, action
        ) VALUES (
            transaction_row.id, current_user_id,
            transaction_row.category_id, transaction_row.category_id,
            transaction_row.needs_review, false,
            transaction_row.transaction_type, transaction_row.transaction_type,
            transaction_row.excluded_from_spending, transaction_row.excluded_from_spending,
            transaction_row.status,
            CASE WHEN action_value = 'mark_reversed' THEN 'reversed' ELSE transaction_row.status END,
            transaction_row.linked_transaction_id, p_linked_transaction_id,
            action_value
        );

        UPDATE public.financehub_transactions
        SET
            status = CASE WHEN action_value = 'mark_reversed' THEN 'reversed' ELSE status END,
            linked_transaction_id = p_linked_transaction_id,
            needs_review = false,
            updated_at = now()
        WHERE id = transaction_row.id;

        IF p_linked_transaction_id IS NOT NULL THEN
            INSERT INTO public.financehub_transaction_audit (
                transaction_id, user_id, previous_category_id, new_category_id,
                previous_needs_review, new_needs_review,
                previous_transaction_type, new_transaction_type,
                previous_excluded_from_spending, new_excluded_from_spending,
                previous_status, new_status,
                previous_linked_transaction_id, new_linked_transaction_id, action
            ) VALUES (
                linked_row.id, current_user_id,
                linked_row.category_id, linked_row.category_id,
                linked_row.needs_review, false,
                linked_row.transaction_type,
                CASE
                    WHEN action_value = 'link_refund' THEN 'refund'
                    ELSE linked_row.transaction_type
                END,
                linked_row.excluded_from_spending, linked_row.excluded_from_spending,
                linked_row.status,
                CASE
                    WHEN action_value = 'mark_reversed' THEN 'reversed'
                    ELSE linked_row.status
                END,
                linked_row.linked_transaction_id, transaction_row.id,
                action_value
            );

            UPDATE public.financehub_transactions
            SET transaction_type = CASE
                    WHEN action_value = 'link_refund' THEN 'refund'
                    ELSE transaction_type
                END,
                status = CASE
                    WHEN action_value = 'mark_reversed' THEN 'reversed'
                    ELSE status
                END,
                linked_transaction_id = transaction_row.id,
                needs_review = false,
                updated_at = now()
            WHERE id = linked_row.id;
        END IF;

    ELSE
        IF transaction_row.status <> 'posted'
           OR transaction_row.direction <> 'debit'
           OR transaction_row.transaction_type <> 'purchase' THEN
            RAISE EXCEPTION 'Only posted purchase debits can be converted to EMI'
                USING ERRCODE = '22023';
        END IF;
        IF length(btrim(coalesce(p_lender_name, ''))) NOT BETWEEN 1 AND 80
           OR coalesce(p_monthly_emi, 0) <= 0
           OR coalesce(p_tenure_months, 0) NOT BETWEEN 2 AND 120
           OR p_start_date IS NULL THEN
            RAISE EXCEPTION 'Complete the EMI lender, amount, tenure and start date'
                USING ERRCODE = '22023';
        END IF;
        IF p_monthly_emi * p_tenure_months < transaction_row.amount THEN
            RAISE EXCEPTION 'Total EMI payments cannot be below the purchase amount'
                USING ERRCODE = '22023';
        END IF;
        IF EXISTS (
            SELECT 1 FROM public.emis WHERE source_transaction_id = transaction_row.id
        ) THEN
            RAISE EXCEPTION 'This transaction already has an EMI plan'
                USING ERRCODE = '22023';
        END IF;

        INSERT INTO public.emis (
            user_id, lender_name, principal, monthly_emi,
            start_date, tenure_months, source_transaction_id
        ) VALUES (
            current_user_id, btrim(p_lender_name), transaction_row.amount,
            p_monthly_emi, p_start_date, p_tenure_months, transaction_row.id
        )
        RETURNING id INTO emi_id_value;

        INSERT INTO public.financehub_transaction_audit (
            transaction_id, user_id, previous_category_id, new_category_id,
            previous_needs_review, new_needs_review,
            previous_transaction_type, new_transaction_type,
            previous_excluded_from_spending, new_excluded_from_spending,
            previous_status, new_status,
            previous_linked_transaction_id, new_linked_transaction_id, action
        ) VALUES (
            transaction_row.id, current_user_id,
            transaction_row.category_id, transaction_row.category_id,
            transaction_row.needs_review, false,
            transaction_row.transaction_type, transaction_row.transaction_type,
            transaction_row.excluded_from_spending, transaction_row.excluded_from_spending,
            transaction_row.status, transaction_row.status,
            transaction_row.linked_transaction_id, transaction_row.linked_transaction_id,
            'convert_emi'
        );

        UPDATE public.financehub_transactions
        SET needs_review = false, updated_at = now()
        WHERE id = transaction_row.id;
    END IF;

    SELECT status, linked_transaction_id INTO resulting_status, resulting_link
    FROM public.financehub_transactions WHERE id = transaction_row.id;

    RETURN jsonb_build_object(
        'id', transaction_row.id,
        'action', action_value,
        'status', resulting_status,
        'linkedTransactionId', resulting_link,
        'emiId', emi_id_value
    );
END
$function$;

REVOKE ALL ON FUNCTION public.list_financehub_lifecycle_candidates(UUID) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.update_financehub_transaction_lifecycle(
    UUID, TEXT, UUID, TEXT, NUMERIC, INTEGER, DATE
) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION public.list_financehub_lifecycle_candidates(UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION public.update_financehub_transaction_lifecycle(
    UUID, TEXT, UUID, TEXT, NUMERIC, INTEGER, DATE
) TO authenticated;

COMMENT ON COLUMN public.emis.source_transaction_id IS
    'Optional canonical imported purchase that created this user-owned EMI plan.';
