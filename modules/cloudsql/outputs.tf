output "instance_name" {
  value = google_sql_database_instance.this.name
}

output "private_ip" {
  value = google_sql_database_instance.this.private_ip_address
}

output "database_name" {
  value = google_sql_database.dspace.name
}

output "user_name" {
  value = google_sql_user.dspace.name
}

output "password_secret_id" {
  description = "Secret Manager secret holding the DSpace DB password."
  value       = google_secret_manager_secret.db_password.secret_id
}
