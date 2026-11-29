output "resource_group" {
  value = azurerm_resource_group.rg.name
}

output "acr_name" {
  value = azurerm_container_registry.acr.name
}

output "acr_login_server" {
  value = azurerm_container_registry.acr.login_server
}

output "function_app_name" {
  value = azurerm_function_app_flex_consumption.func.name
}

output "cosmos_endpoint" {
  value = azurerm_cosmosdb_account.cosmos.endpoint
}

output "key_vault_name" {
  value = azurerm_key_vault.kv.name
}

output "dashboard_url" {
  value = "http://${azurerm_container_group.dashboard.fqdn}:8000"
}
