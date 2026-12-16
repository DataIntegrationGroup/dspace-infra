# NMBGMR DSpace UI image

The DSpace Angular UI with an NMBGMR theme that matches the InvenioRDM site
([invenio-infra](https://github.com/DataIntegrationGroup/invenio-infra), `image/templates/nmbgmr/`):
same palette (terracotta, sandstone, teal from geoinfo.nmt.edu), same white header with the
Bureau's mark, the San Ysidro anticline hero with a big search box, series and topic cards on
the home page, and the sandstone footer with the Bureau's address.

| Path | What |
|---|---|
| `Dockerfile` | Downloads dspace-angular at `DSPACE_ANGULAR_VERSION`, adds the theme, runs the production build (same steps as upstream's `Dockerfile.dist`) |
| `theme/` | The theme. Copied to `src/themes/nmbgmr/` in the build |
| `build/register-theme.mjs` | Adds the theme to `angular.json` and the two theme component lists, which upstream keeps by hand |
| `config/config.yml` | UI settings baked into the image: the `nmbgmr` theme for every page, its favicons, home page sizes. URLs come from `DSPACE_*` environment variables (`envs/prod/app/main.tf`) |
| `cloudbuild.yaml` | Cloud Build config used by `scripts/build_ui_image.sh` |

## What the theme changes

| Component (`theme/app/…`) | Upstream it replaces |
|---|---|
| `header/` | Logo, wordmark "NMBGMR Data Repository", the menu, search, log in and a **Deposit** button |
| `navbar/`, `header-nav-wrapper/` | Copies of DSpace's own theme with the NMBGMR colors |
| `home-page/` | Hero, then the "ways in" band, then recent additions |
| `home-page/home-news/` | The hero: title, subtitle and search. An administrator's "home news" text (Edit site → `dspace.cms.home-news`) replaces the subtitle |
| `home-page/home-browse/` | New. **Browse by series**: the sub-communities of the one top-level community (the Bureau), or the top-level communities if there are several. **Explore by topic**: the collections of its `Topics` sub-community, with their logos |
| `footer/` | Address, three link groups, copyright bar |
| `assets/i18n/en.json5` | Wording: tab titles, "Recently added", labels for the backend's `series` and `county` search facets and the Authentik (OIDC) login button. Merged over upstream's `en.json5` in the build |
| `styles/` | Bootstrap colors and font (Open Sans), focus rings, search filters and results as cards |

Stock DSpace pages (search, item, community, submission, admin) keep their layout and pick up
the colors, font and card styling.

## Build and roll out

From the repository root, in Cloud Shell (needs `bootstrap/` applied, which creates the
Artifact Registry repository `dspace` and the build service account):

```bash
scripts/build_ui_image.sh        # ~15-20 min in Cloud Build; prints ui_image_tag = "..."
# envs/prod/app/terraform.tfvars:  ui_image_tag = "<that tag>"
cd envs/prod/app && terraform apply
```

After merge, `deploy.yml` does the same whenever `ui/` changes. Set `ui_image_tag = ""` to go
back to the stock upstream image (`frontend_image`).

## Try it locally

You need a DSpace 10 REST API. With Docker:

```bash
docker build -t dspace-angular-nmbgmr ui/
docker run --rm -p 4000:4000 \
  -e DSPACE_REST_HOST=<api host> -e DSPACE_REST_PORT=443 -e DSPACE_REST_SSL=true \
  -e DSPACE_REST_NAMESPACE=/server dspace-angular-nmbgmr
```

The REST API only answers browsers from its own `dspace.ui.url` (CORS), so point it at a local
backend (dspace-angular's `docker/docker-compose-rest.yml`) rather than production.

## Upgrading

Change `DSPACE_ANGULAR_VERSION` in the `Dockerfile` with the backend upgrade. The theme
extends upstream components, so check that `theme/app/**/*.ts` still compiles (the `ui`
workflow builds the image on every PR) and that copied templates (`header`, `navbar`,
`header-nav-wrapper`) haven't diverged from upstream's `src/themes/dspace/`.
