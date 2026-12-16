# Log in with Authentik

DSpace signs people in through Authentik with its built-in OpenID Connect plugin. No custom
code: `envs/prod/app/authentik.tf` sets the plugin's options as environment variables. The
Authentik side is the same as invenio-infra's (`docs/authentik-login.md` there), with a
separate application and a different redirect URI.

## 1. Authentik: provider and application

**Applications > Providers > Create > OAuth2/OpenID Provider**

| Setting | Value |
|---|---|
| Name | `NMBGMR Publications (DSpace)` |
| Authorization flow | `default-provider-authorization-implicit-consent` |
| Client type | **Confidential** |
| Client ID | copy it (Terraform `authentik_client_id`) |
| Client Secret | copy it into Secret Manager (step 2) |
| Redirect URIs | **Strict**: `https://<repository-host>/server/api/authn/oidc` |
| Scopes | the default `openid`, `email` and `profile` mappings |
| Subject mode, issuer mode | defaults |

**Applications > Applications > Create**: name `NMBGMR Publications (DSpace)`, slug `dspace`,
the provider above, launch URL `https://<repository-host>/login`. Bind the group(s) that may
sign in; with no bindings every Authentik user can.

**E-mail must be trusted.** DSpace links an Authentik login to the account with the same
e-mail, so in **System > Settings** turn off **Allow users to change email** (invenio-infra
needs the same). Authentik 2025.10 and later send `email_verified: false` by default; the
deployment tells DSpace to accept the address anyway, which is only safe with that setting off.

The provider's **OpenID Configuration Issuer** is `authentik_issuer`.

## 2. Secret Manager and Terraform

```bash
printf %s 'CLIENT-SECRET' | gcloud secrets create dspace-authentik-client-secret \
  --replication-policy=automatic --data-file=-
```

`envs/prod/app/terraform.tfvars`:

```hcl
authentik_issuer    = "https://<authentik-host>/application/o/dspace/"
authentik_client_id = "<client ID>"
```

Then apply `envs/prod/app` (or merge, once CI deploys).

## 3. What changes

- The login menu offers Authentik only. No password form, password reset or self sign-up.
  Self sign-up with a password is off even without Authentik (`user.registration = false`),
  as on the Invenio site.
- Someone's first Authentik login creates their DSpace account (first name from Authentik's
  `given_name`). An existing account with the same e-mail is used, so the administrator made
  with `dspace create-administrator` keeps its rights once its e-mail matches theirs in
  Authentik.
- **Way back in.** `authentik_local_login = true` brings the e-mail/password form back next
  to Authentik. Accounts created through Authentik have no password, so keep the
  `create-administrator` account's password.

## Differences from the Invenio site

- Invenio gives the `admin` role to members of the Authentik group `Invenio.Admin` at each
  login. DSpace's plugin has no group sync: add administrators to DSpace's Administrator
  group yourself (Access Control > Groups). DSpace can put every Authentik user in one group
  for the session (`authentication-oidc.login.specialgroup`), which isn't used here.
- Log out ends the DSpace session only, as Invenio's default.
- The login button reads "Log in with OIDC" until the UI theme relabels it.
