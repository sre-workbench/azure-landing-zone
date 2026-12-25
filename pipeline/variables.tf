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

variable "state_group" {
  description = "Resource group of the state storage and the Key Vault."
  type        = string
}

variable "state_account" {
  description = "Storage account of the state."
  type        = string
}

variable "state_container" {
  description = "Container of the state."
  type        = string
}

variable "location" {
  description = "Region of all resources."
  type        = string
  default     = "francecentral"
}

variable "repository" {
  description = "GitHub repository that may deploy, with the permanent numbers GitHub gives to the owner and the repository."
  type = object({
    owner    = string
    owner_id = number
    name     = string
    id       = number
  })
}

variable "enabled" {
  description = "False removes the trust in GitHub, so the pipeline can no longer sign in at all."
  type        = bool
  default     = true
}

variable "devops" {
  description = "Trust in Azure DevOps for plan and apply, as its service connections give it. Empty: no trust."
  type        = map(object({ issuer = string, subject = string }))
  default     = {}

  validation {
    condition     = length(setsubtract(keys(var.devops), ["plan", "apply"])) == 0 && alltrue([for t in var.devops : startswith(t.issuer, "https://") && t.subject != "" && !strcontains(t.subject, "*")])
    error_message = "Only plan and apply, each with a complete issuer and subject."
  }
}
