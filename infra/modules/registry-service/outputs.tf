output "service_url" {
  description = "Cloud Run URL for the registry service."
  value       = google_cloud_run_v2_service.registry.uri
}

output "service_account_email" {
  description = "Runtime service account email for the registry service."
  value       = google_service_account.registry.email
}