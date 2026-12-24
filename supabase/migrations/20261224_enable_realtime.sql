-- Enable Supabase Realtime (Postgres Changes) for live trade streaming
-- Run once in the Supabase SQL Editor (safe to re-run).

DO $$
BEGIN
    IF NOT EXISTS (
        SELECT 1 FROM pg_publication_tables
        WHERE pubname = 'supabase_realtime'
          AND schemaname = 'public'
          AND tablename = 'accounts'
    ) THEN
        ALTER PUBLICATION supabase_realtime ADD TABLE public.accounts;
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM pg_publication_tables
        WHERE pubname = 'supabase_realtime'
          AND schemaname = 'public'
          AND tablename = 'executions'
    ) THEN
        ALTER PUBLICATION supabase_realtime ADD TABLE public.executions;
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM pg_publication_tables
        WHERE pubname = 'supabase_realtime'
          AND schemaname = 'public'
          AND tablename = 'trades'
    ) THEN
        ALTER PUBLICATION supabase_realtime ADD TABLE public.trades;
    END IF;
END $$;

-- Full row payloads on UPDATE/DELETE so clients receive complete records immediately
ALTER TABLE public.accounts REPLICA IDENTITY FULL;
ALTER TABLE public.executions REPLICA IDENTITY FULL;
ALTER TABLE public.trades REPLICA IDENTITY FULL;
