-- Deterministic transfer and credit-card payment matching.
-- Suggestions never affect spending until explicitly confirmed by the owner.

CREATE TABLE public.transaction_match_audit (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    match_id UUID REFERENCES public.transaction_matches(id) ON DELETE SET NULL,
    user_id UUID NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
    action TEXT NOT NULL CHECK (action IN ('confirmed', 'rejected', 'conflict_rejected')),
    previous_status TEXT NOT NULL,
    new_status TEXT NOT NULL,
    match_snapshot JSONB NOT NULL,
    changed_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

ALTER TABLE public.transaction_match_audit ENABLE ROW LEVEL SECURITY;

CREATE POLICY "Users read own transaction match audit"
    ON public.transaction_match_audit
    FOR SELECT TO authenticated
    USING (user_id = auth.uid());

CREATE INDEX ix_transaction_matches_user_status
    ON public.transaction_matches (user_id, status, created_at DESC);

CREATE OR REPLACE FUNCTION public.suggest_financehub_matches_for_transaction(
    p_transaction_id UUID
)
RETURNS INTEGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, extensions
AS $function$
DECLARE
    target_row public.financehub_transactions%ROWTYPE;
    created_count INTEGER := 0;
BEGIN
    SELECT * INTO target_row
    FROM public.financehub_transactions
    WHERE id = p_transaction_id
      AND deleted_at IS NULL
      AND status = 'posted';

    IF NOT FOUND OR target_row.transaction_type IN ('refund', 'income') THEN
        RETURN 0;
    END IF;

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
        target_row.user_id,
        least(target_row.id, candidate_row.id),
        greatest(target_row.id, candidate_row.id),
        CASE
            WHEN (
                target_account.source_type = 'credit_card'
                AND candidate_account.source_type <> 'credit_card'
                AND target_row.direction = 'credit'
                AND candidate_row.direction = 'debit'
            ) OR (
                candidate_account.source_type = 'credit_card'
                AND target_account.source_type <> 'credit_card'
                AND candidate_row.direction = 'credit'
                AND target_row.direction = 'debit'
            )
            THEN 'card_payment'
            ELSE 'transfer'
        END,
        least(
            1::NUMERIC,
            0.70
            + CASE
                WHEN target_row.occurred_at::DATE = candidate_row.occurred_at::DATE THEN 0.20
                WHEN abs(target_row.occurred_at::DATE - candidate_row.occurred_at::DATE) <= 1 THEN 0.15
                ELSE 0.10
              END
            + CASE
                WHEN target_row.external_transaction_ref IS NOT NULL
                 AND target_row.external_transaction_ref = candidate_row.external_transaction_ref
                THEN 0.10
                WHEN coalesce(target_row.payment_rail, '') = coalesce(candidate_row.payment_rail, '')
                 AND target_row.payment_rail IS NOT NULL
                THEN 0.05
                ELSE 0
              END
            + CASE
                WHEN target_account.source_type = 'credit_card'
                  OR candidate_account.source_type = 'credit_card'
                THEN 0.05
                ELSE 0
              END
        )::NUMERIC(5,4),
        jsonb_build_array(
            'Exact amount and currency',
            concat(
                'Opposite directions on ',
                target_account.display_name,
                ' and ',
                candidate_account.display_name
            ),
            concat(
                abs(target_row.occurred_at::DATE - candidate_row.occurred_at::DATE),
                '-day posting difference'
            )
        ),
        'suggested'
    FROM public.financehub_transactions candidate_row
    JOIN public.financial_accounts candidate_account
      ON candidate_account.id = candidate_row.account_id
    JOIN public.financial_accounts target_account
      ON target_account.id = target_row.account_id
    WHERE candidate_row.user_id = target_row.user_id
      AND candidate_row.id <> target_row.id
      AND candidate_row.account_id <> target_row.account_id
      AND candidate_row.deleted_at IS NULL
      AND candidate_row.status = 'posted'
      AND candidate_row.transaction_type NOT IN ('refund', 'income')
      AND candidate_row.direction <> target_row.direction
      AND candidate_row.amount = target_row.amount
      AND candidate_row.currency = target_row.currency
      AND abs(candidate_row.occurred_at::DATE - target_row.occurred_at::DATE) <= 3
    ON CONFLICT (transaction_id, candidate_transaction_id, match_type) DO NOTHING;

    GET DIAGNOSTICS created_count = ROW_COUNT;
    RETURN created_count;
END
$function$;

CREATE OR REPLACE FUNCTION public.suggest_match_after_transaction_insert()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, extensions
AS $function$
BEGIN
    PERFORM public.suggest_financehub_matches_for_transaction(NEW.id);
    RETURN NEW;
END
$function$;

DROP TRIGGER IF EXISTS suggest_match_after_insert
    ON public.financehub_transactions;

CREATE TRIGGER suggest_match_after_insert
AFTER INSERT ON public.financehub_transactions
FOR EACH ROW
EXECUTE FUNCTION public.suggest_match_after_transaction_insert();

CREATE OR REPLACE FUNCTION public.refresh_financehub_match_suggestions()
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, extensions
AS $function$
DECLARE
    current_user_id UUID := auth.uid();
    transaction_id_value UUID;
    created_count INTEGER := 0;
BEGIN
    IF current_user_id IS NULL THEN
        RAISE EXCEPTION 'Authentication is required' USING ERRCODE = '42501';
    END IF;

    FOR transaction_id_value IN
        SELECT id
        FROM public.financehub_transactions
        WHERE user_id = current_user_id
          AND deleted_at IS NULL
          AND status = 'posted'
          AND transaction_type NOT IN ('refund', 'income')
        ORDER BY occurred_at, id
    LOOP
        created_count := created_count
            + public.suggest_financehub_matches_for_transaction(transaction_id_value);
    END LOOP;

    RETURN jsonb_build_object('createdCount', created_count);
END
$function$;

CREATE OR REPLACE FUNCTION public.list_financehub_transaction_matches(
    p_status TEXT DEFAULT 'suggested',
    p_page INTEGER DEFAULT 1,
    p_page_size INTEGER DEFAULT 20
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, extensions
AS $function$
DECLARE
    current_user_id UUID := auth.uid();
    page_value INTEGER := greatest(coalesce(p_page, 1), 1);
    page_size_value INTEGER := least(greatest(coalesce(p_page_size, 20), 1), 50);
    status_value TEXT := lower(coalesce(p_status, 'suggested'));
    total_value BIGINT;
    items_value JSONB;
BEGIN
    IF current_user_id IS NULL THEN
        RAISE EXCEPTION 'Authentication is required' USING ERRCODE = '42501';
    END IF;
    IF status_value NOT IN ('suggested', 'confirmed', 'rejected', 'all') THEN
        RAISE EXCEPTION 'Unsupported match status' USING ERRCODE = '22023';
    END IF;

    SELECT count(*) INTO total_value
    FROM public.transaction_matches match_row
    WHERE match_row.user_id = current_user_id
      AND (status_value = 'all' OR match_row.status = status_value);

    SELECT coalesce(jsonb_agg(item ORDER BY created_value DESC), '[]'::JSONB)
    INTO items_value
    FROM (
        SELECT
            match_row.created_at AS created_value,
            jsonb_build_object(
                'id', match_row.id,
                'matchType', match_row.match_type,
                'score', match_row.score,
                'reasons', match_row.reasons,
                'status', match_row.status,
                'reviewedAt', match_row.reviewed_at,
                'createdAt', match_row.created_at,
                'transaction', jsonb_build_object(
                    'id', left_transaction.id,
                    'occurredAt', left_transaction.occurred_at,
                    'description', coalesce(
                        nullif(left_transaction.merchant_name, ''),
                        left_transaction.narration,
                        'Imported transaction'
                    ),
                    'amount', left_transaction.amount,
                    'currency', left_transaction.currency,
                    'direction', left_transaction.direction,
                    'accountId', left_transaction.account_id,
                    'accountName', left_account.display_name,
                    'sourceType', left_account.source_type,
                    'maskedIdentifier', left_account.masked_identifier
                ),
                'candidate', jsonb_build_object(
                    'id', right_transaction.id,
                    'occurredAt', right_transaction.occurred_at,
                    'description', coalesce(
                        nullif(right_transaction.merchant_name, ''),
                        right_transaction.narration,
                        'Imported transaction'
                    ),
                    'amount', right_transaction.amount,
                    'currency', right_transaction.currency,
                    'direction', right_transaction.direction,
                    'accountId', right_transaction.account_id,
                    'accountName', right_account.display_name,
                    'sourceType', right_account.source_type,
                    'maskedIdentifier', right_account.masked_identifier
                )
            ) AS item
        FROM public.transaction_matches match_row
        JOIN public.financehub_transactions left_transaction
          ON left_transaction.id = match_row.transaction_id
        JOIN public.financial_accounts left_account
          ON left_account.id = left_transaction.account_id
        JOIN public.financehub_transactions right_transaction
          ON right_transaction.id = match_row.candidate_transaction_id
        JOIN public.financial_accounts right_account
          ON right_account.id = right_transaction.account_id
        WHERE match_row.user_id = current_user_id
          AND (status_value = 'all' OR match_row.status = status_value)
        ORDER BY match_row.created_at DESC, match_row.id
        LIMIT page_size_value
        OFFSET (page_value - 1) * page_size_value
    ) match_page;

    RETURN jsonb_build_object(
        'items', items_value,
        'page', page_value,
        'pageSize', page_size_value,
        'totalCount', total_value,
        'totalPages', CASE
            WHEN total_value = 0 THEN 0
            ELSE ceil(total_value::NUMERIC / page_size_value)::INTEGER
        END,
        'suggestedCount', (
            SELECT count(*) FROM public.transaction_matches
            WHERE user_id = current_user_id AND status = 'suggested'
        ),
        'confirmedCount', (
            SELECT count(*) FROM public.transaction_matches
            WHERE user_id = current_user_id AND status = 'confirmed'
        ),
        'rejectedCount', (
            SELECT count(*) FROM public.transaction_matches
            WHERE user_id = current_user_id AND status = 'rejected'
        )
    );
END
$function$;

CREATE OR REPLACE FUNCTION public.review_financehub_transaction_match(
    p_match_id UUID,
    p_decision TEXT
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, extensions
AS $function$
DECLARE
    current_user_id UUID := auth.uid();
    match_row public.transaction_matches%ROWTYPE;
    left_transaction public.financehub_transactions%ROWTYPE;
    right_transaction public.financehub_transactions%ROWTYPE;
    decision_value TEXT := lower(coalesce(p_decision, ''));
    conflict_count INTEGER := 0;
    snapshot_value JSONB;
BEGIN
    IF current_user_id IS NULL THEN
        RAISE EXCEPTION 'Authentication is required' USING ERRCODE = '42501';
    END IF;
    IF decision_value NOT IN ('confirmed', 'rejected') THEN
        RAISE EXCEPTION 'Decision must be confirmed or rejected' USING ERRCODE = '22023';
    END IF;

    SELECT * INTO match_row
    FROM public.transaction_matches
    WHERE id = p_match_id AND user_id = current_user_id
    FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Transaction match not found' USING ERRCODE = '42501';
    END IF;

    IF match_row.status = decision_value THEN
        RETURN jsonb_build_object(
            'id', match_row.id,
            'status', match_row.status,
            'conflictsRejected', 0
        );
    END IF;

    IF match_row.status <> 'suggested' THEN
        RAISE EXCEPTION 'Only suggested matches can be reviewed' USING ERRCODE = '22023';
    END IF;

    SELECT * INTO left_transaction
    FROM public.financehub_transactions
    WHERE id = match_row.transaction_id
      AND user_id = current_user_id
      AND deleted_at IS NULL
    FOR UPDATE;

    SELECT * INTO right_transaction
    FROM public.financehub_transactions
    WHERE id = match_row.candidate_transaction_id
      AND user_id = current_user_id
      AND deleted_at IS NULL
    FOR UPDATE;

    IF left_transaction.id IS NULL OR right_transaction.id IS NULL THEN
        RAISE EXCEPTION 'Matched transactions are unavailable' USING ERRCODE = '42501';
    END IF;

    IF decision_value = 'confirmed' AND EXISTS (
        SELECT 1
        FROM public.transaction_matches confirmed_match
        WHERE confirmed_match.user_id = current_user_id
          AND confirmed_match.status = 'confirmed'
          AND confirmed_match.id <> match_row.id
          AND (
              confirmed_match.transaction_id IN (
                  match_row.transaction_id,
                  match_row.candidate_transaction_id
              )
              OR confirmed_match.candidate_transaction_id IN (
                  match_row.transaction_id,
                  match_row.candidate_transaction_id
              )
          )
    ) THEN
        RAISE EXCEPTION 'One of these transactions already has a confirmed match'
            USING ERRCODE = '22023';
    END IF;

    snapshot_value := jsonb_build_object(
        'id', match_row.id,
        'matchType', match_row.match_type,
        'score', match_row.score,
        'transactionId', match_row.transaction_id,
        'candidateTransactionId', match_row.candidate_transaction_id
    );

    UPDATE public.transaction_matches
    SET status = decision_value, reviewed_at = now()
    WHERE id = match_row.id;

    INSERT INTO public.transaction_match_audit (
        match_id, user_id, action, previous_status, new_status, match_snapshot
    ) VALUES (
        match_row.id,
        current_user_id,
        decision_value,
        match_row.status,
        decision_value,
        snapshot_value
    );

    IF decision_value = 'confirmed' THEN
        INSERT INTO public.financehub_transaction_audit (
            transaction_id, user_id, previous_category_id, new_category_id,
            previous_needs_review, new_needs_review,
            previous_transaction_type, new_transaction_type,
            previous_excluded_from_spending, new_excluded_from_spending, action
        )
        SELECT
            transaction_row.id,
            current_user_id,
            transaction_row.category_id,
            transaction_row.category_id,
            transaction_row.needs_review,
            false,
            transaction_row.transaction_type,
            CASE
                WHEN match_row.match_type = 'transfer' THEN 'transfer'
                ELSE transaction_row.transaction_type
            END,
            transaction_row.excluded_from_spending,
            transaction_row.excluded_from_spending,
            'match_confirm'
        FROM public.financehub_transactions transaction_row
        WHERE transaction_row.id IN (
            match_row.transaction_id,
            match_row.candidate_transaction_id
        );

        UPDATE public.financehub_transactions transaction_row
        SET
            transaction_type = CASE
                WHEN match_row.match_type = 'transfer' THEN 'transfer'
                ELSE transaction_row.transaction_type
            END,
            needs_review = false,
            updated_at = now()
        WHERE transaction_row.id IN (
            match_row.transaction_id,
            match_row.candidate_transaction_id
        );

        WITH rejected AS (
            UPDATE public.transaction_matches conflicting_match
            SET status = 'rejected', reviewed_at = now()
            WHERE conflicting_match.user_id = current_user_id
              AND conflicting_match.status = 'suggested'
              AND conflicting_match.id <> match_row.id
              AND (
                  conflicting_match.transaction_id IN (
                      match_row.transaction_id,
                      match_row.candidate_transaction_id
                  )
                  OR conflicting_match.candidate_transaction_id IN (
                      match_row.transaction_id,
                      match_row.candidate_transaction_id
                  )
              )
            RETURNING conflicting_match.*
        )
        INSERT INTO public.transaction_match_audit (
            match_id, user_id, action, previous_status, new_status, match_snapshot
        )
        SELECT
            rejected.id,
            current_user_id,
            'conflict_rejected',
            'suggested',
            'rejected',
            jsonb_build_object(
                'id', rejected.id,
                'matchType', rejected.match_type,
                'score', rejected.score,
                'transactionId', rejected.transaction_id,
                'candidateTransactionId', rejected.candidate_transaction_id
            )
        FROM rejected;

        GET DIAGNOSTICS conflict_count = ROW_COUNT;
    END IF;

    RETURN jsonb_build_object(
        'id', match_row.id,
        'status', decision_value,
        'matchType', match_row.match_type,
        'conflictsRejected', conflict_count
    );
END
$function$;

REVOKE INSERT, UPDATE, DELETE ON public.transaction_matches FROM authenticated;
REVOKE ALL ON public.transaction_match_audit FROM PUBLIC, anon;
GRANT SELECT ON public.transaction_match_audit TO authenticated;

REVOKE ALL ON FUNCTION public.suggest_financehub_matches_for_transaction(UUID) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.refresh_financehub_match_suggestions() FROM PUBLIC;
REVOKE ALL ON FUNCTION public.list_financehub_transaction_matches(TEXT, INTEGER, INTEGER) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.review_financehub_transaction_match(UUID, TEXT) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION public.refresh_financehub_match_suggestions() TO authenticated;
GRANT EXECUTE ON FUNCTION public.list_financehub_transaction_matches(TEXT, INTEGER, INTEGER) TO authenticated;
GRANT EXECUTE ON FUNCTION public.review_financehub_transaction_match(UUID, TEXT) TO authenticated;

COMMENT ON FUNCTION public.refresh_financehub_match_suggestions() IS
    'Creates conservative owned-account transfer/card-payment suggestions without changing reporting.';
COMMENT ON FUNCTION public.review_financehub_transaction_match(UUID, TEXT) IS
    'Confirms or rejects an owned match; only confirmation affects reporting and is fully audited.';
