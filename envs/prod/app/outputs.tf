output "url" {
  value = local.url
}

output "rest_api_url" {
  value = local.backend_url
}

output "namespace" {
  value = kubernetes_namespace_v1.dspace.metadata[0].name
}
