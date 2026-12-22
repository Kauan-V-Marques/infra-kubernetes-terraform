{{- define "almox.fullname" -}}
{{- if contains .Chart.Name .Release.Name -}}
{{- .Release.Name | trunc 63 | trimSuffix "-" -}}
{{- else -}}
{{- printf "%s-%s" .Release.Name .Chart.Name | trunc 63 | trimSuffix "-" -}}
{{- end -}}
{{- end -}}

{{- define "almox.labels" -}}
helm.sh/chart: {{ printf "%s-%s" .Chart.Name .Chart.Version }}
app.kubernetes.io/name: {{ .Chart.Name }}
app.kubernetes.io/instance: {{ .Release.Name }}
app.kubernetes.io/version: {{ .Chart.AppVersion | quote }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
{{- end -}}

{{/* Uso: include "almox.selector" (dict "ctx" $ "component" "api") */}}
{{- define "almox.selector" -}}
app.kubernetes.io/name: {{ .ctx.Chart.Name }}
app.kubernetes.io/instance: {{ .ctx.Release.Name }}
app.kubernetes.io/component: {{ .component }}
{{- end -}}

{{/* Imagem com tag obrigatória: nada de "latest" implícito */}}
{{- define "almox.image" -}}
{{- $tag := required (printf "%s.image.tag é obrigatório" .name) .image.tag -}}
{{- printf "%s:%s" .image.repository $tag -}}
{{- end -}}

{{/* Every pod runs as the release's own ServiceAccount (no API token mounted), never "default" */}}
{{- define "almox.serviceAccountName" -}}
{{- include "almox.fullname" . -}}
{{- end -}}

{{/* Pod-level settings shared by every workload */}}
{{- define "almox.podDefaults" -}}
serviceAccountName: {{ include "almox.serviceAccountName" . }}
automountServiceAccountToken: false
# No *_SERVICE_HOST/PORT variables for every Service in the namespace
enableServiceLinks: false
{{- end -}}

{{- define "almox.secretName" -}}
{{- required "existingSecret é obrigatório (Secret com POSTGRES_PASSWORD, DATABASE_URL e JWT_SECRET)" .Values.existingSecret -}}
{{- end -}}

{{/* Pod sem privilégios (compatível com o Pod Security Standard "restricted") */}}
{{- define "almox.podSecurityContext" -}}
runAsNonRoot: true
runAsUser: {{ . }}
runAsGroup: {{ . }}
fsGroup: {{ . }}
seccompProfile:
  type: RuntimeDefault
{{- end -}}

{{- define "almox.containerSecurityContext" -}}
allowPrivilegeEscalation: false
readOnlyRootFilesystem: true
capabilities:
  drop: ["ALL"]
{{- end -}}
