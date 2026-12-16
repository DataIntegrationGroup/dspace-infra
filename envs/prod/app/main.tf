# DSpace 10 on GKE Autopilot: three workloads from the upstream images, no Helm chart.
#
#   dspace-frontend  Angular UI (server-side rendered, Node)        port 4000   /
#   dspace-backend   REST API, OAI-PMH, Handle (Spring Boot)        port 8080   /server
#   dspace-solr      Search, statistics, OAI and authority cores   port 8983   in-cluster only
#
# PostgreSQL is Cloud SQL (platform stack). Uploaded files (the assetstore) live on a
# persistent disk mounted into the backend, so the backend runs as a single replica.

locals {
  # Autopilot gives every container without an ephemeral-storage request 1Gi, and rejects a
  # pod whose containers ask for more than 10Gi together. Saying 1Gi explicitly keeps that sum
  # visible here (the backend's uploads disk plus 1Gi for the jobs container must stay within
  # 10Gi) and stops every plan from trying to remove the values Autopilot filled in.
  small_disk = { "ephemeral-storage" = "1Gi" }

  url         = "https://${local.platform.hostname}"
  backend_url = "${local.url}/server"

  # In-cluster address of the REST API. The UI's server-side rendering and DSpace's own
  # links to itself use it instead of going out and back in through the load balancer.
  backend_ssr_url = "http://dspace-backend.${var.namespace}.svc.cluster.local:8080/server"

  labels = { "app.kubernetes.io/part-of" = "dspace" }

  # The NMBGMR UI image (bootstrap/images.tf, scripts/build_ui_image.sh) once one is built,
  # otherwise the stock upstream image.
  frontend_image = (
    var.ui_image_tag != ""
    ? "${local.platform.region}-docker.pkg.dev/${local.platform.project_id}/dspace/dspace-angular-nmbgmr:${var.ui_image_tag}"
    : var.frontend_image
  )

  # dspace.cfg settings as environment variables: "." is __P__ and "-" is __D__
  # (https://github.com/DSpace/DSpace/blob/main/dspace/config/config-definition.xml).
  backend_env = merge(local.auth_env, local.mail_env, {
    dspace__P__dir                    = "/dspace"
    dspace__P__name                   = var.site_name
    dspace__P__server__P__url         = local.backend_url
    dspace__P__server__P__ssr__P__url = local.backend_ssr_url
    dspace__P__ui__P__url             = local.url
    mail__P__admin                    = var.admin_email
    db__P__url                        = "jdbc:postgresql://${local.platform.db_host}:5432/${local.platform.db_name}"
    db__P__username                   = local.platform.db_user
    solr__P__server                   = "http://dspace-solr.${var.namespace}.svc.cluster.local:8983/solr"
    # Requests reach the backend from Google's front ends (the load balancer health checks
    # and proxies come from these ranges) and from the UI pods. Trusting them lets DSpace
    # read the client's address from X-Forwarded-For, for statistics and IP-based access.
    proxies__P__trusted__P__ipranges = "35.191.0.0/16,130.211.0.0/22,${local.platform.pods_cidr}"
    LOGGING_CONFIG                   = "/dspace/config/log4j2-container.xml"
    # Don't record views and downloads by crawlers (DSpace's spider lists and user agents),
    # as Invenio drops COUNTER robots. Keeps the statistics core small under bot traffic.
    usage__D__statistics__P__logBots = "false"
    # Spring caps uploads at 512 MB by default; GIS packages are larger. The request cap
    # needs headroom over the file cap for the multipart headers and form fields.
    SPRING_SERVLET_MULTIPART_MAXFILESIZE    = var.max_upload_size
    SPRING_SERVLET_MULTIPART_MAXREQUESTSIZE = var.max_request_size
    # The image starts with "java -jar", which reads JDK_JAVA_OPTIONS (not JAVA_OPTS).
    JDK_JAVA_OPTIONS = "-Xmx${var.backend_java_heap}"
  })
}

resource "kubernetes_namespace_v1" "dspace" {
  metadata {
    name = var.namespace
  }
}

# Disks that outlive an accidental `terraform destroy` or a deleted claim: Retain keeps the
# Compute Engine disk, so the files and indexes can be re-attached.
resource "kubernetes_storage_class_v1" "retain" {
  metadata {
    name = "dspace-retain"
  }
  storage_provisioner    = "pd.csi.storage.gke.io"
  reclaim_policy         = "Retain"
  volume_binding_mode    = "WaitForFirstConsumer"
  allow_volume_expansion = true
  parameters = {
    type = "pd-balanced"
  }
}

# DB password: Secret Manager (written by the platform stack) -> Kubernetes Secret.
data "google_secret_manager_secret_version" "db_password" {
  secret = local.platform.db_password_secret_id
}

resource "kubernetes_secret_v1" "db" {
  metadata {
    name      = "dspace-db"
    namespace = kubernetes_namespace_v1.dspace.metadata[0].name
  }

  data = {
    password = data.google_secret_manager_secret_version.db_password.secret_data
  }
}

# ------------------------------------------------------------------------------------ Solr

resource "kubernetes_service_v1" "solr" {
  metadata {
    name      = "dspace-solr"
    namespace = kubernetes_namespace_v1.dspace.metadata[0].name
    labels    = local.labels
  }
  spec {
    selector = { app = "dspace-solr" }
    port {
      name = "http"
      port = 8983
    }
  }
}

resource "kubernetes_stateful_set_v1" "solr" {
  metadata {
    name      = "dspace-solr"
    namespace = kubernetes_namespace_v1.dspace.metadata[0].name
    labels    = local.labels
  }

  spec {
    service_name = kubernetes_service_v1.solr.metadata[0].name
    replicas     = 1

    selector {
      match_labels = { app = "dspace-solr" }
    }

    template {
      metadata {
        labels = merge(local.labels, { app = "dspace-solr" })
      }

      spec {
        container {
          name  = "solr"
          image = var.solr_image

          # Same start-up as upstream docker-compose.yml: create any missing core, copy the
          # release's configsets over the cores (so a new image brings its schema), then run
          # Solr as the solr user. Root is needed only to fix ownership of the volume.
          working_dir = "/var/solr/data"

          # The image ends with USER solr; docker-compose overrides it with user: root.
          security_context {
            run_as_user = 0
          }
          command = ["/bin/bash", "-c"]
          args = [<<-EOT
            set -e
            init-var-solr
            for core in authority oai search statistics qaevent suggestion audit; do
              precreate-core "$core" "/opt/solr/server/solr/configsets/$core"
              cp -r "/opt/solr/server/solr/configsets/$core/"* "$core"
            done
            chown -R solr:solr /var/solr
            exec runuser -u solr -- solr-foreground
          EOT
          ]

          env {
            name  = "SOLR_HEAP"
            value = "1g"
          }

          port {
            container_port = 8983
          }

          resources {
            requests = merge(var.solr_resources, local.small_disk)
            limits   = merge(var.solr_resources, local.small_disk)
          }

          readiness_probe {
            http_get {
              path = "/solr/search/admin/ping"
              port = 8983
            }
            initial_delay_seconds = 20
            period_seconds        = 10
          }

          volume_mount {
            name       = "data"
            mount_path = "/var/solr/data"
          }
        }
      }
    }

    volume_claim_template {
      metadata {
        name = "data"
      }
      spec {
        access_modes       = ["ReadWriteOnce"]
        storage_class_name = kubernetes_storage_class_v1.retain.metadata[0].name
        resources {
          requests = { storage = var.solr_size }
        }
      }
    }
  }

  timeouts {
    create = "15m"
    update = "15m"
  }
}

# --------------------------------------------------------------------------------- Backend

# DSpace configuration files kept in this repository (config/), mounted over or next to the
# image's. nmbgmr-discovery.xml: the search facets (Series, County, Year, Type).
resource "kubernetes_config_map_v1" "backend_config" {
  metadata {
    name      = "dspace-backend-config"
    namespace = kubernetes_namespace_v1.dspace.metadata[0].name
    labels    = local.labels
  }
  data = {
    "nmbgmr-discovery.xml" = file("${path.module}/config/nmbgmr-discovery.xml")
  }
}

resource "kubernetes_persistent_volume_claim_v1" "assetstore" {
  metadata {
    name      = "dspace-assetstore"
    namespace = kubernetes_namespace_v1.dspace.metadata[0].name
    labels    = local.labels
  }
  spec {
    access_modes       = ["ReadWriteOnce"]
    storage_class_name = kubernetes_storage_class_v1.retain.metadata[0].name
    resources {
      requests = { storage = var.assetstore_size }
    }
  }
  # The disk binds when the backend pod is scheduled (WaitForFirstConsumer).
  wait_until_bound = false
}

resource "kubernetes_service_v1" "backend" {
  metadata {
    name      = "dspace-backend"
    namespace = kubernetes_namespace_v1.dspace.metadata[0].name
    labels    = local.labels
  }
  spec {
    selector = { app = "dspace-backend" }
    port {
      name = "http"
      port = 8080
    }
  }
}

resource "kubernetes_deployment_v1" "backend" {
  metadata {
    name      = "dspace-backend"
    namespace = kubernetes_namespace_v1.dspace.metadata[0].name
    labels    = local.labels
  }

  spec {
    # One pod: the assetstore disk can be attached to one node at a time.
    replicas = 1
    strategy {
      type = "Recreate"
    }

    selector {
      match_labels = { app = "dspace-backend" }
    }

    template {
      metadata {
        labels = merge(local.labels, { app = "dspace-backend" })
        # Environment variables from a Secret are read at start only: restart the pod when
        # the DB password changes.
        annotations = {
          "checksum/db-password" = sha256(data.google_secret_manager_secret_version.db_password.secret_data)
          "checksum/authentik"   = sha256(join("", data.google_secret_manager_secret_version.authentik_client_secret[*].secret_data))
          "checksum/mail"        = sha256(join("", data.google_secret_manager_secret_version.mail_password[*].secret_data))
          # Files mounted with sub_path aren't updated in a running pod: restart on a change.
          "checksum/config" = sha256(jsonencode(kubernetes_config_map_v1.backend_config.data))
        }
      }

      spec {
        # Bring the database schema up to this release before the API starts. On the first
        # run this creates every table (and the pgcrypto extension).
        init_container {
          name    = "migrate"
          image   = var.backend_image
          command = ["/dspace/bin/dspace", "database", "migrate"]

          dynamic "env" {
            for_each = local.backend_env
            content {
              name  = env.key
              value = env.value
            }
          }
          env {
            name = "db__P__password"
            value_from {
              secret_key_ref {
                name = kubernetes_secret_v1.db.metadata[0].name
                key  = "password"
              }
            }
          }

          resources {
            requests = merge(var.backend_resources, local.small_disk)
            limits   = merge(var.backend_resources, local.small_disk)
          }

          volume_mount {
            name       = "assetstore"
            mount_path = "/dspace/assetstore"
          }
        }

        container {
          name  = "dspace"
          image = var.backend_image

          dynamic "env" {
            for_each = local.backend_env
            content {
              name  = env.key
              value = env.value
            }
          }
          env {
            name = "db__P__password"
            value_from {
              secret_key_ref {
                name = kubernetes_secret_v1.db.metadata[0].name
                key  = "password"
              }
            }
          }

          # The SMTP password (mail.tf), when there is one.
          dynamic "env" {
            for_each = kubernetes_secret_v1.mail
            content {
              name = "mail__P__server__P__password"
              value_from {
                secret_key_ref {
                  name = env.value.metadata[0].name
                  key  = "password"
                }
              }
            }
          }

          # The Authentik client secret (authentik.tf), when the login is on.
          dynamic "env" {
            for_each = kubernetes_secret_v1.authentik
            content {
              name = "authentication__D__oidc__P__client__D__secret"
              value_from {
                secret_key_ref {
                  name = env.value.metadata[0].name
                  key  = "client_secret"
                }
              }
            }
          }

          port {
            container_port = 8080
          }

          # Uploads are buffered on the container's disk (Tomcat's temp dir and DSpace's
          # upload.temp.dir) before they reach the assetstore. Autopilot's default ephemeral
          # storage is too small for a large GIS package.
          resources {
            requests = merge(var.backend_resources, { "ephemeral-storage" = var.backend_ephemeral_storage })
            limits   = merge(var.backend_resources, { "ephemeral-storage" = var.backend_ephemeral_storage })
          }

          # Spring Boot takes a minute or two to start; give it up to 10 minutes.
          startup_probe {
            http_get {
              path = "/server/api"
              port = 8080
            }
            period_seconds    = 10
            failure_threshold = 60
          }

          readiness_probe {
            http_get {
              path = "/server/api"
              port = 8080
            }
            period_seconds = 15
          }

          volume_mount {
            name       = "assetstore"
            mount_path = "/dspace/assetstore"
          }
          # The search facets (config/nmbgmr-discovery.xml).
          volume_mount {
            name       = "config"
            mount_path = "/dspace/config/spring/api/nmbgmr-discovery.xml"
            sub_path   = "nmbgmr-discovery.xml"
            read_only  = true
          }
        }

        # Scheduled tasks that read or write the assetstore. They can't be CronJobs: the disk
        # is ReadWriteOnce and already attached to this pod. A container of their own (not
        # `kubectl exec` into the API's) keeps their memory apart from Tomcat's, so a large
        # PDF can't get the API killed. Invenio runs its equivalents in Celery beat.
        #   filter-media  thumbnails (PDF first page) and text for full-text search, for
        #                 files that don't have them yet; cheap when there's nothing new
        #   cleanup       removes the files of deleted bitstreams from the disk
        #   subscription-send  daily e-mail of new items to subscribers, when mail is on
        # Sitemaps and the Solr/database resync are already scheduled inside the API
        # (sitemap.cron, solr-database-resync.cron in dspace.cfg).
        # Logs: kubectl -n dspace logs deploy/dspace-backend -c jobs
        container {
          name    = "jobs"
          image   = var.backend_image
          command = ["/bin/bash", "-c"]
          args = [<<-EOT
            set -u
            run() {
              echo "$(date -u +%FT%TZ) start: $*"
              /dspace/bin/dspace "$@"
              rc=$?
              echo "$(date -u +%FT%TZ) $1 exited $rc"
            }
            # Let the API finish starting (Hibernate and Solr warm-up) before the first run.
            sleep 600
            n=0
            while true; do
              run filter-media
              if [ $((n % CLEANUP_EVERY)) -eq 0 ]; then run cleanup; fi
              if [ "$SUBSCRIPTIONS_EVERY" -gt 0 ] && [ $((n % SUBSCRIPTIONS_EVERY)) -eq 0 ]; then
                run subscription-send -f D
              fi
              n=$((n + 1))
              sleep $((INTERVAL_MINUTES * 60))
            done
          EOT
          ]

          dynamic "env" {
            # The CLI reads JAVA_OPTS. Clear the API's JDK_JAVA_OPTIONS (its 2 GB heap).
            for_each = merge(local.backend_env, {
              JDK_JAVA_OPTIONS = ""
              JAVA_OPTS        = "-Xmx${var.jobs_java_heap} -Dfile.encoding=UTF-8"
              INTERVAL_MINUTES = tostring(var.media_filter_interval_minutes)
              CLEANUP_EVERY    = tostring(ceil(var.cleanup_interval_days * 24 * 60 / var.media_filter_interval_minutes))
              # Daily; 0 skips it (no mail to send it with).
              SUBSCRIPTIONS_EVERY = local.mail_enabled ? tostring(ceil(24 * 60 / var.media_filter_interval_minutes)) : "0"
            })
            content {
              name  = env.key
              value = env.value
            }
          }
          env {
            name = "db__P__password"
            value_from {
              secret_key_ref {
                name = kubernetes_secret_v1.db.metadata[0].name
                key  = "password"
              }
            }
          }

          dynamic "env" {
            for_each = kubernetes_secret_v1.mail
            content {
              name = "mail__P__server__P__password"
              value_from {
                secret_key_ref {
                  name = env.value.metadata[0].name
                  key  = "password"
                }
              }
            }
          }

          resources {
            requests = merge(var.jobs_resources, local.small_disk)
            limits   = merge(var.jobs_resources, local.small_disk)
          }

          volume_mount {
            name       = "assetstore"
            mount_path = "/dspace/assetstore"
          }
          # The search facets: filter-media reindexes the items it changes.
          volume_mount {
            name       = "config"
            mount_path = "/dspace/config/spring/api/nmbgmr-discovery.xml"
            sub_path   = "nmbgmr-discovery.xml"
            read_only  = true
          }
        }

        volume {
          name = "assetstore"
          persistent_volume_claim {
            claim_name = kubernetes_persistent_volume_claim_v1.assetstore.metadata[0].name
          }
        }
        volume {
          name = "config"
          config_map {
            name = kubernetes_config_map_v1.backend_config.metadata[0].name
          }
        }
      }
    }
  }

  timeouts {
    create = "20m"
    update = "20m"
  }

  depends_on = [kubernetes_stateful_set_v1.solr]
}

# -------------------------------------------------------------------------------- Frontend

resource "kubernetes_service_v1" "frontend" {
  metadata {
    name      = "dspace-frontend"
    namespace = kubernetes_namespace_v1.dspace.metadata[0].name
    labels    = local.labels
  }
  spec {
    selector = { app = "dspace-frontend" }
    port {
      name = "http"
      port = 4000
    }
  }
}

resource "kubernetes_deployment_v1" "frontend" {
  metadata {
    name      = "dspace-frontend"
    namespace = kubernetes_namespace_v1.dspace.metadata[0].name
    labels    = local.labels
  }

  spec {
    replicas = 1

    selector {
      match_labels = { app = "dspace-frontend" }
    }

    template {
      metadata {
        labels = merge(local.labels, { app = "dspace-frontend" })
      }

      spec {
        container {
          name  = "angular"
          image = local.frontend_image

          # The image starts PM2 with one worker per node CPU, not per pod CPU, and they
          # share the pod's memory. One Node process fits the pod's budget.
          command = ["node", "dist/server/main.js"]

          # The browser reaches the API at https://<hostname>/server; server-side rendering
          # uses the in-cluster address.
          env {
            name  = "DSPACE_UI_SSL"
            value = "false"
          }
          env {
            name  = "DSPACE_UI_HOST"
            value = "0.0.0.0"
          }
          env {
            name  = "DSPACE_UI_PORT"
            value = "4000"
          }
          env {
            name  = "DSPACE_UI_NAMESPACE"
            value = "/"
          }
          env {
            name  = "DSPACE_UI_BASEURL"
            value = local.url
          }
          env {
            name  = "DSPACE_REST_SSL"
            value = "true"
          }
          env {
            name  = "DSPACE_REST_HOST"
            value = local.platform.hostname
          }
          env {
            name  = "DSPACE_REST_PORT"
            value = "443"
          }
          env {
            name  = "DSPACE_REST_NAMESPACE"
            value = "/server"
          }
          env {
            name  = "DSPACE_REST_SSRBASEURL"
            value = local.backend_ssr_url
          }

          port {
            container_port = 4000
          }

          resources {
            requests = merge(var.frontend_resources, local.small_disk)
            limits   = merge(var.frontend_resources, local.small_disk)
          }

          readiness_probe {
            tcp_socket {
              port = 4000
            }
            initial_delay_seconds = 10
            period_seconds        = 15
          }
        }
      }
    }
  }

  timeouts {
    create = "15m"
    update = "15m"
  }

  depends_on = [kubernetes_deployment_v1.backend]
}

# ------------------------------------------------------------------------------- Scheduled

# OAI-PMH serves from its own Solr core, which DSpace fills only when `dspace oai import`
# runs. It reads the database and Solr, not the assetstore, so it can run in its own pod.
resource "kubernetes_cron_job_v1" "oai_import" {
  metadata {
    name      = "dspace-oai-import"
    namespace = kubernetes_namespace_v1.dspace.metadata[0].name
    labels    = local.labels
  }

  spec {
    schedule                      = var.oai_import_schedule
    concurrency_policy            = "Forbid"
    successful_jobs_history_limit = 1
    failed_jobs_history_limit     = 3

    job_template {
      metadata {
        labels = local.labels
      }
      spec {
        backoff_limit = 1
        template {
          metadata {
            labels = local.labels
          }
          spec {
            restart_policy = "Never"
            container {
              name    = "oai-import"
              image   = var.backend_image
              command = ["/dspace/bin/dspace", "oai", "import"]

              dynamic "env" {
                for_each = local.backend_env
                content {
                  name  = env.key
                  value = env.value
                }
              }
              env {
                name = "db__P__password"
                value_from {
                  secret_key_ref {
                    name = kubernetes_secret_v1.db.metadata[0].name
                    key  = "password"
                  }
                }
              }

              resources {
                requests = merge(var.backend_resources, local.small_disk)
                limits   = merge(var.backend_resources, local.small_disk)
              }
            }
          }
        }
      }
    }
  }
}
