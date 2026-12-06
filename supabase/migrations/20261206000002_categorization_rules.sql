-- Deterministic, user-controlled categorization rules.
-- Rules are local FinanceHub configuration; no external provider connectivity is added.

CREATE OR REPLACE FUNCTION public.is_valid_categorization_match(p_definition JSONB)
RETURNS BOOLEAN
LANGUAGE sql
IMMUTABLE
SET search_path = public, extensions
AS $function$
    SELECT
        jsonb_typeof(p_definition) = 'object'
        AND p_definition ->> 'field' IN (
            'merchant', 'narration', 'upi_handle', 'amount', 'account'
        )
        AND p_definition ->> 'operator' IN ('contains', 'equals')
        AND length(btrim(coalesce(p_definition ->> 'value', ''))) BETWEEN 1 AND 120
        AND (
            p_definition ->> 'field' NOT IN ('amount', 'account')
            OR p_definition ->> 'operator' = 'equals'
        )
        AND (
            p_definition ->> 'field' <> 'amount'
            OR (
                p_definition ->> 'value' ~ '^[0-9]+([.][0-9]{1,2})?$'
                AND (p_definition ->> 'value')::NUMERIC >= 0
            )
        )
        AND (
            p_definition ->> 'field' <> 'account'
            OR p_definition ->> 'value' ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[1-5][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$'
        );
$function$;

CREATE OR REPLACE FUNCTION public.financehub_rule_matches(
    p_definition JSONB,
    p_merchant_name TEXT,
    p_narration TEXT,
    p_payment_reference TEXT,
    p_external_reference TEXT,
    p_amount NUMERIC,
    p_account_id UUID
)
RETURNS BOOLEAN
LANGUAGE plpgsql
IMMUTABLE
SET search_path = public, extensions
AS $function$
DECLARE
    field_value TEXT := p_definition ->> 'field';
    operator_value TEXT := p_definition ->> 'operator';
    rule_value TEXT := btrim(coalesce(p_definition ->> 'value', ''));
    candidate_value TEXT;
BEGIN
    IF NOT public.is_valid_categorization_match(p_definition) THEN
        RETURN false;
    END IF;

    candidate_value := CASE field_value
        WHEN 'merchant' THEN coalesce(p_merchant_name, '')
        WHEN 'narration' THEN coalesce(p_narration, '')
        WHEN 'upi_handle' THEN concat_ws(
            ' ',
            p_narration,
            p_payment_reference,
            p_external_reference
        )
        WHEN 'amount' THEN p_amount::TEXT
        WHEN 'account' THEN p_account_id::TEXT
        ELSE ''
    END;

    IF field_value = 'amount' THEN
        RETURN p_amount = rule_value::NUMERIC;
    END IF;

    IF field_value = 'account' THEN
        RETURN p_account_id = rule_value::UUID;
    END IF;

    IF operator_value = 'equals' THEN
        RETURN lower(btrim(candidate_value)) = lower(rule_value);
    END IF;

    RETURN lower(candidate_value) LIKE '%' || lower(rule_value) || '%';
END
$function$;

ALTER TABLE public.categorization_rules
    ADD CONSTRAINT categorization_rules_valid_match
    CHECK (public.is_valid_categorization_match(match_definition)) NOT VALID;

ALTER TABLE public.financehub_transactions
    ADD COLUMN categorization_rule_id UUID
        REFERENCES public.categorization_rules(id) ON DELETE SET NULL,
    ADD COLUMN category_rule_explanation TEXT;

CREATE INDEX ix_financehub_transactions_rule
    ON public.financehub_transactions (categorization_rule_id)
    WHERE categorization_rule_id IS NOT NULL;

CREATE TABLE public.categorization_rule_audit (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    rule_id UUID REFERENCES public.categorization_rules(id) ON DELETE SET NULL,
    user_id UUID NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
    action TEXT NOT NULL CHECK (action IN ('created', 'enabled', 'disabled', 'applied', 'deleted')),
    rule_snapshot JSONB NOT NULL,
    affected_count INTEGER NOT NULL DEFAULT 0 CHECK (affected_count >= 0),
    changed_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

ALTER TABLE public.categorization_rule_audit ENABLE ROW LEVEL SECURITY;

CREATE POLICY "Users read own categorization rule audit"
    ON public.categorization_rule_audit
    FOR SELECT TO authenticated
    USING (user_id = auth.uid());

CREATE OR REPLACE FUNCTION public.apply_categorization_rule_to_new_transaction()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, extensions
AS $function$
DECLARE
    matched_rule public.categorization_rules%ROWTYPE;
BEGIN
    IF NEW.category_source = 'user' THEN
        RETURN NEW;
    END IF;

    SELECT rule_row.*
    INTO matched_rule
    FROM public.categorization_rules rule_row
    WHERE rule_row.user_id = NEW.user_id
      AND rule_row.enabled
      AND public.financehub_rule_matches(
          rule_row.match_definition,
          NEW.merchant_name,
          NEW.narration,
          NEW.payment_reference,
          NEW.external_transaction_ref,
          NEW.amount,
          NEW.account_id
      )
    ORDER BY rule_row.priority, rule_row.created_at, rule_row.id
    LIMIT 1;

    IF FOUND THEN
        NEW.category_id := matched_rule.category_id;
        NEW.category_source := 'rule';
        NEW.category_confidence := 1;
        NEW.categorization_rule_id := matched_rule.id;
        NEW.category_rule_explanation := concat(
            'Rule "', matched_rule.name, '": ',
            replace(matched_rule.match_definition ->> 'field', '_', ' '), ' ',
            matched_rule.match_definition ->> 'operator', ' "',
            matched_rule.match_definition ->> 'value', '"'
        );
    END IF;

    RETURN NEW;
END
$function$;

DROP TRIGGER IF EXISTS apply_categorization_rule_before_insert
    ON public.financehub_transactions;

CREATE TRIGGER apply_categorization_rule_before_insert
BEFORE INSERT ON public.financehub_transactions
FOR EACH ROW
EXECUTE FUNCTION public.apply_categorization_rule_to_new_transaction();

CREATE OR REPLACE FUNCTION public.import_financehub_statement(
    p_source_type TEXT,
    p_file_type TEXT,
    p_account_name TEXT,
    p_masked_identifier TEXT,
    p_idempotency_key TEXT,
    p_transactions JSONB
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, extensions
AS $$
DECLARE
    current_user_id UUID := auth.uid();
    current_family_id UUID;
    account_id_value UUID;
    import_id_value UUID;
    raw_id_value UUID;
    transaction_item JSONB;
    transaction_fingerprint TEXT;
    transaction_checksum TEXT;
    imported_count_value INTEGER := 0;
    duplicate_count_value INTEGER := 0;
    received_count_value INTEGER := 0;
    review_count_value INTEGER := 0;
    existing_run public.import_runs%ROWTYPE;
    external_reference_value TEXT;
    occurred_at_value TIMESTAMPTZ;
    amount_value NUMERIC(18,2);
    direction_value TEXT;
    narration_value TEXT;
    merchant_name_value TEXT;
    payment_rail_value TEXT;
    transaction_type_value TEXT;
    needs_review_value BOOLEAN;
    occurrence_index_value INTEGER;
    account_reference_value TEXT;
BEGIN
    IF current_user_id IS NULL THEN
        RAISE EXCEPTION 'Authentication is required' USING ERRCODE = '42501';
    END IF;

    IF p_source_type NOT IN ('bank', 'credit_card') THEN
        RAISE EXCEPTION 'Source type must be bank or credit_card' USING ERRCODE = '22023';
    END IF;

    IF p_file_type NOT IN ('csv', 'pdf') THEN
        RAISE EXCEPTION 'File type must be csv or pdf' USING ERRCODE = '22023';
    END IF;

    IF p_account_name IS NULL
       OR char_length(btrim(p_account_name)) = 0
       OR char_length(btrim(p_account_name)) > 80 THEN
        RAISE EXCEPTION 'Account name must contain 1 to 80 characters' USING ERRCODE = '22023';
    END IF;

    IF p_masked_identifier IS NOT NULL
       AND (
           char_length(p_masked_identifier) > 32
           OR p_masked_identifier ~ '[0-9]{5,}'
       ) THEN
        RAISE EXCEPTION 'Only a masked identifier or last four digits may be stored' USING ERRCODE = '22023';
    END IF;

    IF p_idempotency_key IS NULL OR char_length(p_idempotency_key) <> 64 THEN
        RAISE EXCEPTION 'A SHA-256 idempotency key is required' USING ERRCODE = '22023';
    END IF;

    IF p_transactions IS NULL
       OR jsonb_typeof(p_transactions) <> 'array'
       OR jsonb_array_length(p_transactions) = 0
       OR jsonb_array_length(p_transactions) > 5000 THEN
        RAISE EXCEPTION 'Transactions must be a non-empty array of at most 5000 rows'
            USING ERRCODE = '22023';
    END IF;

    SELECT *
    INTO existing_run
    FROM public.import_runs
    WHERE user_id = current_user_id
      AND idempotency_key = p_idempotency_key;

    IF FOUND THEN
        RETURN jsonb_build_object(
            'importId', existing_run.id,
            'status', existing_run.status,
            'alreadyImported', true,
            'receivedCount', existing_run.received_count,
            'importedCount', existing_run.imported_count,
            'duplicateCount', existing_run.duplicate_count,
            'reviewCount', existing_run.review_count
        );
    END IF;

    current_family_id := public.get_my_family_id();
    account_reference_value := 'statement:' || encode(
        digest(
            lower(
                p_source_type || '|' ||
                btrim(p_account_name) || '|' ||
                coalesce(p_masked_identifier, '')
            ),
            'sha256'
        ),
        'hex'
    );

    INSERT INTO public.financial_accounts (
        user_id,
        family_id,
        source_type,
        provider_name,
        provider_account_ref,
        display_name,
        masked_identifier,
        currency,
        status,
        last_synced_at,
        updated_at
    )
    VALUES (
        current_user_id,
        current_family_id,
        p_source_type,
        'statement_import',
        account_reference_value,
        btrim(p_account_name),
        nullif(btrim(p_masked_identifier), ''),
        'INR',
        'active',
        now(),
        now()
    )
    ON CONFLICT (user_id, provider_name, provider_account_ref)
    DO UPDATE SET
        display_name = EXCLUDED.display_name,
        masked_identifier = EXCLUDED.masked_identifier,
        last_synced_at = now(),
        updated_at = now()
    RETURNING id INTO account_id_value;

    INSERT INTO public.import_runs (
        user_id,
        source_kind,
        idempotency_key,
        status,
        started_at
    )
    VALUES (
        current_user_id,
        p_file_type,
        p_idempotency_key,
        'processing',
        now()
    )
    RETURNING id INTO import_id_value;

    FOR transaction_item IN
        SELECT value FROM jsonb_array_elements(p_transactions)
    LOOP
        received_count_value := received_count_value + 1;

        BEGIN
            occurred_at_value := (transaction_item ->> 'occurredAt')::timestamptz;
            amount_value := (transaction_item ->> 'amount')::numeric(18,2);
            direction_value := lower(transaction_item ->> 'direction');
            narration_value := left(btrim(transaction_item ->> 'narration'), 500);
            merchant_name_value := nullif(
                left(btrim(transaction_item ->> 'merchantName'), 160),
                ''
            );
            external_reference_value := nullif(
                left(btrim(transaction_item ->> 'externalReference'), 120),
                ''
            );
            payment_rail_value := nullif(
                left(upper(btrim(transaction_item ->> 'paymentRail')), 20),
                ''
            );
            transaction_type_value := lower(
                coalesce(transaction_item ->> 'transactionType', 'purchase')
            );
            needs_review_value := coalesce(
                (transaction_item ->> 'needsReview')::boolean,
                false
            );
            occurrence_index_value := coalesce(
                (transaction_item ->> 'occurrenceIndex')::integer,
                1
            );
        EXCEPTION WHEN OTHERS THEN
            RAISE EXCEPTION 'Transaction row % is malformed', received_count_value
                USING ERRCODE = '22023';
        END;

        IF amount_value <= 0
           OR direction_value NOT IN ('debit', 'credit')
           OR narration_value IS NULL
           OR narration_value = ''
           OR occurrence_index_value < 1
           OR occurrence_index_value > 5000
           OR transaction_type_value NOT IN (
               'purchase', 'income', 'transfer', 'fee',
               'refund', 'cash', 'adjustment'
           ) THEN
            RAISE EXCEPTION 'Transaction row % contains invalid values', received_count_value
                USING ERRCODE = '22023';
        END IF;

        transaction_checksum := encode(
            digest(transaction_item::text, 'sha256'),
            'hex'
        );

        INSERT INTO public.raw_transactions (
            user_id,
            import_run_id,
            provider_name,
            external_transaction_ref,
            payload,
            payload_checksum
        )
        VALUES (
            current_user_id,
            import_id_value,
            'statement_import',
            external_reference_value,
            transaction_item,
            transaction_checksum
        )
        ON CONFLICT DO NOTHING
        RETURNING id INTO raw_id_value;

        IF raw_id_value IS NULL THEN
            duplicate_count_value := duplicate_count_value + 1;
            CONTINUE;
        END IF;

        transaction_fingerprint := encode(
            digest(
                account_id_value::text || '|' ||
                occurred_at_value::text || '|' ||
                amount_value::text || '|' ||
                direction_value || '|' ||
                lower(narration_value) || '|' ||
                coalesce(external_reference_value, '') || '|' ||
                occurrence_index_value::text,
                'sha256'
            ),
            'hex'
        );

        INSERT INTO public.financehub_transactions (
            user_id,
            family_id,
            account_id,
            raw_transaction_id,
            external_transaction_ref,
            payment_reference,
            payment_rail,
            merchant_name,
            narration,
            amount,
            currency,
            direction,
            transaction_type,
            status,
            occurred_at,
            posted_at,
            fingerprint,
            needs_review
        )
        VALUES (
            current_user_id,
            current_family_id,
            account_id_value,
            raw_id_value,
            external_reference_value,
            external_reference_value,
            payment_rail_value,
            merchant_name_value,
            narration_value,
            amount_value,
            'INR',
            direction_value,
            transaction_type_value,
            'posted',
            occurred_at_value,
            occurred_at_value,
            transaction_fingerprint,
            needs_review_value
        )
        ON CONFLICT DO NOTHING;

        IF FOUND THEN
            imported_count_value := imported_count_value + 1;
            IF needs_review_value THEN
                review_count_value := review_count_value + 1;
            END IF;
        ELSE
            duplicate_count_value := duplicate_count_value + 1;
        END IF;

        raw_id_value := NULL;
    END LOOP;

    UPDATE public.import_runs
    SET
        status = 'completed',
        received_count = received_count_value,
        imported_count = imported_count_value,
        duplicate_count = duplicate_count_value,
        review_count = review_count_value,
        completed_at = now()
    WHERE id = import_id_value;

    RETURN jsonb_build_object(
        'importId', import_id_value,
        'accountId', account_id_value,
        'status', 'completed',
        'alreadyImported', false,
        'receivedCount', received_count_value,
        'importedCount', imported_count_value,
        'duplicateCount', duplicate_count_value,
        'reviewCount', review_count_value
    );
END
$$;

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



CREATE OR REPLACE FUNCTION public.list_categorization_rules()
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, extensions
AS $function$
DECLARE
    current_user_id UUID := auth.uid();
    items_value JSONB;
    accounts_value JSONB;
BEGIN
    IF current_user_id IS NULL THEN
        RAISE EXCEPTION 'Authentication is required' USING ERRCODE = '42501';
    END IF;

    SELECT coalesce(jsonb_agg(item ORDER BY priority_value, created_value), '[]'::JSONB)
    INTO items_value
    FROM (
        SELECT
            rule_row.priority AS priority_value,
            rule_row.created_at AS created_value,
            jsonb_build_object(
                'id', rule_row.id,
                'name', rule_row.name,
                'priority', rule_row.priority,
                'enabled', rule_row.enabled,
                'match', rule_row.match_definition,
                'categoryId', rule_row.category_id,
                'categoryName', category_row.name,
                'categoryColor', category_row.color,
                'matchedCount', (
                    SELECT count(*)
                    FROM public.financehub_transactions transaction_row
                    WHERE transaction_row.user_id = current_user_id
                      AND transaction_row.deleted_at IS NULL
                      AND public.financehub_rule_matches(
                          rule_row.match_definition,
                          transaction_row.merchant_name,
                          transaction_row.narration,
                          transaction_row.payment_reference,
                          transaction_row.external_transaction_ref,
                          transaction_row.amount,
                          transaction_row.account_id
                      )
                ),
                'appliedCount', (
                    SELECT count(*)
                    FROM public.financehub_transactions transaction_row
                    WHERE transaction_row.user_id = current_user_id
                      AND transaction_row.deleted_at IS NULL
                      AND transaction_row.categorization_rule_id = rule_row.id
                ),
                'createdAt', rule_row.created_at,
                'updatedAt', rule_row.updated_at
            ) AS item
        FROM public.categorization_rules rule_row
        JOIN public.categories category_row ON category_row.id = rule_row.category_id
        WHERE rule_row.user_id = current_user_id
    ) rules;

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
        '[]'::JSONB
    )
    INTO accounts_value
    FROM public.financial_accounts account_row
    WHERE account_row.user_id = current_user_id
      AND account_row.status = 'active';

    RETURN jsonb_build_object('items', items_value, 'accounts', accounts_value);
END
$function$;

CREATE OR REPLACE FUNCTION public.preview_categorization_rule(
    p_match_definition JSONB,
    p_limit INTEGER DEFAULT 25
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, extensions
AS $function$
DECLARE
    current_user_id UUID := auth.uid();
    limit_value INTEGER := least(greatest(coalesce(p_limit, 25), 1), 50);
    total_value BIGINT;
    eligible_value BIGINT;
    items_value JSONB;
BEGIN
    IF current_user_id IS NULL THEN
        RAISE EXCEPTION 'Authentication is required' USING ERRCODE = '42501';
    END IF;
    IF NOT public.is_valid_categorization_match(p_match_definition) THEN
        RAISE EXCEPTION 'The rule match is invalid' USING ERRCODE = '22023';
    END IF;
    IF p_match_definition ->> 'field' = 'account' AND NOT EXISTS (
        SELECT 1 FROM public.financial_accounts
        WHERE id = (p_match_definition ->> 'value')::UUID
          AND user_id = current_user_id
    ) THEN
        RAISE EXCEPTION 'The selected account is unavailable' USING ERRCODE = '42501';
    END IF;

    SELECT count(*), count(*) FILTER (WHERE category_source IS DISTINCT FROM 'user')
    INTO total_value, eligible_value
    FROM public.financehub_transactions transaction_row
    WHERE transaction_row.user_id = current_user_id
      AND transaction_row.deleted_at IS NULL
      AND public.financehub_rule_matches(
          p_match_definition,
          transaction_row.merchant_name,
          transaction_row.narration,
          transaction_row.payment_reference,
          transaction_row.external_transaction_ref,
          transaction_row.amount,
          transaction_row.account_id
      );

    SELECT coalesce(jsonb_agg(item ORDER BY occurred_value DESC), '[]'::JSONB)
    INTO items_value
    FROM (
        SELECT
            transaction_row.occurred_at AS occurred_value,
            jsonb_build_object(
                'id', transaction_row.id,
                'occurredAt', transaction_row.occurred_at,
                'description', coalesce(
                    nullif(transaction_row.merchant_name, ''),
                    transaction_row.narration,
                    'Imported transaction'
                ),
                'accountName', account_row.display_name,
                'amount', transaction_row.amount,
                'currency', transaction_row.currency,
                'direction', transaction_row.direction,
                'currentCategoryName', category_row.name,
                'willUpdate', transaction_row.category_source IS DISTINCT FROM 'user'
            ) AS item
        FROM public.financehub_transactions transaction_row
        JOIN public.financial_accounts account_row ON account_row.id = transaction_row.account_id
        LEFT JOIN public.categories category_row ON category_row.id = transaction_row.category_id
        WHERE transaction_row.user_id = current_user_id
          AND transaction_row.deleted_at IS NULL
          AND public.financehub_rule_matches(
              p_match_definition,
              transaction_row.merchant_name,
              transaction_row.narration,
              transaction_row.payment_reference,
              transaction_row.external_transaction_ref,
              transaction_row.amount,
              transaction_row.account_id
          )
        ORDER BY transaction_row.occurred_at DESC, transaction_row.id
        LIMIT limit_value
    ) matches;

    RETURN jsonb_build_object(
        'totalCount', total_value,
        'eligibleCount', eligible_value,
        'items', items_value
    );
END
$function$;

CREATE OR REPLACE FUNCTION public.apply_categorization_rule(p_rule_id UUID)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, extensions
AS $function$
DECLARE
    current_user_id UUID := auth.uid();
    rule_row public.categorization_rules%ROWTYPE;
    matched_count BIGINT;
    updated_count INTEGER;
    snapshot_value JSONB;
BEGIN
    IF current_user_id IS NULL THEN
        RAISE EXCEPTION 'Authentication is required' USING ERRCODE = '42501';
    END IF;

    SELECT * INTO rule_row
    FROM public.categorization_rules
    WHERE id = p_rule_id AND user_id = current_user_id
    FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Categorization rule not found' USING ERRCODE = '42501';
    END IF;

    SELECT count(*) INTO matched_count
    FROM public.financehub_transactions transaction_row
    WHERE transaction_row.user_id = current_user_id
      AND transaction_row.deleted_at IS NULL
      AND public.financehub_rule_matches(
          rule_row.match_definition,
          transaction_row.merchant_name,
          transaction_row.narration,
          transaction_row.payment_reference,
          transaction_row.external_transaction_ref,
          transaction_row.amount,
          transaction_row.account_id
      );

    INSERT INTO public.financehub_transaction_audit (
        transaction_id, user_id, previous_category_id, new_category_id,
        previous_needs_review, new_needs_review,
        previous_transaction_type, new_transaction_type,
        previous_excluded_from_spending, new_excluded_from_spending, action
    )
    SELECT
        transaction_row.id, current_user_id,
        transaction_row.category_id, rule_row.category_id,
        transaction_row.needs_review, transaction_row.needs_review,
        transaction_row.transaction_type, transaction_row.transaction_type,
        transaction_row.excluded_from_spending, transaction_row.excluded_from_spending,
        'rule_apply'
    FROM public.financehub_transactions transaction_row
    WHERE transaction_row.user_id = current_user_id
      AND transaction_row.deleted_at IS NULL
      AND transaction_row.category_source IS DISTINCT FROM 'user'
      AND public.financehub_rule_matches(
          rule_row.match_definition,
          transaction_row.merchant_name,
          transaction_row.narration,
          transaction_row.payment_reference,
          transaction_row.external_transaction_ref,
          transaction_row.amount,
          transaction_row.account_id
      );

    UPDATE public.financehub_transactions transaction_row
    SET
        category_id = rule_row.category_id,
        category_source = 'rule',
        category_confidence = 1,
        categorization_rule_id = rule_row.id,
        category_rule_explanation = concat(
            'Rule "', rule_row.name, '": ',
            replace(rule_row.match_definition ->> 'field', '_', ' '), ' ',
            rule_row.match_definition ->> 'operator', ' "',
            rule_row.match_definition ->> 'value', '"'
        ),
        updated_at = now()
    WHERE transaction_row.user_id = current_user_id
      AND transaction_row.deleted_at IS NULL
      AND transaction_row.category_source IS DISTINCT FROM 'user'
      AND public.financehub_rule_matches(
          rule_row.match_definition,
          transaction_row.merchant_name,
          transaction_row.narration,
          transaction_row.payment_reference,
          transaction_row.external_transaction_ref,
          transaction_row.amount,
          transaction_row.account_id
      );

    GET DIAGNOSTICS updated_count = ROW_COUNT;
    snapshot_value := jsonb_build_object(
        'id', rule_row.id, 'name', rule_row.name,
        'match', rule_row.match_definition, 'categoryId', rule_row.category_id
    );

    INSERT INTO public.categorization_rule_audit (
        rule_id, user_id, action, rule_snapshot, affected_count
    ) VALUES (
        rule_row.id, current_user_id, 'applied', snapshot_value, updated_count
    );

    RETURN jsonb_build_object(
        'matchedCount', matched_count,
        'updatedCount', updated_count,
        'skippedUserCount', matched_count - updated_count
    );
END
$function$;

CREATE OR REPLACE FUNCTION public.create_categorization_rule(
    p_name TEXT,
    p_match_definition JSONB,
    p_category_id UUID,
    p_apply_existing BOOLEAN DEFAULT false
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, extensions
AS $function$
DECLARE
    current_user_id UUID := auth.uid();
    current_family_id UUID;
    created_rule public.categorization_rules%ROWTYPE;
    application_value JSONB := jsonb_build_object(
        'matchedCount', 0, 'updatedCount', 0, 'skippedUserCount', 0
    );
BEGIN
    IF current_user_id IS NULL THEN
        RAISE EXCEPTION 'Authentication is required' USING ERRCODE = '42501';
    END IF;
    IF length(btrim(coalesce(p_name, ''))) NOT BETWEEN 1 AND 80 THEN
        RAISE EXCEPTION 'Rule name must be between 1 and 80 characters' USING ERRCODE = '22023';
    END IF;
    IF NOT public.is_valid_categorization_match(p_match_definition) THEN
        RAISE EXCEPTION 'The rule match is invalid' USING ERRCODE = '22023';
    END IF;

    SELECT family_id INTO current_family_id
    FROM public.family_members
    WHERE user_id = current_user_id
    ORDER BY joined_at
    LIMIT 1;

    IF NOT EXISTS (
        SELECT 1 FROM public.categories
        WHERE id = p_category_id
          AND family_id = current_family_id
          AND NOT is_archived
    ) THEN
        RAISE EXCEPTION 'The selected category is unavailable' USING ERRCODE = '22023';
    END IF;

    IF p_match_definition ->> 'field' = 'account' AND NOT EXISTS (
        SELECT 1 FROM public.financial_accounts
        WHERE id = (p_match_definition ->> 'value')::UUID
          AND user_id = current_user_id
    ) THEN
        RAISE EXCEPTION 'The selected account is unavailable' USING ERRCODE = '42501';
    END IF;

    INSERT INTO public.categorization_rules (
        user_id, name, priority, enabled, match_definition, category_id
    ) VALUES (
        current_user_id, btrim(p_name), 100, true, p_match_definition, p_category_id
    )
    RETURNING * INTO created_rule;

    INSERT INTO public.categorization_rule_audit (
        rule_id, user_id, action, rule_snapshot
    ) VALUES (
        created_rule.id,
        current_user_id,
        'created',
        jsonb_build_object(
            'id', created_rule.id, 'name', created_rule.name,
            'match', created_rule.match_definition,
            'categoryId', created_rule.category_id, 'enabled', true
        )
    );

    IF coalesce(p_apply_existing, false) THEN
        application_value := public.apply_categorization_rule(created_rule.id);
    END IF;

    RETURN jsonb_build_object(
        'id', created_rule.id,
        'name', created_rule.name,
        'enabled', created_rule.enabled,
        'match', created_rule.match_definition,
        'categoryId', created_rule.category_id,
        'application', application_value,
        'createdAt', created_rule.created_at
    );
END
$function$;

CREATE OR REPLACE FUNCTION public.set_categorization_rule_enabled(
    p_rule_id UUID,
    p_enabled BOOLEAN
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, extensions
AS $function$
DECLARE
    current_user_id UUID := auth.uid();
    updated_rule public.categorization_rules%ROWTYPE;
BEGIN
    IF current_user_id IS NULL THEN
        RAISE EXCEPTION 'Authentication is required' USING ERRCODE = '42501';
    END IF;

    UPDATE public.categorization_rules
    SET enabled = coalesce(p_enabled, false), updated_at = now()
    WHERE id = p_rule_id AND user_id = current_user_id
    RETURNING * INTO updated_rule;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Categorization rule not found' USING ERRCODE = '42501';
    END IF;

    INSERT INTO public.categorization_rule_audit (
        rule_id, user_id, action, rule_snapshot
    ) VALUES (
        updated_rule.id, current_user_id,
        CASE WHEN updated_rule.enabled THEN 'enabled' ELSE 'disabled' END,
        jsonb_build_object(
            'id', updated_rule.id, 'name', updated_rule.name,
            'match', updated_rule.match_definition,
            'categoryId', updated_rule.category_id,
            'enabled', updated_rule.enabled
        )
    );

    RETURN jsonb_build_object('id', updated_rule.id, 'enabled', updated_rule.enabled);
END
$function$;

CREATE OR REPLACE FUNCTION public.delete_categorization_rule(p_rule_id UUID)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, extensions
AS $function$
DECLARE
    current_user_id UUID := auth.uid();
    deleted_rule public.categorization_rules%ROWTYPE;
BEGIN
    IF current_user_id IS NULL THEN
        RAISE EXCEPTION 'Authentication is required' USING ERRCODE = '42501';
    END IF;

    SELECT * INTO deleted_rule
    FROM public.categorization_rules
    WHERE id = p_rule_id AND user_id = current_user_id
    FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Categorization rule not found' USING ERRCODE = '42501';
    END IF;

    INSERT INTO public.categorization_rule_audit (
        rule_id, user_id, action, rule_snapshot
    ) VALUES (
        deleted_rule.id, current_user_id, 'deleted',
        jsonb_build_object(
            'id', deleted_rule.id, 'name', deleted_rule.name,
            'match', deleted_rule.match_definition,
            'categoryId', deleted_rule.category_id,
            'enabled', deleted_rule.enabled
        )
    );

    DELETE FROM public.categorization_rules
    WHERE id = deleted_rule.id;

    RETURN jsonb_build_object('id', deleted_rule.id, 'deleted', true);
END
$function$;

REVOKE INSERT, UPDATE, DELETE ON public.categorization_rules FROM authenticated;
REVOKE ALL ON public.categorization_rule_audit FROM PUBLIC, anon;
GRANT SELECT ON public.categorization_rule_audit TO authenticated;

REVOKE ALL ON FUNCTION public.list_categorization_rules() FROM PUBLIC;
REVOKE ALL ON FUNCTION public.preview_categorization_rule(JSONB, INTEGER) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.apply_categorization_rule(UUID) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.create_categorization_rule(TEXT, JSONB, UUID, BOOLEAN) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.set_categorization_rule_enabled(UUID, BOOLEAN) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.delete_categorization_rule(UUID) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION public.list_categorization_rules() TO authenticated;
GRANT EXECUTE ON FUNCTION public.preview_categorization_rule(JSONB, INTEGER) TO authenticated;
GRANT EXECUTE ON FUNCTION public.apply_categorization_rule(UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION public.create_categorization_rule(TEXT, JSONB, UUID, BOOLEAN) TO authenticated;
GRANT EXECUTE ON FUNCTION public.set_categorization_rule_enabled(UUID, BOOLEAN) TO authenticated;
GRANT EXECUTE ON FUNCTION public.delete_categorization_rule(UUID) TO authenticated;
