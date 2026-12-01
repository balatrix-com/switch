-- Wallet trigger not represented by the current Prisma schema.

ALTER TABLE customers ADD CONSTRAINT customers_new_id_six_digits_check
  CHECK (id ~ '^[0-9]{6}$') NOT VALID;
ALTER TABLE global_number_inventory ADD CONSTRAINT global_number_inventory_did_category_check
  CHECK (number_type = 'DID' AND number_subtype IN ('TFN', 'LOCAL'));
ALTER TABLE customer_wallets ADD CONSTRAINT customer_wallets_single_did_minute_pool_check
  CHECK (tfn_free_minutes = 0);
ALTER TABLE rate_cards
  ADD CONSTRAINT rate_cards_inbound_rate_nonnegative CHECK (inbound_rate_per_minute >= 0),
  ADD CONSTRAINT rate_cards_outbound_rate_nonnegative CHECK (outbound_rate_per_minute >= 0),
  ADD CONSTRAINT rate_cards_inbound_initial_positive CHECK (inbound_initial_increment_seconds > 0),
  ADD CONSTRAINT rate_cards_inbound_increment_positive CHECK (inbound_increment_seconds > 0),
  ADD CONSTRAINT rate_cards_outbound_initial_positive CHECK (outbound_initial_increment_seconds > 0),
  ADD CONSTRAINT rate_cards_outbound_increment_positive CHECK (outbound_increment_seconds > 0);

CREATE OR REPLACE FUNCTION update_wallet_daily_usage() RETURNS TRIGGER AS $$
BEGIN
    INSERT INTO wallet_daily_usage (
        customer_id, usage_date, currency, call_count, recording_batches,
        free_minutes_used, call_charge, recording_charge
    )
    SELECT
        tx.customer_id, (tx.created_at AT TIME ZONE 'UTC')::date, tx.currency,
        COUNT(*) FILTER (WHERE tx.source_type = 'cdr')::integer,
        COUNT(*) FILTER (WHERE tx.source_type = 'recording')::integer,
        COALESCE(SUM(tx.free_minutes_used) FILTER (WHERE tx.source_type = 'cdr'), 0)::integer,
        COALESCE(SUM(tx.fiat_debit_amount) FILTER (WHERE tx.source_type = 'cdr'), 0),
        COALESCE(SUM(tx.fiat_debit_amount) FILTER (WHERE tx.source_type = 'recording'), 0)
    FROM inserted_transactions AS tx
    CROSS JOIN wallet_daily_usage_rollout AS rollout
    WHERE tx.id > rollout.cutoff_id
      AND tx.status = 'posted'
      AND tx.source_type IN ('cdr', 'recording')
    GROUP BY tx.customer_id, (tx.created_at AT TIME ZONE 'UTC')::date, tx.currency
    ON CONFLICT (customer_id, usage_date, currency) DO UPDATE SET
        call_count = wallet_daily_usage.call_count + EXCLUDED.call_count,
        recording_batches = wallet_daily_usage.recording_batches + EXCLUDED.recording_batches,
        free_minutes_used = wallet_daily_usage.free_minutes_used + EXCLUDED.free_minutes_used,
        call_charge = wallet_daily_usage.call_charge + EXCLUDED.call_charge,
        recording_charge = wallet_daily_usage.recording_charge + EXCLUDED.recording_charge,
        updated_at = NOW();
    RETURN NULL;
END;
$$ LANGUAGE plpgsql;

INSERT INTO wallet_daily_usage_rollout (singleton, cutoff_id, backfilled)
VALUES (TRUE, 0, TRUE) ON CONFLICT (singleton) DO NOTHING;
DROP TRIGGER IF EXISTS transactions_wallet_daily_usage_insert ON transactions;
CREATE TRIGGER transactions_wallet_daily_usage_insert
AFTER INSERT ON transactions REFERENCING NEW TABLE AS inserted_transactions
FOR EACH STATEMENT EXECUTE FUNCTION update_wallet_daily_usage();
