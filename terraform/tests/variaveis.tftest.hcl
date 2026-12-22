# terraform test: roda sem cluster nenhum, com os providers simulados

mock_provider "kubernetes" {}
mock_provider "helm" {}
mock_provider "random" {}
mock_provider "tls" {}

variables {
  kube_context = "teste"
  hostname     = "almox.teste"
  imagens      = { api = "almoxarifado-api", web = "almoxarifado-web" }
  versao       = "3f9c2ab"
}

run "configuracao_valida_passa" {
  command = plan
}

run "tag_latest_e_recusada" {
  command = plan

  variables {
    versao = "latest"
  }

  expect_failures = [var.versao]
}

run "tag_com_caractere_invalido_e_recusada" {
  command = plan

  variables {
    versao = "v1 beta"
  }

  expect_failures = [var.versao]
}

run "api_com_uma_replica_e_recusada" {
  command = plan

  variables {
    replicas = { api_min = 1, api_max = 3, web = 2 }
  }

  expect_failures = [var.replicas]
}

run "maximo_menor_que_minimo_e_recusado" {
  command = plan

  variables {
    replicas = { api_min = 4, api_max = 2, web = 2 }
  }

  expect_failures = [var.replicas]
}

run "hostname_with_scheme_or_uppercase_is_rejected" {
  command = plan

  variables {
    hostname = "https://Almox.teste"
  }

  expect_failures = [var.hostname]
}

run "hostname_with_underscore_is_rejected" {
  command = plan

  variables {
    hostname = "almox_prod.teste"
  }

  expect_failures = [var.hostname]
}

run "empty_kube_context_is_rejected" {
  command = plan

  variables {
    kube_context = " "
  }

  expect_failures = [var.kube_context]
}

run "image_repository_with_tag_is_rejected" {
  command = plan

  variables {
    imagens = { api = "almoxarifado-api:v1", web = "almoxarifado-web" }
  }

  expect_failures = [var.imagens]
}

run "registry_with_port_is_accepted" {
  command = plan

  variables {
    imagens = { api = "localhost:5000/almoxarifado-api", web = "ghcr.io/org/almoxarifado-web" }
  }
}

run "front_without_replicas_is_rejected" {
  command = plan

  variables {
    replicas = { api_min = 2, api_max = 5, web = 0 }
  }

  expect_failures = [var.replicas]
}

run "database_size_with_wrong_unit_is_rejected" {
  command = plan

  variables {
    tamanho_banco = "10GB"
  }

  expect_failures = [var.tamanho_banco]
}

run "invalid_backup_schedule_is_rejected" {
  command = plan

  variables {
    backup = { horario = "todo dia" }
  }

  expect_failures = [var.backup]
}

run "backup_retention_of_zero_is_rejected" {
  command = plan

  variables {
    backup = { manter = 0 }
  }

  expect_failures = [var.backup]
}

run "quota_too_small_for_the_hpa_is_rejected" {
  command = plan

  variables {
    replicas = { api_min = 2, api_max = 20, web = 2 }
  }

  expect_failures = [var.cota]
}

run "quota_with_invalid_quantity_is_rejected" {
  command = plan

  variables {
    cota = { memoria_limits = "6GB" }
  }

  expect_failures = [var.cota]
}

run "monitoring_without_pinned_version_is_rejected" {
  command = plan

  variables {
    monitoramento = { instalar = true }
  }

  expect_failures = [var.monitoramento]
}

run "monitoring_is_off_by_default" {
  command = plan

  assert {
    condition     = length(module.monitoramento) == 0
    error_message = "The monitoring stack is opt-in"
  }
}

run "monitoring_installs_the_stack_and_wires_alerts" {
  command = plan

  variables {
    monitoramento = { instalar = true, versao_chart = "75.15.1" }
  }

  assert {
    condition     = length(module.monitoramento) == 1
    error_message = "monitoramento.instalar must install the stack"
  }
}
