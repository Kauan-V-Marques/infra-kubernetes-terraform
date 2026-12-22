output "namespace" {
  description = "Namespace da stack de monitoramento"
  value       = kubernetes_namespace_v1.monitoramento.metadata[0].name
}

output "acesso_grafana" {
  description = "Comandos para abrir o Grafana localmente"
  value       = "kubectl -n ${var.namespace} port-forward svc/kps-grafana 3000:80  # senha: kubectl -n ${var.namespace} get secret grafana-admin -o jsonpath='{.data.admin-password}' | base64 -d"
}
