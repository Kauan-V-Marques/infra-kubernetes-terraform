#!/usr/bin/env bash
# Teste de fumaça de fora do cluster, pelo mesmo caminho de um usuário:
#   máquina :443 -> kind -> Traefik (Gateway API) -> front / API -> PostgreSQL
# Depois força as situações que derrubam deploys mal feitos: rollout com tráfego,
# banco reiniciando e acesso de onde não deveria.
set -euo pipefail

HOST="${HOST:-almox.localhost}"
NS="${NS:-almox}"
RELEASE="${RELEASE:-almoxarifado}"
TMP="$(mktemp -d)"
CARGA_PID=""
trap '[ -n "$CARGA_PID" ] && kill "$CARGA_PID" 2>/dev/null; rm -rf "$TMP"' EXIT

ok() { printf '  \033[32mok\033[0m  %s\n' "$1"; }
falha() { printf '  \033[31mFALHOU\033[0m  %s\n' "$1"; exit 1; }
secao() { printf '\n\033[1m%s\033[0m\n' "$1"; }

# O certificado é autoassinado (gerado pelo Terraform): ele mesmo vira a CA confiável,
# então o curl confere a cadeia e o nome do host em vez de usar --insecure
kubectl -n gateway get secret tls-publico -o jsonpath='{.data.tls\.crt}' | base64 -d > "$TMP/ca.crt"
c() { curl -sS --cacert "$TMP/ca.crt" --resolve "$HOST:443:127.0.0.1" --resolve "$HOST:80:127.0.0.1" "$@"; }
json() { c -H 'Content-Type: application/json' "$@"; }

secao "Gateway e front"
read -r codigo destino < <(c -o /dev/null -w '%{http_code} %{redirect_url}\n' "http://$HOST/inventario")
if [ "$codigo" = 301 ] && [ "$destino" = "https://$HOST/inventario" ]; then ok "HTTP redireciona para HTTPS"; else falha "redirect: $codigo $destino"; fi

c -D "$TMP/cabecalhos" -o "$TMP/index.html" "https://$HOST/inventario"
grep -q '<div id="root">' "$TMP/index.html" && ok "rota do SPA cai no index.html" || falha "front não respondeu"
grep -qi '^x-content-type-options: nosniff' "$TMP/cabecalhos" && ok "cabeçalhos de segurança do nginx" || falha "sem cabeçalhos de segurança"
[ "$(c "https://$HOST/api/health" | jq -r .status)" = ok ] && ok "API responde em /api pelo mesmo endereço" || falha "API fora do ar"
[ "$(c "https://$HOST/api/health/ready" | jq -r .database)" = ok ] && ok "readiness da API confirma o banco" || falha "API sem banco"

secao "Autenticação"
json -c "$TMP/cookies" -D "$TMP/login-cabecalhos" -d '{"email":"capitao@almox.dev","password":"robotica123"}' \
  "https://$HOST/api/auth/login" > "$TMP/login.json"
TOKEN="$(jq -r .accessToken "$TMP/login.json")"
[ -n "$TOKEN" ] && [ "$TOKEN" != null ] && ok "login com os dados de exemplo" || falha "login: $(cat "$TMP/login.json")"

cookie="$(grep -i '^set-cookie: almox_refresh=' "$TMP/login-cabecalhos" | tr -d '\r')"
for atributo in HttpOnly Secure SameSite=Strict; do
  grep -qi "$atributo" <<< "$cookie" || falha "cookie de refresh sem $atributo"
done
ok "cookie de refresh HttpOnly, Secure e SameSite=Strict (HTTPS de ponta a ponta)"

novo="$(c -b "$TMP/cookies" -c "$TMP/cookies" -X POST "https://$HOST/api/auth/refresh" | jq -r .accessToken)"
[ -n "$novo" ] && [ "$novo" != null ] && ok "refresh pelo cookie gera um novo token" || falha "refresh"

SKU="FUMACA-$RANDOM"
status="$(json -o /dev/null -w '%{http_code}' -H "Authorization: Bearer $TOKEN" \
  -d "{\"name\":\"Teste de fumaça\",\"sku\":\"$SKU\",\"category\":\"sensor\",\"quantity\":3,\"minQuantity\":1,\"location\":\"CI\"}" \
  "https://$HOST/api/components")"
[ "$status" = 201 ] && ok "capitã cadastra um componente ($SKU)" || falha "cadastro devolveu $status"

secao "Rollout sem downtime"
# Requisições sem parar enquanto todos os pods da API e do front são trocados
carga() {
  while :; do
    for caminho in /api/health /; do
      c -o /dev/null -w '%{http_code}\n' --max-time 5 "https://$HOST$caminho" >> "$TMP/status" 2>/dev/null || echo 000 >> "$TMP/status"
    done
    sleep 0.05
  done
}
carga &
CARGA_PID=$!
kubectl -n "$NS" rollout restart "deploy/$RELEASE-api" "deploy/$RELEASE-web" > /dev/null
kubectl -n "$NS" rollout status "deploy/$RELEASE-api" --timeout=300s > /dev/null
kubectl -n "$NS" rollout status "deploy/$RELEASE-web" --timeout=300s > /dev/null
# Os pods antigos ainda estão terminando (preStop + desligamento): a carga continua até sumirem
for _ in $(seq 60); do
  terminando="$(kubectl -n "$NS" get pods -l "app.kubernetes.io/instance=$RELEASE,app.kubernetes.io/component in (api,web)" \
    -o jsonpath='{range .items[*]}{.metadata.deletionTimestamp}{"\n"}{end}' | grep -c . || true)"
  [ "$terminando" = 0 ] && break
  sleep 2
done
sleep 3
kill "$CARGA_PID"; CARGA_PID=""
total="$(wc -l < "$TMP/status")"
erros="$(grep -vc '^200$' "$TMP/status" || true)"
[ "$erros" = 0 ] && ok "todas as réplicas trocadas, $total requisições e nenhuma falhou" \
  || falha "$erros de $total requisições falharam durante o rollout: $(sort "$TMP/status" | uniq -c | tr '\n' ' ')"

secao "Banco fora do ar: readiness tira a API da rota, liveness não reinicia"
API_PODS="app.kubernetes.io/instance=$RELEASE,app.kubernetes.io/component=api"
kubectl -n "$NS" scale statefulset "$RELEASE-postgres" --replicas=0 > /dev/null
kubectl -n "$NS" wait --for=delete "pod/$RELEASE-postgres-0" --timeout=180s > /dev/null 2>&1 || true
kubectl -n "$NS" wait pods -l "$API_PODS" --for=condition=Ready=false --timeout=90s > /dev/null \
  && ok "sem o banco, todos os pods da API saem de Ready (/api/health/ready)" || falha "pods da API continuaram Ready sem o banco"
# O Service fica sem endpoints prontos: o Kubernetes tira os pods da API do balanceamento
prontos="$(kubectl -n "$NS" get endpointslices -l "kubernetes.io/service-name=$RELEASE-api" \
  -o jsonpath='{range .items[*].endpoints[*]}{.conditions.ready}{"\n"}{end}' | grep -c '^true$' || true)"
[ "$prontos" = 0 ] && ok "Service da API sem nenhum endpoint pronto" || falha "$prontos endpoint(s) da API ainda prontos"
# E quem pergunta pela prontidão recebe 503 (do Gateway sem backend ou da própria API)
status=000
for _ in $(seq 15); do
  status="$(c -o /dev/null -w '%{http_code}' --max-time 5 "https://$HOST/api/health/ready" || true)"
  case "$status" in 502|503) break ;; esac
  sleep 2
done
case "$status" in
  502|503) ok "/api/health/ready responde $status com o banco fora" ;;
  *) falha "esperava 502/503 em /api/health/ready com o banco fora, veio $status" ;;
esac

kubectl -n "$NS" scale statefulset "$RELEASE-postgres" --replicas=1 > /dev/null
for _ in $(seq 60); do kubectl -n "$NS" get pod "$RELEASE-postgres-0" > /dev/null 2>&1 && break; sleep 2; done
kubectl -n "$NS" wait --for=condition=Ready "pod/$RELEASE-postgres-0" --timeout=180s > /dev/null
kubectl -n "$NS" wait pods -l "$API_PODS" --for=condition=Ready --timeout=120s > /dev/null \
  && ok "banco de volta: a API volta para a rota sozinha" || falha "API não voltou a ficar Ready"

encontrados=0
for _ in $(seq 30); do
  encontrados="$(c -H "Authorization: Bearer $TOKEN" "https://$HOST/api/components?search=$SKU" | jq 'length' 2>/dev/null || echo 0)"
  [ "$encontrados" = 1 ] && break
  sleep 2
done
[ "$encontrados" = 1 ] && ok "componente cadastrado antes continua lá (volume persistente)" || falha "dado perdido após reiniciar o banco"

reinicios="$(kubectl -n "$NS" get pods -l "$API_PODS" \
  -o jsonpath='{range .items[*]}{.status.containerStatuses[0].restartCount}{"\n"}{end}' | sort -n | tail -1)"
[ "$reinicios" = 0 ] && ok "nenhum pod da API reiniciou com a queda do banco (liveness só olha o processo)" || falha "a API reiniciou $reinicios vez(es)"

secao "Backup e restauração"
kubectl -n "$NS" create job --from="cronjob/$RELEASE-backup" backup-fumaca > /dev/null
kubectl -n "$NS" wait --for=condition=complete job/backup-fumaca --timeout=300s > /dev/null \
  || falha "job de backup não terminou: $(kubectl -n "$NS" logs job/backup-fumaca --tail=20 2>&1)"
linha="$(kubectl -n "$NS" logs job/backup-fumaca | grep '^backup ok:' || true)"
[ -n "$linha" ] && ok "pg_dump conferido com pg_restore --list (${linha#backup ok: })" || falha "backup sem confirmação"

scripts/restaurar-backup.sh > "$TMP/restauracao.log" 2>&1 || falha "restauração falhou: $(tail -20 "$TMP/restauracao.log")"
restaurado="$(kubectl -n "$NS" exec "$RELEASE-postgres-0" -c postgres -- \
  sh -c "psql -h 127.0.0.1 -U almox -d almox_restaurado -tAc \"select count(*) from components where sku = '$SKU'\"" | tr -d '[:space:]')"
[ "$restaurado" = 1 ] && ok "dump restaurado num banco separado contém o componente $SKU" || falha "restauração sem o dado ($restaurado)"
kubectl -n "$NS" exec "$RELEASE-postgres-0" -c postgres -- \
  psql -h 127.0.0.1 -U almox -d postgres -qc 'DROP DATABASE almox_restaurado' > /dev/null

secao "Cotas do namespace"
usado="$(kubectl -n "$NS" get resourcequota "$RELEASE-cota" -o jsonpath='{.status.used.pods}/{.status.hard.pods} pods, {.status.used.limits\.cpu}/{.status.hard.limits\.cpu} CPU')"
[ -n "$usado" ] && ok "ResourceQuota ativa: $usado" || falha "namespace sem ResourceQuota"
if kubectl -n "$NS" run "fora-da-cota-$RANDOM" --restart=Never --image=busybox:1.37 --dry-run=server \
     --overrides='{"spec":{"securityContext":{"runAsNonRoot":true,"runAsUser":1000,"seccompProfile":{"type":"RuntimeDefault"}},"containers":[{"name":"x","image":"busybox:1.37","resources":{"limits":{"cpu":"64","memory":"1Gi"}},"securityContext":{"allowPrivilegeEscalation":false,"capabilities":{"drop":["ALL"]}}}]}}' \
     > "$TMP/cota.log" 2>&1; then
  falha "um pod pedindo 64 CPUs foi aceito"
else
  grep -qiE 'exceeded quota|maximum cpu usage' "$TMP/cota.log" && ok "pod acima da cota/limite é recusado pela API do Kubernetes" || falha "recusado por outro motivo: $(cat "$TMP/cota.log")"
fi

secao "Isolamento de rede"
# Um pod de outro namespace tenta falar direto com a API e com o banco
for alvo in "$RELEASE-api.$NS:3333" "$RELEASE-postgres.$NS:5432"; do
  codigo="$(kubectl run "netpol-$RANDOM" -n default --rm -i --quiet --restart=Never --image=curlimages/curl:8.22.0 \
    --command -- sh -c "curl -s -o /dev/null --connect-timeout 3 http://$alvo/; echo \$?" | tail -1 | tr -d '\r')"
  if [ "$codigo" = 28 ] || [ "$codigo" = 7 ]; then ok "$alvo bloqueado para quem está fora (curl $codigo)"; else falha "$alvo acessível de outro namespace (curl $codigo)"; fi
done

secao "Autoscaling"
for _ in $(seq 40); do
  cpu="$(kubectl -n "$NS" get hpa "$RELEASE-api" -o jsonpath='{.status.currentMetrics[0].resource.current.averageUtilization}' 2>/dev/null || true)"
  [ -n "$cpu" ] && break
  sleep 5
done
[ -n "$cpu" ] && ok "HPA lendo a CPU da API pelo metrics-server (${cpu}% do pedido)" || falha "HPA sem métricas"

printf '\n\033[32mTudo certo.\033[0m\n'
