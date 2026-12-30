#!/usr/bin/env bash
#
# Génère les SealedSecrets du repo joutio-gitops.
#
# Prérequis :
#   export SEALED_SECRETS_CERT=./sealed-secrets-cert.pem   # kubeseal --fetch-cert > ...
#   kubectl + kubeseal disponibles
#
# Usage :
#   ./scripts/seal-secrets.sh all
#   ./scripts/seal-secrets.sh server
#   ./scripts/seal-secrets.sh broker
#   ./scripts/seal-secrets.sh infra
#   ./scripts/seal-secrets.sh ghcr-pull
#   ./scripts/seal-secrets.sh monitoring
#
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
: "${SEALED_SECRETS_CERT:?SEALED_SECRETS_CERT doit pointer vers le certificat public sealed-secrets}"

seal_generic() {
  local ns="$1" name="$2" out="$3"
  shift 3
  kubectl create secret generic "${name}" --namespace "${ns}" "$@" \
    --dry-run=client -o json \
    | kubeseal --cert "${SEALED_SECRETS_CERT}" --format=yaml \
    > "${ROOT_DIR}/${out}"
  echo "sealed: ${out}"
}

seal_docker() {
  local ns="$1" name="$2" out="$3"
  shift 3
  kubectl create secret docker-registry "${name}" --namespace "${ns}" "$@" \
    --dry-run=client -o json \
    | kubeseal --cert "${SEALED_SECRETS_CERT}" --format=yaml \
    > "${ROOT_DIR}/${out}"
  echo "sealed: ${out}"
}

# Ajoute un SealedSecret à un fichier multi-documents (sans écraser le contenu existant).
append_sealed_generic() {
  local ns="$1" name="$2" out="$3"
  shift 3
  kubectl create secret generic "${name}" --namespace "${ns}" "$@" \
    --dry-run=client -o json \
    | kubeseal --cert "${SEALED_SECRETS_CERT}" --format=yaml \
    >> "${ROOT_DIR}/${out}"
  echo "sealed: ${out} (${name})"
}

# Secret racine MinIO (StatefulSet + hook d'init `minio-init`).
seal_minio() {
  seal_generic joutio-prod joutio-minio-secret apps/minio/sealed-secret.yml \
    --from-literal=MINIO_ROOT_USER="${MINIO_ROOT_USER:?MINIO_ROOT_USER manquant}" \
    --from-literal=MINIO_ROOT_PASSWORD="${MINIO_ROOT_PASSWORD:?MINIO_ROOT_PASSWORD manquant}"
}

# Utilisateur applicatif MinIO (créé par le hook d'init, injecté dans joutio-server).
seal_media() {
  seal_generic joutio-prod joutio-media-secret apps/minio/media-sealed-secret.yml \
    --from-literal=JOUTIO_MEDIA_ACCESS_KEY="${JOUTIO_MEDIA_ACCESS_KEY:?JOUTIO_MEDIA_ACCESS_KEY manquant}" \
    --from-literal=JOUTIO_MEDIA_SECRET_KEY="${JOUTIO_MEDIA_SECRET_KEY:?JOUTIO_MEDIA_SECRET_KEY manquant}"
}

# Tout ce que lit joutio-server : clés de signature des jetons, connexion Google et Facebook, envoi d'e-mails (Resend),
# clients OIDC de Grafana et d'ArgoCD.
seal_server() {
  seal_generic joutio-prod joutio-server-secret apps/joutio-server/sealed-secret.yml \
    --from-literal=JOUTIO_IDENTITY_JWK="${IDENTITY_JWK:?IDENTITY_JWK manquant}" \
    --from-literal=JOUTIO_OAUTH2_GOOGLE_CLIENT_ID="${JOUTIO_OAUTH2_GOOGLE_CLIENT_ID:?JOUTIO_OAUTH2_GOOGLE_CLIENT_ID manquant}" \
    --from-literal=JOUTIO_OAUTH2_GOOGLE_CLIENT_SECRET="${JOUTIO_OAUTH2_GOOGLE_SECRET:?JOUTIO_OAUTH2_GOOGLE_SECRET manquant}" \
    --from-literal=JOUTIO_OAUTH2_FACEBOOK_CLIENT_SECRET="${JOUTIO_OAUTH2_FACEBOOK_SECRET:?JOUTIO_OAUTH2_FACEBOOK_SECRET manquant}" \
    --from-literal=JOUTIO_MAIL_API_KEY="${JOUTIO_MAIL_API_KEY:?JOUTIO_MAIL_API_KEY manquant}" \
    --from-literal=JOUTIO_GRAFANA_CLIENT_SECRET="${GRAFANA_OIDC_CLIENT_SECRET:?GRAFANA_OIDC_CLIENT_SECRET manquant}" \
    --from-literal=JOUTIO_ARGOCD_CLIENT_SECRET="${ARGOCD_OIDC_CLIENT_SECRET:?ARGOCD_OIDC_CLIENT_SECRET manquant}"
}

# Compte de RabbitMQ, lu par le courtier et par joutio-server.
seal_broker() {
  seal_generic joutio-prod joutio-broker-secret infrastructure/broker-sealed-secret.yml \
    --from-literal=JOUTIO_BROKER_USERNAME="${JOUTIO_BROKER_USERNAME:?JOUTIO_BROKER_USERNAME manquant}" \
    --from-literal=JOUTIO_BROKER_PASSWORD="${JOUTIO_BROKER_PASSWORD:?JOUTIO_BROKER_PASSWORD manquant}"
}

# Secret OIDC ArgoCD (namespace `argocd`) : lu par le rôle Ansible
# `argocd_bootstrap` pour renseigner `oidc.clientSecret` dans `argocd-secret`.
seal_argocd_oidc() {
  seal_generic argocd joutio-argocd-oidc argocd/config/sealed-secret.yml \
    --from-literal=client-secret="${ARGOCD_OIDC_CLIENT_SECRET:?ARGOCD_OIDC_CLIENT_SECRET manquant}"
}

seal_infra() {
  seal_generic joutio-prod joutio-infra-secret infrastructure/sealed-secret.yml \
    --from-literal=POSTGRES_PASSWORD="${INFRA_POSTGRES_PASSWORD:?INFRA_POSTGRES_PASSWORD manquant}"
}

seal_ghcr() {
  seal_docker joutio-prod ghcr-pull infrastructure/registry-secret.yml \
    --docker-server=ghcr.io \
    --docker-username="${GHCR_USERNAME:?GHCR_USERNAME manquant}" \
    --docker-password="${GHCR_TOKEN:?GHCR_TOKEN manquant}" \
    --docker-email="${GHCR_EMAIL:-unused@joutio.local}"
}

# Credential ArgoCD pour le dépôt GitOps. Le dépôt est public aujourd'hui, mais on garde
# un credential dédié pour les futurs dépôts privés et pour éviter un changement de
# bootstrap le jour où il le deviendra.
seal_argocd_repo_creds() {
  kubectl create secret generic joutio-gitops-repo-creds --namespace argocd \
    --from-literal=type=git \
    --from-literal=url=https://github.com/joutio/joutio-gitops.git \
    --from-literal=username="${GHCR_USERNAME:?GHCR_USERNAME manquant}" \
    --from-literal=password="${GHCR_TOKEN:?GHCR_TOKEN manquant}" \
    --dry-run=client -o json \
    | jq '.metadata.labels["argocd.argoproj.io/secret-type"]="repo-creds"' \
    | kubeseal --cert "${SEALED_SECRETS_CERT}" --format=yaml \
    > "${ROOT_DIR}/argocd/repo-creds/sealed-secret.yml"
  echo "sealed: argocd/repo-creds/sealed-secret.yml"
}

# Secret de pull GHCR du namespace argocd (ArgoCD Image Updater).
seal_argocd_registry() {
  seal_docker argocd ghcr-pull argocd/repo-creds/registry-secret.yml \
    --docker-server=ghcr.io \
    --docker-username="${GHCR_USERNAME:?GHCR_USERNAME manquant}" \
    --docker-password="${GHCR_TOKEN:?GHCR_TOKEN manquant}" \
    --docker-email="${GHCR_EMAIL:-unused@joutio.local}"
}

# Secrets de la stack d'observabilité (namespace `monitoring`).
seal_monitoring() {
  local out="monitoring/secrets/sealed-secret.yml"
  : > "${ROOT_DIR}/${out}"

  append_sealed_generic monitoring grafana-admin "${out}" \
    --from-literal=admin-user="${GRAFANA_ADMIN_USER:-admin}" \
    --from-literal=admin-password="${GRAFANA_ADMIN_PASSWORD:?GRAFANA_ADMIN_PASSWORD manquant}"

  append_sealed_generic monitoring grafana-oidc "${out}" \
    --from-literal=GF_AUTH_GENERIC_OAUTH_CLIENT_SECRET="${GRAFANA_OIDC_CLIENT_SECRET:?GRAFANA_OIDC_CLIENT_SECRET manquant}"

  append_sealed_generic monitoring telegram-alertmanager "${out}" \
    --from-literal=bot-token="${TELEGRAM_BOT_TOKEN:?TELEGRAM_BOT_TOKEN manquant}"
}

seal_all() {
  seal_infra
  seal_broker
  seal_ghcr
  seal_server
  seal_minio
  seal_media
}

case "${1:-all}" in
  all) seal_all ;;
  server) seal_server ;;
  infra) seal_infra ;;
  broker) seal_broker ;;
  ghcr-pull) seal_ghcr ;;
  minio) seal_minio ;;
  media) seal_media ;;
  argocd-oidc) seal_argocd_oidc ;;
  argocd-repo-creds) seal_argocd_repo_creds ;;
  argocd-registry) seal_argocd_registry ;;
  monitoring) seal_monitoring ;;
  *)
    echo "usage: $0 [all|server|infra|broker|ghcr-pull|minio|media|argocd-oidc|argocd-repo-creds|argocd-registry|monitoring]" >&2
    exit 1
    ;;
esac
