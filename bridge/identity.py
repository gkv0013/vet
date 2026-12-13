"""An optional, single-issuer OIDC authorization-code broker behind the web proxy."""
import os
import secrets
from datetime import timedelta

import requests
from authlib.integrations.flask_client import OAuth
from flask import Flask, redirect, request, session

from claims import https, identity

issuer = https(os.environ["OIDC_ISSUER"])
callback = https(os.environ["PUBLIC_ORIGIN"]) + "/connect/callback"
tenant = os.environ["OIDC_TENANT"]
key = os.environ["VET_SSO_KEY"]
cookie_key = os.environ["OIDC_STATE_KEY"]
if not tenant or min(len(key), len(cookie_key)) < 32 or cookie_key == key:
    raise RuntimeError("Configure an issuer, clinic and two independent secrets")

app = Flask(__name__)
app.config.update(SECRET_KEY=cookie_key, SESSION_COOKIE_NAME="clinic_oidc",
                  SESSION_COOKIE_PATH="/connect", SESSION_COOKIE_SECURE=True,
                  SESSION_COOKIE_HTTPONLY=True, SESSION_COOKIE_SAMESITE="Lax",
                  PERMANENT_SESSION_LIFETIME=timedelta(minutes=5))
provider = OAuth(app).register(
    name="clinic", client_id=os.environ["OIDC_CLIENT_ID"], client_secret=os.environ["OIDC_CLIENT_SECRET"],
    server_metadata_url=issuer + "/.well-known/openid-configuration",
    client_kwargs={"scope": "openid email", "code_challenge_method": "S256", "timeout": 8})


@app.after_request
def private(response):
    response.headers["Cache-Control"] = "no-store"
    response.headers["Referrer-Policy"] = "no-referrer"
    return response


@app.errorhandler(Exception)
def failed(_):
    session.clear()
    return "Sign-in could not be verified. Return to the clinic and try again.", 403


@app.get("/connect/sso")
def start():
    session.clear()
    session.permanent = True
    metadata = provider.load_server_metadata()
    if metadata["issuer"] != issuer:
        return failed(None)
    for field in ("authorization_endpoint", "token_endpoint", "jwks_uri"):
        https(metadata[field])
    return provider.authorize_redirect(callback, nonce=secrets.token_urlsafe(32))


@app.get("/connect/callback")
def complete():
    if not request.args.get("code") or not request.args.get("state"):
        return failed(None)
    # Authlib validates the authorization state, token signature, audience, expiry and nonce.
    token = provider.authorize_access_token()
    verified = identity(token["userinfo"], issuer, tenant)
    session.clear()
    result = requests.post("http://api:8080/api/auth/federated", json=verified, timeout=8,
                           allow_redirects=False, headers={"Authorization": "Bearer " + key})
    cookie = result.headers.get("Set-Cookie", "")
    if result.status_code != 200 or not cookie.startswith("vet_session=") or "; Secure" not in cookie:
        return failed(None)
    response = redirect("/", code=303)
    response.headers.add("Set-Cookie", cookie)
    return response
