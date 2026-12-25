-- ==============================================================================
-- Trade Journal Database Migration: 20261226_security_and_sync_fixes.sql
--
-- 1. Adds sync/conflict columns used by the iOS client:
--      trades.updated_at, accounts.updated_at, accounts.visible_in_journal,
--      playbooks.updated_at, progress_rules.updated_at, progress_checks.updated_at
-- 2. Aligns legacy tables (attachments, prop_audit, ai_memories,
--    trade_lesson_evaluations) with the columns written by the app.
-- 3. Preserves user-configured settings.ai_reflection AI provider settings unchanged.
-- 4. Adds user_id ownership columns on every user-data table.
-- 5. Backfills legacy NULL user_id rows only when exactly one auth user exists.
-- 6. Replaces "Allow All For Anon" policies with authenticated per-user RLS and
--    directly revokes anon access on economic_calendar.
-- 7. Hardens the SECURITY DEFINER analytics RPC so anon/user_id IS NULL rows
--    are never returned.
-- 8. Keeps the journal-attachments Storage bucket private and cleans legacy
--    permissive storage.objects policies.
-- 9. Documents Realtime RLS filtering.
--
-- IMPORTANT: apply this migration BEFORE shipping the updated iOS build.
-- After applying, cloud sync requires a signed-in Supabase Auth user.
-- Legacy rows with user_id IS NULL are backfilled ONLY when exactly one
-- auth.users row exists; with zero or multiple users they are left NULL
-- (hidden by RLS) so no rows are assigned to the wrong tenant.
-- Follow-up: 20261227_tenant_composite_keys.sql makes primary/unique keys
-- tenant-scoped once user_id backfill has completed.
-- ==============================================================================

-- ------------------------------------------------------------------------------
-- 1. Sync / conflict-resolution columns
-- ------------------------------------------------------------------------------
ALTER TABLE IF EXISTS public.trades ADD COLUMN IF NOT EXISTS updated_at TEXT;
ALTER TABLE IF EXISTS public.accounts ADD COLUMN IF NOT EXISTS updated_at TEXT;
ALTER TABLE IF EXISTS public.accounts ADD COLUMN IF NOT EXISTS visible_in_journal BOOLEAN;
ALTER TABLE IF EXISTS public.playbooks ADD COLUMN IF NOT EXISTS updated_at TEXT;
ALTER TABLE IF EXISTS public.progress_rules ADD COLUMN IF NOT EXISTS updated_at TEXT;
ALTER TABLE IF EXISTS public.progress_checks ADD COLUMN IF NOT EXISTS updated_at TEXT;
ALTER TABLE IF EXISTS public.missed_trades ADD COLUMN IF NOT EXISTS archived_at TEXT;
ALTER TABLE IF EXISTS public.notes ADD COLUMN IF NOT EXISTS trade_key TEXT;
ALTER TABLE IF EXISTS public.notes ADD COLUMN IF NOT EXISTS day_date TEXT;

-- ------------------------------------------------------------------------------
-- 2. Align legacy tables with the app's DTO columns
-- ------------------------------------------------------------------------------

-- attachments: app writes `byte_size`
ALTER TABLE IF EXISTS public.attachments ADD COLUMN IF NOT EXISTS byte_size INTEGER DEFAULT 0 NOT NULL;
ALTER TABLE IF EXISTS public.attachments ADD COLUMN IF NOT EXISTS sha256 TEXT DEFAULT '' NOT NULL;
DO $$
BEGIN
    IF EXISTS (
        SELECT 1 FROM information_schema.columns
        WHERE table_schema = 'public' AND table_name = 'attachments' AND column_name = 'size'
    ) THEN
        EXECUTE 'UPDATE public.attachments SET byte_size = size WHERE byte_size = 0';
    END IF;
END $$;

-- prop_audit: app writes before_json / after_json / reason plus entity_type/entity_id
ALTER TABLE IF EXISTS public.prop_audit ADD COLUMN IF NOT EXISTS before_json TEXT;
ALTER TABLE IF EXISTS public.prop_audit ADD COLUMN IF NOT EXISTS after_json TEXT DEFAULT '{}' NOT NULL;
ALTER TABLE IF EXISTS public.prop_audit ADD COLUMN IF NOT EXISTS reason TEXT DEFAULT 'sync' NOT NULL;
ALTER TABLE IF EXISTS public.prop_audit ADD COLUMN IF NOT EXISTS entity_type TEXT DEFAULT 'entry' NOT NULL;
ALTER TABLE IF EXISTS public.prop_audit ADD COLUMN IF NOT EXISTS entity_id TEXT DEFAULT '' NOT NULL;
ALTER TABLE IF EXISTS public.prop_audit ALTER COLUMN entity_id DROP NOT NULL;
ALTER TABLE IF EXISTS public.prop_audit ALTER COLUMN entity_type DROP NOT NULL;
DO $$
BEGIN
    IF EXISTS (
        SELECT 1 FROM information_schema.columns
        WHERE table_schema = 'public' AND table_name = 'prop_audit' AND column_name = 'payload_json'
    ) THEN
        ALTER TABLE public.prop_audit ALTER COLUMN payload_json DROP NOT NULL;
    END IF;
    IF EXISTS (
        SELECT 1 FROM information_schema.columns
        WHERE table_schema = 'public' AND table_name = 'prop_audit' AND column_name = 'action'
    ) THEN
        ALTER TABLE public.prop_audit ALTER COLUMN action DROP NOT NULL;
    END IF;
END $$;

-- ai_memories: support both legacy (kind/importance) and current app schema
ALTER TABLE IF EXISTS public.ai_memories ADD COLUMN IF NOT EXISTS category TEXT DEFAULT 'context';
ALTER TABLE IF EXISTS public.ai_memories ADD COLUMN IF NOT EXISTS title TEXT DEFAULT '';
ALTER TABLE IF EXISTS public.ai_memories ADD COLUMN IF NOT EXISTS confidence NUMERIC(3,2) DEFAULT 1.00;
ALTER TABLE IF EXISTS public.ai_memories ADD COLUMN IF NOT EXISTS status TEXT DEFAULT 'active';
ALTER TABLE IF EXISTS public.ai_memories ADD COLUMN IF NOT EXISTS superseded_by TEXT;
ALTER TABLE IF EXISTS public.ai_memories ADD COLUMN IF NOT EXISTS source_type TEXT DEFAULT 'manual';
ALTER TABLE IF EXISTS public.ai_memories ADD COLUMN IF NOT EXISTS source_id TEXT;
ALTER TABLE IF EXISTS public.ai_memories ADD COLUMN IF NOT EXISTS metadata_json TEXT DEFAULT '{}';
ALTER TABLE IF EXISTS public.ai_memories ADD COLUMN IF NOT EXISTS created_at TEXT;
ALTER TABLE IF EXISTS public.ai_memories ADD COLUMN IF NOT EXISTS updated_at TEXT;
DO $$
BEGIN
    IF EXISTS (
        SELECT 1 FROM information_schema.columns
        WHERE table_schema = 'public' AND table_name = 'ai_memories' AND column_name = 'kind'
    ) THEN
        ALTER TABLE public.ai_memories ALTER COLUMN kind DROP NOT NULL;
    END IF;
    IF EXISTS (
        SELECT 1 FROM information_schema.columns
        WHERE table_schema = 'public' AND table_name = 'ai_memories' AND column_name = 'content'
    ) THEN
        ALTER TABLE public.ai_memories ALTER COLUMN content DROP NOT NULL;
        ALTER TABLE public.ai_memories ALTER COLUMN content SET DEFAULT '';
    END IF;
    IF EXISTS (
        SELECT 1 FROM information_schema.columns
        WHERE table_schema = 'public' AND table_name = 'ai_memories' AND column_name = 'created_at'
          AND data_type = 'timestamp with time zone'
    ) THEN
        ALTER TABLE public.ai_memories ALTER COLUMN created_at DROP DEFAULT;
        ALTER TABLE public.ai_memories ALTER COLUMN created_at TYPE TEXT USING COALESCE(created_at::text, now()::text);
    END IF;
    IF EXISTS (
        SELECT 1 FROM information_schema.columns
        WHERE table_schema = 'public' AND table_name = 'ai_memories' AND column_name = 'updated_at'
          AND data_type = 'timestamp with time zone'
    ) THEN
        ALTER TABLE public.ai_memories ALTER COLUMN updated_at DROP DEFAULT;
        ALTER TABLE public.ai_memories ALTER COLUMN updated_at TYPE TEXT USING COALESCE(updated_at::text, now()::text);
    END IF;
END $$;

-- trade_lesson_evaluations: support both legacy and current app schema
ALTER TABLE IF EXISTS public.trade_lesson_evaluations ADD COLUMN IF NOT EXISTS trade_id TEXT;
ALTER TABLE IF EXISTS public.trade_lesson_evaluations ADD COLUMN IF NOT EXISTS symbol TEXT DEFAULT '';
ALTER TABLE IF EXISTS public.trade_lesson_evaluations ADD COLUMN IF NOT EXISTS taxonomy TEXT DEFAULT 'unclassified';
ALTER TABLE IF EXISTS public.trade_lesson_evaluations ADD COLUMN IF NOT EXISTS deviation_points NUMERIC(38,10);
ALTER TABLE IF EXISTS public.trade_lesson_evaluations ADD COLUMN IF NOT EXISTS planned_rr NUMERIC(10,2);
ALTER TABLE IF EXISTS public.trade_lesson_evaluations ADD COLUMN IF NOT EXISTS realized_rr NUMERIC(10,2);
ALTER TABLE IF EXISTS public.trade_lesson_evaluations ADD COLUMN IF NOT EXISTS rule_broken TEXT;
ALTER TABLE IF EXISTS public.trade_lesson_evaluations ADD COLUMN IF NOT EXISTS lesson_text TEXT DEFAULT '';
ALTER TABLE IF EXISTS public.trade_lesson_evaluations ADD COLUMN IF NOT EXISTS verified_count INT DEFAULT 0;
ALTER TABLE IF EXISTS public.trade_lesson_evaluations ADD COLUMN IF NOT EXISTS violated_count INT DEFAULT 0;
ALTER TABLE IF EXISTS public.trade_lesson_evaluations ADD COLUMN IF NOT EXISTS metadata_json TEXT DEFAULT '{}';
ALTER TABLE IF EXISTS public.trade_lesson_evaluations ADD COLUMN IF NOT EXISTS created_at TEXT;
ALTER TABLE IF EXISTS public.trade_lesson_evaluations ADD COLUMN IF NOT EXISTS updated_at TEXT;
DO $$
BEGIN
    IF EXISTS (
        SELECT 1 FROM information_schema.columns
        WHERE table_schema = 'public' AND table_name = 'trade_lesson_evaluations' AND column_name = 'created_at'
          AND data_type = 'timestamp with time zone'
    ) THEN
        ALTER TABLE public.trade_lesson_evaluations ALTER COLUMN created_at DROP DEFAULT;
        ALTER TABLE public.trade_lesson_evaluations ALTER COLUMN created_at TYPE TEXT USING COALESCE(created_at::text, now()::text);
    END IF;
    IF EXISTS (
        SELECT 1 FROM information_schema.columns
        WHERE table_schema = 'public' AND table_name = 'trade_lesson_evaluations' AND column_name = 'updated_at'
          AND data_type = 'timestamp with time zone'
    ) THEN
        ALTER TABLE public.trade_lesson_evaluations ALTER COLUMN updated_at DROP DEFAULT;
        ALTER TABLE public.trade_lesson_evaluations ALTER COLUMN updated_at TYPE TEXT USING COALESCE(updated_at::text, now()::text);
    END IF;
END $$;

-- ------------------------------------------------------------------------------
-- 4. Add user_id ownership columns on every user-data table.
--    Runs even when there is no auth user yet so policies can be created.
-- ------------------------------------------------------------------------------
DO $$
DECLARE
    t text;
    tables text[] := ARRAY[
        'accounts', 'executions', 'trades', 'folders', 'notes', 'playbooks',
        'prop_accounts', 'prop_entries', 'prop_receipts', 'prop_audit',
        'attachments', 'settings', 'journal_days', 'progress_rules',
        'progress_checks', 'missed_trades', 'ai_memories',
        'trade_lesson_evaluations', 'ai_research_projects', 'trade_excursions',
        'trade_rule_checks', 'session_footprint_profiles', 'chart_screenshots',
        'economic_calendar', 'import_batches', 'import_source_aliases',
        'import_sources'
    ];
BEGIN
    FOREACH t IN ARRAY tables LOOP
        IF to_regclass(format('public.%I', t)) IS NOT NULL THEN
            EXECUTE format('ALTER TABLE public.%I ADD COLUMN IF NOT EXISTS user_id uuid DEFAULT auth.uid()', t);
            IF EXISTS (
                SELECT 1 FROM information_schema.columns
                WHERE table_schema = 'public' AND table_name = t
                  AND column_name = 'user_id' AND data_type = 'uuid'
            ) THEN
                EXECUTE format('ALTER TABLE public.%I ALTER COLUMN user_id SET DEFAULT auth.uid()', t);
            ELSE
                EXECUTE format('ALTER TABLE public.%I ALTER COLUMN user_id SET DEFAULT auth.uid()::text', t);
            END IF;
        END IF;
    END LOOP;
END $$;

-- ------------------------------------------------------------------------------
-- 5. Backfill legacy rows ONLY when exactly one auth user exists.
--    With 0 or multiple users, leave NULL user_id rows untouched (RLS hides
--    them safely and no data is assigned to the wrong tenant).
-- ------------------------------------------------------------------------------
DO $$
DECLARE
    v_uid uuid;
    v_user_count bigint;
    t text;
    tables text[] := ARRAY[
        'accounts', 'executions', 'trades', 'folders', 'notes', 'playbooks',
        'prop_accounts', 'prop_entries', 'prop_receipts', 'prop_audit',
        'attachments', 'settings', 'journal_days', 'progress_rules',
        'progress_checks', 'missed_trades', 'ai_memories',
        'trade_lesson_evaluations', 'ai_research_projects', 'trade_excursions',
        'trade_rule_checks', 'session_footprint_profiles', 'chart_screenshots',
        'economic_calendar', 'import_batches', 'import_source_aliases',
        'import_sources'
    ];
BEGIN
    IF to_regclass('auth.users') IS NULL THEN
        RAISE NOTICE 'Skipping legacy user_id backfill: auth.users does not exist.';
        RETURN;
    END IF;

    SELECT COUNT(*) INTO v_user_count FROM auth.users;

    IF v_user_count <> 1 THEN
        RAISE NOTICE 'Skipping legacy user_id backfill: found % auth users (exactly 1 required). Rows with user_id IS NULL are left untouched and hidden by RLS.',
                     v_user_count;
        RETURN;
    END IF;

    SELECT id INTO v_uid FROM auth.users ORDER BY created_at ASC LIMIT 1;
    IF v_uid IS NULL THEN
        RAISE NOTICE 'Skipping legacy user_id backfill: auth.users has no usable id.';
        RETURN;
    END IF;

    FOREACH t IN ARRAY tables LOOP
        IF to_regclass(format('public.%I', t)) IS NOT NULL THEN
            IF EXISTS (
                SELECT 1 FROM information_schema.columns
                WHERE table_schema = 'public' AND table_name = t
                  AND column_name = 'user_id' AND data_type = 'uuid'
            ) THEN
                EXECUTE format('UPDATE public.%I SET user_id = $1::uuid WHERE user_id IS NULL', t) USING v_uid::text;
            ELSE
                EXECUTE format('UPDATE public.%I SET user_id = $1::text WHERE user_id IS NULL', t) USING v_uid::text;
            END IF;
        END IF;
    END LOOP;
END $$;

-- ------------------------------------------------------------------------------
-- 6. Replace permissive policies with authenticated per-user RLS
-- ------------------------------------------------------------------------------
DO $$
DECLARE
    t text;
    pol record;
    tables text[] := ARRAY[
        'accounts', 'executions', 'trades', 'folders', 'notes', 'playbooks',
        'prop_accounts', 'prop_entries', 'prop_receipts', 'prop_audit',
        'attachments', 'settings', 'journal_days', 'progress_rules',
        'progress_checks', 'missed_trades', 'ai_memories',
        'trade_lesson_evaluations', 'ai_research_projects', 'trade_excursions',
        'trade_rule_checks', 'session_footprint_profiles', 'chart_screenshots',
        'economic_calendar', 'import_batches', 'import_source_aliases',
        'import_sources'
    ];
BEGIN
    FOREACH t IN ARRAY tables LOOP
        IF to_regclass(format('public.%I', t)) IS NOT NULL THEN
            EXECUTE format('ALTER TABLE public.%I ENABLE ROW LEVEL SECURITY', t);
            -- Drop every legacy policy on the table (Allow All For Anon, Users can only..., etc.)
            FOR pol IN
                SELECT policyname FROM pg_policies
                WHERE schemaname = 'public' AND tablename = t
            LOOP
                EXECUTE format('DROP POLICY IF EXISTS %I ON public.%I', pol.policyname, t);
            END LOOP;
            EXECUTE format(
                'CREATE POLICY %I ON public.%I FOR ALL TO authenticated USING (user_id::text = auth.uid()::text) WITH CHECK (user_id::text = auth.uid()::text)',
                'Users own rows', t
            );
            EXECUTE format('REVOKE ALL ON TABLE public.%I FROM anon', t);
            EXECUTE format('GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE public.%I TO authenticated', t);
        END IF;
    END LOOP;
END $$;

-- Explicit direct hardening for the real economic_calendar table. The legacy
-- "economic_calendar_archive" name was a mistake and often does not exist.
DO $$
BEGIN
    IF to_regclass('public.economic_calendar') IS NOT NULL THEN
        EXECUTE 'ALTER TABLE public.economic_calendar ENABLE ROW LEVEL SECURITY';
        EXECUTE 'REVOKE ALL ON TABLE public.economic_calendar FROM anon';
        EXECUTE 'GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE public.economic_calendar TO authenticated';
    END IF;
END $$;

-- ------------------------------------------------------------------------------
-- 7. Harden the SECURITY DEFINER analytics RPC
-- ------------------------------------------------------------------------------
DO $$
BEGIN
    IF to_regprocedure('public.get_trade_performance_analytics(text,text,timestamptz,timestamptz)') IS NOT NULL THEN
        EXECUTE $fn$
        CREATE OR REPLACE FUNCTION public.get_trade_performance_analytics(
            p_account_id TEXT DEFAULT NULL,
            p_symbol TEXT DEFAULT NULL,
            p_start_date TIMESTAMPTZ DEFAULT NULL,
            p_end_date TIMESTAMPTZ DEFAULT NULL
        )
        RETURNS JSONB
        LANGUAGE plpgsql
        SECURITY DEFINER
        SET search_path = public, pg_temp
        AS $body$
        DECLARE
            v_user_id UUID;
            v_result JSONB;
        BEGIN
            v_user_id := auth.uid();

            WITH scoped_trades AS (
                SELECT
                    t.*,
                    EXTRACT(ISODOW FROM (CASE
                        WHEN t.opened_at IS NULL OR t.opened_at::text = '' THEN NOW()
                        ELSE t.opened_at::text::timestamptz
                    END)) AS day_of_week,
                    EXTRACT(HOUR FROM (CASE
                        WHEN t.opened_at IS NULL OR t.opened_at::text = '' THEN NOW()
                        ELSE t.opened_at::text::timestamptz
                    END) AT TIME ZONE 'UTC') AS utc_hour
                FROM public.trades t
                WHERE v_user_id IS NOT NULL
                  AND t.user_id::text = v_user_id::text
                  AND (p_account_id IS NULL OR p_account_id = '' OR t.account_id = p_account_id)
                  AND (p_symbol IS NULL OR p_symbol = '' OR UPPER(t.symbol) = UPPER(p_symbol))
                  AND (p_start_date IS NULL OR (CASE WHEN t.opened_at IS NULL OR t.opened_at::text = '' THEN NOW() ELSE t.opened_at::text::timestamptz END) >= p_start_date)
                  AND (p_end_date IS NULL OR (CASE WHEN t.opened_at IS NULL OR t.opened_at::text = '' THEN NOW() ELSE t.opened_at::text::timestamptz END) <= p_end_date)
            ),
            closed_trades AS (
                SELECT * FROM scoped_trades
                WHERE LOWER(status) NOT IN ('open', 'pending')
                  AND closed_at IS NOT NULL
                  AND closed_at::text != ''
            ),
            overall_stats AS (
                SELECT
                    COUNT(*)::INT AS total_closed,
                    COUNT(*) FILTER (WHERE net_pnl > 0)::INT AS wins,
                    COUNT(*) FILTER (WHERE net_pnl < 0)::INT AS losses,
                    COUNT(*) FILTER (WHERE net_pnl = 0)::INT AS breakevens,
                    COALESCE(SUM(gross_pnl), 0) AS total_gross_pnl,
                    COALESCE(SUM(fees), 0) AS total_fees,
                    COALESCE(SUM(swap), 0) AS total_swap,
                    COALESCE(SUM(net_pnl), 0) AS total_net_pnl,
                    COALESCE(SUM(net_pnl) FILTER (WHERE net_pnl > 0), 0) AS gross_profit,
                    COALESCE(SUM(ABS(net_pnl)) FILTER (WHERE net_pnl < 0), 0) AS gross_loss,
                    COALESCE(AVG(net_pnl) FILTER (WHERE net_pnl > 0), 0) AS avg_win,
                    COALESCE(AVG(net_pnl) FILTER (WHERE net_pnl < 0), 0) AS avg_loss,
                    COALESCE(AVG(mae), 0) AS avg_mae,
                    COALESCE(AVG(mfe), 0) AS avg_mfe
                FROM closed_trades
            ),
            session_stats AS (
                SELECT
                    jsonb_build_object(
                        'asian', jsonb_build_object(
                            'count', COUNT(*) FILTER (WHERE utc_hour >= 0 AND utc_hour < 8)::INT,
                            'net_pnl', COALESCE(SUM(net_pnl) FILTER (WHERE utc_hour >= 0 AND utc_hour < 8), 0),
                            'win_rate', ROUND(CASE WHEN COUNT(*) FILTER (WHERE utc_hour >= 0 AND utc_hour < 8) > 0
                                THEN (COUNT(*) FILTER (WHERE utc_hour >= 0 AND utc_hour < 8 AND net_pnl > 0)::NUMERIC / COUNT(*) FILTER (WHERE utc_hour >= 0 AND utc_hour < 8)::NUMERIC) * 100
                                ELSE 0 END, 2)
                        ),
                        'london', jsonb_build_object(
                            'count', COUNT(*) FILTER (WHERE utc_hour >= 8 AND utc_hour < 13)::INT,
                            'net_pnl', COALESCE(SUM(net_pnl) FILTER (WHERE utc_hour >= 8 AND utc_hour < 13), 0),
                            'win_rate', ROUND(CASE WHEN COUNT(*) FILTER (WHERE utc_hour >= 8 AND utc_hour < 13) > 0
                                THEN (COUNT(*) FILTER (WHERE utc_hour >= 8 AND utc_hour < 13 AND net_pnl > 0)::NUMERIC / COUNT(*) FILTER (WHERE utc_hour >= 8 AND utc_hour < 13)::NUMERIC) * 100
                                ELSE 0 END, 2)
                        ),
                        'new_york', jsonb_build_object(
                            'count', COUNT(*) FILTER (WHERE utc_hour >= 13)::INT,
                            'net_pnl', COALESCE(SUM(net_pnl) FILTER (WHERE utc_hour >= 13), 0),
                            'win_rate', ROUND(CASE WHEN COUNT(*) FILTER (WHERE utc_hour >= 13) > 0
                                THEN (COUNT(*) FILTER (WHERE utc_hour >= 13 AND net_pnl > 0)::NUMERIC / COUNT(*) FILTER (WHERE utc_hour >= 13)::NUMERIC) * 100
                                ELSE 0 END, 2)
                        )
                    ) AS sessions
                FROM closed_trades
            ),
            direction_stats AS (
                SELECT
                    jsonb_build_object(
                        'long', jsonb_build_object(
                            'count', COUNT(*) FILTER (WHERE LOWER(direction) = 'long')::INT,
                            'net_pnl', COALESCE(SUM(net_pnl) FILTER (WHERE LOWER(direction) = 'long'), 0),
                            'win_rate', ROUND(CASE WHEN COUNT(*) FILTER (WHERE LOWER(direction) = 'long') > 0
                                THEN (COUNT(*) FILTER (WHERE LOWER(direction) = 'long' AND net_pnl > 0)::NUMERIC / COUNT(*) FILTER (WHERE LOWER(direction) = 'long')::NUMERIC) * 100
                                ELSE 0 END, 2)
                        ),
                        'short', jsonb_build_object(
                            'count', COUNT(*) FILTER (WHERE LOWER(direction) = 'short')::INT,
                            'net_pnl', COALESCE(SUM(net_pnl) FILTER (WHERE LOWER(direction) = 'short'), 0),
                            'win_rate', ROUND(CASE WHEN COUNT(*) FILTER (WHERE LOWER(direction) = 'short') > 0
                                THEN (COUNT(*) FILTER (WHERE LOWER(direction) = 'short' AND net_pnl > 0)::NUMERIC / COUNT(*) FILTER (WHERE LOWER(direction) = 'short')::NUMERIC) * 100
                                ELSE 0 END, 2)
                        )
                    ) AS directions
                FROM closed_trades
            )
            SELECT jsonb_build_object(
                'total_trades', (SELECT COUNT(*)::INT FROM scoped_trades),
                'closed_trades', o.total_closed,
                'wins', o.wins,
                'losses', o.losses,
                'breakevens', o.breakevens,
                'win_rate', ROUND(CASE WHEN o.total_closed > 0 THEN (o.wins::NUMERIC / o.total_closed::NUMERIC) * 100 ELSE 0 END, 2),
                'profit_factor', ROUND(CASE WHEN o.gross_loss > 0 THEN (o.gross_profit / o.gross_loss) ELSE CASE WHEN o.gross_profit > 0 THEN 999 ELSE 0 END END, 2),
                'expectancy', ROUND(CASE WHEN o.total_closed > 0 THEN (o.total_net_pnl / o.total_closed::NUMERIC) ELSE 0 END, 2),
                'total_gross_pnl', o.total_gross_pnl,
                'total_net_pnl', o.total_net_pnl,
                'total_fees', o.total_fees,
                'total_swap', o.total_swap,
                'avg_win', o.avg_win,
                'avg_loss', o.avg_loss,
                'avg_mae', o.avg_mae,
                'avg_mfe', o.avg_mfe,
                'sessions', s.sessions,
                'directions', d.directions
            ) INTO v_result
            FROM overall_stats o
            CROSS JOIN session_stats s
            CROSS JOIN direction_stats d;

            RETURN COALESCE(v_result, '{}'::jsonb);
        END;
        $body$;
        $fn$;
    END IF;
END $$;

DO $$
BEGIN
    IF to_regprocedure('public.get_trade_performance_analytics(text,text,timestamptz,timestamptz)') IS NOT NULL THEN
        EXECUTE 'REVOKE ALL ON FUNCTION public.get_trade_performance_analytics(text, text, timestamptz, timestamptz) FROM PUBLIC';
        EXECUTE 'REVOKE ALL ON FUNCTION public.get_trade_performance_analytics(text, text, timestamptz, timestamptz) FROM anon';
        EXECUTE 'GRANT EXECUTE ON FUNCTION public.get_trade_performance_analytics(text, text, timestamptz, timestamptz) TO authenticated, service_role';
    END IF;
END $$;
-- ------------------------------------------------------------------------------
-- 8. Storage: keep journal-attachments private and replace permissive policies.
--    Only bucket-wide/anon/public policies or true policies are dropped;
--    already owner-scoped or unrelated policies are preserved.
-- ------------------------------------------------------------------------------
DO $$
DECLARE
    pol record;
    v_owner_col text;
    v_owner_type text;
    v_owner_expr text;
BEGIN
    IF to_regclass('storage.buckets') IS NOT NULL THEN
        UPDATE storage.buckets
        SET public = false
        WHERE id = 'journal-attachments';
        IF NOT FOUND THEN
            INSERT INTO storage.buckets (id, name, public)
            VALUES ('journal-attachments', 'journal-attachments', false);
        END IF;
    END IF;

    IF to_regclass('storage.objects') IS NOT NULL THEN
        -- Remove legacy permissive policies that could expose this bucket.
        FOR pol IN
            SELECT policyname
            FROM pg_policies
            WHERE schemaname = 'storage'
              AND tablename = 'objects'
              AND policyname <> 'journal_attachments_owner_all'
              AND (
                  coalesce(qual, '') = 'true'
                  OR coalesce(with_check, '') = 'true'
                  OR (
                      (
                          coalesce(qual, '') LIKE '%journal-attachments%'
                          OR coalesce(with_check, '') LIKE '%journal-attachments%'
                      )
                      AND (
                          'anon'::name = ANY(roles)
                          OR 'public'::name = ANY(roles)
                          OR (
                              coalesce(qual, '') NOT LIKE '%auth.uid()%'
                              AND coalesce(with_check, '') NOT LIKE '%auth.uid()%'
                          )
                      )
                  )
              )
        LOOP
            EXECUTE format('DROP POLICY IF EXISTS %I ON storage.objects', pol.policyname);
        END LOOP;

        DROP POLICY IF EXISTS "journal_attachments_owner_all" ON storage.objects;

        SELECT column_name::text, data_type::text
        INTO v_owner_col, v_owner_type
        FROM information_schema.columns
        WHERE table_schema = 'storage'
          AND table_name = 'objects'
          AND column_name IN ('owner_id', 'owner')
        ORDER BY CASE WHEN column_name = 'owner_id' THEN 0 ELSE 1 END
        LIMIT 1;

        IF v_owner_col IS NOT NULL THEN
            IF v_owner_type = 'uuid' THEN
                v_owner_expr := '(' || v_owner_col || ' = auth.uid())';
            ELSE
                v_owner_expr := '(' || v_owner_col || ' = auth.uid()::text)';
            END IF;
        ELSE
            v_owner_expr := NULL;
            RAISE NOTICE 'storage.objects has neither owner_id nor owner column; skipped journal_attachments_owner_all policy.';
        END IF;

        IF v_owner_expr IS NOT NULL THEN
            EXECUTE format(
                'CREATE POLICY "journal_attachments_owner_all" ON storage.objects FOR ALL TO authenticated USING (bucket_id = ''journal-attachments'' AND %s) WITH CHECK (bucket_id = ''journal-attachments'' AND %s)',
                v_owner_expr, v_owner_expr
            );
        END IF;
    END IF;
END $$;

-- ------------------------------------------------------------------------------
-- 9. Realtime: rows are filtered by RLS for authenticated subscribers.
--    Existing publication membership from 20261224_enable_realtime.sql is kept.
-- ------------------------------------------------------------------------------
