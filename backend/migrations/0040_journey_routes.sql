CREATE OR REPLACE FUNCTION expansion_rows(t uuid,b uuid,u uuid,area text,c jsonb) RETURNS SETOF jsonb LANGUAGE plpgsql AS $$
BEGIN
 PERFORM desk_guard(t,b,u);
 CASE area
  WHEN 'clinical' THEN RETURN QUERY SELECT * FROM clinical_v2_rows(t,b,u,c);
  WHEN 'checkout' THEN RETURN QUERY SELECT * FROM checkout_v2_rows(t,b,u,c);
  WHEN 'finance' THEN RETURN QUERY SELECT * FROM finance_v2_rows(t,b,u,c);
  WHEN 'office' THEN RETURN QUERY SELECT * FROM office_v2_rows(t,b,u,c);
  WHEN 'ward' THEN RETURN QUERY SELECT * FROM ward_v2_rows(t,b,u,c);
  WHEN 'supply' THEN RETURN QUERY SELECT * FROM supply_v2_rows(t,b,u,c);
  WHEN 'settlements' THEN RETURN QUERY SELECT * FROM settlements_v2_rows(t,b,u,c);
  ELSE PERFORM operation_require(false,'Unknown section.');
 END CASE;
END $$;
CREATE OR REPLACE FUNCTION expansion_command(t uuid,b uuid,u uuid,area text,c jsonb) RETURNS jsonb LANGUAGE plpgsql AS $$
BEGIN
 PERFORM clinic_lock(t);
 PERFORM desk_guard(t,b,u);
 PERFORM set_config('app.actor_id',u::text,true);
 CASE area
  WHEN 'clinical' THEN RETURN clinical_v2_command(t,b,u,c);
  WHEN 'checkout' THEN RETURN checkout_v2_command(t,b,u,c);
  WHEN 'finance' THEN RETURN finance_v2_command(t,b,u,c);
  WHEN 'office' THEN RETURN office_v2_command(t,b,u,c);
  WHEN 'ward' THEN RETURN ward_v2_command(t,b,u,c);
  WHEN 'supply' THEN RETURN supply_v2_command(t,b,u,c);
  WHEN 'settlements' THEN RETURN settlements_v2_command(t,b,u,c);
  ELSE PERFORM operation_require(false,'Unknown section.');
 END CASE;
END $$;
