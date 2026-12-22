locals {
  # Release com o mesmo nome do chart: os recursos ficam "almoxarifado-api", "almoxarifado-postgres"...
  release       = "almoxarifado"
  host_banco    = "${local.release}-postgres"
  usuario_banco = "almox"
  nome_banco    = "almox"
}

resource "kubernetes_namespace_v1" "app" {
  metadata {
    name = var.namespace
    labels = merge(var.label_acesso, {
      # Pod Security Admission: pods com root, privilégios ou sem seccomp são recusados
      "pod-security.kubernetes.io/enforce" = "restricted"
      "pod-security.kubernetes.io/warn"    = "restricted"
    })
  }
}

# Teto do namespace: um HPA descontrolado, um vazamento de memória ou um job travado
# esbarram aqui antes de consumir o cluster inteiro. Com cota de limits, todo container
# precisa declarar resources; o LimitRange dá um padrão para quem esquecer.
resource "kubernetes_resource_quota_v1" "app" {
  metadata {
    name      = "${local.release}-cota"
    namespace = kubernetes_namespace_v1.app.metadata[0].name
  }
  spec {
    hard = {
      "requests.cpu"           = var.cota.cpu_requests
      "requests.memory"        = var.cota.memoria_requests
      "limits.cpu"             = var.cota.cpu_limits
      "limits.memory"          = var.cota.memoria_limits
      pods                     = tostring(var.cota.pods)
      persistentvolumeclaims   = tostring(var.cota.volumes)
      "requests.storage"       = var.cota.armazenamento
      "services.loadbalancers" = "0"
      "services.nodeports"     = "0"
    }
  }
}

resource "kubernetes_limit_range_v1" "app" {
  metadata {
    name      = "${local.release}-limites"
    namespace = kubernetes_namespace_v1.app.metadata[0].name
  }
  spec {
    limit {
      type            = "Container"
      default_request = { cpu = "50m", memory = "64Mi" }
      default         = { cpu = "250m", memory = "256Mi" }
      max             = { cpu = "2", memory = "2Gi" }
    }
    limit {
      type = "PersistentVolumeClaim"
      min  = { storage = "100Mi" }
      max  = { storage = "100Gi" }
    }
  }
}

# Volume dos backups, separado do volume do banco e fora do release Helm: um helm uninstall
# (ou um disco do banco corrompido) não leva os dumps junto
resource "kubernetes_persistent_volume_claim_v1" "backups" {
  count = var.backup.ativo ? 1 : 0

  metadata {
    name      = "${local.release}-backups"
    namespace = kubernetes_namespace_v1.app.metadata[0].name
    labels = {
      "app.kubernetes.io/instance"  = local.release
      "app.kubernetes.io/component" = "backup"
    }
  }
  spec {
    access_modes = ["ReadWriteOnce"]
    resources {
      requests = { storage = var.backup.tamanho }
    }
  }
  # Com StorageClass WaitForFirstConsumer o volume só é criado quando o primeiro job rodar
  wait_until_bound = false

  depends_on = [kubernetes_resource_quota_v1.app, kubernetes_limit_range_v1.app]
}

# Os segredos nascem aqui e vão direto para um Secret: nunca passam pelo Git nem pelos values
resource "random_password" "banco" {
  length  = 32
  special = false
}

resource "random_password" "jwt" {
  length  = 64
  special = false
}

resource "kubernetes_secret_v1" "app" {
  metadata {
    name      = "${local.release}-segredos"
    namespace = kubernetes_namespace_v1.app.metadata[0].name
  }
  data = {
    POSTGRES_PASSWORD = random_password.banco.result
    DATABASE_URL      = "postgres://${local.usuario_banco}:${random_password.banco.result}@${local.host_banco}:5432/${local.nome_banco}"
    JWT_SECRET        = random_password.jwt.result
  }
}

resource "helm_release" "app" {
  name        = local.release
  namespace   = kubernetes_namespace_v1.app.metadata[0].name
  chart       = var.chart
  wait        = true
  timeout     = 600
  max_history = 5

  values = [yamlencode({
    hostname       = var.hostname
    existingSecret = kubernetes_secret_v1.app.metadata[0].name
    api = {
      image    = { repository = var.imagens.api, tag = var.versao }
      seedDemo = var.dados_de_exemplo
      autoscaling = {
        enabled     = true
        minReplicas = var.replicas.api_min
        maxReplicas = var.replicas.api_max
      }
    }
    web = {
      image    = { repository = var.imagens.web, tag = var.versao }
      replicas = var.replicas.web
    }
    postgres = {
      database = local.nome_banco
      user     = local.usuario_banco
      storage  = { size = var.tamanho_banco }
    }
    gateway = {
      name      = var.gateway_name
      namespace = var.gateway_namespace
    }
    networkPolicy = { gatewayNamespace = var.gateway_namespace }
    backup = {
      enabled       = var.backup.ativo
      existingClaim = var.backup.ativo ? kubernetes_persistent_volume_claim_v1.backups[0].metadata[0].name : ""
      schedule      = var.backup.horario
      timeZone      = var.backup.fuso
      keep          = var.backup.manter
    }
    monitoring = { enabled = var.monitoramento }
  })]

  # Os pods só sobem dentro da cota: ela precisa existir antes do chart
  depends_on = [kubernetes_resource_quota_v1.app, kubernetes_limit_range_v1.app]
}
