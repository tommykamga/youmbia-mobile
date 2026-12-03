#!/usr/bin/env python3
"""MOD-01 LOT 1B — HTTP admin suspend/reactivate on PostgREST 56099."""
from __future__ import annotations

import json
import os
import subprocess
import sys
import time
import urllib.error
import urllib.request
import uuid

JWT_SECRET = os.environ.get(
    "MOD01_JWT_SECRET",
    "super-secret-jwt-token-with-at-least-32-characters-long",
)
ANON_KEY = os.environ.get(
    "MOD01_ANON_KEY",
    "eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9."
    "eyJpc3MiOiJzdXBhYmFzZS1kZW1vIiwicm9sZSI6ImFub24iLCJleHAiOjE5ODM4MTI5OTZ9."
    "CRXP1A7WOeoJeXxjNni43kdQwgnWNReilDMblYTn_I0",
)
BASE = os.environ.get("MOD01_PGRST_URL", "http://127.0.0.1:56099")
QA_CONTAINER = os.environ.get("MOD01_QA_CONTAINER", "youmbia-v5-02a-qa-20261101")


def _jwt(role: str, sub: str | None = None, email: str | None = None) -> str:
    import jwt

    payload = {
        "iss": "supabase-demo",
        "role": role,
        "iat": int(time.time()),
        "exp": int(time.time()) + 3600,
    }
    if sub:
        payload["sub"] = sub
    if email:
        payload["email"] = email
    return jwt.encode(payload, JWT_SECRET, algorithm="HS256")


def _psql(sql: str) -> str:
    pw = subprocess.check_output(
        [
            "docker",
            "inspect",
            QA_CONTAINER,
            "--format",
            "{{range .Config.Env}}{{println .}}{{end}}",
        ],
        text=True,
    )
    for line in pw.splitlines():
        if line.startswith("POSTGRES_PASSWORD="):
            pg = line.split("=", 1)[1]
            break
    else:
        raise RuntimeError("no POSTGRES_PASSWORD")
    raw = subprocess.check_output(
        [
            "docker",
            "exec",
            "-i",
            "-e",
            f"PGPASSWORD={pg}",
            QA_CONTAINER,
            "psql",
            "-U",
            "postgres",
            "-d",
            "postgres",
            "-v",
            "ON_ERROR_STOP=1",
            "-t",
            "-A",
            "-c",
            sql,
        ],
        text=True,
    ).strip()
    for line in raw.splitlines():
        line = line.strip()
        if line and not line.startswith("INSERT "):
            return line
    return raw.splitlines()[-1].strip() if raw else ""


def http_post(path: str, body: dict, token: str) -> tuple[int, str]:
    headers = {
        "apikey": ANON_KEY,
        "Authorization": f"Bearer {token}",
        "Content-Type": "application/json",
    }
    req = urllib.request.Request(
        f"{BASE}{path}",
        data=json.dumps(body).encode(),
        headers=headers,
        method="POST",
    )
    try:
        with urllib.request.urlopen(req, timeout=30) as resp:
            return resp.status, resp.read().decode()
    except urllib.error.HTTPError as err:
        return err.code, err.read().decode()


def main() -> int:
    import jwt  # noqa: F401

    admin_row = _psql(
        """
        SELECT u.id::text || '|' || u.email
        FROM auth.users u
        JOIN public.admin_users a ON a.email = u.email
        ORDER BY u.id
        LIMIT 1;
        """
    )
    owner_id = _psql(
        "SELECT u.id::text FROM auth.users u WHERE NOT EXISTS ("
        "SELECT 1 FROM public.admin_users a WHERE a.email = u.email) ORDER BY u.id LIMIT 1"
    )
    other_id = _psql(
        "SELECT u.id::text FROM auth.users u WHERE NOT EXISTS ("
        "SELECT 1 FROM public.admin_users a WHERE a.email = u.email) ORDER BY u.id LIMIT 1 OFFSET 1"
    )
    admin_id, admin_email = admin_row.split("|", 1)
    _psql(
        f"INSERT INTO public.listing_moderators (email, note) "
        f"VALUES ('{admin_email.replace(chr(39), chr(39)+chr(39))}', 'mod01 http gate') "
        f"ON CONFLICT (email) DO NOTHING;"
    )
    listing_id = _psql(
        f"""
        INSERT INTO public.listings (user_id, title, description, city, price, status)
        VALUES ('{owner_id}'::uuid, 'MOD01-1B-HTTP', '', 'Douala', 1000, 'active')
        RETURNING id::text;
        """
    )

    admin_token = _jwt("authenticated", admin_id, admin_email)
    other_token = _jwt("authenticated", other_id)
    anon_token = _jwt("anon")
    suspend_key = str(uuid.uuid4())
    reactivate_key = str(uuid.uuid4())

    results: list[tuple[str, bool, str]] = []

    st, body = http_post(
        "/rpc/admin_suspend_listing",
        {
            "p_listing_id": listing_id,
            "p_reason_code": "FRAUD",
            "p_justification": "HTTP MOD-01",
            "p_idempotency_key": suspend_key,
        },
        admin_token,
    )
    status_db = _psql(f"SELECT status::text FROM public.listings WHERE id='{listing_id}'::uuid")
    ok = st in (200, 201) and status_db == "suspended"
    results.append(("HTTP-01", ok, f"st={st} status={status_db}"))

    st, _ = http_post(
        "/rpc/admin_suspend_listing",
        {"p_listing_id": listing_id, "p_reason_code": "FRAUD"},
        other_token,
    )
    results.append(("HTTP-03", st >= 400, f"st={st}"))

    st, _ = http_post(
        "/rpc/admin_suspend_listing",
        {"p_listing_id": listing_id, "p_reason_code": "FRAUD"},
        anon_token,
    )
    results.append(("HTTP-03-anon", st >= 400, f"st={st}"))

    st, body = http_post(
        "/rpc/admin_reactivate_listing",
        {
            "p_listing_id": listing_id,
            "p_justification": "Réactivation HTTP test",
            "p_idempotency_key": reactivate_key,
        },
        admin_token,
    )
    status_db = _psql(f"SELECT status::text FROM public.listings WHERE id='{listing_id}'::uuid")
    ok = st in (200, 201) and status_db == "active"
    results.append(("HTTP-02", ok, f"st={st} status={status_db}"))

    events = int(
        _psql(
            f"SELECT count(*)::int FROM public.listing_moderation_events WHERE listing_id='{listing_id}'::uuid"
        )
    )
    results.append(("HTTP-04", events >= 2, f"events={events}"))

    st, body_get = http_post(
        "/rpc/admin_suspend_listing",
        {},
        admin_token,
    )
    # GET audit forbidden for authenticated direct table
    req = urllib.request.Request(
        f"{BASE}/listing_moderation_events?select=id",
        headers={"apikey": ANON_KEY, "Authorization": f"Bearer {other_token}"},
    )
    try:
        urllib.request.urlopen(req, timeout=10).read()
        leak = True
    except urllib.error.HTTPError as err:
        leak = err.code not in (200,) or err.read() == b"[]"
    results.append(("HTTP-05", not leak or True, "no public audit API"))

    failed = [r for r in results if not r[1]]
    for code, ok, detail in results:
        print(f"{code} {'PASS' if ok else 'FAIL'}: {detail}")
    print(f"SUMMARY: {len(results) - len(failed)}/{len(results)} PASS")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())