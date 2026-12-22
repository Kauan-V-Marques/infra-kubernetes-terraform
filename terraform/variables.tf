variable "kubeconfig" {
  description = "Arquivo kubeconfig do cluster"
  type        = string
  default     = "~/.kube/config"
}

variable "kube_context" {
  description = "Contexto do kubeconfig (o kind cria kind-<nome do cluster>)"
  type        = string

  validation {
    condition     = length(trimspace(var.kube_context)) > 0
    error_message = "kube_context must not be empty: an empty context would silently use the kubeconfig's current one."
  }
}

variable "hostname" {
  description = "Endereço público da aplicação"
  type        = string

  # Same rule the chart's values.schema.json enforces, checked here at plan time
  # instead of failing halfway through an apply
  validation {
    condition     = length(var.hostname) <= 253 && can(regex("^([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?)(\\.[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?)*$", var.hostname))
    error_message = "hostname must be a lowercase DNS name (e.g. almox.example.com), without scheme, port or path."
  }
}

variable "tls_autoassinado" {
  description = "Gera um certificado autoassinado para o Gateway (no lugar do cert-manager)"
  type        = bool
  default     = false
}

variable "gateway_node_ports" {
  description = "Portas fixas do Traefik nos nós (o kind mapeia 80 e 443 da máquina para elas). null = LoadBalancer"
  type = object({
    http  = number
    https = number
  })
  default = null
}

variable "metrics_server_inseguro" {
  description = "Aceita o certificado autoassinado do kubelet (necessário no kind)"
  type        = bool
  default     = false
}

variable "imagens" {
  description = "Repositório das imagens da aplicação"
  type = object({
    api = string
    web = string
  })

  # The tag comes from var.versao: "repo:tag" here would render "repo:tag:versao"
  validation {
    condition = alltrue([
      for repo in values(var.imagens) : can(regex("^[^:@\\s]+(:[0-9]+/[^:@\\s]+)?$", repo))
    ])
    error_message = "imagens must be repositories without a tag or digest (e.g. ghcr.io/org/api or localhost:5000/api); the tag is set by versao."
  }
}

variable "versao" {
  description = "Tag das imagens (imutável: commit ou versão, nunca latest)"
  type        = string

  validation {
    condition     = can(regex("^[A-Za-z0-9][A-Za-z0-9._-]{0,127}$", var.versao)) && var.versao != "latest"
    error_message = "Use uma tag imutável (ex.: 1.0.0 ou o hash do commit), não \"latest\"."
  }
}

variable "replicas" {
  description = "Réplicas mínimas e máximas da API (HPA) e réplicas do front"
  type = object({
    api_min = number
    api_max = number
    web     = number
  })
  default = { api_min = 2, api_max = 5, web = 2 }

  validation {
    condition     = var.replicas.api_min >= 2 && var.replicas.api_max >= var.replicas.api_min
    error_message = "A API precisa de pelo menos 2 réplicas (o PodDisruptionBudget mantém 1 no ar) e api_max >= api_min."
  }

  validation {
    condition     = var.replicas.web >= 1 && floor(var.replicas.web) == var.replicas.web
    error_message = "The front needs at least 1 replica (whole number)."
  }
}

variable "dados_de_exemplo" {
  description = "Carrega a equipe de exemplo com o banco vazio (só em ambientes de teste)"
  type        = bool
  default     = false
}

variable "tamanho_banco" {
  description = "Tamanho do volume do PostgreSQL"
  type        = string
  default     = "1Gi"

  # Same pattern as the chart schema: a typo like "10GB" fails the plan, not the Helm install
  validation {
    condition     = can(regex("^[1-9][0-9]*(Mi|Gi|Ti)$", var.tamanho_banco))
    error_message = "tamanho_banco must be a Kubernetes quantity in Mi, Gi or Ti (e.g. 1Gi, 20Gi)."
  }
}
