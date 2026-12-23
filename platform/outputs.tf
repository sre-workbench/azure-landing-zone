output "resource_groups" {
  description = "Resource groups of the landing zone, by role."
  value       = { for k, v in azurerm_resource_group.zone : k => v.name }
}
