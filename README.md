# dspace-infra

Infrastructure as code for running [DSpace 10](https://wiki.lyrasis.org/display/DSDOC10x) on
Google Cloud, as a replacement for the publications part of NMBGMR's GeoInfo site.

It follows [invenio-infra](https://github.com/DataIntegrationGroup/invenio-infra): the same
GCP building blocks, the same two-stack Terraform layout, and the same CI. The difference is
the application: the backend and Solr run DSpace's upstream Docker images, and there is no Helm
chart. The one image built here is the UI: dspace-angular with an NMBGMR theme that matches the
InvenioRDM site (`ui/`).

## Architecture

| Component | Runs on |
|---|---|
| Angular UI (`ui/`: dspace-angular with the NMBGMR theme, server-side rendered) | GKE Autopilot, 1 pod. Image built by Cloud Build into Artifact Registry |
| REST API, OAI-PMH (`dspace/dspace`) | GKE Autopilot, 1 pod; DB migrations run in an init container on every start. Uploads up to 2 GB |
| OAI-PMH index refresh | Kubernetes CronJob, `dspace oai import` hourly |
| Thumbnails, full-text extraction, file cleanup | `jobs` container in the backend pod (it needs the assetstore disk): `dspace filter-media` hourly, `dspace cleanup` weekly |
| Solr (`dspace/dspace-solr`) | GKE Autopilot StatefulSet, 1 pod, persistent disk |
| PostgreSQL | Cloud SQL for PostgreSQL 16, private IP, point-in-time recovery |
| Uploaded files (assetstore) | Persistent disk (`pd-balanced`, 250 GiB by default) mounted in the backend |
| HTTPS | GKE Gateway → global external Application LB, Certificate Manager managed cert, static IP |
| Secrets | Secret Manager (DB password, Authentik client secret) → Kubernetes Secret |
| Login | E-mail and password, or Authentik through DSpace's OpenID Connect plugin (`docs/authentik-login.md`). No self sign-up |
| Egress | Cloud NAT |

One hostname serves everything: `/server` goes to the REST API, every other path to the UI.

The disks use the `dspace-retain` storage class, so deleting the claim (or the whole app
stack) leaves the Compute Engine disk behind instead of deleting your files and indexes.

Not included, compared with invenio-infra: Redis and RabbitMQ (DSpace doesn't use them) and a
Cloud Storage bucket for files.
DSpace can store files in S3, but its S3 client and Google's S3-compatible API have not been
tested together here, so files stay on a disk for now.

## Layout

```
bootstrap/            One-time: enable APIs, create the Terraform state bucket, CI identities,
                      Artifact Registry and the image builder (images.tf)
modules/
  network/            VPC, subnet with pod/service ranges, Cloud NAT, private service access
  gke/                GKE Autopilot cluster (Gateway API)
  cloudsql/           Cloud SQL Postgres, database, user, password in Secret Manager
envs/prod/
  platform/           GCP resources (state prefix: prod/platform)
  app/                Kubernetes: DSpace backend, UI, Solr, Gateway (state prefix: prod/app)
    config/           DSpace configuration files mounted into the backend (search facets)
ui/                   The NMBGMR UI image: dspace-angular theme, config, Cloud Build (ui/README.md)
scripts/
  build_ui_image.sh   build ui/ in Cloud Build, push to Artifact Registry, print the tag
  check.sh            the one verification command (fmt, validate, tflint); CI runs the same
  ci_tfvars.sh        push/pull the gitignored tfvars to/from Secret Manager, where CI reads them
  ci_plan.sh          terraform plan for the CI workflows
  seed_dspace.py      GeoInfo importer (see Seeding from GeoInfo)
  run_seed_job.sh     run seed_dspace.py in the cluster as a Kubernetes Job
  tests/              unit tests for the importer (fake DSpace REST API)
docs/ci.md            CI/CD: workflows, GitHub and GCP setup
docs/authentik-login.md  Log in with Authentik (OpenID Connect)
```

The platform and app stacks are separate because the Kubernetes provider needs a running
cluster. The app stack reads platform outputs through `terraform_remote_state`.

It can share a GCP project with invenio-infra. Every name it creates is prefixed with
`dspace` (state bucket `<project>-dspace-tfstate`, VPC, cluster, database, IP, certificate,
secrets, and the CI pool `github-dspace` and service accounts `dspace-ci-*`), so it never
touches invenio-infra's resources or state. A project of its own keeps the bills apart.

## Quick test deploy (Cloud Shell)

For a throwaway test you need only a GCP project with billing enabled. No DNS is needed: the
site comes up at `https://<ingress-ip-with-dashes>.sslip.io` with a real certificate.

```bash
git clone https://github.com/DataIntegrationGroup/dspace-infra.git && cd dspace-infra
export PROJECT_ID=your-gcp-project-id
gcloud config set project $PROJECT_ID

# 1. bootstrap (APIs + state bucket)
cd bootstrap
echo "project_id = \"$PROJECT_ID\"" > terraform.tfvars
terraform init && terraform apply

# 2. platform (~20-25 min, mostly Cloud SQL + GKE)
cd ../envs/prod
echo "bucket = \"$PROJECT_ID-dspace-tfstate\"" > backend.hcl
cd platform
sed "s/your-gcp-project-id/$PROJECT_ID/" test.tfvars.example > terraform.tfvars
terraform init -backend-config=../backend.hcl && terraform apply

# 3. app (first start creates the database tables; allow ~10 min)
cd ../app
echo "state_bucket = \"$PROJECT_ID-dspace-tfstate\"" > terraform.tfvars
terraform init -backend-config=../backend.hcl && terraform apply
terraform output url
```

The certificate takes 15-60 minutes to go active after the app apply. Until then, HTTPS fails
with an SSL error.

The site starts with DSpace's stock UI. To switch to the NMBGMR theme, build the UI image and
apply again with its tag (`ui/README.md`):

```bash
cd ../../..   # repository root
scripts/build_ui_image.sh                       # ~15-20 min; prints ui_image_tag = "..."
echo 'ui_image_tag = "<tag it printed>"' >> envs/prod/app/terraform.tfvars
(cd envs/prod/app && terraform apply)
```

Create the first administrator:

```bash
gcloud container clusters get-credentials dspace-prod --region us-west3
kubectl -n dspace exec -it deploy/dspace-backend -c dspace -- \
  /dspace/bin/dspace create-administrator -e you@example.edu -f First -l Last -c en
```

It prompts for a password. Then load publications from GeoInfo (next section), which creates
the communities and collections too.

## Seeding from GeoInfo

`scripts/seed_dspace.py` loads NMBGMR publications from [GeoInfo](https://geoinfo.nmt.edu/publications/)
the way invenio-infra loads them into Invenio. It doesn't parse GeoInfo itself: it imports
invenio-infra's `scripts/seed_geoinfo.py` at a pinned commit (downloaded once, checksum
checked), so both sites get the same titles, authors, abstracts, DOIs, counties, quadrangles,
map footprints and source corrections. It then writes them through the DSpace REST API as an
administrator (DSpace has no personal access tokens, so it logs in with e-mail and password).

What it creates (once; re-runs find them by name):

```
New Mexico Bureau of Geology and Mineral Resources     community, NMBGMR logo
  Reports and Bulletins                                Open-file Reports, Bulletins, Circulars, Memoirs, Argon Reports
  Geologic and Resource Maps                           Geologic Maps, Open-file Geologic Maps, Resource Maps
  Water Resources                                      Hydrologic Reports, Groundwater Reports, Hydrogeologic Sheets
  Journals and Magazines                               New Mexico Geology, Lite Geology, Earth Matters, Isochron/West
  Guidebooks                                           Scenic Trips, Decision-Makers Field Guides
  New Mexico Mineral Symposium                         Symposium Abstracts, Program and Abstracts Volumes
  Topics                                               Hydrogeology & Water Resources, Petroleum & Energy,
                                                       Mining & Mineral Resources, Geologic Mapping & Stratigraphy, Geothermal
```

Each publication is an item in its series' collection, mapped into the topic collections its
title and abstract match (Invenio's topic keywords), with up to 5 files (`--max-files`, each up
to `--max-file-mb` 250) in `ORIGINAL` and GeoInfo's cover in `THUMBNAIL`. Metadata:

| Field | From GeoInfo |
|---|---|
| `dc.title` | title plus "(Open-file Report 615)"; journal articles keep their own title |
| `dc.contributor.author` / `.editor` / `.other` | byline (editors marked), volume authors, co-publishers |
| `dc.date.issued`, `dc.publisher`, `dc.type`, `dc.language.iso` | year (left out when GeoInfo has none), the Bureau, Technical Report / Book / Map / Article / Other, `en` |
| `dc.description.abstract` | abstract, or a description generated from the catalog data |
| `dc.relation.ispartofseries` | `Open-file Report;615` |
| `dc.identifier.other` | the GeoInfo page (what re-runs match on) |
| `dc.identifier.doi`, `.isbn`, `.issn` | Bureau DOI as `https://doi.org/...`, ISBNs, journal ISSN |
| `oaire.citation.*`, `dc.relation.ispartof` | journal title, volume, issue, pages |
| `dc.relation.replaces` / `.isreplacedby` / `.ispartof` / `.uri` | supersedes, superseded by, volume sets, companions and Data Repository datasets |
| `dc.subject` | New Mexico, Geology, the series, counties, topics |
| `dc.coverage.spatial`, `dcterms.spatial` | counties and quadrangles; the map footprint as WKT |
| `dc.description`, `.tableofcontents`, `.sponsorship`, `dc.format.extent` | series notes, GIS notes, contents, STATEMAP funding, pages and scale |
| `dc.rights`, `dc.rights.uri` | In Copyright - Educational Use Permitted (rightsstatements.org), as in Invenio |
| `nmbgmr.series`, `nmbgmr.county` | series name and counties, for the search facets (Invenio's `nmbgmr:series`, `nmbgmr:counties`). The script creates the `nmbgmr` schema |

A lettered volume gets only its own files: GeoInfo's page for Open-file Report 444H lists
444A to 444E's files too, and the script drops files named for another letter of the same
number.

A field missing from the instance's metadata registry is left out with a warning. Not done
yet, compared with Invenio: the Data Repository datasets as items of their own (they are
links), the photo archive and the bibliography, and the data-services records.

From Cloud Shell, after creating the administrator:

```bash
cd dspace-infra
python3 scripts/seed_dspace.py --series ofr --count 3 --dry-run      # preview; writes nothing
export DSPACE_URL=$(cd envs/prod/app && terraform output -raw url)
export DSPACE_EMAIL=you@example.edu                                  # the administrator
printf "DSpace password: "; read -rs DSPACE_PASSWORD; echo; export DSPACE_PASSWORD   # bash and zsh
gcloud container clusters get-credentials dspace-prod --region us-west3   # once, for kubectl
scripts/run_seed_job.sh                                              # 10 per series, in the cluster
kubectl -n dspace logs -f job/geoinfo-seed
```

Thumbnails (for items without a GeoInfo cover) and the text for full-text search come
from DSpace's `filter-media`, which the backend pod's `jobs` container runs every hour. To
get them right after a seed instead of waiting:

```bash
kubectl -n dspace exec deploy/dspace-backend -c jobs -- /dspace/bin/dspace filter-media
kubectl -n dspace logs deploy/dspace-backend -c jobs     # the scheduled runs
```

`python3 scripts/seed_dspace.py ...` with the same variables runs it from Cloud Shell instead
(fine for a few items; the Job keeps going if the tab closes). Re-running never duplicates an
item; one imported without its files gets them on the next run.

| Option | What it does |
|---|---|
| `--series ofr,gm,...` / `--numbers 48,615` | limit to series / specific numbers (seed_geoinfo.py's series keys) |
| `--count N` | evenly spaced sample of N per series (default 10; `--count 10000` for everything) |
| `--update` | rewrite the metadata this script manages on items imported earlier; handles, dates and provenance stay |
| `--structure-only` | create the communities and collections and map imported items into topics; no GeoInfo crawl |
| `--no-files`, `--max-files 5`, `--max-file-mb 250` | metadata only / cap files per item / skip larger files |
| `--dry-run` | print the metadata; needs no DSpace |

Tests (a fake DSpace REST API; GeoInfo stubbed): `python3 -m unittest discover -s scripts/tests`.
To move to a newer GeoInfo parser, change `INVENIO_INFRA_COMMIT` and `PARSER_SHA256` in the
script.

Tear down (stop the bill), from the repository root. The platform goes only if the app
destroy succeeded:

```bash
(cd envs/prod/app && terraform destroy) && (cd envs/prod/platform && terraform destroy)
```

Only destroy the platform of a test deploy (`deletion_protection = false`). With deletion
protection on, `terraform destroy` still removes the database password and its secret from
state and Secret Manager (and abandons the database and user) before it stops at the
protected instance, leaving a deployment that a plain apply can't put back. In production,
never run it.

The `dspace-retain` disks survive the destroy; delete them in Compute Engine → Disks when
you're sure.

## Search facets

The search page offers Invenio's facets first: Series, County, Year and Type, then DSpace's
Author, Subject, Has files and Access. They are set in
`envs/prod/app/config/nmbgmr-discovery.xml`, which replaces DSpace's stock
`defaultConfiguration` (the file says how). Series and County read `nmbgmr.series` and
`nmbgmr.county`. Items seeded before those fields existed get them with `--update`, which
also reindexes each item it rewrites:

```bash
scripts/run_seed_job.sh --update --no-files    # same sample as before; add --count 10000 for all
```

After changing the facet file, reindex everything (a few minutes for a few thousand items):

```bash
kubectl -n dspace exec deploy/dspace-backend -c dspace -- /dspace/bin/dspace index-discovery -b
```

## Upgrading DSpace

Change `backend_image` and `solr_image` in `envs/prod/app` (variables or tfvars), and
`DSPACE_ANGULAR_VERSION` in `ui/Dockerfile` (or `frontend_image`, if you run the stock UI), and
merge. The backend's init container runs `dspace database migrate` before the new
version starts, and Solr copies the new release's core configuration on start. Read the
[release notes](https://wiki.lyrasis.org/display/DSDOC10x/Upgrading+DSpace) first: some
upgrades also need a full reindex (`kubectl -n dspace exec deploy/dspace-backend -c dspace --
/dspace/bin/dspace index-discovery -b`). Compare `envs/prod/app/config/nmbgmr-discovery.xml`
with the new release's `defaultConfiguration` in `dspace/config/spring/api/discovery.xml` and
carry the NMBGMR lines over.

## Cost

A rough estimate at list prices, before egress and bot traffic: about $250 to $400 a month.
The largest parts are Cloud SQL (`db-custom-2-7680`), the GKE pods (about 2.25 vCPU and 7 GiB
requested in total), the Autopilot cluster fee if the billing account's free cluster is
already used, about 270 GiB of persistent disk, and the load balancer. Check against the
billing report after the first month.

## Not done yet

- The rest of what invenio-infra imports: Data Repository datasets as items, the photo
  archive, the bibliography and the data-services records (see Seeding from GeoInfo).
- Outgoing mail is off until `mail_server` is set (`envs/prod/app/mail.tf`), as on the
  Invenio site. With it on, the jobs container also sends the daily subscription e-mails.
- DOI registration with DataCite. Neither site mints DOIs: the Bureau registers them
  (10.58799) outside both, and the seeder stores them in `dc.identifier.doi`, which DSpace
  already puts in Google Scholar's `citation_doi` tag and OAI-PMH. DSpace's DataCite provider
  is there if minting moves into the repository.
- Bot defense beyond what the Invenio site has today: Cloud Armor, rate limits and budget
  alerts, as in section 9 of the invenio-infra white paper. Needed before the site is public.
  What is in place: the UI's stock robots.txt (search and admin pages off limits, sitemaps
  listed), server-side rendering that skips search and browse pages and caches pages for
  bots (dspace-angular's defaults since 7.6.3), and statistics that don't record crawlers.
- Backups of the assetstore disk (snapshot schedule) and a tested restore.
