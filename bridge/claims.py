"""Reduce verified OpenID claims to the pre-provisioned identity."""
from urllib.parse import urlsplit


def https(value):
    url = urlsplit(value)
    if url.scheme != "https" or not url.hostname or url.username or url.query or url.fragment:
        raise ValueError("Set an HTTPS issuer and a fixed HTTPS public origin")
    return value.rstrip("/")


def identity(claims, issuer, tenant):
    methods = claims.get("amr")
    if (claims.get("iss") != issuer or claims.get("email_verified") is not True
            or not isinstance(methods, list)
            or not ("mfa" in methods or {"pwd", "otp"} <= set(methods))
            or not all(isinstance(claims.get(k), str) and claims[k].strip() for k in ("sub", "email"))):
        raise ValueError("Verified multifactor identity required")
    return {"subject": claims["sub"], "email": claims["email"], "tenant": tenant}
