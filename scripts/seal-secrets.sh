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
#   ./scripts/seal-secrets.sh identity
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

# Utilisateur applicatif MinIO (créé par le hook d'init, injecté dans joutio-app).
seal_bff_media() {
  seal_generic joutio-prod joutio-bff-media apps/minio/media-sealed-secret.yml \
    --from-literal=JOUTIO_MEDIA_ACCESS_KEY="${JOUTIO_MEDIA_ACCESS_KEY:?JOUTIO_MEDIA_ACCESS_KEY manquant}" \
    --from-literal=JOUTIO_MEDIA_SECRET_KEY="${JOUTIO_MEDIA_SECRET_KEY:?JOUTIO_MEDIA_SECRET_KEY manquant}"
}

# Les secrets `joutio-identity*` et `joutio-bff-media` sont lus par joutio-app. Ils gardent leur nom : un SealedSecret
# est lié à son nom, les renommer obligerait à tout resceller.
# Principal : clés de signature des jetons et client OAuth2 Google (login social).
seal_identity() {
  seal_generic joutio-prod joutio-identity-secret apps/app/sealed-secret.yml \
    --from-literal=JOUTIO_IDENTITY_JWK="${IDENTITY_JWK:?IDENTITY_JWK manquant}" \
    --from-literal=JOUTIO_OAUTH2_GOOGLE_CLIENT_ID="${JOUTIO_OAUTH2_GOOGLE_CLIENT_ID:?JOUTIO_OAUTH2_GOOGLE_CLIENT_ID manquant}" \
    --from-literal=JOUTIO_OAUTH2_GOOGLE_SECRET="${JOUTIO_OAUTH2_GOOGLE_SECRET:?JOUTIO_OAUTH2_GOOGLE_SECRET manquant}"
}

# Secret additionnel d'identity : App Secret Facebook (login social web/mobile).
# Séparé du secret principal pour ne pas avoir à le resceller en entier.
seal_identity_facebook() {
  seal_generic joutio-prod joutio-identity-facebook apps/app/facebook-sealed-secret.yml \
    --from-literal=JOUTIO_OAUTH2_FACEBOOK_SECRET="${JOUTIO_OAUTH2_FACEBOOK_SECRET:?JOUTIO_OAUTH2_FACEBOOK_SECRET manquant}"
}

# Secret additionnel d'identity : clé API Resend pour les codes de connexion OTP email.
# Séparé du secret principal pour ne pas avoir à le resceller en entier.
seal_identity_mail() {
  seal_generic joutio-prod joutio-identity-mail apps/app/mail-sealed-secret.yml \
    --from-literal=JOUTIO_MAIL_API_KEY="${JOUTIO_MAIL_API_KEY:?JOUTIO_MAIL_API_KEY manquant}"
}

# Secret additionnel d'identity : client OIDC `grafana` (confidentiel).
# Séparé du secret principal pour ne pas avoir à le resceller en entier.
seal_identity_grafana() {
  seal_generic joutio-prod joutio-identity-grafana apps/app/grafana-sealed-secret.yml \
    --from-literal=JOUTIO_GRAFANA_CLIENT_SECRET="${GRAFANA_OIDC_CLIENT_SECRET:?GRAFANA_OIDC_CLIENT_SECRET manquant}"
}

# Secret additionnel d'identity : client OIDC `argocd` (confidentiel).
# Séparé du secret principal pour ne pas avoir à le resceller en entier.
seal_identity_argocd() {
  seal_generic joutio-prod joutio-identity-argocd apps/app/argocd-sealed-secret.yml \
    --from-literal=JOUTIO_ARGOCD_CLIENT_SECRET="${ARGOCD_OIDC_CLIENT_SECRET:?ARGOCD_OIDC_CLIENT_SECRET manquant}"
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
  seal_ghcr
  seal_identity
  if [ -n "${JOUTIO_OAUTH2_FACEBOOK_SECRET:-}" ]; then
    seal_identity_facebook
  else
    echo "skip: identity-facebook (JOUTIO_OAUTH2_FACEBOOK_SECRET absent)"
  fi
  seal_minio
  seal_bff_media
}

case "${1:-all}" in
  all) seal_all ;;
  identity) seal_identity ;;
  identity-facebook) seal_identity_facebook ;;
  identity-mail) seal_identity_mail ;;
  identity-grafana) seal_identity_grafana ;;
  identity-argocd) seal_identity_argocd ;;
  argocd-oidc) seal_argocd_oidc ;;
  infra) seal_infra ;;
  ghcr-pull) seal_ghcr ;;
  argocd-repo-creds) seal_argocd_repo_creds ;;
  argocd-registry) seal_argocd_registry ;;
  monitoring) seal_monitoring ;;
  minio) seal_minio ;;
  bff-media) seal_bff_media ;;
  *)
    echo "usage: $0 [all|infra|ghcr-pull|argocd-repo-creds|argocd-registry|monitoring|identity|identity-facebook|identity-mail|identity-grafana|identity-argocd|argocd-oidc|minio|bff-media]" >&2
    exit 1
    ;;
esac
