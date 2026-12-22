output "namespace" {
  description = "Namespace da aplicação"
  value       = kubernetes_namespace_v1.app.metadata[0].name
}

output "release" {
  description = "Nome do release Helm"
  value       = helm_release.app.name
}

output "pvc_backups" {
  description = "PVC onde ficam os dumps (null com backup desligado)"
  value       = var.backup.ativo ? kubernetes_persistent_volume_claim_v1.backups[0].metadata[0].name : null
}
