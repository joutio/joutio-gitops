#!/usr/bin/env bash
#
# Restaure une sauvegarde du bucket `joutio-backups` dans la base `joutio_app_restore`, recréée à chaque fois.
# La base `joutio_app` n'est pas touchée.
#
# Usage : ./scripts/restore-postgres.sh <fichier>     # par exemple 20261225-1817.dump
#         ./scripts/restore-postgres.sh --list
#
set -euo pipefail

NS="${JOUTIO_NS:-joutio-prod}"
FILE="${1:?usage: $0 <fichier>|--list}"
JOB=postgres-restore

if [[ "${FILE}" == "--list" ]]; then
  FETCH='mc ls local/joutio-backups'
  RESTORE='true'
else
  [[ "${FILE}" =~ ^[0-9]{8}-[0-9]{4}\.dump$ ]] || { echo "nom de sauvegarde inattendu : ${FILE}" >&2; exit 2; }
  FETCH="mc cp local/joutio-backups/${FILE} /dump/joutio.dump"
  RESTORE='dropdb -h postgres -U "$POSTGRES_USER" --if-exists joutio_app_restore
    createdb -h postgres -U "$POSTGRES_USER" joutio_app_restore
    pg_restore -h postgres -U "$POSTGRES_USER" -d joutio_app_restore --exit-on-error /dump/joutio.dump
    echo "restaurée dans joutio_app_restore"'
fi

kubectl -n "${NS}" delete job "${JOB}" --ignore-not-found >/dev/null
kubectl -n "${NS}" apply -f - >/dev/null <<EOF
apiVersion: batch/v1
kind: Job
metadata:
  name: ${JOB}
spec:
  backoffLimit: 0
  template:
    spec:
      restartPolicy: Never
      volumes:
        - name: dump
          emptyDir: {}
      initContainers:
        - name: fetch
          image: docker.io/bitnamilegacy/minio-client
          command: [bash, -ec]
          args:
            - |
              mc alias set local http://minio "\$MINIO_ROOT_USER" "\$MINIO_ROOT_PASSWORD" >/dev/null
              ${FETCH}
          envFrom:
            - secretRef:
                name: joutio-minio-secret
          volumeMounts:
            - name: dump
              mountPath: /dump
      containers:
        - name: restore
          image: postgres:16-alpine
          command: [sh, -ec]
          args:
            - |
$(printf '%s\n' "${RESTORE}" | sed 's/^ */              /')
          envFrom:
            - configMapRef:
                name: joutio-infra-config
          env:
            - name: PGPASSWORD
              valueFrom:
                secretKeyRef:
                  name: joutio-infra-secret
                  key: POSTGRES_PASSWORD
          volumeMounts:
            - name: dump
              mountPath: /dump
EOF

if ! kubectl -n "${NS}" wait --for=condition=complete "job/${JOB}" --timeout=600s >/dev/null; then
  kubectl -n "${NS}" logs "job/${JOB}" --all-containers >&2 || true
  echo "échec : job ${JOB} conservé pour inspection" >&2
  exit 1
fi
kubectl -n "${NS}" logs "job/${JOB}" --all-containers
kubectl -n "${NS}" delete job "${JOB}" >/dev/null
