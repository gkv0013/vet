"""Optional test adapter. No clinic, patient, phone or card details from source records."""
import json
import os
import re
import time
from urllib.error import HTTPError
from urllib.parse import urlencode
from urllib.request import build_opener, HTTPRedirectHandler, ProxyHandler, Request

API = "http://api:8080/api/internal/exchange"
CHECKOUT = "https://api.stripe.com/v1/checkout/sessions"


class NoRedirect(HTTPRedirectHandler):
    def redirect_request(self, *args):
        return None


def send(url, token, payload=None, form=False, key=None):
    data = None
    headers = {"Authorization": "Bearer " + token, "Accept": "application/json"}
    if key:
        headers["Idempotency-Key"] = key
    if payload is not None:
        headers["Content-Type"] = "application/x-www-form-urlencoded" if form else "application/json"
        data = (urlencode(payload) if form else json.dumps(payload)).encode()
    with build_opener(ProxyHandler({}), NoRedirect()).open(Request(url, data, headers), timeout=10) as res:
        return json.loads(res.read(512000))


def checkout(job, env, request=send):
    key, callback = env["STRIPE_TEST_KEY"], env["TEST_RETURN_URL"]
    if not key.startswith("sk_test_") or not callback.startswith("https://"):
        raise ValueError("Sandbox settings required")
    if job["testOnly"] is not True or job["currency"] not in ("GBP", "INR", "SAR", "AED") or job["amountMinor"] < 1:
        raise ValueError("Unknown test currency or amount")
    ref = job.get("reference")
    if ref:
        if not re.fullmatch(r"cs_test_[A-Za-z0-9_]+", ref):
            raise ValueError("Invalid reference")
        reply = request(CHECKOUT + "/" + ref, key)
    else:
        reply = request(CHECKOUT, key, {
            "mode": "payment", "client_reference_id": job["id"],
            "success_url": callback, "cancel_url": callback,
            "line_items[0][quantity]": 1,
            "line_items[0][price_data][currency]": job["currency"].lower(),
            "line_items[0][price_data][unit_amount]": job["amountMinor"],
            "line_items[0][price_data][product_data][name]": "Fictional veterinary test",
        }, form=True, key=job["id"])
    if (reply["livemode"] is not False or reply["client_reference_id"] != job["id"]
            or reply["currency"].upper() != job["currency"] or reply["amount_total"] != job["amountMinor"]
            or not re.fullmatch(r"cs_test_[A-Za-z0-9_]+", reply["id"]) or (ref and ref != reply["id"])):
        raise ValueError("Provider response mismatch")
    result = dict(reference=reply["id"], amountMinor=reply["amount_total"], currency=job["currency"],
                  client=job["id"], live=False)
    if reply["payment_status"] == "paid":
        return dict(result, action="paid")
    if reply["status"] == "expired":
        return dict(result, action="expired")
    if reply["status"] != "open" or not str(reply.get("url")).startswith("https://checkout.stripe.com/"):
        return {"action": "uncertain"}
    return dict(result, action="ready", url=reply["url"])


def whatsapp(job, env, request=send):
    version, sender, number = env["META_VERSION"], env["META_TEST_PHONE_ID"], env["META_TEST_TO"]
    if (env.get("META_TEST_APPROVED") != "yes" or job["testOnly"] is not True
            or not re.fullmatch(r"v[0-9]{2}[.]0", version) or not re.fullmatch(r"[0-9]+", sender)
            or not re.fullmatch(r"[1-9][0-9]{7,14}", number)):
        raise ValueError("Configure the sandbox test sender and allow-listed recipient")
    response = request(f"https://graph.facebook.com/{version}/{sender}/messages", env["META_TEST_TOKEN"],
                       {"messaging_product": "whatsapp", "to": number, "type": "template",
                        "template": {"name": "hello_world", "language": {"code": "en_US"}}})
    ref = response["messages"][0]["id"]
    if not ref.startswith("wamid."):
        raise ValueError("Missing message identifier")
    return {"action": "accepted", "reference": ref}


def process(kind, env, request=send):
    def exchange(**body):
        return request(API, env["VET_BRIDGE_KEY"], dict(body, tenant=env["TEST_TENANT"]))
    job = exchange(action="take", kind=kind)
    if not job.get("lease"):
        return
    try:
        result = {"payment": checkout, "whatsapp": whatsapp}[kind](job, env, request)
    except HTTPError as e:
        result = {"action": "failed" if e.code in (400, 401, 403, 404, 422) else "uncertain"}
    except (LookupError, ValueError, TypeError, OSError):
        result = {"action": "uncertain"}
    exchange(id=job["id"], lease=job["lease"], **result)


if __name__ == "__main__":
    config = os.environ
    enabled = []
    if config.get("STRIPE_TEST_KEY", "").startswith("sk_test_") and config.get("TEST_RETURN_URL","").startswith("https://"):
        enabled.append("payment")
    if config.get("META_TEST_APPROVED") == "yes" and config.get("META_TEST_TOKEN"):
        enabled.append("whatsapp")
    if not enabled or len(config.get("VET_BRIDGE_KEY", "")) < 32 or not config.get("TEST_TENANT"):
        raise SystemExit("Sandbox inactive. Check bridge configuration.")
    while True:
        for provider in enabled:
            try:
                process(provider, config)
            except (LookupError, OSError, ValueError):
                print("Sandbox communication failed. Check the exchange log.", flush=True)
        time.sleep(5)
