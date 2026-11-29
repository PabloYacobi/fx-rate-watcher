import logging
import os
from datetime import datetime, timezone

import azure.functions as func
import requests
from azure.cosmos import CosmosClient
from azure.identity import DefaultAzureCredential

import collector

app = func.FunctionApp()

_client: CosmosClient | None = None


def _database():
    global _client
    if _client is None:
        _client = CosmosClient(os.environ["COSMOS_ENDPOINT"], credential=DefaultAzureCredential())
    return _client.get_database_client(os.environ.get("COSMOS_DATABASE", "fx"))


def _notifier():
    url = os.environ.get("ALERT_WEBHOOK_URL", "")
    if not url.startswith("http"):
        return None  # "disabled" or an unresolved reference: skip notifications

    def notify(message: str) -> None:
        # "text" is read by Slack/Teams-style webhooks, "content" by Discord-style ones.
        requests.post(url, json={"text": message, "content": message}, timeout=10).raise_for_status()

    return notify


@app.timer_trigger(schedule="0 */15 * * * *", arg_name="timer", run_on_startup=False, use_monitor=False)
@app.retry(strategy="fixed_delay", max_retry_count="3", delay_interval="00:00:30")
def poll_fx_rates(timer: func.TimerRequest) -> None:
    api_url = os.environ.get("FX_API_URL", "https://open.er-api.com/v6/latest/USD")
    currencies = [c.strip().upper() for c in os.environ.get("TRACKED_CURRENCIES", "EUR,GBP,MXN,BOB").split(",") if c.strip()]
    threshold = float(os.environ.get("ALERT_THRESHOLD_PCT", "0.5"))

    response = requests.get(api_url, timeout=15)
    response.raise_for_status()

    db = _database()
    result = collector.run_collection(
        rates=db.get_container_client("rates"),
        alerts=db.get_container_client("alerts"),
        payload=response.json(),
        now=datetime.now(timezone.utc),
        currencies=currencies,
        threshold_pct=threshold,
        notify=_notifier(),
    )
    logging.info("FX poll done: %d new points, %d alerts (source update %s)",
                 len(result["new"]), len(result["alerts"]), result["source_ts"])
