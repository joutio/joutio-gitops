# Re-scellement des secrets Joutio

Procédure de (re)scellement de tous les secrets du namespace `joutio-prod`. Les jetons Telegram,
GHCR, Google et Resend viennent de leurs fournisseurs ; les autres valeurs sont générées.

## Source de vérité locale

Les valeurs sont stockées **hors du dépôt** dans :

```text
~/Homeware/joutio-secrets/prod-secrets.env   (mode 0600)
```

Ce fichier ne doit **jamais** être commité ni affiché dans un terminal partagé. Il contient
les secrets générés (Postgres, JWK identity, client secrets OIDC, MinIO, média,
Grafana admin, Google, Facebook, Resend, GHCR, RabbitMQ).

> Le token Telegram ne peut pas être régénéré sans BotFather ; il est réutilisé.
> Le token GHCR provient de `gh auth token` (compte `CNadjim`).

## Compte de RabbitMQ

`JOUTIO_BROKER_USERNAME` et `JOUTIO_BROKER_PASSWORD` ne viennent d'aucun fournisseur : les choisir une fois et les ajouter au
fichier des valeurs. RabbitMQ ne garde rien, un nouveau mot de passe s'applique en redémarrant `rabbitmq` puis `joutio-server`.

```bash
printf 'JOUTIO_BROKER_USERNAME=joutio\nJOUTIO_BROKER_PASSWORD=%s\n' "$(openssl rand -hex 24)" >> prod-secrets.env
```

## Procédure de re-scellement

### 1. Récupérer le certificat public

Avec un kubeconfig local :

```bash
kubeseal --fetch-cert \
  --controller-name sealed-secrets \
  --controller-namespace sealed-secrets \
  > /tmp/joutio-sealed-secrets.pem
```

Sans kubeconfig, via le nœud k3s :

```bash
KEY=$(ssh pi@192.168.1.150 \
  'sudo k3s kubectl -n sealed-secrets get secret \
   -l sealedsecrets.bitnami.com/sealed-secrets-key=active -o json' \
  | jq -r '.items | sort_by(.metadata.creationTimestamp) | last | .metadata.name')

ssh pi@192.168.1.150 \
  "sudo k3s kubectl -n sealed-secrets get secret $KEY -o jsonpath='{.data.tls\.crt}'" \
  | base64 -d > /tmp/joutio-sealed-secrets.pem
```

### 2. Charger les valeurs et sceller

```bash
cd devops/joutio-gitops
set -a
source ~/Homeware/joutio-secrets/prod-secrets.env
set +a
export SEALED_SECRETS_CERT=/tmp/joutio-sealed-secrets.pem

# Application + infrastructure
./scripts/seal-secrets.sh all

# Secrets hors `all`
./scripts/seal-secrets.sh argocd-oidc
./scripts/seal-secrets.sh argocd-repo-creds
./scripts/seal-secrets.sh argocd-registry
./scripts/seal-secrets.sh monitoring
```

`all` scelle `infra`, `broker`, `ghcr-pull`, `server`, `minio` et `media`.

### 3. Vérifier

```bash
# Aucun secret en clair (les valeurs ne sont pas affichées)
for f in $(git ls-files '*.yml'); do
  grep -q 'encryptedData' "$f" || continue
done

# Namespaces et noms
grep -R -A2 '^metadata:' apps/*/*sealed-secret.yml \
  argocd/config/sealed-secret.yml argocd/repo-creds/*.yml \
  monitoring/secrets/sealed-secret.yml infrastructure/*.yml | grep -E 'name:|namespace:'

# Build kustomize
for d in apps/*/ argocd/config argocd/repo-creds monitoring monitoring/secrets infrastructure; do
  kubectl kustomize "$d" >/dev/null || echo "KO $d"
done
```

## Points d'exploitation

- **ArgoCD OIDC** : `argocd/config` et `monitoring/secrets` sont **auto-synchronisés**
  sur le cluster. Après le déploiement de `joutio-prod`, il faut mettre à jour
  `argocd-secret` (`oidc.clientSecret`) et `argocd-cm` (`oidc.config`), puis redémarrer
  `argocd-server` (ou relancer le rôle `argocd_bootstrap`).
- **Grafana** : après application de `monitoring/secrets`, redémarrer le Deployment
  Grafana pour qu'il prenne le nouveau mot de passe admin et le nouveau client secret
  OIDC.

## Fichiers concernés

Un SealedSecret est lié à son nom et à son namespace : renommer un secret oblige à le resceller.

- `infrastructure/sealed-secret.yml`, `infrastructure/registry-secret.yml`
- `infrastructure/broker-sealed-secret.yml` (`joutio-broker-secret` : RabbitMQ et `joutio-server`)
- `apps/joutio-server/sealed-secret.yml` (`joutio-server-secret`)
- `apps/minio/sealed-secret.yml`, `apps/minio/media-sealed-secret.yml` (`joutio-media-secret`, lu aussi par `joutio-server`)
- `argocd/config/sealed-secret.yml`, `argocd/repo-creds/{sealed-secret,registry-secret}.yml`
- `monitoring/secrets/sealed-secret.yml`
