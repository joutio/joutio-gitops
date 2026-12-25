# AGENTS.md — joutio-gitops

Manifests Kubernetes et ArgoCD (app-of-apps) du cluster k3s de production : infrastructure de
données, applications, addons, supervision. Les machines sont provisionnées par
`joutio-infrastructure`.

Lire : `../../AGENTS.md`, puis **[`docs/ops/exploitation.md`](../../docs/ops/exploitation.md)**
(arborescence, conventions, déploiement, configuration, remise à zéro, pièges) et
[`docs/ops/observabilite.md`](../../docs/ops/observabilite.md). Secrets : [`RESEAL.md`](RESEAL.md).

## Dans ce dépôt

| Dossier | Contenu |
|---|---|
| `argocd/` | `root-app.yml`, une Application par app et addon (`applications/`), config OIDC (`config/`), Image Updater, identifiants du dépôt |
| `infrastructure/` | Postgres (`postgres-init.yml` : la base `joutio_app`), sauvegarde (`postgres-backup.yml`), config, secrets |
| `apps/<app>/` | `manifests.yml`, `kustomization.yml`, SealedSecrets, `autoscaling.yml` (HPA/PDB, web seulement), ingress |
| `monitoring/` | ServiceMonitors, Probes, `prometheus-rules.yml`, exporters, `dashboards/`, datasources, `alertmanager-config.yml`, secrets |
| `scripts/` | `seal-secrets.sh <cible>`, `reset.sh [--yes] [--media]`, `restore-postgres.sh <fichier>`, `reset-observability.sh` |

Apps : `app` (serveur `joutio-app`), `joutio-web`, `joutio-web-console`, `joutio-landing`, `minio`.

## Règles

- Rien en clair : tout secret passe par `scripts/seal-secrets.sh`.
- `joutio-app` : **1 réplique**, `strategy: Recreate`, aucun HPA (le temps réel et les minuteurs vivent dans le
  processus).
- `/actuator` ne sort pas du cluster : tout nouveau domaine vers `joutio-app` porte le middleware `actuator-deny`.
- Un Deployment piloté par HPA ne fixe pas `replicas`.
- Sondes tolérantes à la saturation. Ne pas les resserrer sans mesure.
- Les tags d'image sont écrits par Image Updater (git write-back) : ne pas les éditer à la main.
- Une nouvelle application exige son Application ArgoCD, ses secrets scellés et son ServiceMonitor.

## Commandes

```bash
for d in apps/*/ argocd/config argocd/repo-creds monitoring infrastructure; do kubectl kustomize "$d" >/dev/null || echo "KO $d"; done
./scripts/seal-secrets.sh <cible>      # SEALED_SECRETS_CERT=./sealed-secrets-cert.pem
./scripts/reset.sh --yes               # efface Postgres (voir docs/ops/exploitation.md)
```
