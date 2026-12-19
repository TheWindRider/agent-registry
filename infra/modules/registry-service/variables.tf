variable "project_id" {
  description = "GCP project ID for the registry service."
  type        = string
}

variable "region" {
  description = "Region where the Cloud Run service will be deployed."
  type        = string
}

variable "service_name" {
  description = "Name of the Cloud Run registry service."
  type        = string
}

variable "container_image" {
  description = "Container image URI for the registry service."
  type        = string
}

variable "service_account_id" {
  description = "Account ID for the registry runtime service account."
  type        = string
}

variable "max_instance_count" {
  description = "Maximum Cloud Run instances for the registry service."
  type        = number
  default     = 10
}