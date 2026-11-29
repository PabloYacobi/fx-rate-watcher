"""Backfill ~60 days of daily USD rates so the dashboard has a history on day one.

Source: Frankfurter (ECB reference rates). The ECB does not publish every currency we track
(e.g. BOB), so those start empty and fill up from live polling. Backfilled points are tagged
source="frankfurter-backfill" so they can never be mistaken for live data.

Usage: COSMOS_ENDPOINT=https://<account>.documents.azure.com:443/ python scripts/seed_history.py [--days 60]
Auth:  your own `az login` session (the Terraform gives the deployer a Cosmos data role).
"""
import argparse
import os
import sys
from datetime import date, datetime, time, timedelta, timezone

import requests
from azure.cosmos import CosmosClient
from azure.identity import DefaultAzureCredential

BASE = "USD"


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--days", type=int, default=60)
    parser.add_argument("--currencies", default=os.environ.get("TRACKED_CURRENCIES", "EUR,GBP,MXN,BOB"))
    args = parser.parse_args()

    currencies = [c.strip().upper() for c in args.currencies.split(",") if c.strip()]
    end = date.today() - timedelta(days=2)  # stop before today so we never overlap a live point
    start = end - timedelta(days=args.days)

    resp = requests.get(
        f"https://api.frankfurter.dev/v1/{start}..{end}",
        params={"base": BASE, "symbols": ",".join(currencies)},
        timeout=30,
    )
    resp.raise_for_status()
    by_day = resp.json()["rates"]

    covered = {c for day in by_day.values() for c in day}
    for missing in sorted(set(currencies) - covered):
        print(f"No history available for {missing} (not an ECB reference currency) - it will fill from live polling.")

    client = CosmosClient(os.environ["COSMOS_ENDPOINT"], credential=DefaultAzureCredential())
    rates = client.get_database_client(os.environ.get("COSMOS_DATABASE", "fx")).get_container_client("rates")

    written = 0
    for day, quotes in sorted(by_day.items()):
        source_ts = int(datetime.combine(date.fromisoformat(day), time.min, tzinfo=timezone.utc).timestamp())
        for currency, rate in quotes.items():
            pair = f"{BASE}-{currency}"
            rates.upsert_item({
                "id": f"{pair}-{source_ts}", "pair": pair, "base": BASE, "quote": currency,
                "rate": float(rate), "source_ts": source_ts,
                "fetched_at": datetime.now(timezone.utc).isoformat(), "source": "frankfurter-backfill",
            })
            written += 1
    print(f"Seeded {written} points for {sorted(covered)} ({start} to {end}).")
    return 0


if __name__ == "__main__":
    sys.exit(main())
