"""Read eligible diagnostic orders or submit review candidates. No image retrieval."""
import argparse
import json
import os
import re
import sys
from urllib.parse import urlencode, urlsplit
from urllib.request import ProxyHandler, Request, build_opener
from uuid import UUID

from .outbound import NoRedirect, TIMEOUT, bearer, endpoint, post, require


def unique_object(pairs):
    result = dict(pairs)
    require(len(pairs) == len(result))
    return result


def identifier(value):
    require(isinstance(value, str) and str(UUID(value)) == value)
    return value


def versioned(row):
    identifier(row["id"])
    require(type(row["version"]) is int and row["version"] > 0)


def reference(obj, kind):
    require(set(obj) == {"reference"})
    prefix = kind + "/"
    value = obj["reference"]
    require(value.startswith(prefix))
    identifier(value[len(prefix):])


def report(stream):
    # Read redirected JSON as bytes even on Windows with a legacy console encoding.
    raw = getattr(stream, "buffer", stream).read(65537)
    require(len(raw) <= 65536)
    row = json.loads(raw, object_pairs_hook=unique_object)
    require(set(row) == {"id", "version", "resource", "priority"})
    versioned(row)
    require(row["priority"] in ("Routine", "Urgent", "Critical"))
    resource = row["resource"]
    require(set(resource) == {"id", "resourceType", "subject", "status", "basedOn", "conclusion"})
    require(resource["resourceType"] == "DiagnosticReport" and resource["status"] == "final"
            and re.fullmatch(r"[A-Za-z0-9.-]{1,64}", resource["id"]))
    reference(resource["subject"], "Patient")
    links = resource["basedOn"]
    require(isinstance(links, list) and len(links) == 1)
    reference(links[0], "ServiceRequest")
    require(isinstance(resource["conclusion"], str) and resource["conclusion"].strip()
            and len(resource["conclusion"]) <= 8000)
    return dict(action="report", **row)


def tag(study, key, vr):
    attr = study[key]
    values = attr["Value"]
    require(attr["vr"] == vr and isinstance(values, list) and len(values) == 1
            and isinstance(values[0], str))
    return values[0]


def qido(url, secret, row):
    patient = identifier(row["patient"])
    accession = row["accession"]
    # Never issue wildcard or multi-value searches for a patient.
    require(isinstance(accession, str) and accession.strip()
            and not re.search(r"[\x00-\x1f\x7f*?\\]", accession))
    query = urlencode({"00100020": patient, "00080050": accession,
                       "includefield": "0020000D", "limit": 2})
    request = Request(url + "?" + query, headers={"Accept": "application/dicom+json",
                                                 "Authorization": "Bearer " + secret})
    with build_opener(ProxyHandler({}), NoRedirect()).open(request, timeout=TIMEOUT) as response:
        if response.status == 204:
            return None
        require(response.status == 200 and response.headers.get_content_type() == "application/dicom+json"
                and not response.headers.get("Warning") and not response.headers.get("Link"))
        raw = response.read(65537)
        require(len(raw) <= 65536)
        entries = json.loads(raw, object_pairs_hook=unique_object)
        require(isinstance(entries, list) and len(entries) <= 1)
        if not entries:
            return None
        study = entries[0]
        require(tag(study, "00100020", "LO") == patient and tag(study, "00080050", "SH") == accession)
        uid = tag(study, "0020000D", "UI")
        require(3 <= len(uid) <= 64 and re.fullmatch(r"[012](?:\.(?:0|[1-9][0-9]*))+", uid)
                and (uid.startswith("2.") or int(uid.split(".")[1]) <= 39))
        return uid


def pages(url, key, action):
    request = {"action": action}
    while True:
        rows = post(url, key, request)["items"]
        require(isinstance(rows, list) and len(rows) <= 40)
        for row in rows:
            versioned(row)
            require(row["id"] > request.get("id", ""))
            request = {"action": action, "id": row["id"]}
            yield row
        if len(rows) < 40:
            break


def submit(url, key, body):
    reply = post(url, key, body)
    require(reply["state"] == "review")
    identifier(reply["id"])


def order(row):
    resource = row["resource"]
    require(set(resource) == {"resourceType", "id", "identifier", "status", "intent", "subject", "code", "authoredOn"})
    require(resource["identifier"] == [{"system": "urn:ietf:rfc:3986", "value": "urn:uuid:" + row["id"]}])
    require(resource["resourceType"] == "ServiceRequest" and resource["status"] == "active"
            and resource["intent"] == "order" and set(resource["code"]) == {"text"}
            and isinstance(resource["code"]["text"], str) and isinstance(resource["authoredOn"], str))
    identifier(resource["id"])
    reference(resource["subject"], "Patient")
    return {"id": row["id"], "version": row["version"], "resource": resource}


def run(args, env, source, target):
    require(env.get("VET_DIAGNOSTICS_ENABLED") == "yes")
    url = endpoint(env["VET_DIAGNOSTICS_ORIGIN"], True) + "/api/internal/diagnostics"
    key = bearer(env["VET_DIAGNOSTICS_KEY"])
    if args.action == "report":
        submit(url, key, report(source))
        print("review", file=target)
        return
    if args.action == "studies" and args.sync:
        archive = endpoint(env["VET_QIDO_URL"])
        token = bearer(env["VET_QIDO_KEY"])
        require(token != key and urlsplit(archive).hostname != urlsplit(url).hostname)
    count = matched = 0
    for row in pages(url, key, args.action):
        count += 1
        if args.action == "orders" and args.export:
            print(json.dumps(order(row)), file=target)
        elif args.action == "studies" and args.sync:
            uid = qido(archive, token, row)
            if uid:
                submit(url, key, dict(action="study", uid=uid, id=row["id"], version=row["version"],
                                      patient=row["patient"], accession=row["accession"]))
                matched += 1
    if args.action == "orders" and args.export:
        return
    print(f"{args.action}={count}", file=target)
    if args.action == "studies" and args.sync:
        print(f"review={matched}", file=target)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="action", required=True)
    commands.add_parser("orders").add_argument("--export", action="store_true",
                                                help="Emit private order envelopes on stdout as JSON lines")
    commands.add_parser("report", help="Submit one final report envelope from stdin for review")
    commands.add_parser("studies").add_argument("--sync", action="store_true",
                                               help="Query the configured archive and submit exact matches for review")
    args = parser.parse_args()
    try:
        run(args, os.environ, sys.stdin, sys.stdout)
        return 0
    except Exception:
        # HTTP errors can contain clinical identifiers in URLs and provider text.
        print("Diagnostic exchange stopped. Review configuration and clinic audit records.", file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
