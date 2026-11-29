import logging
import os

from flask import Flask, jsonify, render_template, request

from store import Store


def create_app(store: Store | None = None) -> Flask:
    app = Flask(__name__)
    currencies = [c.strip().upper() for c in os.environ.get("TRACKED_CURRENCIES", "EUR,GBP,MXN,BOB").split(",") if c.strip()]
    pairs = [f"USD-{c}" for c in currencies]
    holder = {"store": store}

    def get_store() -> Store:
        if holder["store"] is None:  # lazy: the app starts (and passes /healthz) even if Cosmos is down
            holder["store"] = Store.from_env()
        return holder["store"]

    def limit_arg(default: int, maximum: int) -> int:
        try:
            return max(1, min(int(request.args.get("limit", default)), maximum))
        except ValueError:
            return default

    @app.get("/")
    def index():
        return render_template("index.html", pairs=pairs)

    @app.get("/healthz")
    def healthz():
        return "ok"

    @app.get("/api/pairs")
    def api_pairs():
        out = []
        for pair in pairs:
            rows = get_store().history(pair, 2)
            latest = rows[-1] if rows else None
            change = None
            if len(rows) == 2 and rows[0]["rate"]:
                change = (rows[1]["rate"] - rows[0]["rate"]) / rows[0]["rate"] * 100
            out.append({"pair": pair, "rate": latest["rate"] if latest else None,
                        "source_ts": latest["source_ts"] if latest else None, "change_pct": change})
        return jsonify(out)

    @app.get("/api/rates/<pair>")
    def api_rates(pair: str):
        if pair not in pairs:
            return jsonify(error=f"unknown pair {pair}"), 404
        return jsonify(get_store().history(pair, limit_arg(120, 1000)))

    @app.get("/api/alerts")
    def api_alerts():
        return jsonify(get_store().recent_alerts(limit_arg(20, 100)))

    @app.get("/api/status")
    def api_status():
        return jsonify(get_store().heartbeat() or {})

    @app.errorhandler(Exception)
    def on_error(exc):
        logging.exception("Request failed")
        return jsonify(error="data store unavailable"), 503

    return app


app = create_app()
