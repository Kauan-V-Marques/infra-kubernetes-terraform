# Testa o módulo de monitoramento isolado (providers simulados)

mock_provider "kubernetes" {}
mock_provider "helm" {}
mock_provider "random" {}

variables {
  versao_chart = "75.15.1"
}

run "stack_com_versao_fixa_e_senha_fora_dos_values" {
  command = apply

  module {
    source = "./modules/monitoramento"
  }

  assert {
    condition     = helm_release.kube_prometheus_stack.version == "75.15.1" && helm_release.kube_prometheus_stack.chart == "kube-prometheus-stack"
    error_message = "The chart version must be the pinned one"
  }

  assert {
    condition     = !strcontains(helm_release.kube_prometheus_stack.values[0], random_password.grafana.result)
    error_message = "The Grafana password must stay in the Secret, never in the Helm values"
  }

  assert {
    condition     = yamldecode(helm_release.kube_prometheus_stack.values[0]).grafana.admin.existingSecret == "grafana-admin"
    error_message = "Grafana must read its admin password from the generated Secret"
  }
}

run "regras_e_paineis_de_qualquer_namespace" {
  command = plan

  module {
    source = "./modules/monitoramento"
  }

  assert {
    condition = (
      yamldecode(helm_release.kube_prometheus_stack.values[0]).prometheus.prometheusSpec.ruleSelectorNilUsesHelmValues == false &&
      yamldecode(helm_release.kube_prometheus_stack.values[0]).grafana.sidecar.dashboards.searchNamespace == "ALL"
    )
    error_message = "The application's PrometheusRule and dashboard live in its own namespace"
  }

  assert {
    condition     = yamldecode(helm_release.kube_prometheus_stack.values[0]).prometheus.prometheusSpec.retention == "7d"
    error_message = "Default retention is 7 days"
  }
}

run "retencao_invalida_e_recusada" {
  command = plan

  module {
    source = "./modules/monitoramento"
  }

  variables {
    retencao = "uma semana"
  }

  expect_failures = [var.retencao]
}
