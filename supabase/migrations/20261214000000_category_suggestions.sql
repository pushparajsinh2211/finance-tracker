-- Explainable category suggestions learned only from the owner's confirmed history.

CREATE TABLE public.financehub_category_suggestion_preferences (
    user_id UUID NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
    transaction_id UUID NOT NULL REFERENCES public.financehub_transactions(id) ON DELETE CASCADE,
    status TEXT NOT NULL DEFAULT 'dismissed' CHECK (status IN ('active', 'dismissed')),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    PRIMARY KEY (user_id, transaction_id)
);

ALTER TABLE public.financehub_category_suggestion_preferences ENABLE ROW LEVEL SECURITY;

CREATE POLICY "Users manage their own category suggestion preferences"
ON public.financehub_category_suggestion_preferences
FOR ALL TO authenticated
USING (user_id = auth.uid())
WITH CHECK (user_id = auth.uid());

CREATE OR REPLACE FUNCTION public.enforce_category_suggestion_preference_owner()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $function$
BEGIN
    PERFORM 1
    FROM public.financehub_transactions transaction_row
    WHERE transaction_row.id = NEW.transaction_id
      AND transaction_row.user_id = NEW.user_id
      AND transaction_row.deleted_at IS NULL;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'The suggested transaction must belong to the preference owner'
            USING ERRCODE = '42501';
    END IF;
    RETURN NEW;
END
$function$;

CREATE TRIGGER enforce_category_suggestion_preference_owner
BEFORE INSERT OR UPDATE OF transaction_id, user_id
ON public.financehub_category_suggestion_preferences
FOR EACH ROW
EXECUTE FUNCTION public.enforce_category_suggestion_preference_owner();

CREATE OR REPLACE FUNCTION public.financehub_merchant_key(
    p_merchant_name TEXT,
    p_narration TEXT
)
RETURNS TEXT
LANGUAGE sql
IMMUTABLE
PARALLEL SAFE
SET search_path = public
AS $function$
    SELECT regexp_replace(
        btrim(left(lower(regexp_replace(
            regexp_replace(
                coalesce(nullif(btrim(p_merchant_name), ''), nullif(btrim(p_narration), '')),
                '[0-9]+', ' ', 'g'
            ),
            '[^[:alnum:]]+', ' ', 'g'
        )), 160)),
        '\s+', ' ', 'g'
    );
$function$;

CREATE OR REPLACE FUNCTION public.list_financehub_category_suggestions(
    p_status TEXT DEFAULT 'active'
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, extensions
AS $function$
DECLARE
    current_user_id UUID := auth.uid();
    status_value TEXT := lower(coalesce(p_status, 'active'));
    items_value JSONB;
BEGIN
    IF current_user_id IS NULL THEN
        RAISE EXCEPTION 'Authentication is required' USING ERRCODE = '42501';
    END IF;
    IF status_value NOT IN ('active', 'dismissed', 'all') THEN
        RAISE EXCEPTION 'Status must be active, dismissed or all' USING ERRCODE = '22023';
    END IF;

    WITH candidates AS (
        SELECT
            transaction_row.*,
            public.financehub_merchant_key(
                transaction_row.merchant_name,
                transaction_row.narration
            ) AS merchant_key,
            coalesce(
                nullif(btrim(transaction_row.merchant_name), ''),
                nullif(btrim(transaction_row.narration), ''),
                'Transaction'
            ) AS display_name
        FROM public.financehub_transactions transaction_row
        WHERE transaction_row.user_id = current_user_id
          AND transaction_row.deleted_at IS NULL
          AND transaction_row.status = 'posted'
          AND transaction_row.direction = 'debit'
          AND transaction_row.transaction_type IN ('purchase', 'fee', 'cash')
          AND transaction_row.category_id IS NULL
          AND transaction_row.needs_review
          AND NOT transaction_row.excluded_from_spending
          AND transaction_row.occurred_at >= now() - interval '180 days'
    ),
    suggested AS (
        SELECT
            candidate.*,
            evidence.category_id AS suggested_category_id,
            evidence.evidence_count,
            evidence.total_count,
            evidence.confidence,
            category_row.name AS category_name,
            category_row.color AS category_color,
            coalesce(preference.status, 'active') AS suggestion_status
        FROM candidates candidate
        CROSS JOIN LATERAL (
            SELECT
                grouped.category_id,
                grouped.evidence_count,
                (sum(grouped.evidence_count) OVER ())::integer AS total_count,
                grouped.evidence_count::numeric
                    / sum(grouped.evidence_count) OVER () AS confidence
            FROM (
                SELECT history.category_id, count(*)::integer AS evidence_count
                FROM public.financehub_transactions history
                WHERE history.user_id = current_user_id
                  AND history.id <> candidate.id
                  AND history.deleted_at IS NULL
                  AND history.status = 'posted'
                  AND history.category_id IS NOT NULL
                  AND history.category_source = 'user'
                  AND NOT history.needs_review
                  AND history.occurred_at < candidate.occurred_at
                  AND history.occurred_at >= candidate.occurred_at - interval '730 days'
                  AND public.financehub_merchant_key(
                        history.merchant_name, history.narration
                      ) = candidate.merchant_key
                GROUP BY history.category_id
            ) grouped
            ORDER BY grouped.evidence_count DESC, grouped.category_id
            LIMIT 1
        ) evidence
        JOIN public.categories category_row
          ON category_row.id = evidence.category_id
         AND category_row.family_id = candidate.family_id
         AND NOT category_row.is_archived
        LEFT JOIN public.financehub_category_suggestion_preferences preference
          ON preference.user_id = current_user_id
         AND preference.transaction_id = candidate.id
        WHERE length(candidate.merchant_key) >= 3
          AND evidence.evidence_count >= 2
          AND evidence.confidence >= 0.75
    )
    SELECT coalesce(jsonb_agg(
        jsonb_build_object(
            'transactionId', suggestion.id,
            'merchantName', suggestion.display_name,
            'occurredAt', suggestion.occurred_at,
            'amount', suggestion.amount,
            'currency', suggestion.currency,
            'categoryId', suggestion.suggested_category_id,
            'categoryName', suggestion.category_name,
            'categoryColor', suggestion.category_color,
            'evidenceCount', suggestion.evidence_count,
            'totalEvidenceCount', suggestion.total_count,
            'confidence', round(suggestion.confidence, 2),
            'status', suggestion.suggestion_status,
            'explanation', format(
                '%s of %s earlier confirmed %s transactions used %s.',
                suggestion.evidence_count,
                suggestion.total_count,
                suggestion.display_name,
                suggestion.category_name
            )
        ) ORDER BY suggestion.occurred_at DESC, suggestion.id
    ), '[]'::jsonb)
    INTO items_value
    FROM suggested suggestion
    WHERE status_value = 'all' OR suggestion.suggestion_status = status_value;

    RETURN jsonb_build_object(
        'items', items_value,
        'generatedAt', now(),
        'method', 'confirmed_merchant_category_history_v1',
        'disclaimer',
        'Suggestions use only categories you previously confirmed. Nothing is changed until you accept.'
    );
END
$function$;

CREATE OR REPLACE FUNCTION public.set_financehub_category_suggestion_status(
    p_transaction_id UUID,
    p_status TEXT
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $function$
DECLARE
    current_user_id UUID := auth.uid();
    status_value TEXT := lower(coalesce(p_status, ''));
BEGIN
    IF current_user_id IS NULL THEN
        RAISE EXCEPTION 'Authentication is required' USING ERRCODE = '42501';
    END IF;
    IF status_value NOT IN ('active', 'dismissed') THEN
        RAISE EXCEPTION 'Status must be active or dismissed' USING ERRCODE = '22023';
    END IF;

    PERFORM 1 FROM public.financehub_transactions
    WHERE id = p_transaction_id
      AND user_id = current_user_id
      AND deleted_at IS NULL;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Transaction not found' USING ERRCODE = '42501';
    END IF;

    INSERT INTO public.financehub_category_suggestion_preferences (
        user_id, transaction_id, status, updated_at
    ) VALUES (current_user_id, p_transaction_id, status_value, now())
    ON CONFLICT (user_id, transaction_id) DO UPDATE
    SET status = excluded.status, updated_at = now();

    RETURN jsonb_build_object(
        'transactionId', p_transaction_id,
        'status', status_value
    );
END
$function$;

CREATE OR REPLACE FUNCTION public.accept_financehub_category_suggestion(
    p_transaction_id UUID
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, extensions
AS $function$
DECLARE
    current_user_id UUID := auth.uid();
    transaction_row public.financehub_transactions%ROWTYPE;
    suggested_category_id UUID;
    evidence_count INTEGER;
    total_count INTEGER;
    confidence_value NUMERIC;
    category_name_value TEXT;
BEGIN
    IF current_user_id IS NULL THEN
        RAISE EXCEPTION 'Authentication is required' USING ERRCODE = '42501';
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
    IF transaction_row.category_id IS NOT NULL OR NOT transaction_row.needs_review THEN
        RAISE EXCEPTION 'This transaction no longer needs a category suggestion'
            USING ERRCODE = '22023';
    END IF;
    IF transaction_row.status <> 'posted'
       OR transaction_row.direction <> 'debit'
       OR transaction_row.transaction_type NOT IN ('purchase', 'fee', 'cash')
       OR transaction_row.excluded_from_spending
       OR transaction_row.occurred_at < now() - interval '180 days'
       OR length(public.financehub_merchant_key(
            transaction_row.merchant_name, transaction_row.narration
          )) < 3 THEN
        RAISE EXCEPTION 'This transaction is not eligible for a category suggestion'
            USING ERRCODE = '22023';
    END IF;

    SELECT evidence.category_id, evidence.evidence_count, evidence.total_count,
           evidence.confidence, category_row.name
    INTO suggested_category_id, evidence_count, total_count,
         confidence_value, category_name_value
    FROM (
        SELECT grouped.category_id, grouped.evidence_count,
               (sum(grouped.evidence_count) OVER ())::integer AS total_count,
               grouped.evidence_count::numeric / sum(grouped.evidence_count) OVER () AS confidence
        FROM (
            SELECT history.category_id, count(*)::integer AS evidence_count
            FROM public.financehub_transactions history
            WHERE history.user_id = current_user_id
              AND history.id <> transaction_row.id
              AND history.deleted_at IS NULL
              AND history.status = 'posted'
              AND history.category_id IS NOT NULL
              AND history.category_source = 'user'
              AND NOT history.needs_review
              AND history.occurred_at < transaction_row.occurred_at
              AND history.occurred_at >= transaction_row.occurred_at - interval '730 days'
              AND public.financehub_merchant_key(history.merchant_name, history.narration)
                  = public.financehub_merchant_key(
                      transaction_row.merchant_name, transaction_row.narration
                    )
            GROUP BY history.category_id
        ) grouped
        ORDER BY grouped.evidence_count DESC, grouped.category_id
        LIMIT 1
    ) evidence
    JOIN public.categories category_row
      ON category_row.id = evidence.category_id
     AND category_row.family_id = transaction_row.family_id
     AND NOT category_row.is_archived;

    IF suggested_category_id IS NULL
       OR evidence_count < 2
       OR confidence_value < 0.75 THEN
        RAISE EXCEPTION 'This category suggestion is no longer supported by enough history'
            USING ERRCODE = '22023';
    END IF;

    INSERT INTO public.financehub_transaction_audit (
        transaction_id, user_id, previous_category_id, new_category_id,
        previous_needs_review, new_needs_review,
        previous_transaction_type, new_transaction_type,
        previous_excluded_from_spending, new_excluded_from_spending, action
    ) VALUES (
        transaction_row.id, current_user_id, transaction_row.category_id,
        suggested_category_id, transaction_row.needs_review, false,
        transaction_row.transaction_type, transaction_row.transaction_type,
        transaction_row.excluded_from_spending,
        transaction_row.excluded_from_spending, 'suggestion_accept'
    );

    UPDATE public.financehub_transactions
    SET category_id = suggested_category_id,
        category_source = 'suggestion',
        category_confidence = round(confidence_value, 4),
        needs_review = false,
        updated_at = now()
    WHERE id = transaction_row.id;

    DELETE FROM public.financehub_category_suggestion_preferences
    WHERE user_id = current_user_id AND transaction_id = transaction_row.id;

    RETURN jsonb_build_object(
        'transactionId', transaction_row.id,
        'categoryId', suggested_category_id,
        'categoryName', category_name_value,
        'categorySource', 'suggestion',
        'confidence', round(confidence_value, 2),
        'evidenceCount', evidence_count,
        'totalEvidenceCount', total_count,
        'needsReview', false
    );
END
$function$;

REVOKE ALL ON FUNCTION public.list_financehub_category_suggestions(TEXT) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.set_financehub_category_suggestion_status(UUID, TEXT) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.accept_financehub_category_suggestion(UUID) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.list_financehub_category_suggestions(TEXT) TO authenticated;
GRANT EXECUTE ON FUNCTION public.set_financehub_category_suggestion_status(UUID, TEXT) TO authenticated;
GRANT EXECUTE ON FUNCTION public.accept_financehub_category_suggestion(UUID) TO authenticated;

COMMENT ON FUNCTION public.list_financehub_category_suggestions(TEXT) IS
    'Derives explainable suggestions from the authenticated user previous confirmed merchant categories.';
