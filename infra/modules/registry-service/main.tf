resource "google_service_account" "registry" {
  project      = var.project_id
  account_id   = var.service_account_id
  display_name = "A2A registry Cloud Run service"
  description  = "Runtime identity for the A2A registry service."
}

resource "google_project_iam_member" "firestore_user" {
  project = var.project_id
  role    = "roles/datastore.user"
  member  = "serviceAccount:${google_service_account.registry.email}"
}

resource "google_cloud_run_v2_service" "registry" {
  project  = var.project_id
  name     = var.service_name
  location = var.region
  ingress  = "INGRESS_TRAFFIC_ALL"

  template {
    service_account = google_service_account.registry.email
    timeout         = "300s"

    scaling {
      max_instance_count = var.max_instance_count
    }

    containers {
      image = var.container_image

      ports {
        container_port = 8080
      }

      env {
        name  = "REGISTRY_BACKEND"
        value = "firestore"
      }

      env {
        name  = "GCP_PROJECT"
        value = var.project_id
      }

      env {
        name  = "PORT"
        value = "8080"
      }

      env {
        name  = "HEARTBEAT_TIMEOUT_SECONDS"
        value = "90"
      }

      env {
        name  = "CLEANUP_INTERVAL_SECONDS"
        value = "30"
      }

      resources {
        limits = {
          cpu    = "1"
          memory = "512Mi"
        }
      }
    }
  }

  depends_on = [google_project_iam_member.firestore_user]
}