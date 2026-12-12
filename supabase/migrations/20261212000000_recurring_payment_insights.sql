-- Explainable recurring-payment insights derived from owned canonical transactions.

CREATE TABLE public.financehub_recurring_insight_preferences (
    user_id UUID NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
    merchant_key TEXT NOT NULL,
    status TEXT NOT NULL DEFAULT 'active'
        CHECK (status IN ('active', 'dismissed')),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    PRIMARY KEY (user_id, merchant_key),
    CHECK (merchant_key = lower(merchant_key)),
    CHECK (length(merchant_key) BETWEEN 3 AND 160)
);

ALTER TABLE public.financehub_recurring_insight_preferences ENABLE ROW LEVEL SECURITY;

CREATE POLICY "Users manage their own recurring insight preferences"
ON public.financehub_recurring_insight_preferences
FOR ALL TO authenticated
USING (user_id = auth.uid())
WITH CHECK (user_id = auth.uid());

CREATE OR REPLACE FUNCTION public.list_financehub_recurring_insights(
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
            transaction_row.occurred_at::date AS occurred_on,
            transaction_row.amount,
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
            ) AS raw_key,
            coalesce(
                nullif(btrim(transaction_row.merchant_name), ''),
                nullif(btrim(transaction_row.narration), ''),
                'Recurring payment'
            ) AS display_name
        FROM public.financehub_transactions transaction_row
        WHERE transaction_row.user_id = current_user_id
          AND transaction_row.deleted_at IS NULL
          AND transaction_row.status = 'posted'
          AND transaction_row.direction = 'debit'
          AND transaction_row.transaction_type IN ('purchase', 'fee')
          AND NOT transaction_row.excluded_from_spending
          AND transaction_row.occurred_at >= now() - interval '800 days'
    ),
    eligible AS (
        SELECT
            id,
            occurred_on,
            amount,
            regexp_replace(btrim(raw_key), '\s+', ' ', 'g') AS merchant_key,
            display_name
        FROM normalized
        WHERE length(regexp_replace(btrim(raw_key), '\s+', ' ', 'g')) >= 3
    ),
    sequenced AS (
        SELECT
            *,
            occurred_on - lag(occurred_on) OVER (
                PARTITION BY merchant_key ORDER BY occurred_on, id
            ) AS gap_days
        FROM eligible
    ),
    stats AS (
        SELECT
            merchant_key,
            min(display_name) AS display_name,
            count(*)::integer AS occurrence_count,
            round(avg(amount), 2) AS average_amount,
            round(coalesce(stddev_pop(amount), 0), 2) AS amount_deviation,
            round(avg(gap_days) FILTER (WHERE gap_days IS NOT NULL), 2) AS average_gap,
            round(coalesce(stddev_pop(gap_days) FILTER (WHERE gap_days IS NOT NULL), 0), 2) AS gap_deviation,
            min(occurred_on) AS first_seen,
            max(occurred_on) AS last_seen
        FROM sequenced
        GROUP BY merchant_key
        HAVING count(*) >= 3
    ),
    classified AS (
        SELECT
            *,
            CASE
                WHEN average_gap BETWEEN 5 AND 9 THEN 'weekly'
                WHEN average_gap BETWEEN 25 AND 35 THEN 'monthly'
                WHEN average_gap BETWEEN 80 AND 100 THEN 'quarterly'
                WHEN average_gap BETWEEN 350 AND 380 THEN 'annual'
                ELSE NULL
            END AS cadence,
            CASE
                WHEN average_gap BETWEEN 5 AND 9 THEN average_amount * 30.4375 / 7
                WHEN average_gap BETWEEN 25 AND 35 THEN average_amount
                WHEN average_gap BETWEEN 80 AND 100 THEN average_amount / 3
                WHEN average_gap BETWEEN 350 AND 380 THEN average_amount / 12
                ELSE 0
            END AS monthly_equivalent
        FROM stats
        WHERE average_gap IS NOT NULL
          AND average_amount > 0
          AND amount_deviation / average_amount <= 0.15
          AND gap_deviation / average_gap <= 0.20
    ),
    visible AS (
        SELECT
            classified.*,
            coalesce(preference.status, 'active') AS insight_status,
            least(
                0.99,
                greatest(
                    0.50,
                    1 - (
                        (classified.amount_deviation / nullif(classified.average_amount, 0))
                        + (classified.gap_deviation / nullif(classified.average_gap, 0))
                    ) / 2
                )
            ) AS confidence
        FROM classified
        LEFT JOIN public.financehub_recurring_insight_preferences preference
          ON preference.user_id = current_user_id
         AND preference.merchant_key = classified.merchant_key
        WHERE classified.cadence IS NOT NULL
          AND classified.last_seen
              + greatest(1, round(classified.average_gap))::integer
              >= current_date - greatest(7, round(classified.average_gap * 0.35))::integer
    )
    SELECT coalesce(
        jsonb_agg(
            jsonb_build_object(
                'merchantKey', merchant_key,
                'merchantName', display_name,
                'cadence', cadence,
                'occurrenceCount', occurrence_count,
                'averageAmount', average_amount,
                'monthlyEquivalent', round(monthly_equivalent, 2),
                'annualEstimate', round(monthly_equivalent * 12, 2),
                'firstSeen', first_seen,
                'lastSeen', last_seen,
                'nextExpected', last_seen + greatest(1, round(average_gap))::integer,
                'confidence', round(confidence, 2),
                'status', insight_status,
                'explanation', format(
                    '%s similar debits, usually %s days apart; amount variation is %s%%.',
                    occurrence_count,
                    round(average_gap),
                    round((amount_deviation / nullif(average_amount, 0)) * 100, 1)
                )
            )
            ORDER BY monthly_equivalent DESC, display_name
        ),
        '[]'::jsonb
    )
    INTO items_value
    FROM visible
    WHERE status_value = 'all' OR insight_status = status_value;

    RETURN jsonb_build_object(
        'items', items_value,
        'generatedAt', now(),
        'method', 'deterministic_recurring_pattern_v1',
        'disclaimer', 'These are explainable pattern observations, not financial advice or confirmed subscriptions.'
    );
END
$function$;

CREATE OR REPLACE FUNCTION public.set_financehub_recurring_insight_status(
    p_merchant_key TEXT,
    p_status TEXT
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, extensions
AS $function$
DECLARE
    current_user_id UUID := auth.uid();
    key_value TEXT := lower(regexp_replace(btrim(coalesce(p_merchant_key, '')), '\s+', ' ', 'g'));
    status_value TEXT := lower(coalesce(p_status, ''));
BEGIN
    IF current_user_id IS NULL THEN
        RAISE EXCEPTION 'Authentication is required' USING ERRCODE = '42501';
    END IF;
    IF length(key_value) NOT BETWEEN 3 AND 160 THEN
        RAISE EXCEPTION 'Choose a valid recurring-payment insight' USING ERRCODE = '22023';
    END IF;
    IF status_value NOT IN ('active', 'dismissed') THEN
        RAISE EXCEPTION 'Status must be active or dismissed' USING ERRCODE = '22023';
    END IF;

    INSERT INTO public.financehub_recurring_insight_preferences (
        user_id, merchant_key, status, updated_at
    ) VALUES (
        current_user_id, key_value, status_value, now()
    )
    ON CONFLICT (user_id, merchant_key)
    DO UPDATE SET status = excluded.status, updated_at = now();

    RETURN jsonb_build_object(
        'merchantKey', key_value,
        'status', status_value
    );
END
$function$;

REVOKE ALL ON FUNCTION public.list_financehub_recurring_insights(TEXT) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.set_financehub_recurring_insight_status(TEXT, TEXT) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.list_financehub_recurring_insights(TEXT) TO authenticated;
GRANT EXECUTE ON FUNCTION public.set_financehub_recurring_insight_status(TEXT, TEXT) TO authenticated;

COMMENT ON FUNCTION public.list_financehub_recurring_insights(TEXT) IS
    'Returns deterministic, owner-scoped recurring debit patterns with transparent evidence.';
