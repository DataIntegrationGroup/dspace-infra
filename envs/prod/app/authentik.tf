# "Log in with Authentik": DSpace's OpenID Connect plugin (docs/authentik-login.md). Same
# shape as invenio-infra's authentik.tf.
#
# Off until authentik_issuer is set. The client secret lives in Secret Manager. Create it
# yourself before the apply that turns the login on (its value never goes in tfvars):
#
#   printf %s 'CLIENT-SECRET' | gcloud secrets create dspace-authentik-client-secret \
#     --replication-policy=automatic --data-file=-
#
# and to rotate it later:
#
#   printf %s 'NEW-SECRET' | gcloud secrets versions add dspace-authentik-client-secret --data-file=-
#
# Terraform copies the latest version into a Kubernetes Secret (as for the DB password in
# main.tf), so a rotated secret reaches the pod on the next apply.

locals {
  authentik_enabled = var.authentik_issuer != ""

  # https://auth.example.org/application/o/dspace/ -> https://auth.example.org. Authentik's
  # authorize, token and userinfo endpoints are shared by every application on the host.
  authentik_base = try(regex("^(https://[^/]+)", var.authentik_issuer)[0], "")

  auth_methods = concat(
    local.authentik_enabled ? ["org.dspace.authenticate.OidcAuthentication"] : [],
    !local.authentik_enabled || var.authentik_local_login ? ["org.dspace.authenticate.PasswordAuthentication"] : [],
  )

  # dspace.cfg / modules/authentication-oidc.cfg settings ("." is __P__, "-" is __D__).
  auth_env = merge(
    {
      plugin__P__sequence__P__org__P__dspace__P__authenticate__P__AuthenticationMethod = join(",", local.auth_methods)
      # No self sign-up with a password, as on the Invenio site. People get an account at
      # their first Authentik login; administrators create the rest.
      user__P__registration = "false"
    },
    !local.authentik_enabled ? {} : {
      authentication__D__oidc__P__authorize__D__endpoint     = "${local.authentik_base}/application/o/authorize/"
      authentication__D__oidc__P__token__D__endpoint         = "${local.authentik_base}/application/o/token/"
      authentication__D__oidc__P__user__D__info__D__endpoint = "${local.authentik_base}/application/o/userinfo/"
      authentication__D__oidc__P__client__D__id              = var.authentik_client_id
      authentication__D__oidc__P__scopes                     = "openid,email,profile"
      # The redirect URI to register in Authentik.
      authentication__D__oidc__P__redirect__D__url = "${local.backend_url}/api/authn/oidc"
      # First login creates the account (who may sign in is decided by the application's
      # bindings in Authentik). An existing account with the same e-mail is used as is.
      authentication__D__oidc__P__can__D__self__D__register = "true"
      # Authentik 2025.10+ sends email_verified=false unless a mapping says otherwise, and
      # DSpace refuses such logins. Trusting the address needs Authentik's "Allow users to
      # change email" off, as invenio-infra's docs/authentik-login.md already requires.
      authentication__D__oidc__P__login__P__disable__D__email__D__verified = "true"
      # Authentik's profile scope has "name" and "given_name", no family name.
      authentication__D__oidc__P__user__D__info__P__first__D__name = "given_name"
      # Password resets need mail and a password login.
      user__P__forgot__D__password = var.authentik_local_login ? "true" : "false"
    },
  )
}

data "google_secret_manager_secret_version" "authentik_client_secret" {
  count  = local.authentik_enabled ? 1 : 0
  secret = var.authentik_client_secret_id
}

resource "kubernetes_secret_v1" "authentik" {
  count = local.authentik_enabled ? 1 : 0

  metadata {
    name      = "dspace-authentik"
    namespace = kubernetes_namespace_v1.dspace.metadata[0].name
  }

  data = {
    client_secret = data.google_secret_manager_secret_version.authentik_client_secret[0].secret_data
  }
}

check "authentik_client_id" {
  assert {
    condition     = !local.authentik_enabled || var.authentik_client_id != ""
    error_message = "authentik_issuer needs authentik_client_id (the Authentik provider's client ID)."
  }
}

check "authentik_issuer" {
  assert {
    condition     = !local.authentik_enabled || can(regex("^https://[^/]+(/.*)?/application/o/[^/]+/?$", var.authentik_issuer))
    error_message = "authentik_issuer is the provider's OpenID Configuration Issuer: https://<host>/application/o/<slug>/."
  }
}
