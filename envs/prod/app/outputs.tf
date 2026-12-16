output "url" {
  value = local.url
}

output "rest_api_url" {
  value = local.backend_url
}

output "namespace" {
  value = kubernetes_namespace_v1.dspace.metadata[0].name
}

output "ui_image_tag" {
  description = "NMBGMR UI image tag in use (empty: the stock frontend_image). deploy.yml reads it to keep the running tag."
  value       = var.ui_image_tag
}
