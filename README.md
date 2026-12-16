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
| Solr (`dspace/dspace-solr`) | GKE Autopilot StatefulSet, 1 pod, persistent disk |
| PostgreSQL | Cloud SQL for PostgreSQL 16, private IP, point-in-time recovery |
| Uploaded files (assetstore) | Persistent disk (`pd-balanced`, 250 GiB by default) mounted in the backend |
| HTTPS | GKE Gateway → global external Application LB, Certificate Manager managed cert, static IP |
| Secrets | Secret Manager (DB password) → Kubernetes Secret |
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
ui/                   The NMBGMR UI image: dspace-angular theme, config, Cloud Build (ui/README.md)
scripts/
  build_ui_image.sh   build ui/ in Cloud Build, push to Artifact Registry, print the tag
  check.sh            the one verification command (fmt, validate, tflint); CI runs the same
  ci_tfvars.sh        push/pull the gitignored tfvars to/from Secret Manager, where CI reads them
  ci_plan.sh          terraform plan for the CI workflows
docs/ci.md            CI/CD: workflows, GitHub and GCP setup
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

It prompts for a password. Then log in at the site URL and create the top-level community
and collections (for example one collection per GeoInfo series).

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

## Upgrading DSpace

Change `backend_image` and `solr_image` in `envs/prod/app` (variables or tfvars), and
`DSPACE_ANGULAR_VERSION` in `ui/Dockerfile` (or `frontend_image`, if you run the stock UI), and
merge. The backend's init container runs `dspace database migrate` before the new
version starts, and Solr copies the new release's core configuration on start. Read the
[release notes](https://wiki.lyrasis.org/display/DSDOC10x/Upgrading+DSpace) first: some
upgrades also need a full reindex (`kubectl -n dspace exec deploy/dspace-backend -c dspace --
/dspace/bin/dspace index-discovery -b`).

## Cost

A rough estimate at list prices, before egress and bot traffic: about $250 to $400 a month.
The largest parts are Cloud SQL (`db-custom-2-7680`), the GKE pods (about 2 vCPU and 6 GiB
requested in total), the Autopilot cluster fee if the billing account's free cluster is
already used, about 270 GiB of persistent disk, and the load balancer. Check against the
billing report after the first month.

## Not done yet

- Loading GeoInfo's publications. DSpace imports in bulk from Simple Archive Format
  (`dspace import`) or CSV (batch metadata editing); the cleanup rules in invenio-infra's
  GeoInfo importer apply here too.
- Outgoing mail. `mail.admin` is set, but no SMTP server is, so password resets,
  registration and submission notices aren't delivered. Set `mail.server` and friends
  (credentials through Secret Manager) once there's a relay to use.
- Scheduled tasks other than the OAI import: `filter-media` (thumbnails and full-text
  extraction for search), subscription e-mails and `cleanup`. `filter-media` needs the
  assetstore disk, so it has to run in the backend pod (for example `kubectl exec`) until
  files move to object storage.
- Login through Authentik (DSpace supports OpenID Connect).
- DOI registration with DataCite (DSpace has a DataCite DOI provider).
- Bot defense: Cloud Armor, rate limits and budget alerts, as in section 9 of the invenio-infra
  white paper. Needed before the site is public.
- Backups of the assetstore disk (snapshot schedule) and a tested restore.
