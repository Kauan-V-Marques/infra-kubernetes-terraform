variable "versao_chart" {
  description = "Versão exata do chart kube-prometheus-stack"
  type        = string
}

variable "namespace" {
  description = "Namespace da stack de monitoramento"
  type        = string
  default     = "monitoramento"
}

variable "retencao" {
  description = "Por quanto tempo o Prometheus guarda as métricas"
  type        = string
  default     = "7d"

  validation {
    condition     = can(regex("^[0-9]+(h|d|w)$", var.retencao))
    error_message = "retencao must look like 12h, 7d or 2w."
  }
}

variable "tamanho_volume" {
  description = "Volume do Prometheus"
  type        = string
  default     = "5Gi"
}
