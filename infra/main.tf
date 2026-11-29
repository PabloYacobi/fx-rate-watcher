data "azurerm_client_config" "current" {}

resource "random_string" "suffix" {
  length  = 5
  upper   = false
  special = false
}

locals {
  suffix = random_string.suffix.result
  tags   = { project = var.project }

  # Built-in Cosmos DB data-plane roles (these are not Azure RBAC roles)
  cosmos_role_reader      = "${azurerm_cosmosdb_account.cosmos.id}/sqlRoleDefinitions/00000000-0000-0000-0000-000000000001"
  cosmos_role_contributor = "${azurerm_cosmosdb_account.cosmos.id}/sqlRoleDefinitions/00000000-0000-0000-0000-000000000002"
}

resource "azurerm_resource_group" "rg" {
  name     = "rg-${var.project}"
  location = var.location
  tags     = local.tags
}

# ---------------------------------------------------------------- Container registry
resource "azurerm_container_registry" "acr" {
  name                = "acrfx${local.suffix}"
  resource_group_name = azurerm_resource_group.rg.name
  location            = azurerm_resource_group.rg.location
  sku                 = "Basic"
  admin_enabled       = false
  tags                = local.tags
}

# ---------------------------------------------------------------- Observability
resource "azurerm_log_analytics_workspace" "law" {
  name                = "log-fx-${local.suffix}"
  resource_group_name = azurerm_resource_group.rg.name
  location            = azurerm_resource_group.rg.location
  sku                 = "PerGB2018"
  retention_in_days   = 30
  tags                = local.tags
}

resource "azurerm_application_insights" "ai" {
  name                = "appi-fx-${local.suffix}"
  resource_group_name = azurerm_resource_group.rg.name
  location            = azurerm_resource_group.rg.location
  workspace_id        = azurerm_log_analytics_workspace.law.id
  application_type    = "web"
  tags                = local.tags
}

# ---------------------------------------------------------------- Cosmos DB (the only state)
resource "azurerm_cosmosdb_account" "cosmos" {
  name                = "cosmos-fx-${local.suffix}"
  resource_group_name = azurerm_resource_group.rg.name
  location            = azurerm_resource_group.rg.location
  offer_type          = "Standard"
  kind                = "GlobalDocumentDB"

  local_authentication_enabled = false

  capabilities {
    name = "EnableServerless"
  }

  consistency_policy {
    consistency_level = "Session"
  }

  geo_location {
    location          = azurerm_resource_group.rg.location
    failover_priority = 0
  }

  tags = local.tags
}

resource "azurerm_cosmosdb_sql_database" "fx" {
  name                = "fx"
  resource_group_name = azurerm_resource_group.rg.name
  account_name        = azurerm_cosmosdb_account.cosmos.name
}

resource "azurerm_cosmosdb_sql_container" "rates" {
  name                = "rates"
  resource_group_name = azurerm_resource_group.rg.name
  account_name        = azurerm_cosmosdb_account.cosmos.name
  database_name       = azurerm_cosmosdb_sql_database.fx.name
  partition_key_paths = ["/pair"]
}

resource "azurerm_cosmosdb_sql_container" "alerts" {
  name                = "alerts"
  resource_group_name = azurerm_resource_group.rg.name
  account_name        = azurerm_cosmosdb_account.cosmos.name
  database_name       = azurerm_cosmosdb_sql_database.fx.name
  partition_key_paths = ["/pair"]
}

# The person running terraform may seed history (scripts/seed_history.py)
resource "azurerm_cosmosdb_sql_role_assignment" "deployer" {
  resource_group_name = azurerm_resource_group.rg.name
  account_name        = azurerm_cosmosdb_account.cosmos.name
  role_definition_id  = local.cosmos_role_contributor
  principal_id        = data.azurerm_client_config.current.object_id
  scope               = azurerm_cosmosdb_account.cosmos.id
}

# ---------------------------------------------------------------- Key Vault (alert webhook URL)
resource "azurerm_key_vault" "kv" {
  name                       = "kv-fx-${local.suffix}"
  resource_group_name        = azurerm_resource_group.rg.name
  location                   = azurerm_resource_group.rg.location
  tenant_id                  = data.azurerm_client_config.current.tenant_id
  sku_name                   = "standard"
  rbac_authorization_enabled = true
  soft_delete_retention_days = 7
  purge_protection_enabled   = false
  tags                       = local.tags
}

resource "azurerm_role_assignment" "kv_deployer" {
  scope                = azurerm_key_vault.kv.id
  role_definition_name = "Key Vault Secrets Officer"
  principal_id         = data.azurerm_client_config.current.object_id
}

resource "azurerm_key_vault_secret" "webhook" {
  name         = "alert-webhook-url"
  value        = var.alert_webhook_url
  key_vault_id = azurerm_key_vault.kv.id
  depends_on   = [azurerm_role_assignment.kv_deployer]
}

# ---------------------------------------------------------------- Function app (event-driven collector)
resource "azurerm_storage_account" "func" {
  name                            = "stfx${local.suffix}"
  resource_group_name             = azurerm_resource_group.rg.name
  location                        = azurerm_resource_group.rg.location
  account_tier                    = "Standard"
  account_replication_type        = "LRS"
  min_tls_version                 = "TLS1_2"
  allow_nested_items_to_be_public = false
  tags                            = local.tags
}

# Flex Consumption keeps the deployed code package in a blob container.
resource "azurerm_storage_container" "func_deploy" {
  name                  = "app-package"
  storage_account_id    = azurerm_storage_account.func.id
  container_access_type = "private"
}

resource "azurerm_service_plan" "func" {
  name                = "plan-fx-${local.suffix}"
  resource_group_name = azurerm_resource_group.rg.name
  location            = azurerm_resource_group.rg.location
  os_type             = "Linux"
  sku_name            = "FC1" # Flex Consumption: pay per execution (Y1 quota is 0 on Azure for Students)
  tags                = local.tags
}

resource "azurerm_function_app_flex_consumption" "func" {
  name                = "func-fx-${local.suffix}"
  resource_group_name = azurerm_resource_group.rg.name
  location            = azurerm_resource_group.rg.location
  service_plan_id     = azurerm_service_plan.func.id
  https_only          = true
  tags                = local.tags

  # The Function reaches its storage with its own identity (AzureWebJobsStorage__accountName), not a key
  storage_container_type      = "blobContainer"
  storage_container_endpoint  = "${azurerm_storage_account.func.primary_blob_endpoint}${azurerm_storage_container.func_deploy.name}"
  storage_authentication_type = "SystemAssignedIdentity"

  runtime_name           = "python"
  runtime_version        = "3.11"
  instance_memory_in_mb  = 2048
  maximum_instance_count = 40 # the minimum Flex allows; one timer run never needs more than 1

  identity {
    type = "SystemAssigned"
  }

  site_config {
    application_insights_connection_string = azurerm_application_insights.ai.connection_string
  }

  # Flex always builds Python dependencies remotely on zip deploy (no SCM_/ORYX settings allowed).
  app_settings = {
    AzureWebJobsStorage__accountName = azurerm_storage_account.func.name

    COSMOS_ENDPOINT     = azurerm_cosmosdb_account.cosmos.endpoint
    COSMOS_DATABASE     = azurerm_cosmosdb_sql_database.fx.name
    TRACKED_CURRENCIES  = var.tracked_currencies
    ALERT_THRESHOLD_PCT = tostring(var.alert_threshold_pct)
    ALERT_WEBHOOK_URL   = "@Microsoft.KeyVault(SecretUri=${azurerm_key_vault_secret.webhook.versionless_id})"
  }
}

resource "azurerm_cosmosdb_sql_role_assignment" "func" {
  resource_group_name = azurerm_resource_group.rg.name
  account_name        = azurerm_cosmosdb_account.cosmos.name
  role_definition_id  = local.cosmos_role_contributor
  principal_id        = azurerm_function_app_flex_consumption.func.identity[0].principal_id
  scope               = azurerm_cosmosdb_account.cosmos.id
}

resource "azurerm_role_assignment" "func_storage" {
  scope                = azurerm_storage_account.func.id
  role_definition_name = "Storage Blob Data Owner"
  principal_id         = azurerm_function_app_flex_consumption.func.identity[0].principal_id
}

resource "azurerm_role_assignment" "func_kv" {
  scope                = azurerm_key_vault.kv.id
  role_definition_name = "Key Vault Secrets User"
  principal_id         = azurerm_function_app_flex_consumption.func.identity[0].principal_id
}

# ---------------------------------------------------------------- Dashboard (Container Instances)
resource "azurerm_user_assigned_identity" "dashboard" {
  name                = "id-fx-dashboard-${local.suffix}"
  resource_group_name = azurerm_resource_group.rg.name
  location            = azurerm_resource_group.rg.location
  tags                = local.tags
}

resource "azurerm_role_assignment" "dashboard_acr" {
  scope                = azurerm_container_registry.acr.id
  role_definition_name = "AcrPull"
  principal_id         = azurerm_user_assigned_identity.dashboard.principal_id
}

resource "azurerm_cosmosdb_sql_role_assignment" "dashboard" {
  resource_group_name = azurerm_resource_group.rg.name
  account_name        = azurerm_cosmosdb_account.cosmos.name
  role_definition_id  = local.cosmos_role_reader
  principal_id        = azurerm_user_assigned_identity.dashboard.principal_id
  scope               = azurerm_cosmosdb_account.cosmos.id
}

resource "azurerm_container_group" "dashboard" {
  name                = "ci-fx-dashboard-${local.suffix}"
  resource_group_name = azurerm_resource_group.rg.name
  location            = azurerm_resource_group.rg.location
  os_type             = "Linux"
  ip_address_type     = "Public"
  dns_name_label      = "fx-dashboard-${local.suffix}"
  restart_policy      = "Always"
  tags                = local.tags

  identity {
    type         = "UserAssigned"
    identity_ids = [azurerm_user_assigned_identity.dashboard.id]
  }

  # the image is pulled with the identity's AcrPull role, as in the S04 lab
  image_registry_credential {
    server                    = azurerm_container_registry.acr.login_server
    user_assigned_identity_id = azurerm_user_assigned_identity.dashboard.id
  }

  container {
    name   = "dashboard"
    image  = "${azurerm_container_registry.acr.login_server}/fx-dashboard:${var.dashboard_image_tag}"
    cpu    = 0.25
    memory = 0.5

    ports {
      port     = 8000
      protocol = "TCP"
    }

    environment_variables = {
      COSMOS_ENDPOINT    = azurerm_cosmosdb_account.cosmos.endpoint
      COSMOS_DATABASE    = azurerm_cosmosdb_sql_database.fx.name
      TRACKED_CURRENCIES = var.tracked_currencies
      AZURE_CLIENT_ID    = azurerm_user_assigned_identity.dashboard.client_id # tells DefaultAzureCredential which identity to use
    }
  }

  depends_on = [
    azurerm_role_assignment.dashboard_acr,
    azurerm_cosmosdb_sql_role_assignment.dashboard,
  ]
}
