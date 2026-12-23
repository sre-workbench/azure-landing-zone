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
  default     = "swedencentral"
}

variable "image" {
  description = "Image of the incident register, by digest, so exactly the tested image runs."
  type        = string

  validation {
    condition     = can(regex("^ghcr\\.io/[a-z0-9-]+/incident-register@sha256:[0-9a-f]{64}$", var.image))
    error_message = "Use the image with its sha256 digest, not a tag."
  }
}

variable "allowed_address" {
  description = "The only public IPv4 address that may open the app."
  type        = string
  sensitive   = true

  validation {
    condition     = can(cidrhost("${var.allowed_address}/32", 0))
    error_message = "Give one IPv4 address, without a range."
  }
}
