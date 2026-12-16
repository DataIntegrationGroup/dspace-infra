#!/usr/bin/env bash
# Build the NMBGMR DSpace UI image (ui/) with Cloud Build and push it to Artifact Registry.
# Prints the tag to put in envs/prod/app/terraform.tfvars (ui_image_tag).
#
# Usage:  scripts/build_ui_image.sh            # tag = <UTC date>-<git sha>[-dirty]
#         TAG=my-tag scripts/build_ui_image.sh
#
# Needs: gcloud (logged in, project set or PROJECT_ID exported) and an applied bootstrap
# (bootstrap/images.tf creates the repository, build service account and source bucket).
set -euo pipefail
cd "$(dirname "$0")/.."

PROJECT=${PROJECT_ID:-$(gcloud config get-value project 2>/dev/null)}
REGION=${REGION:-us-west3}
[ -n "$PROJECT" ] || { echo "Set PROJECT_ID or run: gcloud config set project <id>" >&2; exit 1; }

# Fixed names from bootstrap/images.tf
REPO="${REGION}-docker.pkg.dev/${PROJECT}/dspace"
SA="dspace-image-builder@${PROJECT}.iam.gserviceaccount.com"
SOURCE_BUCKET="${PROJECT}-dspace-build-source"
IMAGE="${REPO}/dspace-angular-nmbgmr"

if [ -z "${TAG:-}" ]; then
  TAG="$(date -u +%Y%m%d-%H%M)-$(git rev-parse --short HEAD)"
  git diff --quiet HEAD -- ui || TAG="${TAG}-dirty"
fi

echo "Building ${IMAGE}:${TAG} in project ${PROJECT} (takes ~15-20 minutes)..."
gcloud builds submit ui \
  --project "$PROJECT" \
  --region "$REGION" \
  --config ui/cloudbuild.yaml \
  --gcs-source-staging-dir "gs://${SOURCE_BUCKET}/source" \
  --service-account "projects/${PROJECT}/serviceAccounts/${SA}" \
  --substitutions "_IMAGE=${IMAGE},_TAG=${TAG}"

echo
echo "Built ${IMAGE}:${TAG}"
echo "Set this in envs/prod/app/terraform.tfvars, then terraform apply:"
echo "  ui_image_tag = \"${TAG}\""
