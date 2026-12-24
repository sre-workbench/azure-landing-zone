"""Runs against a real PostgreSQL (PGHOST, PGUSER, PGPASSWORD, PGDATABASE)."""

import json
import threading
import time
from http.server import BaseHTTPRequestHandler, HTTPServer

import psycopg
import pytest
from register import PRIORITY, create_app, store, watch


@pytest.fixture
def client():
    with psycopg.connect(autocommit=True) as connection:
        connection.execute("drop table if exists incidents")
    store._ready = False
    return create_app().test_client()


GOOD = {"title": "Mail is slow", "impact": "high", "urgency": "medium"}


def test_api_add_list_close(client):
    made = client.post("/api/incidents", json=GOOD)
    assert made.status_code == 201 and made.json["priority"] == 2 and made.json["closed"] is None
    number = made.json["id"]
    assert [row["id"] for row in client.get("/api/incidents").json] == [number]
    assert client.post(f"/api/incidents/{number}/close").status_code == 200
    assert client.post(f"/api/incidents/{number}/close").status_code == 404
    assert client.get("/api/incidents").json[0]["closed"]


def test_every_combination_has_a_priority():
    assert len(PRIORITY) == 9 and set(PRIORITY.values()) == {1, 2, 3, 4, 5}


@pytest.mark.parametrize(
    "bad",
    [None, [], "text", {}, GOOD | {"title": "ab"}, GOOD | {"title": "x" * 201}, GOOD | {"title": 5},
     GOOD | {"title": "a\x00bcd"}, GOOD | {"impact": "huge"}, GOOD | {"urgency": ["high"]}],
)
def test_bad_input_is_refused(client, bad):
    assert client.post("/api/incidents", json=bad).status_code == 400
    assert client.get("/api/incidents").json == []


def test_page_escapes_and_stores_text_as_text(client):
    nasty = "<script>alert(1)</script>'); drop table incidents; --"
    assert client.post("/incidents", data=GOOD | {"title": nasty}).status_code == 303
    body = client.get("/").text
    assert "<script>" not in body and "&lt;script&gt;" in body


def test_other_sites_cannot_post(client):
    assert client.post("/incidents", data=GOOD, headers={"Origin": "https://evil.example"}).status_code == 403
    assert client.post("/incidents", data=GOOD, headers={"Origin": "http://localhost"}).status_code == 303


def test_security_headers(client):
    headers = client.get("/").headers
    assert "default-src 'none'" in headers["Content-Security-Policy"]
    assert headers["X-Content-Type-Options"] == "nosniff"


def test_unknown_numbers(client):
    assert client.post("/api/incidents/999/close").status_code == 404
    assert client.post(f"/api/incidents/{10**30}/close").status_code == 404


def test_database_down(client, monkeypatch):
    monkeypatch.setenv("PGPORT", "1")
    assert client.get("/healthz").status_code == 200
    assert client.get("/readyz").status_code == 503
    assert client.get("/api/incidents").json == {"error": "the database cannot be reached"}
    page = client.get("/")
    assert page.status_code == 503 and "cannot be reached" in page.text


def test_managed_identity_token_is_used_and_kept(client, monkeypatch):
    calls = []

    class Platform(BaseHTTPRequestHandler):
        def do_GET(self):
            calls.append((self.path, self.headers.get("X-IDENTITY-HEADER")))
            body = json.dumps({"access_token": "token-1", "expires_on": str(int(time.time()) + 3600)}).encode()
            self.send_response(200)
            self.end_headers()
            self.wfile.write(body)

        def log_message(self, *_):
            pass

    server = HTTPServer(("127.0.0.1", 0), Platform)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    monkeypatch.setenv("IDENTITY_ENDPOINT", f"http://127.0.0.1:{server.server_port}/token")
    monkeypatch.setenv("IDENTITY_HEADER", "header-1")
    monkeypatch.setenv("AZURE_CLIENT_ID", "client-1")
    monkeypatch.setattr(store, "_token", {"value": None, "expires": 0.0})
    seen, real = [], psycopg.connect
    monkeypatch.setenv("REAL_PASSWORD", __import__("os").environ["PGPASSWORD"])
    monkeypatch.setattr(
        store.psycopg, "connect",
        lambda password, **rest: seen.append(password) or real(password=__import__("os").environ["REAL_PASSWORD"], **rest),
    )
    assert client.get("/readyz").status_code == 200 and client.get("/readyz").status_code == 200
    server.shutdown()
    assert seen == ["token-1", "token-1"] and len(calls) == 1
    assert "client_id=client-1" in calls[0][0] and "ossrdbms-aad" in calls[0][0] and calls[0][1] == "header-1"


def test_watch_reports_both_states(client, monkeypatch):
    good = watch.check()
    assert good["event"] == "database_check" and good["ok"] is True and good["ms"] >= 0
    monkeypatch.setenv("PGPORT", "1")
    assert watch.check()["ok"] is False


def test_watch_writes_one_line_and_survives_faults(monkeypatch, capsys):
    calls = []

    def broken():
        calls.append(1)
        if len(calls) == 2:
            raise SystemExit
        raise RuntimeError("anything")

    monkeypatch.setattr(watch, "check", broken)
    monkeypatch.setattr(watch.time, "sleep", lambda _seconds: None)
    with pytest.raises(SystemExit):
        watch._forever(5)
    assert json.loads(capsys.readouterr().out) == {"event": "database_check", "ok": False, "error": "RuntimeError"}


def test_watch_is_off_by_default(monkeypatch):
    monkeypatch.delenv("CHECK_SECONDS", raising=False)
    watch.start()
    assert "watch" not in [thread.name for thread in threading.enumerate()]
