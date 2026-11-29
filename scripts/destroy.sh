#!/usr/bin/env bash
# Delete everything this project created (and stop spending credit).
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
terraform -chdir="$ROOT/infra" destroy -input=false -auto-approve -var "dashboard_image_tag=none"
echo "Everything deleted. Check Cost Management tomorrow to confirm spend is back to zero."
