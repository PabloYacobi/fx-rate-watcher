import os

from azure.cosmos import CosmosClient
from azure.identity import DefaultAzureCredential


class Store:
    def __init__(self, rates, alerts):
        self.rates = rates
        self.alerts = alerts

    @classmethod
    def from_env(cls) -> "Store":
        # in Azure AZURE_CLIENT_ID picks the user-assigned identity; locally it uses `az login`
        client = CosmosClient(os.environ["COSMOS_ENDPOINT"], credential=DefaultAzureCredential())
        db = client.get_database_client(os.environ.get("COSMOS_DATABASE", "fx"))
        return cls(db.get_container_client("rates"), db.get_container_client("alerts"))

    def history(self, pair: str, limit: int) -> list[dict]:
        rows = list(self.rates.query_items(
            query="SELECT c.source_ts, c.rate FROM c WHERE c.pair = @p "
                  "ORDER BY c.source_ts DESC OFFSET 0 LIMIT @n",
            parameters=[{"name": "@p", "value": pair}, {"name": "@n", "value": limit}],
            partition_key=pair,
        ))
        return list(reversed(rows))  # oldest first, for charting

    def recent_alerts(self, limit: int) -> list[dict]:
        return list(self.alerts.query_items(
            query="SELECT c.pair, c.from_rate, c.to_rate, c.pct_change, c.direction, c.source_ts, c.detected_at "
                  "FROM c ORDER BY c.detected_at DESC OFFSET 0 LIMIT @n",
            parameters=[{"name": "@n", "value": limit}],
            enable_cross_partition_query=True,
        ))

    def heartbeat(self) -> dict | None:
        rows = list(self.rates.query_items(
            query="SELECT c.fetched_at, c.source_ts, c.new_points FROM c WHERE c.id = 'last-poll'",
            partition_key="_meta",
        ))
        return rows[0] if rows else None
