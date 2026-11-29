import logging
from datetime import datetime
from typing import Callable

import fx_logic


def _query(container, query: str, params: dict, pair: str) -> list[dict]:
    parameters = [{"name": k, "value": v} for k, v in params.items()]
    return list(container.query_items(query=query, parameters=parameters, partition_key=pair))


def run_collection(rates, alerts, payload: dict, now: datetime, currencies: list[str],
                   threshold_pct: float, notify: Callable[[str], None] | None = None) -> dict:
    """Store new rates, detect big moves, and notify.

    Delivery semantics: AT-LEAST-ONCE. For each new rate we write the alert and notify first,
    and write the rate document last, because the rate document is what marks the update as
    processed. A crash in between means the next poll redoes the alert (same id, so no
    duplicate row) and may notify twice - never zero times.
    """
    source_ts, quotes = fx_logic.parse_response(payload, currencies)
    result = {"source_ts": source_ts, "new": [], "alerts": []}

    for currency, rate in quotes.items():
        doc = fx_logic.make_rate_doc(currency, rate, source_ts, now)
        pair = doc["pair"]

        if _query(rates, "SELECT c.id FROM c WHERE c.id = @id", {"@id": doc["id"]}, pair):
            continue

        previous = _query(
            rates,
            "SELECT TOP 1 c.rate FROM c WHERE c.pair = @p AND c.source_ts < @ts ORDER BY c.source_ts DESC",
            {"@p": pair, "@ts": source_ts},
            pair,
        )
        if previous:
            pct = fx_logic.pct_change(previous[0]["rate"], rate)
            if fx_logic.is_big_move(pct, threshold_pct):
                alert = fx_logic.make_alert_doc(doc, previous[0]["rate"], pct, now)
                alerts.upsert_item(alert)
                result["alerts"].append(alert)
                if notify:
                    try:
                        notify(fx_logic.alert_message(alert))
                    except Exception:  # a broken webhook must not lose the data point
                        logging.exception("Alert notification failed for %s", pair)

        rates.upsert_item(doc)
        result["new"].append(pair)

    # lets the dashboard show "last checked" even when the source did not change
    rates.upsert_item({
        "id": "last-poll", "pair": "_meta", "fetched_at": now.isoformat(),
        "source_ts": source_ts, "new_points": len(result["new"]),
    })
    return result
