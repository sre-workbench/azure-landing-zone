"""All database work. The app has no database password: in Azure it signs in with its managed identity."""

import json
import logging
import os
import threading
import time
import urllib.request
from urllib.parse import urlencode

import psycopg
from psycopg.rows import dict_row

log = logging.getLogger(__name__)
SCOPE = "https://ossrdbms-aad.database.windows.net"  # Entra ID audience of Azure Database for PostgreSQL
SCHEMA = """
create table if not exists incidents (
    id       bigint generated always as identity primary key,
    title    text not null check (length(title) between 3 and 200),
    impact   text not null check (impact in ('high', 'medium', 'low')),
    urgency  text not null check (urgency in ('high', 'medium', 'low')),
    priority smallint not null check (priority between 1 and 5),
    opened   timestamptz not null default now(),
    closed   timestamptz
)"""
COLUMNS = "id, title, impact, urgency, priority, opened, closed"


class DatabaseDown(Exception):
    """The database cannot be reached or refuses the sign-in."""


_lock = threading.Lock()
_token = {"value": None, "expires": 0.0}
_ready = False


def _identity_token():
    """Short-lived sign-in token from the platform, kept until five minutes before it ends."""
    with _lock:
        if _token["value"] and time.time() < _token["expires"] - 300:
            return _token["value"]
        query = {"api-version": "2019-08-01", "resource": SCOPE}
        if os.environ.get("AZURE_CLIENT_ID"):
            query["client_id"] = os.environ["AZURE_CLIENT_ID"]
        # The address comes from the platform itself, not from a visitor.
        call = urllib.request.Request(  # noqa: S310
            os.environ["IDENTITY_ENDPOINT"] + "?" + urlencode(query),
            headers={"X-IDENTITY-HEADER": os.environ["IDENTITY_HEADER"]},
        )
        with urllib.request.urlopen(call, timeout=10) as answer:  # noqa: S310
            data = json.load(answer)
        _token.update(value=data["access_token"], expires=float(data["expires_on"]))
        return _token["value"]


def _connect():
    global _ready
    # Host, user, database and sslmode come from the standard PGHOST, PGUSER, PGDATABASE and PGSSLMODE.
    try:
        password = _identity_token() if os.environ.get("IDENTITY_ENDPOINT") else os.environ.get("PGPASSWORD")
        connection = psycopg.connect(password=password, connect_timeout=5, row_factory=dict_row)
        if not _ready:
            with _lock:
                # Several workers can start together: the lock in the database lets one create the table.
                connection.execute("select pg_advisory_xact_lock(4151)")
                connection.execute(SCHEMA)
                connection.commit()
                _ready = True
        return connection
    except (psycopg.OperationalError, OSError, KeyError, ValueError) as error:
        # The type is enough to act on; the message can hold host names.
        log.error("database not reachable: %s", type(error).__name__)
        raise DatabaseDown from error


def _run(query, values=()):
    connection = _connect()
    try:
        with connection:
            return connection.execute(query, values).fetchall()
    except psycopg.OperationalError as error:
        log.error("database connection lost: %s", type(error).__name__)
        raise DatabaseDown from error


def _public(row):
    row["opened"] = row["opened"].isoformat(timespec="seconds")
    row["closed"] = row["closed"] and row["closed"].isoformat(timespec="seconds")
    return row


def ping():
    _run("select 1")


def all_incidents():
    rows = _run(f"select {COLUMNS} from incidents order by closed is not null, priority, id desc limit 200")  # noqa: S608
    return [_public(row) for row in rows]


def add(title, impact, urgency, priority):
    rows = _run(
        f"insert into incidents (title, impact, urgency, priority) values (%s, %s, %s, %s) returning {COLUMNS}",  # noqa: S608
        (title, impact, urgency, priority),
    )
    return _public(rows[0])


def close(number):
    if number > 2**63 - 1:
        return False
    return bool(_run("update incidents set closed = now() where id = %s and closed is null returning id", (number,)))
