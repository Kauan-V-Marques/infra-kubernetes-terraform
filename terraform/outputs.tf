output "url" {
  description = "Endereço da aplicação"
  value       = "https://${var.hostname}"
}

output "namespace" {
  description = "Namespace da aplicação"
  value       = module.almoxarifado.namespace
}

output "release" {
  description = "Release do Helm (para helm status / helm test)"
  value       = module.almoxarifado.release
}

output "pvc_backups" {
  description = "PVC com os dumps do PostgreSQL"
  value       = module.almoxarifado.pvc_backups
}

output "grafana" {
  description = "Como abrir o Grafana (com monitoramento ligado)"
  value       = var.monitoramento.instalar ? module.monitoramento[0].acesso_grafana : null
}
