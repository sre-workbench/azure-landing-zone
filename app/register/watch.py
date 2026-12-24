"""Checks the database from inside the app and writes the result to the log, for the alerts.

Only one address may open the app, so a test from outside is not possible. This check uses the same way in,
the same sign-in and the same network as a visitor's request.
"""

import json
import os
import threading
import time

from . import store


def check():
    start = time.monotonic()
    try:
        store.ping()
        ok = True
    except store.DatabaseDown:
        ok = False
    return {"event": "database_check", "ok": ok, "ms": round((time.monotonic() - start) * 1000)}


def _forever(seconds):
    while True:
        try:
            result = check()
        except Exception as error:  # noqa: BLE001 - the watcher must outlive every fault
            result = {"event": "database_check", "ok": False, "error": type(error).__name__}
        print(json.dumps(result), flush=True)
        time.sleep(seconds)


def start():
    """Starts only when CHECK_SECONDS is set."""
    seconds = int(os.environ.get("CHECK_SECONDS", "0"))
    if seconds > 0:
        threading.Thread(target=_forever, args=(max(seconds, 5),), daemon=True, name="watch").start()
