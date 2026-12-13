#!/usr/bin/env python3
"""Upload an app bundle to a Google Play track (used by release.yml).

Standard library only, plus the `openssl` CLI for the RS256 signature, so the
release job needs no extra packages or third-party actions.

usage: play_upload.py PACKAGE AAB TRACK NOTES_FILE RELEASE_NAME

Environment:
  PLAY_SERVICE_ACCOUNT_JSON  service-account key (JSON text). The account needs
                             "Release apps to testing tracks" on the app in
                             Play Console > Users and permissions.

The release is created with status "completed" (full rollout of that track),
which sends it for review; with managed publishing off it goes live once
approved.
"""
import base64
import json
import os
import subprocess
import sys
import tempfile
import time
import urllib.error
import urllib.request

API = "https://androidpublisher.googleapis.com/androidpublisher/v3/applications/"
UPLOAD = "https://androidpublisher.googleapis.com/upload/androidpublisher/v3/applications/"
MAX_NOTES = 500  # Play's limit per language


def _b64(data: bytes) -> bytes:
    return base64.urlsafe_b64encode(data).rstrip(b"=")


def access_token(key: dict) -> str:
    now = int(time.time())
    header = _b64(json.dumps({"alg": "RS256", "typ": "JWT"}).encode())
    claim = _b64(json.dumps({
        "iss": key["client_email"],
        "scope": "https://www.googleapis.com/auth/androidpublisher",
        "aud": "https://oauth2.googleapis.com/token",
        "iat": now,
        "exp": now + 3000,
    }).encode())
    signing_input = header + b"." + claim
    fd, pem = tempfile.mkstemp(suffix=".pem")
    try:
        with os.fdopen(fd, "w") as f:
            f.write(key["private_key"])
        signature = subprocess.run(
            ["openssl", "dgst", "-sha256", "-sign", pem],
            input=signing_input, capture_output=True, check=True).stdout
    finally:
        os.remove(pem)
    assertion = (signing_input + b"." + _b64(signature)).decode()
    body = ("grant_type=urn%3Aietf%3Aparams%3Aoauth%3Agrant-type%3Ajwt-bearer"
            "&assertion=" + assertion).encode()
    req = urllib.request.Request(
        "https://oauth2.googleapis.com/token", data=body,
        headers={"Content-Type": "application/x-www-form-urlencoded"})
    with urllib.request.urlopen(req, timeout=60) as r:
        return json.load(r)["access_token"]


def call(token, method, url, data=None, content_type="application/json"):
    if data is not None and content_type == "application/json":
        data = json.dumps(data).encode()
    req = urllib.request.Request(url, data=data, method=method, headers={
        "Authorization": "Bearer " + token, "Content-Type": content_type})
    try:
        with urllib.request.urlopen(req, timeout=900) as r:
            text = r.read()
            return json.loads(text) if text else {}
    except urllib.error.HTTPError as e:
        sys.exit(f"::error::Play API {e.code} on {method} {url.split('?')[0]}: "
                 f"{e.read().decode()[:1000]}")


def main():
    package, aab, track, notes_file, release_name = sys.argv[1:6]
    key_json = os.environ.get("PLAY_SERVICE_ACCOUNT_JSON", "").strip()
    if not key_json:
        sys.exit("::error::PLAY_SERVICE_ACCOUNT_JSON is not set.")
    notes = open(notes_file, encoding="utf-8").read().strip()
    if not notes:
        sys.exit(f"::error::{notes_file} is empty.")
    if len(notes) > MAX_NOTES:
        sys.exit(f"::error::{notes_file} is {len(notes)} characters; "
                 f"Play allows {MAX_NOTES}.")

    token = access_token(json.loads(key_json))
    base = API + package
    edit = call(token, "POST", base + "/edits", {})["id"]
    committed = False
    try:
        with open(aab, "rb") as f:
            bundle = call(token, "POST",
                          f"{UPLOAD}{package}/edits/{edit}/bundles?uploadType=media",
                          f.read(), "application/octet-stream")
        version_code = str(bundle["versionCode"])
        print(f"Uploaded {aab} as versionCode {version_code}")
        call(token, "PUT", f"{base}/edits/{edit}/tracks/{track}", {
            "track": track,
            "releases": [{
                "name": release_name,
                "versionCodes": [version_code],
                "status": "completed",
                "releaseNotes": [{"language": "en-US", "text": notes}],
            }],
        })
        call(token, "POST", f"{base}/edits/{edit}:commit")
        committed = True
        print(f"Committed {release_name} (versionCode {version_code}) to the "
              f"'{track}' track; it is now in review.")
    finally:
        if not committed:
            call(token, "DELETE", f"{base}/edits/{edit}")


if __name__ == "__main__":
    main()
