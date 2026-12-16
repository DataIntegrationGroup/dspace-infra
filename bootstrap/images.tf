# The NMBGMR DSpace UI image (ui/, the dspace-angular theme): where it is built and stored.
# scripts/build_ui_image.sh submits ui/ to Cloud Build, which pushes to this repository; the
# app stack runs it when ui_image_tag is set.
#
# Here and not in the platform stack because it is mostly IAM, and the stacks manage none
# (bootstrap/github_ci.tf: ci-deploy has no IAM admin role). The names are fixed so the build
# script can work them out from the project alone:
#
#   repository  <region>-docker.pkg.dev/<project>/dspace
#   builder     dspace-image-builder@<project>.iam.gserviceaccount.com
#   source      gs://<project>-dspace-build-source

resource "google_artifact_registry_repository" "images" {
  project       = var.project_id
  location      = var.region
  repository_id = "dspace"
  format        = "DOCKER"
  description   = "NMBGMR DSpace images (ui/)"

  cleanup_policies {
    id     = "keep-recent"
    action = "KEEP"
    most_recent_versions {
      keep_count = 20
    }
  }

  depends_on = [google_project_service.this]
}

# Cloud Build runs as this account instead of the project's default Cloud Build account,
# so a build can push here and nowhere else.
resource "google_service_account" "image_builder" {
  project      = var.project_id
  account_id   = "dspace-image-builder"
  display_name = "Builds the NMBGMR DSpace UI image (Cloud Build)"

  depends_on = [google_project_service.this]
}

resource "google_artifact_registry_repository_iam_member" "builder_push" {
  project    = var.project_id
  location   = google_artifact_registry_repository.images.location
  repository = google_artifact_registry_repository.images.name
  role       = "roles/artifactregistry.writer"
  member     = "serviceAccount:${google_service_account.image_builder.email}"
}

# A build with a user-specified service account must write its own logs (CLOUD_LOGGING_ONLY).
resource "google_project_iam_member" "builder_logs" {
  project = var.project_id
  role    = "roles/logging.logWriter"
  member  = "serviceAccount:${google_service_account.image_builder.email}"
}

# Build context uploads (the build script passes --gcs-source-staging-dir), instead of
# gcloud's shared gs://<project>_cloudbuild bucket. The builder can only read it.
resource "google_storage_bucket" "build_source" {
  project                     = var.project_id
  name                        = "${var.project_id}-dspace-build-source"
  location                    = var.region
  uniform_bucket_level_access = true
  public_access_prevention    = "enforced"
  force_destroy               = true

  lifecycle_rule {
    condition {
      age = 7
    }
    action {
      type = "Delete"
    }
  }
}

resource "google_storage_bucket_iam_member" "builder_source" {
  bucket = google_storage_bucket.build_source.name
  role   = "roles/storage.objectViewer"
  member = "serviceAccount:${google_service_account.image_builder.email}"
}

# GKE Autopilot nodes run as the Compute Engine default service account; let them pull.
resource "google_artifact_registry_repository_iam_member" "nodes_pull" {
  project    = var.project_id
  location   = google_artifact_registry_repository.images.location
  repository = google_artifact_registry_repository.images.name
  role       = "roles/artifactregistry.reader"
  member     = "serviceAccount:${data.google_project.this.number}-compute@developer.gserviceaccount.com"
}

# ------------------------------------------------------------------- CI (deploy.yml) builds
# ci-deploy builds the image when ui/ changes on main. Each grant is on the one resource it
# needs, except Cloud Build itself, which has no per-resource roles.

resource "google_project_iam_member" "ci_deploy_cloudbuild" {
  for_each = local.ci_enabled ? toset([
    "roles/cloudbuild.builds.editor", # submit builds
    "roles/logging.viewer",           # follow the build's log (CLOUD_LOGGING_ONLY)
  ]) : toset([])

  project = var.project_id
  role    = each.value
  member  = "serviceAccount:${google_service_account.ci["deploy"].email}"
}

# Run the build as the builder account
resource "google_service_account_iam_member" "ci_deploy_builder" {
  count = local.ci_enabled ? 1 : 0

  service_account_id = google_service_account.image_builder.name
  role               = "roles/iam.serviceAccountUser"
  member             = "serviceAccount:${google_service_account.ci["deploy"].email}"
}

# Upload the build context. storage.admin on this bucket only: gcloud also reads the
# bucket's metadata, which objectAdmin doesn't allow.
resource "google_storage_bucket_iam_member" "ci_deploy_source" {
  count = local.ci_enabled ? 1 : 0

  bucket = google_storage_bucket.build_source.name
  role   = "roles/storage.admin"
  member = "serviceAccount:${google_service_account.ci["deploy"].email}"
}
