# kube-prometheus-stack enxuto: Prometheus Operator, Prometheus, Alertmanager, Grafana,
# kube-state-metrics e node-exporter. As regras e painéis da aplicação vêm do chart dela
# (PrometheusRule e ConfigMap com label grafana_dashboard), de qualquer namespace.
resource "kubernetes_namespace_v1" "monitoramento" {
  metadata {
    name = var.namespace
    labels = {
      # O node-exporter lê métricas do host (hostNetwork/hostPID): não cabe no "restricted"
      "pod-security.kubernetes.io/enforce" = "privileged"
      "pod-security.kubernetes.io/warn"    = "baseline"
    }
  }
}

# Senha do Grafana gerada aqui, guardada só num Secret (nunca nos values do Helm)
resource "random_password" "grafana" {
  length  = 32
  special = false
}

resource "kubernetes_secret_v1" "grafana" {
  metadata {
    name      = "grafana-admin"
    namespace = kubernetes_namespace_v1.monitoramento.metadata[0].name
  }
  data = {
    admin-user     = "admin"
    admin-password = random_password.grafana.result
  }
}

resource "helm_release" "kube_prometheus_stack" {
  name        = "kube-prometheus-stack"
  namespace   = kubernetes_namespace_v1.monitoramento.metadata[0].name
  repository  = "https://prometheus-community.github.io/helm-charts"
  chart       = "kube-prometheus-stack"
  version     = var.versao_chart
  wait        = true
  timeout     = 900
  max_history = 5

  values = [templatefile("${path.module}/valores.yaml.tftpl", {
    retencao       = var.retencao
    tamanho_volume = var.tamanho_volume
    secret_grafana = kubernetes_secret_v1.grafana.metadata[0].name
  })]
}
