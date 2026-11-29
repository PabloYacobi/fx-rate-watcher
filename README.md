# FX Rate Watcher

> Cloud Computing group project — IE School of Science & Technology.
> Items marked **TODO** need numbers or screenshots from your own Azure subscription before the 14 Dec deadline.

**Live deployment:** http://fx-dashboard-u98bt.francecentral.azurecontainer.io:8000 (resource group `rg-fx-watcher`, France Central). Evidence for the report is in [`docs/`](docs/).

## 1. Problem

People who are paid, or who pay suppliers, in a currency other than their own — small importers, freelancers, students with income abroad — lose money when exchange rates move and they do not notice. FX Rate Watcher checks USD exchange rates every 15 minutes, keeps the history, flags unusually large moves, and shows everything on a simple dashboard.

## 2. Architecture

```mermaid
flowchart LR
  T[[Timer: every 15 min]] --> F[Function: poll_fx_rates]
  API[(Public FX API)] --> F
  KV[Key Vault: webhook URL] -->|secret reference| F
  F -->|rates + alerts| C[(Cosmos DB serverless)]
  F -.->|big move| W[Slack / Discord webhook]
  U[User browser] --> CA[Container Instance: dashboard]
  CA -->|read-only| C
  ACR[(Container Registry)] -->|image pull| CA
```

| Component | What it does | Runs on | Why this and not the obvious alternative |
|---|---|---|---|
| `src/fx-collector` | Every 15 min: fetch rates, store new points, detect big moves, notify | Azure Functions (Flex Consumption, Python 3.11), **event-driven** | A VM or container running a `while True: sleep` loop would bill 24/7 for ~2 s of work every 15 min; a timer trigger is billed per execution and gives retries for free |
| `src/dashboard` | Web UI + small JSON API over the stored data | Azure Container Instances (ACI), **always-on**, 0.25 vCPU / 0.5 GB | Runs the exact image we build, pulled from ACR with a managed identity, as in the Session 4 lab. App Service would add HTTPS but bills a plan; a VM would mean patching an OS for one small web app |
| Container Registry | Stores the dashboard image | Azure Container Registry (Basic) | Pulls use a managed identity (`AcrPull`), so the admin user is disabled |
| State | Rate history, alerts, last-poll heartbeat | Cosmos DB for NoSQL, **serverless** | Data is small, append-mostly, and read by key (pair) — a document store fits; serverless costs ~nothing when idle, unlike provisioned Azure SQL |
| Secrets | Alert webhook URL | Key Vault (RBAC mode) | A webhook URL is a credential; it must not be in the repo or in plain app settings |
| Observability | Logs, traces | Application Insights + Log Analytics | Needed to see why a timer run failed |

## 3. Azure ↔ AWS

| Component | Azure | AWS equivalent |
|---|---|---|
| Scheduled event-driven code | Functions (timer trigger) | Lambda + EventBridge Scheduler |
| Containerised web app | Container Instances | ECS on Fargate |
| Image registry | Container Registry | ECR |
| Document database | Cosmos DB (serverless) | DynamoDB (on-demand) |
| Secrets | Key Vault | Secrets Manager |
| Workload identity | Managed identity + RBAC | IAM roles |
| Logs / traces | Application Insights, Log Analytics | CloudWatch Logs, X-Ray |

## 4. Deploy and tear down

Prerequisites: an Azure for Students subscription (the host's), `az`, `terraform` ≥ 1.6, `zip`, and `docker` **running** (ACR Tasks is blocked on Azure for Students, so the script always falls back to a local Docker build).

```bash
git clone <this repo> && cd fx-rate-watcher
az login
cp infra/terraform.tfvars.example infra/terraform.tfvars   # set subscription_id, location (allowed region), project=<your group>
./scripts/deploy.sh          # ~10-15 min the first time
# prints the dashboard URL at the end
./scripts/destroy.sh         # deletes everything
```

Optional alerts to chat: `export TF_VAR_alert_webhook_url="https://hooks.slack.com/..."` before `deploy.sh` (stored in Key Vault).

Adding teammates (object ID, not email; each teammate runs `az ad signed-in-user show --query id -o tsv`):

```bash
az role assignment create --assignee-object-id <teammate-object-id> --assignee-principal-type User \
  --role Contributor --scope $(az group show -n rg-<project> --query id -o tsv)
```

Contributor lets teammates see and manage the resources, but **not** deploy: `deploy.sh` creates role assignments and the seed step needs a Cosmos data role, neither of which Contributor grants. One person (the subscription owner) runs the deploys.

### Deployment notes (what we hit on Azure for Students)

- **Functions Consumption (Y1) quota is 0**, so the plan is **Flex Consumption (FC1)** instead: still serverless and billed per execution, with the code package kept in a blob container (`app-package`) in the Function's storage account. Flex always builds Python dependencies remotely on zip deploy.
- **ACR Tasks is blocked** (`TasksOperationsNotAllowed`), so `az acr build` fails and the script builds with local Docker (`--platform linux/amd64`, which also works on Apple Silicon). Start Docker Desktop before deploying.
- **Allowed regions** (policy *Allowed resource deployment regions*): polandcentral, austriaeast, switzerlandnorth, spaincentral, francecentral. We use francecentral.
- New role assignments can take a minute to reach Key Vault and ACR, so `deploy.sh` retries the main `terraform apply` once after 60 s.
- The timer does not run on startup (`run_on_startup=False`, as advised in Session 8), so after a fresh deploy the first poll comes at the next quarter hour.
- `deploy.sh` works from paths that contain spaces (e.g. iCloud Drive).
- Right after the first deploy, App Insights may show "0 functions loaded" from the placeholder host; the real host starts a minute later and the timer runs on startup.

## 5. Cost

**Estimate (TODO — fill from the Azure pricing calculator, record the date and region):**

| Component | Size / assumption | €/month |
|---|---|---|
| Container Instances | 0.25 vCPU, 0.5 GB, Linux, 24/7 | TODO |
| Functions (Flex Consumption) | 96 runs/day × ~2 s, 2 GB instance | TODO (free grant likely covers it) |
| Cosmos DB serverless | TODO RU/month from metrics | TODO |
| Container Registry Basic | 1 registry | TODO |
| Key Vault | 1 secret, few reads | TODO |
| Log Analytics / App Insights | TODO GB/month | TODO |
| Storage account (Functions) | LRS, tiny | TODO |
| **Total** | | **TODO** |

Pricing source and date: **TODO**.

**Actual spend (TODO — from Cost Management, filtered by tag `project`), and why it differs from the estimate:** TODO.

## 6. Reliability

- **Composite SLA of the main request path** (browser → Container Instance → Cosmos DB): product of the two service SLAs. **TODO** — take the current figures from the Azure SLA pages, show the multiplication, and note ACR is only on the deploy/restart path, not the request path.
- **Data store redundancy:** Cosmos DB, single region, serverless (zone redundancy not available/needed for this scope — **TODO** confirm in the portal). Trade-off: a regional outage means downtime; history is re-seedable from public sources.
- **Failed events:** the timer is the event source. A failed run is retried 3 times (fixed 30 s delay). If all fail, the error lands in Application Insights and the next 15-minute tick starts clean. Writes are idempotent (deterministic document ids), so retries and overlapping runs never duplicate data. Delivery is **at-least-once**: the alert and notification are written *before* the rate document that marks the update as processed, so a crash can cause a repeated notification but never a lost one. A failing webhook is logged but does not stop the data point from being stored.

## 7. Security

- No secrets in the repository; `.gitignore` excludes state files, `*.tfvars`, `.env`, `local.settings.json`.
- Cosmos DB has **key authentication disabled** (`local_authentication_enabled = false`): only Entra ID identities with a data-plane role can reach it.

| Identity | Role | Scope |
|---|---|---|
| Function app (system-assigned) | Cosmos DB Built-in Data Contributor | Cosmos account |
| Function app (system-assigned) | Key Vault Secrets User | Key Vault |
| Function app (system-assigned) | Storage Blob Data Owner | Function storage account |
| Dashboard (user-assigned) | Cosmos DB Built-in Data **Reader** | Cosmos account |
| Dashboard (user-assigned) | AcrPull | Container registry |
| Deployer (whoever runs Terraform) | Cosmos Data Contributor, Key Vault Secrets Officer | Cosmos account, Key Vault |

- The Function reaches its own storage account with its identity (`AzureWebJobsStorage__accountName`, Session 8) instead of a connection string, so no service in the project uses a key.
- Trade-off: ACI serves plain HTTP on port 8000 (no TLS). The dashboard is read-only public data, so this is acceptable here; App Service or a gateway in front would add HTTPS.

## 8. Scale

**TODO — measure, then fill in.** Hypothesis to test: the dashboard container (0.25 vCPU, 1 gunicorn worker × 4 threads) saturates first. Run a load test (e.g. `hey -z 30s -c 50 <url>/api/pairs`), record requests/s and latency, ACI does not autoscale, so this is the ceiling of one container group. Then check Cosmos RU consumption per page load to see whether the database or the container is the real bottleneck, and say what you would do (cache `/api/pairs` for a few seconds, give the container more vCPU, run several container groups behind a load balancer, move to provisioned throughput).

## 9. Limitations

- **The data source updates once a day**, so a 15-minute poll mostly confirms "nothing changed"; real alerts can only appear when a new source update arrives. The 15-minute schedule is a design choice for responsiveness if the source changes, not a promise of intraday data. With another month: add an intraday source and compare sources.
- History starts at deployment, apart from ECB-backed currencies seeded from Frankfurter; BOB has no free history source.
- Single region, single Cosmos account, no zone redundancy.
- One dashboard container with no autoscaling and no HTTPS (ACI).
- No user accounts or per-user alert rules; the threshold is global.

## 10. Team

| Member | Responsibility |
|---|---|
| TODO | TODO |
| TODO | TODO |
| TODO | TODO |

## 11. AI acknowledgement

TODO — write this in the course format from Session 1. Generative AI (Claude) was used to draft the code, Terraform and this README; the team reviewed, deployed and tested it.
