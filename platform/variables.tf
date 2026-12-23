variable "subscription_id" {
  description = "Azure subscription that is placed under the workloads management group."
  type        = string
  sensitive   = true
}

variable "state_vault_uri" {
  description = "Key Vault that holds the state encryption key."
  type        = string
}

variable "state_vault_key" {
  description = "Name of the state encryption key."
  type        = string
  default     = "tofu-state"
}

variable "location" {
  description = "The only region where resources of the landing zone may be created."
  type        = string
  default     = "swedencentral"
}

variable "monthly_budget" {
  description = "Monthly budget of the subscription, in the billing currency."
  type        = number
  default     = 20
}

variable "budget_start" {
  description = "First day of the month in which the budget starts (cannot be changed later)."
  type        = string
  default     = "2026-12-01T00:00:00Z"
}
