<p align="center">
  <img src="https://capsule-render.vercel.app/api?type=waving&color=0:0D1117,50:1F6FEB,100:58A6FF&height=110&section=header" alt="" width="100%">
</p>

<h1 align="center">Almoxarifado Infrastructure: Kubernetes, Helm and Terraform</h1>

<p align="center"><b>Kubernetes · Helm · Terraform · Gateway API · tested on a real cluster in CI</b></p>

<p align="center">
  <a href="https://github.com/Kauan-V-Marques/infra-kubernetes-terraform/actions/workflows/ci.yml"><img src="https://github.com/Kauan-V-Marques/infra-kubernetes-terraform/actions/workflows/ci.yml/badge.svg" alt="CI"></a>
  <img src="https://img.shields.io/badge/Kubernetes-1.34-326CE5?logo=kubernetes&logoColor=white" alt="Kubernetes">
  <img src="https://img.shields.io/badge/Terraform-1.16-844FBA?logo=terraform&logoColor=white" alt="Terraform">
  <img src="https://img.shields.io/badge/Helm-3-0F1689?logo=helm&logoColor=white" alt="Helm">
  <img src="https://img.shields.io/badge/Gateway%20API-v1.6-326CE5" alt="Gateway API">
</p>

<p align="center">
  <a href="#architecture">Architecture</a> ·
  <a href="#what-the-ci-proves">What the CI proves</a> ·
  <a href="#design-decisions">Design decisions</a> ·
  <a href="#running-locally">Running locally</a> ·
  <a href="#project-structure">Project structure</a>
</p>

---

Deploys [almoxarifado-robotica](https://github.com/Kauan-V-Marques/almoxarifado-robotica) (a robotics team's parts inventory: React + Fastify API + PostgreSQL) to Kubernetes. **Terraform** provisions both the **platform** (Gateway, TLS, metrics) and the **application** (namespace, secrets, Helm chart).

On every push, GitHub Actions spins up a **real 3-node cluster (kind)**, runs the full deployment and tests it from the outside over HTTPS, like a user would. Then it breaks things on purpose and checks that nothing goes down:

- replaces every replica **under load** without losing a single request;
- kills the database and checks that the data is still there;
- tries to reach what it should not.

> Resource names, Terraform variables and script names are in Portuguese (`almoxarifado` = stockroom, `plataforma` = platform, `versao` = version), matching the application.

## Stack

| Area | Tooling |
| --- | --- |
| Cluster | Kubernetes 1.34 on kind (1 control plane + 2 workers), Gateway API v1.6 CRDs |
| Infrastructure as code | Terraform 1.16 (kubernetes, helm, random, tls providers), two modules |
| Packaging | Helm 3 chart with `values.schema.json` and `helm test` |
| Ingress | Traefik as the Gateway API implementation, HTTP → HTTPS redirect |
| Testing | `terraform test` with mocked providers, helm-unittest, kubeconform, smoke tests on kind |
| Security | Trivy (IaC and images), Pod Security "restricted", NetworkPolicies |
| CI | GitHub Actions with pinned, checksum-verified tools |

## Architecture

```mermaid
flowchart LR
    U[Browser / curl] -->|":80 → 301"| GW
    U -->|":443 TLS"| GW
    subgraph cluster [kind cluster: 1 control plane + 2 workers]
        subgraph ns-gateway [namespace gateway]
            GW[Traefik<br/>Gateway API]
        end
        subgraph ns-almox [namespace almox · Pod Security restricted]
            R{{HTTPRoute}}
            W[web nginx<br/>2 replicas]
            A[Fastify API<br/>2–5 replicas · HPA]
            P[(PostgreSQL 18<br/>StatefulSet + volume)]
        end
        MS[metrics-server]
    end
    GW --> R
    R -->|/| W
    R -->|/api| A
    A --> P
    MS -.CPU.-> A
```

| Layer | Created by | Contents |
|---|---|---|
| Cluster | `scripts/criar-cluster.sh` | kind with 3 nodes (Kubernetes 1.34) + Gateway API CRDs |
| Platform | Terraform, [`modules/plataforma`](terraform/modules/plataforma) | Traefik as the Gateway (HTTP + HTTPS), TLS certificate, metrics-server |
| Application | Terraform, [`modules/almoxarifado`](terraform/modules/almoxarifado) | Restricted namespace, generated passwords, Secret and the chart release |
| Manifests | Chart [`charts/almoxarifado`](charts/almoxarifado) | Deployments, StatefulSet, Services, HTTPRoutes, HPA, PDBs, NetworkPolicies, `helm test` |

### Deployment pipeline

```mermaid
flowchart LR
    subgraph validation [validation job · no cluster]
        L[helm lint +<br/>kubeconform] --> UT[helm-unittest<br/>41 tests]
        UT --> TF[terraform fmt,<br/>validate, test<br/>19 tests]
        TF --> TV[Trivy<br/>IaC scan]
    end
    subgraph kind [kind job · real cluster]
        C[create cluster +<br/>build images] --> AP[terraform apply]
        AP --> HT[helm test]
        HT --> SM[smoke test +<br/>chaos checks]
        SM --> DR[plan: no drift]
        DR --> DS[terraform destroy]
    end
    validation --> kind
```

## What the CI proves

**Validation (no cluster):**

| Step | What it checks |
|---|---|
| `helm lint` + **kubeconform** | Manifests are valid against the Kubernetes 1.34 schema, including the HTTPRoute |
| **helm-unittest** (41 tests) | Rendered fields per template: HPA vs fixed replicas, rollout strategy, `pg_isready` with explicit user/database, secrets only via `secretKeyRef`, restricted security contexts, routes and redirect, deny-all NetworkPolicies, PVC retention, `helm test` hook. Plus every input the chart must refuse: missing tag, `latest`, missing Secret, unknown keys, invalid database name or volume size, repository with a tag, HPA max below min |
| `terraform test` (19 tests) | Mocked providers: variable validation (immutable tag, replicas, DNS hostname, image repository, volume size, NodePort range), NodePort on kind × LoadBalancer in production, Gateway closed to namespaces without permission, passwords kept out of the Helm values |
| **Trivy** | Insecure configuration in the manifests and in Terraform. CI fails on HIGH/CRITICAL |

**Deployment on kind:**

| Step | What it checks |
|---|---|
| `terraform apply` | Brings up the platform and the application from scratch and waits until everything is ready |
| `helm test` | From inside the cluster: API and front respond, and a pod that is not the API **cannot** open the database |
| Smoke test | HTTP→HTTPS redirect, SPA routing, security headers, login, `HttpOnly; Secure; SameSite=Strict` cookie, refresh, creating a record |
| **Rollout under load** | Restarts every API and front pod while requests keep flowing: **zero failures** |
| **Database restart** | Deletes the PostgreSQL pod: the StatefulSet recreates it, the data survives on the volume and **no API pod restarts** |
| Network isolation | A pod in another namespace tries to reach the API and the database directly: blocked |
| Autoscaling | The HPA reads the API's CPU through metrics-server |
| No drift | `terraform plan` right after the apply has nothing to change |
| `terraform destroy` | The full lifecycle works |

## Design decisions

| Decision | Why |
|---|---|
| **Gateway API** (HTTPRoute) instead of Ingress | It is the current Kubernetes standard. The Gateway belongs to the platform and routes belong to each application. Only namespaces with the access label can attach routes |
| Front and API on the **same host** (`/` and `/api`) | The refresh cookie stays same-site and the browser needs no CORS |
| Secrets generated by **Terraform** into a Secret | Passwords never go through Git or the Helm values (which are visible in the release). A test enforces this |
| Pod Security **restricted** on the namespaces | No root, no privilege escalation, `drop: ALL`, seccomp and a **read-only root filesystem** (nginx and PostgreSQL only write to `emptyDir` volumes) |
| **NetworkPolicy** deny-all + exceptions | Only the Gateway reaches the front and the API, and only the API reaches the database |
| `maxUnavailable: 0`, `preStop` and PDB | Rollouts replace one replica at a time. A pod leaves the rotation before getting SIGTERM, and a node drain never takes down every replica |
| `startupProbe` separate from `livenessProbe` | Migrations run at API startup without Kubernetes thinking it hung |
| HPA instead of fixed `replicas` | If the Deployment pinned replicas, every deploy would undo the scaling. The chart omits the field when the HPA is on (and a unit test checks it) |
| Inputs validated **twice** | Terraform variable validations mirror the chart schema, so a typo fails at `plan` instead of halfway through an `apply` that already created the namespace and secrets |
| Tools with **verified SHA-256** | [`instalar-ferramentas.sh`](scripts/instalar-ferramentas.sh) downloads pinned versions (including the helm-unittest plugin) and checks the published checksum. No `curl \| sh` and no third-party actions on moving tags |
| **Immutable** image tags | The tag is the application commit. `latest` is refused by the chart and by Terraform |

### Application changes Kubernetes required

Running several replicas exposed three problems in [almoxarifado-robotica](https://github.com/Kauan-V-Marques/almoxarifado-robotica), fixed there with tests:

1. **Concurrent migrations:** two replicas starting together tried to create the same tables. Database setup now runs under a PostgreSQL *advisory lock*.
2. **Login rate limit behind the proxy:** every client showed up with the Gateway's IP. With `TRUST_PROXY`, the limit applies per client (`X-Forwarded-For`).
3. **A database restart crashed the API:** an idle connection that dropped emitted `error` with no handler and Node exited. The "database restart" test here is what keeps it from coming back.

## Running locally

You need Docker, [kind](https://kind.sigs.k8s.io), kubectl, Helm and Terraform (`make ferramentas` installs pinned versions on Linux amd64). Clone this repository next to `almoxarifado-robotica`:

```bash
make cluster     # kind with 3 nodes + Gateway API CRDs
make imagens     # build the images from ../almoxarifado-robotica and kind load them
make deploy      # terraform apply
make teste       # helm test + smoke test
```

Then open https://almox.localhost (self-signed certificate) and sign in with `capitao@almox.dev` / `robotica123` (demo data).

```bash
make validar     # validation only, no cluster (lint, kubeconform, helm-unittest, terraform test)
make destruir    # delete the cluster
```

For another environment only the values change ([`producao.tfvars.example`](terraform/producao.tfvars.example)): images in a registry, LoadBalancer instead of NodePort, a cert-manager certificate and more replicas.

## Project structure

```text
charts/almoxarifado/      Helm chart (templates, values.schema.json, helm test)
  tests/                  helm-unittest suites (excluded from the package by .helmignore)
terraform/
  main.tf                 wires the modules together
  modules/plataforma/     Traefik (Gateway API), TLS, metrics-server
  modules/almoxarifado/   namespace, secrets and the chart release
  tests/                  terraform test (mocked providers)
  kind.tfvars             local / CI environment
kind/cluster.yaml         3-node cluster with ports 80/443 mapped
scripts/                  tools, cluster, images, chart validation and smoke test
```

## License

[MIT](LICENSE)

---

<p align="center">
  Made by <a href="https://github.com/Kauan-V-Marques"><b>Kauan Victor Marques</b></a> ·
  <a href="https://kauan-v-marques.github.io/curriculo/">Résumé</a> ·
  <a href="https://github.com/Kauan-V-Marques?tab=repositories">More projects</a>
</p>

<p align="center">
  <img src="https://capsule-render.vercel.app/api?type=waving&color=0:0D1117,50:1F6FEB,100:58A6FF&height=80&section=footer" alt="" width="100%">
</p>
