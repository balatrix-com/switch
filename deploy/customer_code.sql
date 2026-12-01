CREATE OR REPLACE FUNCTION generate_customer_code()
RETURNS text LANGUAGE plpgsql AS $$
DECLARE candidate text;
BEGIN
  PERFORM pg_advisory_xact_lock(hashtext('billing_switch_customer_code'));
  LOOP
    candidate := (100000 + floor(random() * 900000))::integer::text;
    EXIT WHEN NOT EXISTS (SELECT 1 FROM customers WHERE id = candidate);
  END LOOP;
  RETURN candidate;
END;
$$;
