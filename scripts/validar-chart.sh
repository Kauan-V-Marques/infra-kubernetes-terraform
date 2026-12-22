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
# Everything optional switched on (backup CronJob, PrometheusRule, Grafana dashboard),
# as Terraform deploys it, so kubeconform and Trivy also see those manifests
helm template almoxarifado "$CHART" -n almox "${VALORES[@]}" \
  --set backup.enabled=true --set backup.existingClaim=almoxarifado-backups \
  --set monitoring.enabled=true > render/almoxarifado-completo.yaml
# CRDs (HTTPRoute, PrometheusRule) validadas pelo catálogo de schemas da comunidade
kubeconform -strict -summary -kubernetes-version "$VERSAO_K8S" \
  -schema-location default \
  -schema-location 'https://raw.githubusercontent.com/datreeio/CRDs-catalog/main/{{.Group}}/{{.ResourceKind}}_{{.ResourceAPIVersion}}.json' \
  render/almoxarifado.yaml render/almoxarifado-completo.yaml
ok "manifests válidos para o Kubernetes $VERSAO_K8S"

# The dashboard must be valid JSON once the release name is filled in (no PyYAML needed:
# the JSON is the indented block after "almoxarifado.json: |-")
python3 - render/almoxarifado-completo.yaml <<'PY'
import json, sys
lines = open(sys.argv[1], encoding="utf-8").read().splitlines()
start = next(i for i, line in enumerate(lines) if line.strip() == "almoxarifado.json: |-") + 1
block = []
for line in lines[start:]:
    if line.strip() and not line.startswith("    "):
        break
    block.append(line[4:])
dash = json.loads("\n".join(block))
assert dash["panels"] and "__RELEASE__" not in json.dumps(dash), "dashboard without panels or placeholders left"
PY
ok "Grafana dashboard is valid JSON"

# The helm test Pod lives in templates/tests/: make sure .helmignore never drops it
grep -q '^kind: Pod$' render/almoxarifado.yaml || falha "helm test Pod missing from the rendered chart"
ok "helm test Pod is part of the chart"

# Unit tests of the templates (charts/almoxarifado/tests): rendered fields, security
# context, HPA x fixed replicas, NetworkPolicies, routes and every input the chart must refuse
# (no tag, "latest", no Secret, unknown keys, invalid names and sizes, HPA max < min...)
helm unittest --strict "$CHART"
ok "helm unittest"
