# Global external Application Load Balancer via the GKE Gateway controller, using the static
# IP and Certificate Manager map from the platform stack. One hostname: /server goes to the
# REST API, everything else to the Angular UI.

resource "kubernetes_manifest" "gateway" {
  manifest = {
    apiVersion = "gateway.networking.k8s.io/v1"
    kind       = "Gateway"
    metadata = {
      name      = "dspace"
      namespace = kubernetes_namespace_v1.dspace.metadata[0].name
      annotations = {
        "networking.gke.io/certmap" = local.platform.certificate_map_name
      }
    }
    spec = {
      gatewayClassName = "gke-l7-global-external-managed"
      addresses = [{
        type  = "NamedAddress"
        value = local.platform.ingress_ip_name
      }]
      listeners = [
        {
          name     = "https"
          protocol = "HTTPS"
          port     = 443
        },
        {
          name     = "http"
          protocol = "HTTP"
          port     = 80
        },
      ]
    }
  }
}

resource "kubernetes_manifest" "route_https" {
  manifest = {
    apiVersion = "gateway.networking.k8s.io/v1"
    kind       = "HTTPRoute"
    metadata = {
      name      = "dspace"
      namespace = kubernetes_namespace_v1.dspace.metadata[0].name
    }
    spec = {
      parentRefs = [{ name = "dspace", sectionName = "https" }]
      hostnames  = [local.platform.hostname]
      rules = [
        {
          matches     = [{ path = { type = "PathPrefix", value = "/server" } }]
          backendRefs = [{ name = kubernetes_service_v1.backend.metadata[0].name, port = 8080 }]
        },
        {
          backendRefs = [{ name = kubernetes_service_v1.frontend.metadata[0].name, port = 4000 }]
        },
      ]
    }
  }

  depends_on = [kubernetes_manifest.gateway]
}

resource "kubernetes_manifest" "route_http_redirect" {
  manifest = {
    apiVersion = "gateway.networking.k8s.io/v1"
    kind       = "HTTPRoute"
    metadata = {
      name      = "dspace-http-redirect"
      namespace = kubernetes_namespace_v1.dspace.metadata[0].name
    }
    spec = {
      parentRefs = [{ name = "dspace", sectionName = "http" }]
      hostnames  = [local.platform.hostname]
      rules = [{
        filters = [{
          type = "RequestRedirect"
          requestRedirect = {
            scheme     = "https"
            statusCode = 301
          }
        }]
      }]
    }
  }

  depends_on = [kubernetes_manifest.gateway]
}

# The load balancer's default health check asks for "/" on the serving port; neither service
# answers that cheaply, so point each at a path that does.
locals {
  health_checks = {
    (kubernetes_service_v1.backend.metadata[0].name)  = { path = "/server/api", port = 8080 }
    (kubernetes_service_v1.frontend.metadata[0].name) = { path = "/robots.txt", port = 4000 }
  }
}

resource "kubernetes_manifest" "healthcheck" {
  for_each = local.health_checks

  manifest = {
    apiVersion = "networking.gke.io/v1"
    kind       = "HealthCheckPolicy"
    metadata = {
      name      = each.key
      namespace = kubernetes_namespace_v1.dspace.metadata[0].name
    }
    spec = {
      default = {
        config = {
          type = "HTTP"
          httpHealthCheck = {
            requestPath       = each.value.path
            portSpecification = "USE_FIXED_PORT"
            port              = each.value.port
          }
        }
      }
      targetRef = {
        group = ""
        kind  = "Service"
        name  = each.key
      }
    }
  }
}

# The load balancer gives a request 30 s by default, too short for uploading a large GIS
# package through the REST API.
resource "kubernetes_manifest" "backend_timeout" {
  manifest = {
    apiVersion = "networking.gke.io/v1"
    kind       = "GCPBackendPolicy"
    metadata = {
      name      = kubernetes_service_v1.backend.metadata[0].name
      namespace = kubernetes_namespace_v1.dspace.metadata[0].name
    }
    spec = {
      default = {
        timeoutSec = var.upload_timeout_sec
      }
      targetRef = {
        group = ""
        kind  = "Service"
        name  = kubernetes_service_v1.backend.metadata[0].name
      }
    }
  }
}
