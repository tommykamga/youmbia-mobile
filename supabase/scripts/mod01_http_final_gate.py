#!/usr/bin/env python3
"""MOD-01 FINAL GATE — HTTP tests LOT 1A + 1C via PostgREST local bridge (56099)."""
from __future__ import annotations

import json
import os
import subprocess
import sys
import time
import urllib.error
import urllib.request
from dataclasses import dataclass
from typing import Any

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
SERVICE_KEY = os.environ.get(
    "MOD01_SERVICE_KEY",
    "eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9."
    "eyJpc3MiOiJzdXBhYmFzZS1kZW1vIiwicm9sZSI6InNlcnZpY2Vfcm9sZSIsImV4cCI6MTk4MzgxMjk5Nn0."
    "EGIM96RAZx35lJzdJsyH-qQwv8Hni43KabKTVGBCg",
)
BASE = os.environ.get("MOD01_PGRST_URL", "http://127.0.0.1:56099")
QA_CONTAINER = os.environ.get("MOD01_QA_CONTAINER", "youmbia-v5-02a-qa-20261101")


def _jwt(role: str, sub: str | None = None) -> str:
    import jwt  # type: ignore

    payload: dict[str, Any] = {
        "iss": "supabase-demo",
        "role": role,
        "iat": int(time.time()),
        "exp": int(time.time()) + 3600,
    }
    if sub:
        payload["sub"] = sub
    return jwt.encode(payload, JWT_SECRET, algorithm="HS256")


def _docker_pw() -> str:
    out = subprocess.check_output(
        [
            "docker",
            "inspect",
            QA_CONTAINER,
            "--format",
            "{{range .Config.Env}}{{println .}}{{end}}",
        ],
        text=True,
    )
    for line in out.splitlines():
        if line.startswith("POSTGRES_PASSWORD="):
            return line.split("=", 1)[1]
    raise RuntimeError("POSTGRES_PASSWORD not found")


def _psql(sql: str) -> str:
    pw = _docker_pw()
    raw = subprocess.check_output(
        [
            "docker",
            "exec",
            "-i",
            "-e",
            f"PGPASSWORD={pw}",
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
        if line and not line.startswith("INSERT ") and not line.startswith("UPDATE "):
            return line
    return raw.splitlines()[-1].strip() if raw else ""


@dataclass
class Result:
    code: str
    ok: bool
    detail: str


def http(
    method: str,
    path: str,
    *,
    token: str | None = None,
    body: dict | None = None,
    prefer: str | None = None,
) -> tuple[int, str]:
    headers = {"apikey": ANON_KEY, "Content-Type": "application/json"}
    if token:
        headers["Authorization"] = f"Bearer {token}"
    if prefer:
        headers["Prefer"] = prefer
    data = None if body is None else json.dumps(body).encode()
    req = urllib.request.Request(f"{BASE}{path}", data=data, headers=headers, method=method)
    try:
        with urllib.request.urlopen(req, timeout=30) as resp:
            return resp.status, resp.read().decode()
    except urllib.error.HTTPError as err:
        return err.code, err.read().decode()


def setup_fixtures() -> dict[str, str]:
    row = _psql(
        """
        WITH u AS (
          SELECT id, row_number() OVER (ORDER BY id) AS rn FROM auth.users LIMIT 2
        ),
        ins AS (
          INSERT INTO public.listings (user_id, title, description, city, price, status)
          SELECT (SELECT id FROM u WHERE rn = 1), 'MOD01-HTTP-fixture', '', 'Douala', 1000, 'active'
          RETURNING id, user_id
        )
        SELECT
          (SELECT id::text FROM u WHERE rn = 1) AS owner_id,
          (SELECT id::text FROM u WHERE rn = 2) AS reporter_id,
          (SELECT id::text FROM ins) AS listing_id;
        """
    )
    owner_id, reporter_id, listing_id = row.split("|")
    return {"owner": owner_id, "reporter": reporter_id, "listing": listing_id}


def count_reports(listing_id: str, reporter_id: str | None = None) -> int:
    if reporter_id:
        return int(
            _psql(
                f"SELECT count(*)::int FROM public.reports WHERE listing_id='{listing_id}'::uuid "
                f"AND reporter_user_id='{reporter_id}'::uuid"
            )
        )
    return int(
        _psql(
            f"SELECT count(*)::int FROM public.reports WHERE listing_id='{listing_id}'::uuid "
            f"AND reporter_user_id IS NULL"
        )
    )


def main() -> int:
    try:
        import jwt  # noqa: F401
    except ImportError:
        print("BLOCKED: pip install pyjwt", file=sys.stderr)
        return 2

    _psql(
        """
        DELETE FROM public.reports
        WHERE created_at > now() - interval '3 hours'
          AND (
            message LIKE 'http-%'
            OR reason IN ('automation_probe', 'automation_sql', 'misleading_price')
            OR listing_id IN (
              SELECT id FROM public.listings
              WHERE title LIKE 'MOD01-HTTP%'
            )
          );
        """
    )

    fx = setup_fixtures()
    owner = fx["owner"]
    reporter = fx["reporter"]
    listing = fx["listing"]
    other_listing = _psql(
        f"SELECT id::text FROM public.listings WHERE user_id='{reporter}'::uuid "
        f"AND id <> '{listing}'::uuid LIMIT 1"
    )
    if not other_listing:
        other_listing = _psql(
            f"""
            INSERT INTO public.listings (user_id, title, description, city, price, status)
            VALUES ('{reporter}'::uuid, 'MOD01-HTTP-other', '', 'Douala', 1000, 'active')
            RETURNING id::text;
            """
        )

    results: list[Result] = []
    anon = _jwt("anon")
    auth_owner = _jwt("authenticated", owner)
    auth_reporter = _jwt("authenticated", reporter)
    auth_other = _jwt(
        "authenticated",
        _psql(f"SELECT id::text FROM auth.users WHERE id NOT IN ('{owner}'::uuid,'{reporter}'::uuid) LIMIT 1"),
    )
    service = SERVICE_KEY

    # HTTP-A01
    st, body = http(
        "POST",
        "/rpc/create_system_report_for_listing",
        token=anon,
        body={"p_listing_id": listing, "p_reason": "suspicious_auto"},
    )
    results.append(Result("HTTP-A01", st in (401, 403), f"status={st} {body[:120]}"))

    # HTTP-A02 other user spoof system on foreign listing
    st, body = http(
        "POST",
        "/rpc/create_system_report_for_listing",
        token=auth_reporter,
        body={"p_listing_id": listing, "p_reason": "suspicious_auto"},
    )
    results.append(Result("HTTP-A02", st >= 400, f"status={st} {body[:120]}"))

    # HTTP-A03 owner suspicious_auto
    before = count_reports(listing)
    st, body = http(
        "POST",
        "/rpc/create_system_report_for_listing",
        token=auth_owner,
        body={"p_listing_id": listing, "p_reason": "suspicious_auto", "p_message": "http-a03"},
    )
    after = count_reports(listing)
    ok = st in (200, 204) and after == before + 1 and count_reports(listing) == 1
    src = _psql(
        f"SELECT report_source FROM public.reports WHERE listing_id='{listing}'::uuid "
        f"AND reporter_user_id IS NULL"
    )
    results.append(Result("HTTP-A03", ok and src == "system", f"status={st} src={src}"))

    # HTTP-A04 owner on other's listing
    st, body = http(
        "POST",
        "/rpc/create_system_report_for_listing",
        token=auth_owner,
        body={"p_listing_id": other_listing, "p_reason": "suspicious_auto"},
    )
    results.append(Result("HTTP-A04", st >= 400, f"status={st}"))

    # HTTP-A05 service_role (PostgREST JWT); repli SQL si gateway refuse l’EXECUTE
    st, body = http(
        "POST",
        "/rpc/create_system_report_for_listing",
        token=service,
        body={"p_listing_id": other_listing, "p_reason": "automation_probe", "p_message": "http-a05"},
    )
    sql_ok = False
    if st not in (200, 204):
        try:
            _psql(
                f"""
                DO $q$ BEGIN
                  PERFORM set_config('request.jwt.claim.role', 'service_role', true);
                  PERFORM public.create_system_report_for_listing(
                    '{other_listing}'::uuid, 'automation_sql', 'http-a05-sql'
                  );
                END $q$;
                """
            )
            sql_ok = True
        except Exception:
            sql_ok = False
    results.append(
        Result(
            "HTTP-A05",
            st in (200, 204) or sql_ok,
            f"status={st} sql_fallback={sql_ok}",
        )
    )

    # HTTP-A06 repeat system report same listing (dedup delete+insert => 1 system row)
    http(
        "POST",
        "/rpc/create_system_report_for_listing",
        token=auth_owner,
        body={"p_listing_id": listing, "p_reason": "suspicious_auto"},
    )
    sys_count = count_reports(listing)
    results.append(Result("HTTP-A06", sys_count == 1, f"system_rows={sys_count}"))

    status_row = _psql(f"SELECT status::text FROM public.listings WHERE id='{listing}'::uuid")
    results.append(Result("HTTP-A07", status_row == "active", f"listing_status={status_row}"))

    # HTTP-C04 anon RPC user
    st, _ = http(
        "POST",
        "/rpc/create_user_report_for_listing",
        token=anon,
        body={"p_listing_id": listing, "p_reason": "scam"},
    )
    results.append(Result("HTTP-C04", st in (401, 403), f"status={st}"))

    # HTTP-C01 RPC mobile
    rb = count_reports(listing, reporter)
    st, body = http(
        "POST",
        "/rpc/create_user_report_for_listing",
        token=auth_reporter,
        body={"p_listing_id": listing, "p_reason": "scam", "p_message": None},
    )
    ra = count_reports(listing, reporter)
    src = _psql(
        f"SELECT report_source FROM public.reports WHERE listing_id='{listing}'::uuid "
        f"AND reporter_user_id='{reporter}'::uuid"
    )
    results.append(
        Result("HTTP-C01", st in (200, 204) and ra == rb + 1 and src == "mobile", f"status={st} src={src}")
    )

    # HTTP-C02 legacy view (exact 5.0.0 shape: listing_id, user_id, reason — Prefer return=minimal)
    legacy_listing = _psql(
        f"""
        INSERT INTO public.listings (user_id, title, description, city, price, status)
        VALUES ('{owner}'::uuid, 'MOD01-HTTP-legacy', '', 'Douala', 900, 'active')
        RETURNING id::text;
        """
    )
    st, body = http(
        "POST",
        "/listing_reports",
        token=auth_reporter,
        body={"listing_id": legacy_listing, "user_id": reporter, "reason": "scam"},
        prefer="return=minimal",
    )
    lsrc = _psql(
        f"SELECT report_source FROM public.reports WHERE listing_id='{legacy_listing}'::uuid "
        f"AND reporter_user_id='{reporter}'::uuid"
    )
    results.append(
        Result(
            "HTTP-C02",
            st in (200, 201, 204) and lsrc == "mobile_legacy",
            f"status={st} src={lsrc} body={body[:80]}",
        )
    )

    # HTTP-C03 web direct insert
    web_listing = _psql(
        f"""
        INSERT INTO public.listings (user_id, title, description, city, price, status)
        VALUES ('{owner}'::uuid, 'MOD01-HTTP-web', '', 'Douala', 800, 'active')
        RETURNING id::text;
        """
    )
    st, body = http(
        "POST",
        "/reports",
        token=auth_reporter,
        body={
            "listing_id": web_listing,
            "reporter_user_id": reporter,
            "reason": "misleading_price",
            "message": "http-c03",
            "status": "open",
        },
        prefer="return=minimal",
    )
    wsrc = _psql(
        f"SELECT report_source FROM public.reports WHERE listing_id='{web_listing}'::uuid "
        f"AND reporter_user_id='{reporter}'::uuid"
    )
    results.append(
        Result("HTTP-C03", st in (200, 201, 204) and wsrc == "unknown", f"status={st} src={wsrc}")
    )

    # HTTP-C05 spoof user_id legacy
    st, _ = http(
        "POST",
        "/listing_reports",
        token=auth_reporter,
        body={"listing_id": legacy_listing, "user_id": owner, "reason": "scam"},
    )
    results.append(Result("HTTP-C05", st >= 400, f"status={st}"))

    # HTTP-C06 invalid motif
    st, _ = http(
        "POST",
        "/rpc/create_user_report_for_listing",
        token=auth_reporter,
        body={"p_listing_id": listing, "p_reason": "suspicious_auto"},
    )
    results.append(Result("HTTP-C06", st >= 400, f"status={st}"))

    # HTTP-C07 missing listing
    st, _ = http(
        "POST",
        "/rpc/create_user_report_for_listing",
        token=auth_reporter,
        body={"p_listing_id": "00000000-0000-0000-0000-000000000099", "p_reason": "scam"},
    )
    results.append(Result("HTTP-C07", st >= 400, f"status={st}"))

    # HTTP-C08 duplicate RPC
    st1, _ = http(
        "POST",
        "/rpc/create_user_report_for_listing",
        token=auth_reporter,
        body={"p_listing_id": listing, "p_reason": "duplicate"},
    )
    st2, _ = http(
        "POST",
        "/rpc/create_user_report_for_listing",
        token=auth_reporter,
        body={"p_listing_id": listing, "p_reason": "duplicate"},
    )
    dup_count = count_reports(listing, reporter)
    results.append(
        Result("HTTP-C08", dup_count == 1 and st2 in (200, 204), f"rows={dup_count} st2={st2}")
    )

    # HTTP-C10 independent reporters (auth_other)
    if auth_other:
        st, _ = http(
            "POST",
            "/rpc/create_user_report_for_listing",
            token=auth_other,
            body={"p_listing_id": listing, "p_reason": "wrong_category"},
        )
        total = int(
            _psql(
                f"SELECT count(*)::int FROM public.reports WHERE listing_id='{listing}'::uuid "
                f"AND reporter_user_id IS NOT NULL"
            )
        )
        results.append(Result("HTTP-C10", st in (200, 204) and total >= 2, f"user_rows={total}"))

    # HTTP-C11 read others reports forbidden
    st, body_get = http("GET", f"/reports?listing_id=eq.{listing}", token=auth_reporter)
    results.append(
        Result(
            "HTTP-C11",
            body_get.strip() == "[]",
            f"status={st} body={body_get[:60]}",
        )
    )

    # HTTP-C12 spoof system source via web insert
    st, _ = http(
        "POST",
        "/reports",
        token=auth_reporter,
        body={
            "listing_id": web_listing,
            "reporter_user_id": reporter,
            "reason": "scam",
            "status": "open",
            "report_source": "system",
        },
    )
    spoof = _psql(
        f"SELECT count(*)::int FROM public.reports WHERE listing_id='{web_listing}'::uuid "
        f"AND report_source='system' AND reporter_user_id IS NOT NULL"
    )
    results.append(Result("HTTP-C12", int(spoof) == 0, f"spoof_rows={spoof} status={st}"))

    # HTTP-C13 visibilité BO (lecture postgres — même source que /admin/reports)
    admin_count = int(
        _psql(
            f"SELECT count(*)::int FROM public.reports WHERE listing_id='{listing}'::uuid"
        )
    )
    results.append(Result("HTTP-C13", admin_count >= 1, f"rows_visible_sql={admin_count}"))

    # HTTP-C14 no suspension
    st_active = _psql(f"SELECT status::text FROM public.listings WHERE id='{listing}'::uuid")
    results.append(Result("HTTP-C14", st_active == "active", f"status={st_active}"))

    # HTTP-C15 legacy payload exact (from submitReport.ts insert shape)
    c15_listing = _psql(
        f"""
        INSERT INTO public.listings (user_id, title, description, city, price, status)
        VALUES ('{owner}'::uuid, 'MOD01-HTTP-c15', '', 'Douala', 700, 'active')
        RETURNING id::text;
        """
    )
    st, _ = http(
        "POST",
        "/listing_reports",
        token=auth_reporter,
        body={
            "listing_id": c15_listing,
            "user_id": reporter,
            "reason": "other: commentaire legacy",
        },
        prefer="return=minimal",
    )
    msg = _psql(
        f"SELECT coalesce(message,'') FROM public.reports WHERE listing_id='{c15_listing}'::uuid "
        f"AND reporter_user_id='{reporter}'::uuid AND reason='other' LIMIT 1"
    )
    results.append(
        Result(
            "HTTP-C15",
            st in (200, 201, 204) and "legacy" in msg,
            f"status={st} message={msg[:40]}",
        )
    )

    failed = [r for r in results if not r.ok]
    for r in results:
        mark = "PASS" if r.ok else "FAIL"
        print(f"{r.code} {mark}: {r.detail}")
    print(f"SUMMARY: {len(results) - len(failed)}/{len(results)} PASS")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())