"""Incident register: a small web page and API that stores incidents in PostgreSQL."""

from urllib.parse import urlsplit

from flask import Flask, abort, jsonify, redirect, render_template, request, url_for

from . import store, watch

LEVELS = ("high", "medium", "low")
# ITIL priority matrix: impact x urgency.
PRIORITY = {
    ("high", "high"): 1,
    ("high", "medium"): 2,
    ("medium", "high"): 2,
    ("high", "low"): 3,
    ("medium", "medium"): 3,
    ("low", "high"): 3,
    ("medium", "low"): 4,
    ("low", "medium"): 4,
    ("low", "low"): 5,
}


def read_new(data):
    """Return (title, impact, urgency, priority) or stop with a clear 400."""
    if not hasattr(data, "get"):
        abort(400, "send title, impact and urgency")
    title = data.get("title")
    impact, urgency = data.get("impact"), data.get("urgency")
    if not isinstance(title, str) or not 3 <= len(title.strip()) <= 200 or "\x00" in title:
        abort(400, "title must have 3 to 200 characters")
    if impact not in LEVELS or urgency not in LEVELS:
        abort(400, "impact and urgency must be high, medium or low")
    return title.strip(), impact, urgency, PRIORITY[(impact, urgency)]


def create_app():
    app = Flask(__name__)
    app.config["MAX_CONTENT_LENGTH"] = 16 * 1024

    @app.before_request
    def same_site_only():
        # Browsers always send Origin with a cross-site POST. Tools such as curl send none.
        origin = request.headers.get("Origin")
        if request.method == "POST" and origin and urlsplit(origin).netloc != request.host:
            abort(403, "requests from another site are refused")

    @app.after_request
    def headers(response):
        response.headers["Content-Security-Policy"] = (
            "default-src 'none'; style-src 'self'; form-action 'self'; base-uri 'none'; frame-ancestors 'none'"
        )
        response.headers["X-Content-Type-Options"] = "nosniff"
        response.headers["Referrer-Policy"] = "same-origin"
        response.headers["Cache-Control"] = "no-store"
        return response

    @app.errorhandler(store.DatabaseDown)
    def database_down(_error):
        if request.path.startswith("/api/"):
            return jsonify(error="the database cannot be reached"), 503
        return render_template("down.html"), 503

    @app.errorhandler(400)
    @app.errorhandler(403)
    @app.errorhandler(404)
    def refused(error):
        return jsonify(error=error.description), error.code

    @app.get("/healthz")
    def healthz():
        """The process runs. Does not touch the database, or a database fault would restart the app."""
        return jsonify(status="ok")

    @app.get("/readyz")
    def readyz():
        """The app can really work: the database answers."""
        store.ping()
        return jsonify(status="ready")

    @app.get("/")
    def page():
        return render_template("index.html", incidents=store.all_incidents(), levels=LEVELS)

    @app.post("/incidents")
    def page_add():
        store.add(*read_new(request.form))
        return redirect(url_for("page"), code=303)

    @app.post("/incidents/<int:number>/close")
    def page_close(number):
        if not store.close(number):
            abort(404, "no open incident with this number")
        return redirect(url_for("page"), code=303)

    @app.get("/api/incidents")
    def api_list():
        return jsonify(store.all_incidents())

    @app.post("/api/incidents")
    def api_add():
        return jsonify(store.add(*read_new(request.get_json(silent=True)))), 201

    @app.post("/api/incidents/<int:number>/close")
    def api_close(number):
        if not store.close(number):
            abort(404, "no open incident with this number")
        return jsonify(id=number, status="closed")

    watch.start()
    return app
