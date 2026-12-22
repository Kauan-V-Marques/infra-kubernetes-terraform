# Operations runbook

Day-2 tasks for the almoxarifado deployment. Commands assume the defaults (`almox` namespace, `almoxarifado` release); adjust `NS`/`RELEASE` for other environments.

## Health checks

| Endpoint | Used by | Meaning |
|---|---|---|
| `/api/health` | startup and liveness probes | the Node.js process is up. It does **not** touch the database, so a database outage never restarts the API |
| `/api/health/ready` | readiness probe | the API can run `select 1` on PostgreSQL. While it fails, the pod is removed from the Service endpoints and the Gateway stops sending it traffic |

So "API pods NotReady but not restarting" is the expected picture while the database is down, and they come back by themselves when it recovers:

```bash
kubectl -n almox get pods -l app.kubernetes.io/component=api      # READY 0/1, RESTARTS 0
kubectl -n almox get pods -l app.kubernetes.io/component=postgres # the real problem
```

## Backups

A CronJob runs `pg_dump --format=custom` every day at 03:15 (America/Sao_Paulo) into the `almoxarifado-backups` volume, which Terraform creates outside the Helm release. Each dump is written to a temporary file, verified with `pg_restore --list` and only then renamed; the newest 7 are kept (`backup.manter`).

```bash
make backup                                                    # run one now and print the log
kubectl -n almox get cronjob,jobs -l app.kubernetes.io/component=backup
kubectl -n almox logs job/<job-name>                           # "backup ok: /backups/almox-...dump (1.2M), 7 no volume"
```

Change the schedule, time zone, retention or volume size through the Terraform variable:

```hcl
backup = { horario = "0 */6 * * *", fuso = "UTC", manter = 28, tamanho = "10Gi" }
```

> The dumps live in the same cluster. For real disaster recovery, copy them off-site (object storage, another region) with a second job or the storage provider's snapshot feature.

## Restoring

`scripts/restaurar-backup.sh` starts a short-lived pod with the backups volume mounted read-only, under the same restrictions as the backup job and with the label the database NetworkPolicy accepts.

```bash
# 1. Restore the newest dump into a separate database and inspect it
scripts/restaurar-backup.sh
kubectl -n almox exec almoxarifado-postgres-0 -- psql -h 127.0.0.1 -U almox -d almox_restaurado -c 'select count(*) from components'

# 2. A specific dump
scripts/restaurar-backup.sh --arquivo almox-20261222T061500Z.dump

# 3. Replace the live data (stop the API first so nothing writes during the restore)
kubectl -n almox scale deploy/almoxarifado-api --replicas=0   # the HPA min is restored by the next terraform apply
scripts/restaurar-backup.sh --sobrescrever
terraform -chdir=terraform apply -var-file=kind.tfvars -var versao=<tag>
```

The CI restores a fresh dump on every push (into `almox_restaurado`) and checks that a record created minutes earlier is there.

## Alerts

With `monitoramento = { instalar = true, versao_chart = "<x.y.z>" }`, Terraform installs kube-prometheus-stack and the chart ships a `PrometheusRule` plus the "Almoxarifado" Grafana dashboard.

| Alert | Severity | What to check |
|---|---|---|
| `AlmoxApiSemReplicasProntas` | critical | almost always the database: `AlmoxPostgresFora` usually fires too. Check `almoxarifado-postgres-0` events and logs |
| `AlmoxApiReplicasIndisponiveis` | warning | pods stuck in `Pending` (quota or node capacity: `kubectl describe pod`) or failing readiness |
| `AlmoxPostgresFora` | critical | `kubectl -n almox describe pod almoxarifado-postgres-0`; volume full? node lost? |
| `AlmoxPodsReiniciando` | warning | `kubectl logs --previous`; `OOMKilled` means the memory limit is too low |
| `AlmoxHpaNoMaximo` | warning | sustained load: raise `replicas.api_max` (and `cota` if needed) or find the hot endpoint |
| `AlmoxTaxaDeErros` | critical | 5xx ratio measured at the Gateway; correlate with deploys and database alerts |
| `AlmoxLatenciaAlta` | warning | p95 of the API at the Gateway; slow queries or CPU throttling (`container_cpu_cfs_throttled_seconds_total`) |
| `AlmoxVolumeQuaseCheio` | warning | grow the PVC (`tamanho_banco` / `backup.tamanho`) or reduce `backup.manter` |
| `AlmoxBackupAtrasado` | critical | no successful backup for 26 h: look at the latest job logs |
| `AlmoxBackupFalhou` | warning | `kubectl -n almox logs job/<job>`; common causes are a full volume or the database being down at 03:15 |

Open Grafana with the command in the `grafana` Terraform output (port-forward plus the generated password).

## Quotas and limits

The namespace has a `ResourceQuota` (`almoxarifado-cota`) and a `LimitRange` (`almoxarifado-limites`):

```bash
kubectl -n almox describe resourcequota almoxarifado-cota
```

Defaults fit the HPA maximum of 5 API pods plus one surge pod, the front, the database, a backup and the `helm test` pod. When raising `replicas.api_max`, raise `cota.pods` and `cota.cpu_limits` too; Terraform refuses a plan where the pod quota is too small for the HPA maximum.

## Scaling

| Knob | Where |
|---|---|
| API minimum/maximum replicas | `replicas = { api_min, api_max, web }` |
| CPU target, optional memory target, scale-up/down speed | chart values `api.autoscaling.*` |
| Database volume | `tamanho_banco` (grow only; the StorageClass must allow expansion) |
