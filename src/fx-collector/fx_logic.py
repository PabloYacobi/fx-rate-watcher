from datetime import datetime

BASE = "USD"
SOURCE_NAME = "open.er-api.com"


def parse_response(payload: dict, currencies: list[str]) -> tuple[int, dict[str, float]]:
    if payload.get("result") != "success":
        raise ValueError(f"FX API did not return success: {payload.get('result')!r}")
    source_ts = int(payload["time_last_update_unix"])
    rates = payload.get("rates") or {}
    quotes = {c: float(rates[c]) for c in currencies if c in rates}
    if not quotes:
        raise ValueError(f"None of the tracked currencies {currencies} were in the response")
    return source_ts, quotes


def pair_id(currency: str) -> str:
    return f"{BASE}-{currency}"


def make_rate_doc(currency: str, rate: float, source_ts: int, fetched_at: datetime,
                  source: str = SOURCE_NAME) -> dict:
    """One document per (pair, source update). The id is deterministic, so re-polling the
    same source update never creates a duplicate."""
    pair = pair_id(currency)
    return {
        "id": f"{pair}-{source_ts}",
        "pair": pair,  # partition key
        "base": BASE,
        "quote": currency,
        "rate": rate,
        "source_ts": source_ts,
        "fetched_at": fetched_at.isoformat(),
        "source": source,
    }


def pct_change(previous: float | None, current: float) -> float | None:
    if not previous:
        return None
    return (current - previous) / previous * 100.0


def is_big_move(pct: float | None, threshold_pct: float) -> bool:
    return pct is not None and abs(pct) >= threshold_pct


def make_alert_doc(rate_doc: dict, previous_rate: float, pct: float, detected_at: datetime) -> dict:
    return {
        "id": rate_doc["id"],  # same id as the rate -> alert writes are idempotent too
        "pair": rate_doc["pair"],
        "from_rate": previous_rate,
        "to_rate": rate_doc["rate"],
        "pct_change": round(pct, 4),
        "direction": "up" if pct > 0 else "down",
        "source_ts": rate_doc["source_ts"],
        "detected_at": detected_at.isoformat(),
    }


def alert_message(alert: dict) -> str:
    return (f"FX alert: {alert['pair']} moved {alert['pct_change']:+.2f}% "
            f"({alert['from_rate']:.4f} -> {alert['to_rate']:.4f})")
