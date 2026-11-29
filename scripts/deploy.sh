#!/usr/bin/env bash
# Deploy the FX Rate Watcher from a fresh clone. Safe to re-run.
# Needs: az (logged in: az login), terraform, zip, and Docker running (ACR Tasks is blocked on Azure for Students).
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
INFRA="$ROOT/infra"
tf() { terraform -chdir="$INFRA" "$@"; }  # function, not a string: the path may contain spaces

[ -f "$INFRA/terraform.tfvars" ] || { echo "Create infra/terraform.tfvars first (copy infra/terraform.tfvars.example)."; exit 1; }
az account show >/dev/null 2>&1 || { echo "Run 'az login' first."; exit 1; }

echo "==> 1/6 Registering Azure resource providers (first run can take a few minutes)"
PROVIDERS="Microsoft.App Microsoft.OperationalInsights Microsoft.DocumentDB Microsoft.ContainerRegistry Microsoft.KeyVault Microsoft.Web Microsoft.Storage Microsoft.Insights Microsoft.Consumption"
for ns in $PROVIDERS; do az provider register --namespace "$ns" >/dev/null; done
for ns in $PROVIDERS; do az provider register --namespace "$ns" --wait >/dev/null; done

echo "==> 2/6 Terraform: resource group + container registry"
tf init -input=false
tf apply -input=false -auto-approve -target=azurerm_container_registry.acr -var dashboard_image_tag=none
ACR_NAME=$(tf output -raw acr_name)
ACR_SERVER=$(tf output -raw acr_login_server)

echo "==> 3/6 Building and pushing the dashboard image to $ACR_SERVER"
TAG=$(git -C "$ROOT" rev-parse --short HEAD 2>/dev/null || date +%Y%m%d%H%M%S)
IMAGE="fx-dashboard:$TAG"
if ! az acr build --registry "$ACR_NAME" --image "$IMAGE" "$ROOT/src/dashboard"; then
  echo "az acr build (ACR Tasks) not available here - falling back to a local docker build + push"
  az acr login --name "$ACR_NAME"
  docker build --platform linux/amd64 -t "$ACR_SERVER/$IMAGE" "$ROOT/src/dashboard"
  docker push "$ACR_SERVER/$IMAGE"
fi

echo "==> 4/6 Terraform: everything else (Cosmos DB, Key Vault, Function app, Container Instance)"
if ! tf apply -input=false -auto-approve -var "dashboard_image_tag=$TAG"; then
  echo "Apply failed - new role assignments can take a minute to reach Key Vault/ACR. Retrying in 60 s..."
  sleep 60
  tf apply -input=false -auto-approve -var "dashboard_image_tag=$TAG"
fi
RG=$(tf output -raw resource_group)
FUNC=$(tf output -raw function_app_name)

echo "==> 5/6 Deploying the Function app code"
ZIP="$(mktemp -d)/fx-collector.zip"
(cd "$ROOT/src/fx-collector" && zip -qr "$ZIP" . -x "*/__pycache__/*" ".venv/*" "tests/*" "local.settings.json")
az functionapp deployment source config-zip --resource-group "$RG" --name "$FUNC" --src "$ZIP" --build-remote true

echo "==> 6/6 Seeding price history (optional, skip with SEED_HISTORY=0)"
if [ "${SEED_HISTORY:-1}" = "1" ]; then
  VENV="$(mktemp -d)/venv"
  python3 -m venv "$VENV" && "$VENV/bin/pip" install -q azure-cosmos azure-identity requests
  for attempt in 1 2 3; do
    COSMOS_ENDPOINT=$(tf output -raw cosmos_endpoint) "$VENV/bin/python" "$ROOT/scripts/seed_history.py" && break
    echo "Seed failed (role assignments can take a minute to propagate). Retrying in 45 s... ($attempt/3)"
    sleep 45
  done || echo "Seeding skipped - the dashboard still works, it just starts with a short history."
fi

echo
echo "Done. Dashboard: $(tf output -raw dashboard_url)"
echo "Function logs:  az webapp log tail -g $RG -n $FUNC   (or Application Insights in the portal)"
