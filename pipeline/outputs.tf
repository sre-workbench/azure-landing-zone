output "client_ids" {
  description = "IDs with which the pipeline says who it is. They give no access on their own."
  value       = { for k, v in azurerm_user_assigned_identity.this : k => v.client_id }
  sensitive   = true
}

output "tenant_id" {
  description = "Directory of the identities."
  value       = data.azurerm_client_config.current.tenant_id
  sensitive   = true
}
