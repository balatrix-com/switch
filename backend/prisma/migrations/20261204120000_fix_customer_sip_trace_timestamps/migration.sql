-- A fresh Prisma db push previously created these columns as timestamp(3)
-- without time zone, although the original migration used timestamptz.
-- CDR-to-trace inserts converted CDR instants to New York wall time. Restore
-- the instants only on affected installations; never shift an existing
-- timestamptz column a second time.
DO $$
DECLARE
    started_type TEXT;
    ended_type TEXT;
BEGIN
    SELECT data_type INTO started_type
      FROM information_schema.columns
     WHERE table_schema = 'public'
       AND table_name = 'customer_sip_traces'
       AND column_name = 'started_at';
    SELECT data_type INTO ended_type
      FROM information_schema.columns
     WHERE table_schema = 'public'
       AND table_name = 'customer_sip_traces'
       AND column_name = 'ended_at';

    IF started_type IS NULL OR ended_type IS NULL THEN
        RAISE EXCEPTION 'customer_sip_traces call-time columns are missing';
    END IF;

    IF started_type = 'timestamp without time zone' THEN
        -- Refuse to reinterpret data from a differently configured server.
        IF EXISTS (
            SELECT 1
              FROM customer_sip_traces AS trace
              JOIN cdr AS record ON record.id = trace.cdr_id
             WHERE record.started_at IS NOT NULL
               AND ABS(EXTRACT(EPOCH FROM (
                   (trace.started_at AT TIME ZONE 'America/New_York') - record.started_at
               ))) > 1
        ) THEN
            RAISE EXCEPTION 'SIP trace start times do not match New York-local CDR times; inspect before migrating';
        END IF;
        ALTER TABLE customer_sip_traces
            ALTER COLUMN started_at TYPE TIMESTAMPTZ(6)
            USING started_at AT TIME ZONE 'America/New_York';
    ELSIF started_type <> 'timestamp with time zone' THEN
        RAISE EXCEPTION 'Unexpected customer_sip_traces.started_at type: %', started_type;
    END IF;

    IF ended_type = 'timestamp without time zone' THEN
        IF EXISTS (
            SELECT 1
              FROM customer_sip_traces AS trace
              JOIN cdr AS record ON record.id = trace.cdr_id
             WHERE trace.ended_at IS NOT NULL
               AND record.ended_at IS NOT NULL
               AND ABS(EXTRACT(EPOCH FROM (
                   (trace.ended_at AT TIME ZONE 'America/New_York') - record.ended_at
               ))) > 1
        ) THEN
            RAISE EXCEPTION 'SIP trace end times do not match New York-local CDR times; inspect before migrating';
        END IF;
        ALTER TABLE customer_sip_traces
            ALTER COLUMN ended_at TYPE TIMESTAMPTZ(6)
            USING ended_at AT TIME ZONE 'America/New_York';
    ELSIF ended_type <> 'timestamp with time zone' THEN
        RAISE EXCEPTION 'Unexpected customer_sip_traces.ended_at type: %', ended_type;
    END IF;
END $$;
