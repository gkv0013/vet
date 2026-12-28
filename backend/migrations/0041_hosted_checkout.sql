-- Short-lived provider URLs are bearer data. Keep them out of immutable history,
-- generic registers, dispatch payloads and the terminal response.
CREATE TABLE hosted_links (
 tenant_id uuid NOT NULL, branch uuid NOT NULL, intent uuid NOT NULL, portal_digest text NOT NULL,
 url text NOT NULL, expires timestamptz NOT NULL,
 PRIMARY KEY(tenant_id,intent),
 FOREIGN KEY(tenant_id,intent) REFERENCES operation_events(tenant_id,id)
);
CREATE INDEX hosted_expiry ON hosted_links(tenant_id,expires);
CREATE INDEX hosted_portal ON hosted_links(tenant_id,portal_digest);
ALTER TABLE hosted_links ENABLE ROW LEVEL SECURITY;
ALTER TABLE hosted_links FORCE ROW LEVEL SECURITY;
CREATE POLICY clinic_scope ON hosted_links
 USING(tenant_id=nullif(current_setting('app.tenant_id',true),'')::uuid)
 WITH CHECK(tenant_id=nullif(current_setting('app.tenant_id',true),'')::uuid);

CREATE FUNCTION clear_hosted_link() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
 IF TG_TABLE_NAME='operation_events' THEN
  DELETE FROM hosted_links WHERE tenant_id=NEW.tenant_id AND branch=NEW.branch AND intent=NEW.subject;
 ELSE
  DELETE FROM hosted_links WHERE tenant_id=OLD.tenant_id AND portal_digest=OLD.token_hash;
 END IF;
 RETURN NULL;
END $$;
CREATE TRIGGER hosted_done AFTER INSERT ON operation_events FOR EACH ROW
 WHEN (NEW.kind='terminalDone') EXECUTE FUNCTION clear_hosted_link();
CREATE TRIGGER hosted_revoked AFTER DELETE ON booking_access FOR EACH ROW EXECUTE FUNCTION clear_hosted_link();
CREATE TRIGGER hosted_replaced AFTER UPDATE ON booking_access FOR EACH ROW
 WHEN (NEW.token_hash IS DISTINCT FROM OLD.token_hash OR NEW.used_hash IS NOT NULL)
 EXECUTE FUNCTION clear_hosted_link();

-- Use the same checks at attachment and display. A portal code for a different
-- animal, including one with the same owner, cannot see this invoice.
CREATE VIEW hosted_eligible WITH (security_invoker=true) AS
 SELECT x.tenant_id,x.branch,x.id intent,x.actor,x.data,x.lease_digest,g.token_hash,g.expires,
   e.label,e.created,d.owner_due
 FROM checkout_open_terminal x
 JOIN clinic_entries e ON e.tenant_id=x.tenant_id AND e.branch=x.branch AND e.id=x.subject
  AND e.kind='invoice' AND e.state IN ('issued','partial') AND e.version=(x.data->>'version')::bigint
  AND e.currency=x.data->>'currency'
 JOIN desk_balances d ON d.tenant_id=e.tenant_id AND d.branch=e.branch AND d.id=e.id
  AND d.owner_due>0 AND d.owner_due=(x.data->>'amount')::numeric
 JOIN animals a ON a.tenant_id=e.tenant_id AND a.id=e.patient AND a.owner_id::text=e.detail->>'owner'
 JOIN booking_access g ON g.tenant_id=e.tenant_id AND g.branch=e.branch AND g.patient=e.patient
  AND g.owner_id=a.owner_id AND g.expires>now() AND g.used_hash IS NULL
 JOIN operation_events p ON p.tenant_id=g.tenant_id AND p.branch=g.branch AND p.kind='portal'
  AND p.subject=g.patient AND p.link=g.owner_id AND p.token=g.token_hash
 JOIN app_users issuer ON issuer.tenant_id=g.tenant_id AND issuer.id=g.issuer AND issuer.active
  AND issuer.role IN ('vet','nurse','admin','reception') AND (issuer.desk_branch IS NULL OR issuer.desk_branch=g.branch)
 JOIN app_users cashier ON cashier.tenant_id=x.tenant_id AND cashier.id=x.actor AND cashier.active
  AND cashier.role IN ('billing','admin') AND (cashier.desk_branch IS NULL OR cashier.desk_branch=x.branch)
 WHERE x.lease_digest IS NOT NULL;

CREATE FUNCTION hosted_checkout(t uuid,b uuid,c jsonb,trace uuid) RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE origin text:=c->>'origin'; link text:=c->>'url'; item hosted_eligible; previous hosted_links; expiry timestamptz;
BEGIN
 PERFORM clinic_lock(t);
 PERFORM operation_require(c->>'action'='hosted' AND length(origin)<=261
   AND origin COLLATE "C" ~ '^https://([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?[.])+[a-z]{2,63}$'
   AND length(link)<=2048 AND left(link,length(origin)+1)=origin||'/'
   AND substring(link FROM length(origin)+2) COLLATE "C" ~ '^[A-Za-z0-9_~-][A-Za-z0-9_~./?&=%$+,;:!-]*$',
   'Use the configured HTTPS checkout origin and a valid provider URL.');
 SELECT * INTO item FROM hosted_eligible x WHERE x.tenant_id=t AND x.branch=b AND x.intent=(c->>'intent')::uuid;
 PERFORM clinic_require(FOUND,'Check the open terminal, invoice, cashier and patient portal.','P4009','HOSTED_UNAVAILABLE');
 PERFORM clinic_require(item.lease_digest=encode(sha256(convert_to(c->>'lease','UTF8')),'hex'),
   'Invalid terminal callback.','P4003','TERMINAL_LEASE');
 PERFORM operation_require(c->'amountMinor'=item.data->'amountMinor' AND c->>'currency'=item.data->>'currency',
   'Verify terminal currency and amount.');
 DELETE FROM hosted_links WHERE tenant_id=t AND expires<=now();
 SELECT * INTO previous FROM hosted_links WHERE tenant_id=t AND intent=item.intent;
 IF FOUND THEN
  PERFORM clinic_require(previous.url=link AND previous.portal_digest=item.token_hash,
   'A different checkout is already attached.','P4009','HOSTED_CONFLICT');
  expiry:=previous.expires;
 ELSE
  PERFORM clinic_require(NOT EXISTS(SELECT FROM operation_events WHERE tenant_id=t AND branch=b AND kind='terminalHosted'
    AND subject=item.intent),'Reconcile the previous hosted checkout.','P4009','HOSTED_EXPIRED');
  expiry:=least(item.expires,now()+interval '30 minutes');
  INSERT INTO hosted_links(tenant_id,branch,intent,portal_digest,url,expires)
   VALUES(t,b,item.intent,item.token_hash,link,expiry);
  PERFORM operation_log(t,b,item.actor,'terminalHosted',item.intent,NULL,jsonb_build_object('expires',expiry),item.intent::text);
  INSERT INTO audit_events(tenant_id,actor,actor_id,action,entity_type,entity_id,summary,request_id)
   VALUES(t,'Card terminal',item.actor,'terminal.hosted','terminal',item.intent::text,'Hosted checkout attached',trace);
  INSERT INTO outbox(tenant_id,event_type,payload) VALUES(t,'terminal.hosted',jsonb_build_object('id',item.intent));
  PERFORM pg_notify('vet_changes',t::text);
 END IF;
 RETURN jsonb_build_object('state','hosted','intent',item.intent,'expires',expiry);
END $$;

ALTER FUNCTION operation_public(uuid,text,jsonb,uuid) RENAME TO operation_public_v38;
CREATE FUNCTION operation_public(t uuid,digest text,c jsonb,trace uuid) RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE page jsonb; invoices jsonb;
BEGIN
 page:=operation_public_v38(t,digest,c,trace);
 IF c->>'action'='page' AND page->>'type'='portal'
   AND EXISTS(SELECT FROM hosted_links WHERE tenant_id=t AND portal_digest=digest AND expires>now()) THEN
  -- Only decorate invoices already visible on the validated page. The public
  -- response keeps its original order and contains no internal identifiers.
  WITH links AS (
   SELECT h.label,h.created,h.owner_due,min(l.url) url FROM hosted_links l
   JOIN hosted_eligible h ON h.tenant_id=l.tenant_id AND h.branch=l.branch AND h.intent=l.intent
    AND h.token_hash=l.portal_digest
   WHERE l.tenant_id=t AND l.portal_digest=digest AND l.expires>now()
   GROUP BY h.label,h.created,h.owner_due HAVING count(*)=1
  )
  SELECT jsonb_agg(CASE WHEN l.url IS NULL THEN i.bill ELSE i.bill||jsonb_build_object('paymentUrl',l.url) END ORDER BY i.pos)
   INTO invoices FROM jsonb_array_elements(page->'invoices') WITH ORDINALITY i(bill,pos)
   LEFT JOIN links l ON l.label=i.bill->>'label' AND l.created=(i.bill->>'created')::timestamptz
    AND l.owner_due=(i.bill->>'due')::numeric;
  page:=jsonb_set(page,'{invoices}',coalesce(invoices,'[]'));
 END IF;
 RETURN page;
END $$;
