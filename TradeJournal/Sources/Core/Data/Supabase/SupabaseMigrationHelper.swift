import Foundation

// MARK: - Supabase Database Migration & Remote Wipe Helper
extension SupabaseService {
    // MARK: - Database Wipe / Truncate Operations
    
    /// Generates safe TRUNCATE SQL for Supabase SQL Editor that wipes all rows across 20 tables while keeping table structures and RLS intact.
    public func generateTruncateAllSql() -> String {
        return """
        -- ========================================================
        -- Trade Journal: Clean Wipe All Records (Preserve Schemas)
        -- ========================================================
        TRUNCATE TABLE 
            "ai_memories",
            "trade_lesson_evaluations",
            "ai_research_projects",
            "prop_audit",
            "prop_receipts",
            "prop_entries",
            "prop_accounts",
            "trade_excursions",
            "trade_rule_checks",
            "trades",
            "executions",
            "import_batches",
            "import_source_aliases",
            "import_sources",
            "notes",
            "folders",
            "journal_days",
            "playbooks",
            "progress_checks",
            "progress_rules",
            "missed_trades",
            "attachments",
            "accounts"
        CASCADE;
        """
    }
    
    /// Wipes all remote application records across all PostgreSQL tables on Supabase PostgREST.
    /// Preserves database tables, DDL structures, indexes, and RLS policies.
    public func wipeAllRemoteData() async throws {
        guard isConfigured else { throw SupabaseError.notConfigured }
        
        let tablesToWipe = [
            "ai_memories",
            "trade_lesson_evaluations",
            "ai_research_projects",
            "prop_audit",
            "prop_receipts",
            "prop_entries",
            "prop_accounts",
            "trade_excursions",
            "trade_rule_checks",
            "trades",
            "executions",
            "import_batches",
            "import_source_aliases",
            "import_sources",
            "notes",
            "folders",
            "journal_days",
            "playbooks",
            "progress_checks",
            "progress_rules",
            "missed_trades",
            "attachments",
            "accounts"
        ]
        
        for table in tablesToWipe {
            let endpoint: String
            switch table {
            case "trades":
                endpoint = "trades?key=not.is.null"
            case "journal_days":
                endpoint = "journal_days?date=not.is.null"
            default:
                endpoint = "\(table)?id=not.is.null"
            }
            
            do {
                let req = try makeRequest(endpoint: endpoint, method: "DELETE")
                let (data, response) = try await performRequest(req)
                try validateResponse(response, data: data, endpoint: endpoint)
                AppLogger.info("Successfully wiped Supabase table: \(table)")
            } catch {
                AppLogger.warning("Supabase table wipe notice for \(table): \(error.localizedDescription)")
            }
        }
    }
    
    // MARK: - SQL Migration Script Generator
    
    /// Generates idempotent PostgreSQL DDL schema matching web parity
    public func generateDatabaseInitSql() -> String {
        [coreSchemaSql, propFirmSchemaSql, progressAndAISchemaSql, patchesAndRlsSql].joined(separator: "\n\n")
    }
    
    /// Generates quick hotfix SQL script resolving missing columns (e.g. 'swap') and RLS violations
    public func generateQuickFixPatchSql() -> String {
        return """
        -- ========================================================
        -- Trade Journal: Hotfix Migration for Missing Columns & RLS
        -- Paste into Supabase SQL Editor and click 'Run'
        -- ========================================================

        -- 1. Ensure 'swap' and 'asset_class' columns exist in trades and executions
        ALTER TABLE IF EXISTS trades ADD COLUMN IF NOT EXISTS swap numeric(38,10) DEFAULT 0 NOT NULL;
        ALTER TABLE IF EXISTS executions ADD COLUMN IF NOT EXISTS swap numeric(38,10) DEFAULT 0 NOT NULL;
        ALTER TABLE IF EXISTS trades ADD COLUMN IF NOT EXISTS asset_class text;
        ALTER TABLE IF EXISTS executions ADD COLUMN IF NOT EXISTS asset_class text;

        -- 2. Ensure 'prop_audit' table exists with ownership column
        CREATE TABLE IF NOT EXISTS "prop_audit" (
            "id" text PRIMARY KEY NOT NULL,
            "entity_type" text NOT NULL,
            "entity_id" text NOT NULL,
            "before_json" text,
            "after_json" text NOT NULL,
            "reason" text NOT NULL,
            "created_at" text,
            "user_id" uuid DEFAULT auth.uid()
        );

        -- 3. Enable RLS and replace permissive policies with authenticated per-user ownership
        DO $$
        DECLARE
            t text;
            pol record;
            tables text[] := ARRAY['prop_audit', 'trades', 'executions'];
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
                    ELSIF EXISTS (
                        SELECT 1 FROM information_schema.columns
                        WHERE table_schema = 'public' AND table_name = t
                          AND column_name = 'user_id' AND data_type = 'text'
                    ) THEN
                        EXECUTE format('ALTER TABLE public.%I ALTER COLUMN user_id SET DEFAULT auth.uid()::text', t);
                    END IF;
                    EXECUTE format('ALTER TABLE public.%I ENABLE ROW LEVEL SECURITY', t);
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

        -- 4. Reload PostgREST schema cache immediately
        NOTIFY pgrst, 'reload schema';
        """
    }
}
