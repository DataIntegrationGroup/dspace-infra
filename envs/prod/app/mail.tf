# Outgoing mail. Off until mail_server is set: DSpace then sends nothing (instead of failing
# against its placeholder smtp.example.com on every attempt). The Invenio site has no mail
# either; Authentik handles accounts. With mail on, DSpace sends submission and review
# notices, "feedback" form messages and the daily subscription digest (jobs container).
#
# An SMTP password, if the relay needs one, goes in Secret Manager, not tfvars:
#
#   printf %s 'PASSWORD' | gcloud secrets create dspace-smtp-password \
#     --replication-policy=automatic --data-file=-
#
# then set mail_password_secret_id = "dspace-smtp-password".

locals {
  mail_enabled = var.mail_server != ""

  # dspace.cfg mail.* ("." is __P__).
  mail_env = !local.mail_enabled ? { mail__P__server__P__disabled = "true" } : merge(
    {
      mail__P__server__P__disabled = "false"
      mail__P__server              = var.mail_server
      mail__P__server__P__port     = tostring(var.mail_port)
      mail__P__from__P__address    = var.mail_from
    },
    var.mail_username == "" ? {} : { mail__P__server__P__username = var.mail_username },
    # Port 587: upgrade to TLS before logging in.
    var.mail_port != 587 ? {} : { mail__P__extraproperties = "mail.smtp.starttls.enable=true, mail.smtp.starttls.required=true" },
  )
}

data "google_secret_manager_secret_version" "mail_password" {
  count  = local.mail_enabled && var.mail_password_secret_id != "" ? 1 : 0
  secret = var.mail_password_secret_id
}

resource "kubernetes_secret_v1" "mail" {
  count = length(data.google_secret_manager_secret_version.mail_password)

  metadata {
    name      = "dspace-mail"
    namespace = kubernetes_namespace_v1.dspace.metadata[0].name
  }

  data = {
    password = data.google_secret_manager_secret_version.mail_password[0].secret_data
  }
}

check "mail_from" {
  assert {
    condition     = !local.mail_enabled || var.mail_from != ""
    error_message = "mail_server needs mail_from (an address the relay may send as)."
  }
}
