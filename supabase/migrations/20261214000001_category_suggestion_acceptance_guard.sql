-- Bind category acceptance to the exact suggestion the user reviewed.

REVOKE ALL ON FUNCTION public.accept_financehub_category_suggestion(UUID) FROM authenticated;

CREATE OR REPLACE FUNCTION public.accept_financehub_category_suggestion(
    p_transaction_id UUID,
    p_expected_category_id UUID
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
    IF p_expected_category_id IS NULL THEN
        RAISE EXCEPTION 'The reviewed category is required' USING ERRCODE = '22023';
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
    IF suggested_category_id <> p_expected_category_id THEN
        RAISE EXCEPTION 'The category suggestion changed. Refresh and review it again.'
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

REVOKE ALL ON FUNCTION public.accept_financehub_category_suggestion(UUID, UUID) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.accept_financehub_category_suggestion(UUID, UUID) TO authenticated;

COMMENT ON FUNCTION public.accept_financehub_category_suggestion(UUID, UUID) IS
    'Accepts only the exact category suggestion the authenticated user reviewed.';
