terraform {
  required_version = ">= 1.9"

  required_providers {
    google = {
      source  = "hashicorp/google"
      version = ">= 6.0, < 8.0"
    }
    kubernetes = {
      source  = "hashicorp/kubernetes"
      version = ">= 2.30"
    }
  }

  backend "gcs" {
    prefix = "prod/app"
  }
}

data "terraform_remote_state" "platform" {
  backend = "gcs"
  config = {
    bucket = var.state_bucket
    prefix = "prod/platform"
  }
}

locals {
  platform = data.terraform_remote_state.platform.outputs

  # The DNS endpoint (platform gke_dns_endpoint) presents a publicly trusted certificate and
  # needs no IP allowlist, so CI can use it; otherwise the IP endpoint with the cluster CA.
  cluster_dns_endpoint = local.platform.cluster_dns_endpoint
  cluster_host         = local.cluster_dns_endpoint != "" ? "https://${local.cluster_dns_endpoint}" : "https://${local.platform.cluster_endpoint}"
  cluster_ca           = local.cluster_dns_endpoint != "" ? null : base64decode(local.platform.cluster_ca_certificate)
}

data "google_client_config" "current" {}

provider "google" {
  project = local.platform.project_id
  region  = local.platform.region
}

provider "kubernetes" {
  host                   = local.cluster_host
  token                  = data.google_client_config.current.access_token
  cluster_ca_certificate = local.cluster_ca
}
