#!/usr/bin/env bash
# Valida o chart sem cluster: lint, schema do Kubernetes (kubeconform) e
# testes unitários dos templates (helm-unittest). Deixa os manifests em render/ para o Trivy.
set -euo pipefail
cd "$(dirname "$0")/.."

CHART=charts/almoxarifado
VERSAO_K8S=1.34.11
VALORES=(--set existingSecret=almoxarifado-segredos --set api.image.tag=ci --set web.image.tag=ci)

ok() { printf '  \033[32mok\033[0m  %s\n' "$1"; }
falha() { printf '  \033[31mFALHOU\033[0m  %s\n' "$1"; exit 1; }

helm lint "$CHART" --strict "${VALORES[@]}"

rm -rf render && mkdir render
helm template almoxarifado "$CHART" -n almox "${VALORES[@]}" > render/almoxarifado.yaml
# CRDs (HTTPRoute) validadas pelo catálogo de schemas da comunidade
kubeconform -strict -summary -kubernetes-version "$VERSAO_K8S" \
  -schema-location default \
  -schema-location 'https://raw.githubusercontent.com/datreeio/CRDs-catalog/main/{{.Group}}/{{.ResourceKind}}_{{.ResourceAPIVersion}}.json' \
  render/almoxarifado.yaml
ok "manifests válidos para o Kubernetes $VERSAO_K8S"

# The helm test Pod lives in templates/tests/: make sure .helmignore never drops it
grep -q '^kind: Pod$' render/almoxarifado.yaml || falha "helm test Pod missing from the rendered chart"
ok "helm test Pod is part of the chart"

# Unit tests of the templates (charts/almoxarifado/tests): rendered fields, security
# context, HPA x fixed replicas, NetworkPolicies, routes and every input the chart must refuse
# (no tag, "latest", no Secret, unknown keys, invalid names and sizes, HPA max < min...)
helm unittest --strict "$CHART"
ok "helm unittest"
