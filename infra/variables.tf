variable "subscription_id" {
  type        = string
  description = "Azure subscription ID of the member hosting the project (az account show --query id -o tsv)."
}

variable "location" {
  type        = string
  description = "Azure region allowed by the Azure for Students policy, e.g. spaincentral, francecentral, swedencentral."
}

variable "project" {
  type        = string
  default     = "fx-watcher"
  description = "Value of the mandatory project=<group> tag, and the resource group name."
}

variable "tracked_currencies" {
  type        = string
  default     = "EUR,GBP,MXN,BOB"
  description = "Comma-separated quote currencies, all against USD."
}

variable "alert_threshold_pct" {
  type        = number
  default     = 0.5
  description = "A move between two source updates of at least this many percent counts as a big move."
}

variable "alert_webhook_url" {
  type        = string
  default     = "disabled"
  sensitive   = true
  description = "Optional Slack/Discord/Teams webhook for alerts. Stored in Key Vault, never in the repo. Pass with TF_VAR_alert_webhook_url."
}

variable "dashboard_image_tag" {
  type        = string
  description = "Tag of the dashboard image in the project's ACR (scripts/deploy.sh sets it to the git commit)."
}
