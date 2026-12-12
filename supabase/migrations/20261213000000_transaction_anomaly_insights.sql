-- Explainable unusual-amount insights derived from owned transaction history.

CREATE TABLE public.financehub_anomaly_insight_preferences (
    user_id UUID NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
    transaction_id UUID NOT NULL
        REFERENCES public.financehub_transactions(id) ON DELETE CASCADE,
    status TEXT NOT NULL DEFAULT 'active'
        CHECK (status IN ('active', 'dismissed')),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    PRIMARY KEY (user_id, transaction_id)
);

ALTER TABLE public.financehub_anomaly_insight_preferences ENABLE ROW LEVEL SECURITY;

CREATE POLICY "Users manage their own anomaly insight preferences"
ON public.financehub_anomaly_insight_preferences
FOR ALL TO authenticated
USING (user_id = auth.uid())
WITH CHECK (user_id = auth.uid());

CREATE OR REPLACE FUNCTION public.enforce_anomaly_preference_owner()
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
        RAISE EXCEPTION 'The anomaly transaction must belong to the preference owner'
            USING ERRCODE = '42501';
    END IF;

    RETURN NEW;
END
$function$;

CREATE TRIGGER enforce_anomaly_preference_owner
BEFORE INSERT OR UPDATE OF transaction_id, user_id
ON public.financehub_anomaly_insight_preferences
FOR EACH ROW
EXECUTE FUNCTION public.enforce_anomaly_preference_owner();

CREATE OR REPLACE FUNCTION public.list_financehub_anomaly_insights(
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

    WITH normalized AS (
        SELECT
            transaction_row.id,
            transaction_row.account_id,
            transaction_row.category_id,
            transaction_row.occurred_at,
            transaction_row.amount,
            transaction_row.currency,
            regexp_replace(
                btrim(
                    left(
                        lower(
                            regexp_replace(
                                regexp_replace(
                                    coalesce(
                                        nullif(btrim(transaction_row.merchant_name), ''),
                                        nullif(btrim(transaction_row.narration), '')
                                    ),
                                    '[0-9]+', ' ', 'g'
                                ),
                                '[^[:alnum:]]+', ' ', 'g'
                            )
                        ),
                        160
                    )
                ),
                '\s+', ' ', 'g'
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
          AND transaction_row.transaction_type IN ('purchase', 'fee')
          AND NOT transaction_row.excluded_from_spending
          AND transaction_row.occurred_at >= now() - interval '425 days'
    ),
    candidates AS (
        SELECT *
        FROM normalized
        WHERE occurred_at >= now() - interval '60 days'
          AND length(merchant_key) >= 3
    ),
    measured AS (
        SELECT
            candidate.*,
            baseline.sample_count,
            baseline.median_amount,
            baseline.average_amount,
            baseline.amount_deviation,
            greatest(
                baseline.median_amount * 2,
                baseline.average_amount + baseline.amount_deviation * 3,
                baseline.median_amount + 500
            ) AS anomaly_threshold
        FROM candidates candidate
        CROSS JOIN LATERAL (
            SELECT
                count(*)::integer AS sample_count,
                percentile_cont(0.5) WITHIN GROUP (ORDER BY history.amount)::numeric
                    AS median_amount,
                avg(history.amount) AS average_amount,
                coalesce(stddev_pop(history.amount), 0) AS amount_deviation
            FROM normalized history
            WHERE history.id <> candidate.id
              AND history.merchant_key = candidate.merchant_key
              AND history.currency = candidate.currency
              AND history.occurred_at < candidate.occurred_at
              AND history.occurred_at >= candidate.occurred_at - interval '365 days'
        ) baseline
        WHERE baseline.sample_count >= 5
          AND baseline.median_amount > 0
    ),
    anomalous AS (
        SELECT
            measured.*,
            coalesce(preference.status, 'active') AS insight_status,
            least(
                0.99,
                greatest(
                    0.70,
                    0.70 + ((measured.amount / measured.anomaly_threshold) - 1) * 0.20
                )
            ) AS confidence
        FROM measured
        LEFT JOIN public.financehub_anomaly_insight_preferences preference
          ON preference.user_id = current_user_id
         AND preference.transaction_id = measured.id
        WHERE measured.amount >= measured.anomaly_threshold
    )
    SELECT coalesce(
        jsonb_agg(
            jsonb_build_object(
                'transactionId', anomaly.id,
                'merchantKey', anomaly.merchant_key,
                'merchantName', anomaly.display_name,
                'occurredAt', anomaly.occurred_at,
                'amount', anomaly.amount,
                'currency', anomaly.currency,
                'baselineCount', anomaly.sample_count,
                'typicalAmount', round(anomaly.median_amount, 2),
                'thresholdAmount', round(anomaly.anomaly_threshold, 2),
                'multipleOfTypical', round(anomaly.amount / anomaly.median_amount, 2),
                'confidence', round(anomaly.confidence, 2),
                'status', anomaly.insight_status,
                'explanation', format(
                    '%s is %sx the typical %s across %s earlier similar debits.',
                    to_char(anomaly.amount, 'FM999999999990.00'),
                    round(anomaly.amount / anomaly.median_amount, 1),
                    to_char(anomaly.median_amount, 'FM999999999990.00'),
                    anomaly.sample_count
                )
            )
            ORDER BY anomaly.occurred_at DESC, anomaly.amount DESC
        ),
        '[]'::jsonb
    )
    INTO items_value
    FROM anomalous anomaly
    WHERE status_value = 'all' OR anomaly.insight_status = status_value;

    RETURN jsonb_build_object(
        'items', items_value,
        'generatedAt', now(),
        'method', 'deterministic_merchant_amount_baseline_v1',
        'disclaimer',
        'Unusual means different from your earlier similar debits. It does not imply fraud or provide financial advice.'
    );
END
$function$;

CREATE OR REPLACE FUNCTION public.set_financehub_anomaly_insight_status(
    p_transaction_id UUID,
    p_status TEXT
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, extensions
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

    PERFORM 1
    FROM public.financehub_transactions transaction_row
    WHERE transaction_row.id = p_transaction_id
      AND transaction_row.user_id = current_user_id
      AND transaction_row.deleted_at IS NULL;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Transaction not found' USING ERRCODE = '42501';
    END IF;

    INSERT INTO public.financehub_anomaly_insight_preferences (
        user_id, transaction_id, status, updated_at
    ) VALUES (
        current_user_id, p_transaction_id, status_value, now()
    )
    ON CONFLICT (user_id, transaction_id)
    DO UPDATE SET status = excluded.status, updated_at = now();

    RETURN jsonb_build_object(
        'transactionId', p_transaction_id,
        'status', status_value
    );
END
$function$;

REVOKE ALL ON FUNCTION public.list_financehub_anomaly_insights(TEXT) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.set_financehub_anomaly_insight_status(UUID, TEXT) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.list_financehub_anomaly_insights(TEXT) TO authenticated;
GRANT EXECUTE ON FUNCTION public.set_financehub_anomaly_insight_status(UUID, TEXT) TO authenticated;

COMMENT ON FUNCTION public.list_financehub_anomaly_insights(TEXT) IS
    'Returns owner-scoped unusual merchant debit amounts with deterministic baseline evidence.';
