output "url" {
  description = "Address of the app. Only the allowed address can open it."
  value       = "https://${azurerm_container_app.register.ingress[0].fqdn}"
}

output "database_server" {
  description = "Name of the database server."
  value       = azurerm_postgresql_flexible_server.this.name
}

output "database_host" {
  description = "Host name of the database, only reachable from the app network."
  value       = azurerm_postgresql_flexible_server.this.fqdn
}
