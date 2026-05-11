output "acr_login_server" {
  description = "ACR login server URL (use as acrName parameter in CI/CD pipelines)"
  value       = azurerm_container_registry.acr.login_server
}

output "acr_name" {
  description = "ACR resource name"
  value       = azurerm_container_registry.acr.name
}

output "container_app_fqdn" {
  description = "Container App FQDN — use as appFqdn parameter in cd-broken pipeline"
  value       = azurerm_container_app.app.latest_revision_fqdn
}

output "app_insights_name" {
  description = "Application Insights resource name — use as appInsightsName in ai-fix pipeline"
  value       = azurerm_application_insights.ai.name
}

output "app_insights_connection_string" {
  description = "App Insights connection string (injected into Container App env)"
  value       = azurerm_application_insights.ai.connection_string
  sensitive   = true
}

output "log_analytics_workspace_id" {
  description = "Log Analytics workspace resource ID — used for Alert Rule scope"
  value       = azurerm_log_analytics_workspace.law.id
}

output "logic_app_name" {
  description = "Logic App workflow name"
  value       = azurerm_logic_app_workflow.trigger.name
}
