#!/usr/bin/env python3
"""Scripted browser login through Keycloak (→ FreeIPA), over HTTPS verified
by the HOST trust store. Used by phase 14.

    sso_check.py <grafana|argocd|gitea> <domain> <username>   (password on stdin)

Follows the real flow: app → redirect to Keycloak → submit the login form →
callback → the app redeems the code with Keycloak (back-channel TLS) →
session. Prints one line and exits 0 on success. Only stdlib; never prints
the password or tokens.
"""
import html
import http.cookiejar
import json
import re
import ssl
import sys
import urllib.error
import urllib.parse
import urllib.request

APPS = {
    # app: (start path, check path, success test → (ok, detail))
    "grafana": ("/login/generic_oauth", "/api/user/orgs",
                lambda b, u: (bool(json.loads(b)), "org roles: " + ",".join(o["role"] for o in json.loads(b)))),
    "argocd": ("/auth/login?return_url={base}%2F", "/api/v1/session/userinfo",  # must be absolute
               # Argo CD's "username" is the token sub (a Keycloak UUID), so check
               # the session and the FreeIPA group that grants role:admin instead.
               lambda b, u: (json.loads(b).get("loggedIn") is True and "lz-admins" in (json.loads(b).get("groups") or []),
                             "groups: " + ",".join(json.loads(b).get("groups") or []))),
    "gitea": ("/user/oauth2/keycloak", "/",
              lambda b, u: (f'href="/{u}"' in b, "site admin" if "/-/admin" in b else "user")),
}


def main() -> int:
    app, domain, user = sys.argv[1:4]
    password = sys.stdin.read().strip()
    start, check, test = APPS[app]
    base = f"https://{'gitea' if app == 'gitea' else app}.{domain}"
    jar = http.cookiejar.CookieJar()
    opener = urllib.request.build_opener(
        urllib.request.HTTPCookieProcessor(jar),
        urllib.request.HTTPSHandler(context=ssl.create_default_context()))
    try:
        start = start.replace("{base}", urllib.parse.quote(base, safe=""))
        page = opener.open(base + start, timeout=30).read().decode()
        form = re.search(r'<form[^>]+id="kc-form-login"[^>]+action="([^"]+)"', page)
        if not form:
            print(f"{app}: no Keycloak login form")
            return 1
        data = urllib.parse.urlencode({"username": user, "password": password, "credentialId": ""}).encode()
        landed = opener.open(html.unescape(form.group(1)), data=data, timeout=30).geturl()
        if not landed.startswith(base):
            print(f"{app}: login did not return to the app (ended at {urllib.parse.urlsplit(landed).netloc})")
            return 1
        body = opener.open(base + check, timeout=30).read().decode()
        ok, detail = test(body, user)
    except (urllib.error.URLError, ValueError, KeyError) as e:
        print(f"{app}: {type(e).__name__}: {str(e)[:160]}")
        return 1
    print(f"{app}: {'signed in' if ok else 'NOT signed in'} as {user} ({detail})")
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
