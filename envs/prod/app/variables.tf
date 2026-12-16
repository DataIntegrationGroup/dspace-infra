variable "state_bucket" {
  description = "Terraform state bucket (same one passed via backend.hcl)."
  type        = string
}

variable "namespace" {
  type    = string
  default = "dspace"
}

# Upstream images from Docker Hub (https://hub.docker.com/u/dspace). Keep the backend and
# Solr tags on the same release: Solr's cores ship with the backend's schema.
variable "backend_image" {
  description = "DSpace REST API (backend) image."
  type        = string
  default     = "docker.io/dspace/dspace:dspace-10.2"
}

variable "solr_image" {
  description = "DSpace Solr image (cores and schema for this DSpace release)."
  type        = string
  default     = "docker.io/dspace/dspace-solr:dspace-10.2"
}

variable "frontend_image" {
  description = "Stock DSpace Angular UI image (a -dist tag), used while ui_image_tag is empty."
  type        = string
  default     = "docker.io/dspace/dspace-angular:dspace-10.1-dist"
}

variable "ui_image_tag" {
  description = <<-EOT
    Tag of the NMBGMR UI image (ui/: the dspace-angular build with the NMBGMR theme) in the
    project's "dspace" Artifact Registry repository, as printed by scripts/build_ui_image.sh.
    Empty runs the stock frontend_image instead.
  EOT
  type        = string
  default     = ""
}

variable "site_name" {
  description = "Repository name shown in the UI, e-mails and OAI-PMH (dspace.name)."
  type        = string
  default     = "NMBGMR Publications"
}

variable "admin_email" {
  description = "Site administrator address (mail.admin), shown to OAI-PMH harvesters and used for system mail."
  type        = string
  default     = "data-services-nmbg@nmt.edu"
}

variable "assetstore_size" {
  description = "Persistent disk for uploaded files (the assetstore). GeoInfo's archive is about 146 GB; the disk can grow later but never shrink."
  type        = string
  default     = "250Gi"
}

variable "solr_size" {
  description = "Initial size of the Solr disk. Only read when the StatefulSet is created: changing it later would replace the StatefulSet. To grow the disk, raise the claim data-dspace-solr-0 with kubectl (the storage class allows expansion) and leave this value alone."
  type        = string
  default     = "20Gi"
}

variable "backend_resources" {
  description = "CPU and memory for the backend pod (Autopilot bills requests; limits are set equal)."
  type = object({
    cpu    = string
    memory = string
  })
  default = { cpu = "1", memory = "3Gi" }
}

variable "backend_java_heap" {
  description = "Java heap for the backend. Leave about 1 GiB of the pod's memory for everything else."
  type        = string
  default     = "2g"
}

variable "backend_ephemeral_storage" {
  description = "Container disk for the backend, where uploads are buffered. At least twice the largest upload. Autopilot allows 10Gi per pod and the jobs container has 1Gi of it, so at most 9Gi."
  type        = string
  default     = "8Gi"

  validation {
    condition     = can(regex("^[0-9]+Gi$", var.backend_ephemeral_storage)) && try(tonumber(trimsuffix(var.backend_ephemeral_storage, "Gi")) <= 9, false)
    error_message = "Use whole Gi, at most 9Gi: Autopilot caps the pod at 10Gi and the jobs container has 1Gi."
  }
}

variable "max_upload_size" {
  description = "Largest file the REST API accepts, in Spring's format (e.g. 2GB)."
  type        = string
  default     = "2GB"
}

variable "max_request_size" {
  description = "Largest whole upload request, in Spring's format. Keep it somewhat above max_upload_size for the multipart overhead."
  type        = string
  default     = "2100MB"
}

variable "oai_import_schedule" {
  description = "Cron schedule (UTC) for `dspace oai import`, which copies new and changed items into the OAI-PMH index."
  type        = string
  default     = "15 * * * *"
}

variable "frontend_resources" {
  type = object({
    cpu    = string
    memory = string
  })
  default = { cpu = "500m", memory = "1Gi" }
}

variable "solr_resources" {
  type = object({
    cpu    = string
    memory = string
  })
  default = { cpu = "500m", memory = "2Gi" }
}

variable "upload_timeout_sec" {
  description = "Load balancer timeout for the REST API. Uploads of large GIS packages through the UI need more than the default 30 s."
  type        = number
  default     = 900
}

variable "media_filter_interval_minutes" {
  description = "Minutes between runs of `dspace filter-media` (thumbnails and full-text extraction) in the backend pod's jobs container. New uploads get a thumbnail within this time."
  type        = number
  default     = 60
  validation {
    condition     = var.media_filter_interval_minutes >= 5
    error_message = "media_filter_interval_minutes must be at least 5."
  }
}

variable "cleanup_interval_days" {
  description = "Days between runs of `dspace cleanup`, which deletes the files of deleted bitstreams from the assetstore."
  type        = number
  default     = 7
}

variable "jobs_resources" {
  description = "CPU and memory for the backend pod's jobs container (filter-media, cleanup). Billed all the time on Autopilot."
  type = object({
    cpu    = string
    memory = string
  })
  default = { cpu = "250m", memory = "1Gi" }
}

variable "jobs_java_heap" {
  description = "Java heap for the scheduled DSpace commands. Leave about 256 MiB of jobs_resources.memory for everything else."
  type        = string
  default     = "768m"
}

variable "authentik_issuer" {
  description = "\"Log in with Authentik\": the Authentik OAuth2/OpenID provider's issuer, https://<host>/application/o/<slug>/. Empty turns the Authentik login off (authentik.tf)."
  type        = string
  default     = ""
}

variable "authentik_client_id" {
  description = "Client ID of the Authentik OAuth2/OpenID provider (confidential client, redirect URI https://<hostname>/server/api/authn/oidc)."
  type        = string
  default     = ""
}

variable "authentik_client_secret_id" {
  description = "Secret Manager secret holding the provider's client secret (created with gcloud, see authentik.tf). Not invenio-infra's: DSpace is a separate Authentik application."
  type        = string
  default     = "dspace-authentik-client-secret"
}

variable "authentik_local_login" {
  description = "Keep the e-mail/password login next to Authentik. false (default): Authentik only, no password reset. true is the way back in if Authentik is down or misconfigured."
  type        = bool
  default     = false
}

variable "mail_server" {
  description = "SMTP relay for outgoing mail (mail.tf). Empty (default): DSpace sends no mail."
  type        = string
  default     = ""
}

variable "mail_port" {
  description = "SMTP port. 587 turns on STARTTLS."
  type        = number
  default     = 587
}

variable "mail_from" {
  description = "Sender address of DSpace's mail (mail.from.address)."
  type        = string
  default     = ""
}

variable "mail_username" {
  description = "SMTP login, if the relay needs one. Its password comes from mail_password_secret_id."
  type        = string
  default     = ""
}

variable "mail_password_secret_id" {
  description = "Secret Manager secret holding the SMTP password (created with gcloud, see mail.tf). Empty: no password."
  type        = string
  default     = ""
}
