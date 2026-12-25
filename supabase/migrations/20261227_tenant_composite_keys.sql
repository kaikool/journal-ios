-- ==============================================================================
-- Trade Journal Database Migration: 20261227_tenant_composite_keys.sql
--
-- Purpose:
--   The RLS policies from 20261226_security_and_sync_fixes.sql scope rows by
--   user_id, but the client-created tables use global primary/unique keys
--   (e.g. PRIMARY KEY (id), UNIQUE (symbol, session_type, session_date)).
--   Global keys let two tenants collide on the same id/value and cannot be
--   used as tenant-safe upsert targets. This migration converts those keys to
--   composite keys including user_id.
--
-- Safety / idempotency:
--   * No DROP TABLE and no data deletion.
--   * Runs dynamically over public base tables that have a user_id column.
--   * Skips any table/constraint with NULL user_id rows (backfill not done).
--   * Skips keys that already include user_id.
--   * Skips PK/UNIQUE conversion when an incoming FK references that key, so
--     FK dependencies are never broken silently. Tables are processed in
--     exception blocks: a failed conversion rolls back only that change and
--     emits a NOTICE; it never aborts the whole migration.
--   * Preserves constraint names, column order and deferrability.
--   * Sets the user_id default to auth.uid() (uuid) or auth.uid()::text (text)
--     and sets NOT NULL only when no NULL user_id rows exist.
--
-- Preconditions:
--   1. Apply 20261226_security_and_sync_fixes.sql first.
--   2. Re-run this file until it reports no remaining convertible keys.
--   3. Review NOTICE output for tables skipped because of NULL user_id or an
--      incoming FK (notably ai_memories when it has its legacy self-FK
--      superseded_by -> ai_memories(id); convert that FK manually first).
--
-- Live verification needed:
--   PostgREST upserts that omit user_id rely on auth.uid() defaults filling
--   the composite PK conflict target; verify a signed-in sync/upsert on each
--   converted table after applying.
-- ==============================================================================

DO $$
DECLARE
    r record;
    pk record;
    uq record;
    v_user_attnum smallint;
    v_user_type text;
    v_has_null boolean;
    v_has_fk boolean;
    v_col_list text;
    v_defer text;
BEGIN
    FOR r IN
        SELECT c.oid AS relid,
               c.relname::text AS tbl
        FROM pg_class c
        JOIN pg_namespace n ON n.oid = c.relnamespace
        JOIN pg_attribute a ON a.attrelid = c.oid
        WHERE n.nspname = 'public'
          AND c.relkind = 'r'
          AND a.attname = 'user_id'
          AND a.attnum > 0
          AND NOT a.attisdropped
        ORDER BY c.relname
    LOOP
        BEGIN
            -- Resolve the real user_id column metadata.
            SELECT a.attnum, format_type(a.atttypid, a.atttypmod)
            INTO v_user_attnum, v_user_type
            FROM pg_attribute a
            WHERE a.attrelid = r.relid
              AND a.attname = 'user_id'
              AND a.attnum > 0
              AND NOT a.attisdropped;

            IF v_user_attnum IS NULL THEN
                RAISE NOTICE 'Skipping public.%: user_id column not found.', r.tbl;
                CONTINUE;
            END IF;

            -- Never force NOT NULL while legacy NULL rows are visible.
            EXECUTE format('SELECT EXISTS (SELECT 1 FROM public.%I WHERE user_id IS NULL)', r.tbl)
            INTO v_has_null;

            IF v_has_null THEN
                RAISE NOTICE 'Skipping public.%: user_id contains NULL rows; backfill or resolve them first.', r.tbl;
                CONTINUE;
            END IF;

            -- Keep client payloads that omit user_id working after conversion.
            IF v_user_type = 'uuid' THEN
                EXECUTE format('ALTER TABLE public.%I ALTER COLUMN user_id SET DEFAULT auth.uid()', r.tbl);
            ELSE
                EXECUTE format('ALTER TABLE public.%I ALTER COLUMN user_id SET DEFAULT auth.uid()::text', r.tbl);
            END IF;
            EXECUTE format('ALTER TABLE public.%I ALTER COLUMN user_id SET NOT NULL', r.tbl);

            -- --------------------------------------------------------------
            -- Primary key: (old_cols...) -> (user_id, old_cols...)
            -- --------------------------------------------------------------
            BEGIN
                SELECT con.conname::text AS conname,
                       con.conkey AS conkey,
                       con.conindid AS conindid,
                       con.condeferrable AS condeferrable,
                       con.condeferred AS condeferred
                INTO pk
                FROM pg_constraint con
                WHERE con.conrelid = r.relid
                  AND con.contype = 'p'
                LIMIT 1;

                IF NOT FOUND THEN
                    RAISE NOTICE 'Skipping PK for public.%: table has no primary key.', r.tbl;
                ELSIF v_user_attnum = ANY(pk.conkey) THEN
                    RAISE NOTICE 'Primary key on public.% is already tenant-scoped (includes user_id); skipping.', r.tbl;
                ELSE
                    -- Block if any incoming FK references the old PK columns.
                    SELECT EXISTS (
                        SELECT 1
                        FROM pg_constraint fk
                        WHERE fk.contype = 'f'
                          AND fk.confrelid = r.relid
                          AND (
                              fk.conindid = pk.conindid
                              OR (
                                  array_length(fk.confkey, 1) = array_length(pk.conkey, 1)
                                  AND fk.confkey @> pk.conkey
                                  AND fk.confkey <@ pk.conkey
                              )
                          )
                    ) INTO v_has_fk;

                    IF v_has_fk THEN
                        RAISE NOTICE 'Skipping PK conversion for public.%: incoming FK references the old primary key. Convert/drop that FK manually first.', r.tbl;
                    ELSE
                        SELECT string_agg(format('%I', a.attname::text), ', ' ORDER BY k.ord)
                        INTO v_col_list
                        FROM unnest(pk.conkey) WITH ORDINALITY AS k(attnum, ord)
                        JOIN pg_attribute a
                          ON a.attrelid = r.relid AND a.attnum = k.attnum
                        WHERE NOT a.attisdropped;

                        v_defer := '';
                        IF pk.condeferrable THEN
                            v_defer := ' DEFERRABLE';
                            IF pk.condeferred THEN
                                v_defer := v_defer || ' INITIALLY DEFERRED';
                            ELSE
                                v_defer := v_defer || ' INITIALLY IMMEDIATE';
                            END IF;
                        END IF;

                        EXECUTE format('ALTER TABLE public.%I DROP CONSTRAINT %I', r.tbl, pk.conname);
                        EXECUTE format(
                            'ALTER TABLE public.%I ADD CONSTRAINT %I PRIMARY KEY (user_id, %s)%s',
                            r.tbl, pk.conname, v_col_list, v_defer
                        );
                        RAISE NOTICE 'Converted PK on public.% from (%s) to (user_id, %s).', r.tbl, v_col_list, v_col_list;
                    END IF;
                END IF;
            EXCEPTION WHEN OTHERS THEN
                RAISE NOTICE 'PK conversion failed or skipped for public.%: %', r.tbl, SQLERRM;
            END;

            -- --------------------------------------------------------------
            -- Unique constraints: (old_cols...) -> (user_id, old_cols...)
            -- --------------------------------------------------------------
            FOR uq IN
                SELECT con.conname::text AS conname,
                       con.conkey AS conkey,
                       con.conindid AS conindid,
                       con.condeferrable AS condeferrable,
                       con.condeferred AS condeferred
                FROM pg_constraint con
                WHERE con.conrelid = r.relid
                  AND con.contype = 'u'
                ORDER BY con.conname
            LOOP
                BEGIN
                    IF v_user_attnum = ANY(uq.conkey) THEN
                        RAISE NOTICE 'Unique constraint %.% already includes user_id; skipping.', r.tbl, uq.conname;
                        CONTINUE;
                    END IF;

                    SELECT EXISTS (
                        SELECT 1
                        FROM pg_constraint fk
                        WHERE fk.contype = 'f'
                          AND fk.confrelid = r.relid
                          AND (
                              fk.conindid = uq.conindid
                              OR (
                                  array_length(fk.confkey, 1) = array_length(uq.conkey, 1)
                                  AND fk.confkey @> uq.conkey
                                  AND fk.confkey <@ uq.conkey
                              )
                          )
                    ) INTO v_has_fk;

                    IF v_has_fk THEN
                        RAISE NOTICE 'Skipping unique constraint %.%: incoming FK references it. Convert/drop that FK manually first.', r.tbl, uq.conname;
                        CONTINUE;
                    END IF;

                    SELECT string_agg(format('%I', a.attname::text), ', ' ORDER BY k.ord)
                    INTO v_col_list
                    FROM unnest(uq.conkey) WITH ORDINALITY AS k(attnum, ord)
                    JOIN pg_attribute a
                      ON a.attrelid = r.relid AND a.attnum = k.attnum
                    WHERE NOT a.attisdropped;

                    v_defer := '';
                    IF uq.condeferrable THEN
                        v_defer := ' DEFERRABLE';
                        IF uq.condeferred THEN
                            v_defer := v_defer || ' INITIALLY DEFERRED';
                        ELSE
                            v_defer := v_defer || ' INITIALLY IMMEDIATE';
                        END IF;
                    END IF;

                    EXECUTE format('ALTER TABLE public.%I DROP CONSTRAINT %I', r.tbl, uq.conname);
                    EXECUTE format(
                        'ALTER TABLE public.%I ADD CONSTRAINT %I UNIQUE (user_id, %s)%s',
                        r.tbl, uq.conname, v_col_list, v_defer
                    );
                    RAISE NOTICE 'Converted unique constraint %.% from (%s) to (user_id, %s).', r.tbl, uq.conname, v_col_list, v_col_list;
                EXCEPTION WHEN OTHERS THEN
                    RAISE NOTICE 'Unique conversion failed or skipped for %.%: %', r.tbl, uq.conname, SQLERRM;
                END;
            END LOOP;
        EXCEPTION WHEN OTHERS THEN
            RAISE NOTICE 'Skipping public.% due to unexpected error: %', r.tbl, SQLERRM;
        END;
    END LOOP;
END $$;
