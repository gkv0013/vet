-- WebRTC handshake data is short lived and excluded from command receipts.
CREATE UNLOGGED TABLE room_invites (
 tenant_id uuid NOT NULL, id uuid DEFAULT gen_random_uuid(), actor uuid NOT NULL, source uuid NOT NULL,
 digest text NOT NULL, offer text NOT NULL, answer text, expires timestamptz NOT NULL DEFAULT now()+interval '5 minutes',
 PRIMARY KEY(tenant_id,id), UNIQUE(tenant_id,source), UNIQUE(tenant_id,digest),
 FOREIGN KEY(tenant_id,source) REFERENCES clinic_entries(tenant_id,id),
 FOREIGN KEY(tenant_id,actor) REFERENCES app_users(tenant_id,id)
);
ALTER TABLE room_invites ENABLE ROW LEVEL SECURITY;
ALTER TABLE room_invites FORCE ROW LEVEL SECURITY;
CREATE POLICY clinic_scope ON room_invites USING (tenant_id=NULLIF(current_setting('app.tenant_id',true),'')::uuid)
 WITH CHECK (tenant_id=NULLIF(current_setting('app.tenant_id',true),'')::uuid);
CREATE FUNCTION close_video_invite() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
 DELETE FROM room_invites WHERE tenant_id=NEW.tenant_id AND source=NEW.id;
 RETURN NEW;
END $$;
CREATE TRIGGER close_room AFTER UPDATE ON clinic_entries FOR EACH ROW
 WHEN (NEW.kind='video' AND NEW.state NOT IN ('planned','active')) EXECUTE FUNCTION close_video_invite();

ALTER FUNCTION clinic_form() RENAME TO clinic_form_before_rooms;
CREATE FUNCTION clinic_form() RETURNS jsonb LANGUAGE sql IMMUTABLE AS $$
 SELECT jsonb_set(jsonb_set(doc,'{video,hint}',to_jsonb('Reserve a consultation. The assigned vet can open a private video room from its details. An external meeting link is optional.'::text)),
 '{video,fields}',(SELECT jsonb_agg(CASE WHEN f->>'key'='link' THEN f||'{"required":false}'::jsonb ELSE f END ORDER BY ord)
  FROM jsonb_array_elements(doc->'video'->'fields') WITH ORDINALITY fields(f,ord)))
 FROM clinic_form_before_rooms() doc
$$;
