#!/usr/bin/env python3
"""Anikio PC Helper: Authorize AniList or MyAnimeList in your desktop browser and export
a Vita-ready token file (anilist_token.txt or mal_token.txt) to copy to ux0:data/anikio/.

Examples:
  python3 tools/tracker_auth.py anilist --client-id <YOUR_ANILIST_CLIENT_ID>
  python3 tools/tracker_auth.py mal --client-id <YOUR_MAL_CLIENT_ID>
"""
import argparse
import base64
import json
import os
import secrets
import urllib.parse
import urllib.request
import webbrowser


def auth_anilist(client_id: str, out_path: str) -> None:
    url = (
        "https://anilist.co/api/v2/oauth/authorize?"
        + urllib.parse.urlencode({"client_id": client_id, "response_type": "token"})
    )
    print("\n1. Opening AniList authorization in your browser (or visit manually):")
    print("  ", url)
    webbrowser.open(url)
    print("\n2. After approving, copy the access_token from the page/URL fragment and paste it below.")
    token = input("AniList access_token: ").strip()
    if not token:
        raise SystemExit("Aborted: empty token.")
    with open(out_path, "w", encoding="utf-8") as fh:
        fh.write(json.dumps({"access_token": token}, indent=2) + "\n")
    print(f"\nSaved {out_path}")
    print("Copy this file to ux0:data/anikio/anilist_token.txt and open More > Trackers > AniList > Import token file.")


def auth_mal(client_id: str, out_path: str) -> None:
    # MAL API v2 uses PKCE with method=plain (43-128 URL-safe chars)
    verifier = base64.urlsafe_b64encode(secrets.token_bytes(64)).decode("ascii").rstrip("=")[:96]
    params = {
        "response_type": "code",
        "client_id": client_id,
        "code_challenge": verifier,
        "code_challenge_method": "plain",
    }
    url = "https://myanimelist.net/v1/oauth2/authorize?" + urllib.parse.urlencode(params)
    print("\n1. Opening MyAnimeList authorization in your browser (or visit manually):")
    print("  ", url)
    webbrowser.open(url)
    print("\n2. After approving, copy the ?code=... value from the redirected URL and paste it below.")
    code = input("MAL authorization code: ").strip()
    if not code:
        raise SystemExit("Aborted: empty code.")
    data = urllib.parse.urlencode(
        {
            "client_id": client_id,
            "code": code,
            "code_verifier": verifier,
            "grant_type": "authorization_code",
        }
    ).encode("utf-8")
    req = urllib.request.Request(
        "https://myanimelist.net/v1/oauth2/token",
        data=data,
        headers={"Content-Type": "application/x-www-form-urlencoded"},
        method="POST",
    )
    with urllib.request.urlopen(req, timeout=20) as resp:
        payload = json.loads(resp.read().decode("utf-8"))
    payload["client_id"] = client_id
    with open(out_path, "w", encoding="utf-8") as fh:
        fh.write(json.dumps(payload, indent=2) + "\n")
    print(f"\nSaved {out_path}")
    print("Copy this file to ux0:data/anikio/mal_token.txt and open More > Trackers > MyAnimeList > Import token file.")


def main() -> None:
    ap = argparse.ArgumentParser(description="Generate Vita-ready tracker token files for Anikio")
    ap.add_argument("service", choices=["anilist", "mal"])
    ap.add_argument("--client-id", required=True, help="OAuth Client ID registered on AniList or MAL")
    ap.add_argument("--out", help="Output file path (default: anilist_token.txt or mal_token.txt)")
    args = ap.parse_args()
    out = args.out or (f"{args.service}_token.txt")
    if args.service == "anilist":
        auth_anilist(args.client_id, out)
    else:
        auth_mal(args.client_id, out)


if __name__ == "__main__":
    main()
