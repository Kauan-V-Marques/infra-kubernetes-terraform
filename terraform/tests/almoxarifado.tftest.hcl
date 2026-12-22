# Testa o módulo da aplicação: segredos, namespace e values passados ao chart

mock_provider "kubernetes" {}
mock_provider "helm" {}
mock_provider "random" {}

variables {
  chart             = "../charts/almoxarifado"
  hostname          = "almox.localhost"
  imagens           = { api = "almoxarifado-api", web = "almoxarifado-web" }
  versao            = "3f9c2ab"
  replicas          = { api_min = 2, api_max = 5, web = 2 }
  dados_de_exemplo  = true
  tamanho_banco     = "1Gi"
  gateway_name      = "publico"
  gateway_namespace = "gateway"
  label_acesso      = { "gateway.almox.dev/acesso" = "publico" }
  backup            = { ativo = true, horario = "15 3 * * *", fuso = "America/Sao_Paulo", manter = 7, tamanho = "2Gi" }
  cota = {
    cpu_requests     = "2"
    memoria_requests = "2Gi"
    cpu_limits       = "8"
    memoria_limits   = "6Gi"
    pods             = 25
    volumes          = 4
    armazenamento    = "20Gi"
  }
}

run "segredos_e_values_do_chart" {
  # apply com providers simulados: os valores gerados (senhas) ficam conhecidos
  command = apply

  module {
    source = "./modules/almoxarifado"
  }

  assert {
    condition     = kubernetes_secret_v1.app.data["DATABASE_URL"] == "postgres://almox:${random_password.banco.result}@almoxarifado-postgres:5432/almox"
    error_message = "DATABASE_URL precisa usar a senha gerada e o Service do PostgreSQL"
  }

  assert {
    condition     = random_password.jwt.length >= 32 && random_password.banco.special == false
    error_message = "JWT_SECRET precisa de 32+ caracteres e a senha do banco não pode ter símbolos (vai numa URL)"
  }

  assert {
    condition     = yamldecode(helm_release.app.values[0]).existingSecret == kubernetes_secret_v1.app.metadata[0].name
    error_message = "O chart deve ler os segredos do Secret criado pelo Terraform"
  }

  assert {
    condition     = yamldecode(helm_release.app.values[0]).api.image.tag == "3f9c2ab" && yamldecode(helm_release.app.values[0]).web.image.tag == "3f9c2ab"
    error_message = "API e front devem subir na mesma versão"
  }

  assert {
    condition     = !strcontains(helm_release.app.values[0], random_password.banco.result) && !strcontains(helm_release.app.values[0], random_password.jwt.result)
    error_message = "Nenhum segredo pode ir nos values do Helm (eles ficam visíveis no release)"
  }
}

run "namespace_restrito_e_liberado_no_gateway" {
  command = plan

  module {
    source = "./modules/almoxarifado"
  }

  assert {
    condition     = kubernetes_namespace_v1.app.metadata[0].labels["pod-security.kubernetes.io/enforce"] == "restricted"
    error_message = "A aplicação deve rodar sob o Pod Security Standard restricted"
  }

  assert {
    condition     = kubernetes_namespace_v1.app.metadata[0].labels["gateway.almox.dev/acesso"] == "publico"
    error_message = "Sem o label de acesso o Gateway ignora as rotas da aplicação"
  }
}

run "backup_em_volume_proprio_fora_do_release" {
  command = plan

  module {
    source = "./modules/almoxarifado"
  }

  assert {
    condition     = length(kubernetes_persistent_volume_claim_v1.backups) == 1 && kubernetes_persistent_volume_claim_v1.backups[0].spec[0].resources[0].requests["storage"] == "2Gi"
    error_message = "Os dumps precisam de um PVC próprio, criado pelo Terraform"
  }

  assert {
    condition     = kubernetes_persistent_volume_claim_v1.backups[0].wait_until_bound == false
    error_message = "Com WaitForFirstConsumer o PVC só liga no primeiro job: esperar por ele travaria o apply"
  }

  assert {
    condition = (
      yamldecode(helm_release.app.values[0]).backup.enabled == true &&
      yamldecode(helm_release.app.values[0]).backup.existingClaim == "almoxarifado-backups" &&
      yamldecode(helm_release.app.values[0]).backup.keep == 7 &&
      yamldecode(helm_release.app.values[0]).backup.timeZone == "America/Sao_Paulo"
    )
    error_message = "O chart deve receber o PVC, a retenção e o fuso do backup"
  }
}

run "backup_desligado_nao_cria_volume" {
  command = plan

  module {
    source = "./modules/almoxarifado"
  }

  variables {
    backup = { ativo = false, horario = "15 3 * * *", fuso = "UTC", manter = 7, tamanho = "2Gi" }
  }

  assert {
    condition     = length(kubernetes_persistent_volume_claim_v1.backups) == 0 && yamldecode(helm_release.app.values[0]).backup.enabled == false
    error_message = "Sem backup, nada de PVC nem CronJob"
  }
}

run "namespace_com_cota_e_limites_padrao" {
  command = plan

  module {
    source = "./modules/almoxarifado"
  }

  assert {
    condition = (
      kubernetes_resource_quota_v1.app.spec[0].hard["limits.cpu"] == "8" &&
      kubernetes_resource_quota_v1.app.spec[0].hard["pods"] == "25" &&
      kubernetes_resource_quota_v1.app.spec[0].hard["services.loadbalancers"] == "0"
    )
    error_message = "A cota do namespace precisa limitar CPU, pods e proibir LoadBalancers"
  }

  assert {
    condition     = kubernetes_limit_range_v1.app.spec[0].limit[0].default_request["memory"] == "64Mi"
    error_message = "Containers sem resources recebem um padrão do LimitRange"
  }

  assert {
    condition     = yamldecode(helm_release.app.values[0]).monitoring.enabled == false
    error_message = "Sem Prometheus Operator o chart não pode criar PrometheusRule"
  }
}
