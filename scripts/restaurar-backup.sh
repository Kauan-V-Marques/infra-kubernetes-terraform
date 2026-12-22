#!/usr/bin/env bash
# Restaura um dump do volume de backups do PostgreSQL.
#
#   scripts/restaurar-backup.sh                      # dump mais recente -> banco novo "<banco>_restaurado"
#   scripts/restaurar-backup.sh --arquivo almox-20261222T061500Z.dump
#   scripts/restaurar-backup.sh --sobrescrever       # restaura POR CIMA do banco da aplicação
#
# Por padrão nada do banco em uso é tocado: o dump vai para um banco separado, onde dá para
# conferir os dados antes de decidir. O pod de restauração roda com as mesmas restrições do
# job de backup (usuário sem privilégio, raiz somente leitura) e o label que a NetworkPolicy
# do banco aceita.
set -euo pipefail

NS="${NS:-almox}"
RELEASE="${RELEASE:-almoxarifado}"
ARQUIVO=""
DESTINO=""
SOBRESCREVER=0

while [ $# -gt 0 ]; do
  case "$1" in
    --arquivo) ARQUIVO="$2"; shift 2 ;;
    --destino) DESTINO="$2"; shift 2 ;;
    --sobrescrever) SOBRESCREVER=1; shift ;;
    -h|--help) sed -n '2,12p' "$0"; exit 0 ;;
    *) echo "opção desconhecida: $1" >&2; exit 2 ;;
  esac
done

sts() { kubectl -n "$NS" get statefulset "$RELEASE-postgres" -o jsonpath="$1"; }
BANCO="$(sts '{.spec.template.spec.containers[0].env[?(@.name=="POSTGRES_DB")].value}')"
USUARIO="$(sts '{.spec.template.spec.containers[0].env[?(@.name=="POSTGRES_USER")].value}')"
IMAGEM="$(sts '{.spec.template.spec.containers[0].image}')"
if [ -z "$DESTINO" ]; then
  if [ "$SOBRESCREVER" = 1 ]; then DESTINO="$BANCO"; else DESTINO="${BANCO}_restaurado"; fi
fi
[[ "$DESTINO" =~ ^[a-z_][a-z0-9_]*$ ]] || { echo "nome de banco inválido: $DESTINO" >&2; exit 2; }
[[ -z "$ARQUIVO" || "$ARQUIVO" =~ ^[A-Za-z0-9._-]+\.dump$ ]] || { echo "nome de arquivo inválido: $ARQUIVO" >&2; exit 2; }

POD="restaura-$(date +%s)"
# shellcheck disable=SC2016 # expanded inside the pod
SCRIPT='set -eu
arquivo="${ARQUIVO:+/backups/$ARQUIVO}"
arquivo="${arquivo:-$(ls -1t /backups/*.dump | head -1)}"
echo "restaurando $arquivo em $DESTINO"
pg_restore --list "$arquivo" > /dev/null
if [ "$SOBRESCREVER" = 1 ]; then
  pg_restore --clean --if-exists --no-owner --exit-on-error -d "$DESTINO" "$arquivo"
else
  psql -v ON_ERROR_STOP=1 -q -d postgres -c "DROP DATABASE IF EXISTS \"$DESTINO\""
  createdb "$DESTINO"
  pg_restore --no-owner --exit-on-error -d "$DESTINO" "$arquivo"
fi
echo "restauração ok: $DESTINO"'

OVERRIDES="$(jq -n \
  --arg pod "$POD" --arg imagem "$IMAGEM" --arg release "$RELEASE" --arg script "$SCRIPT" \
  --arg banco "$BANCO" --arg usuario "$USUARIO" --arg destino "$DESTINO" \
  --arg arquivo "$ARQUIVO" --arg sobrescrever "$SOBRESCREVER" '{
  metadata: { labels: {
    "app.kubernetes.io/name": "almoxarifado",
    "app.kubernetes.io/instance": $release,
    "app.kubernetes.io/component": "backup" } },
  spec: {
    serviceAccountName: $release,
    automountServiceAccountToken: false,
    securityContext: { runAsNonRoot: true, runAsUser: 70, runAsGroup: 70, fsGroup: 70,
                       seccompProfile: { type: "RuntimeDefault" } },
    containers: [{
      name: $pod, image: $imagem, stdin: true, stdinOnce: true,
      command: ["sh", "-c", $script],
      env: [
        { name: "PGHOST", value: ($release + "-postgres") },
        { name: "PGUSER", value: $usuario },
        { name: "PGDATABASE", value: $banco },
        { name: "PGPASSWORD", valueFrom: { secretKeyRef: { name: ($release + "-segredos"), key: "POSTGRES_PASSWORD" } } },
        { name: "DESTINO", value: $destino },
        { name: "ARQUIVO", value: $arquivo },
        { name: "SOBRESCREVER", value: $sobrescrever }
      ],
      resources: { requests: { cpu: "50m", memory: "64Mi" }, limits: { cpu: "500m", memory: "256Mi" } },
      securityContext: { allowPrivilegeEscalation: false, readOnlyRootFilesystem: true,
                         capabilities: { drop: ["ALL"] } },
      volumeMounts: [{ name: "backups", mountPath: "/backups", readOnly: true },
                     { name: "tmp", mountPath: "/tmp" }]
    }],
    volumes: [{ name: "backups", persistentVolumeClaim: { claimName: ($release + "-backups"), readOnly: true } },
              { name: "tmp", emptyDir: { sizeLimit: "64Mi" } }]
  } }')"

kubectl -n "$NS" run "$POD" --rm -i --quiet --restart=Never --image="$IMAGEM" --overrides="$OVERRIDES"
