output "project_id" {
  value = var.project_id
}

output "region" {
  value = var.region
}

output "hostname" {
  value = local.hostname
}

output "cluster_name" {
  value = module.gke.name
}

output "cluster_location" {
  value = module.gke.location
}

output "cluster_endpoint" {
  value     = module.gke.endpoint
  sensitive = true
}

output "cluster_dns_endpoint" {
  description = "DNS-based control plane endpoint (\"\" unless gke_dns_endpoint); the app stack prefers it."
  value       = module.gke.dns_endpoint
}

output "cluster_ca_certificate" {
  value     = module.gke.ca_certificate
  sensitive = true
}

output "network_name" {
  description = "VPC the cluster runs in."
  value       = module.network.network_name
}

output "pods_cidr" {
  description = "Pod IP range; the backend trusts X-Forwarded-For from the UI pods in it."
  value       = module.network.pods_cidr
}

output "db_host" {
  value = module.cloudsql.private_ip
}

output "db_name" {
  value = module.cloudsql.database_name
}

output "db_user" {
  value = module.cloudsql.user_name
}

output "db_password_secret_id" {
  value = module.cloudsql.password_secret_id
}

output "ingress_ip_name" {
  value = google_compute_global_address.ingress.name
}

output "ingress_ip" {
  description = "Create an A record for the hostname pointing here."
  value       = google_compute_global_address.ingress.address
}

output "certificate_map_name" {
  value = google_certificate_manager_certificate_map.dspace.name
}
