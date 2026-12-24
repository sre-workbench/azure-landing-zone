variable "subscription_id" {
  description = "Azure subscription of the landing zone."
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
  description = "Region of all resources."
  type        = string
  default     = "francecentral"
}

variable "ranges" {
  description = "Private address range of each virtual network. They must not overlap."
  type        = map(string)
  default = {
    hub  = "10.40.0.0/24"
    app  = "10.41.0.0/24"
    data = "10.42.0.0/24"
  }
}

variable "in_pipeline" {
  description = "True in GitHub Actions, false on a laptop that uses the Azure CLI."
  type        = bool
  default     = false
}
