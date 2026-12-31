#!/usr/bin/env bash
#
# scripts/av_clamav_scan.sh
#
# Analyse antivirus (ClamAV) des fichiers d'une release GitHub.
#
# Usage :
#   bash scripts/av_clamav_scan.sh <dossier-des-assets>
#
# Produit, dans le dossier courant :
#   clamav-scan.log    sortie brute de clamscan (une ligne « fichier: OK|… FOUND »)
#   clamav-status.txt  métadonnées lues par scripts/av_report.mjs :
#                        exit_code=<code de sortie de clamscan>
#                        engine=<ClamAV x.y.z>
#                        signatures=<version de la base virale>
#                        signature_date=<date de la base virale>
#
# Codes de sortie :
#   0  aucun fichier infecté — ou analyse impossible (panne d'infrastructure,
#      tracée dans clamav-status.txt : une panne de miroir ne doit pas bloquer
#      la publication d'une release)
#   1  au moins un fichier détecté → la publication DOIT être bloquée
#   2  dossier introuvable (erreur d'appel)
#
# ClamAV est gratuit et ne demande aucune clé d'API. La base virale (~350 Mo)
# est retéléchargée à chaque exécution ; les miroirs officiels limitent le débit
# par IP et les runners GitHub sont mutualisés → 3 tentatives.
#
set -uo pipefail

DIR="${1:-release-assets}"
LOG="clamav-scan.log"
STATUS="clamav-status.txt"

if [ ! -d "$DIR" ]; then
  echo "::error::Dossier introuvable : $DIR"
  exit 2
fi

write_status() {
  {
    echo "exit_code=${1:-2}"
    echo "engine=${2:-}"
    echo "signatures=${3:-}"
    echo "signature_date=${4:-}"
  } >"$STATUS"
}

echo "[AV] Installation de ClamAV…"
sudo apt-get update -qq
sudo apt-get install -y -qq clamav

# Le paquet Ubuntu active le service `clamav-freshclam`, qui verrouille le
# journal et télécharge la base en tâche de fond : on le neutralise pour piloter
# la mise à jour nous-mêmes. (`systemctl` peut être absent des runners → `|| true`.)
sudo systemctl stop clamav-freshclam 2>/dev/null || true
sudo pkill -x freshclam 2>/dev/null || true

echo "[AV] Mise à jour de la base virale…"
FRESHCLAM_OK=0
for attempt in 1 2 3; do
  # `--log` explicite : évite le verrou sur /var/log/clamav/freshclam.log laissé
  # par le service `clamav-freshclam` du paquet Ubuntu.
  if sudo freshclam --stdout --log=/tmp/freshclam.log; then
    FRESHCLAM_OK=1
    break
  fi
  echo "::warning::freshclam : tentative ${attempt}/3 échouée (miroir saturé ?)."
  sleep 20
done

# `clamscan --version` → « ClamAV 1.4.5/27563/Thu Dec 31 09:12:00 2026 »
VERSION_LINE="$(clamscan --version 2>/dev/null | head -1 || true)"
ENGINE="$(printf '%s' "$VERSION_LINE" | cut -d/ -f1)"
SIGNATURES="$(printf '%s' "$VERSION_LINE" | cut -d/ -f2)"
SIGNATURE_DATE="$(printf '%s' "$VERSION_LINE" | cut -d/ -f3)"

if [ "$FRESHCLAM_OK" -ne 1 ]; then
  echo "::warning::Base virale ClamAV indisponible → analyse non exécutée (le rapport l'indiquera)."
  write_status 2 "$ENGINE" "" ""
  exit 0
fi

# --max-filesize / --max-scansize : les valeurs par défaut de ClamAV (25 Mo /
# 100 Mo) feraient SAUTER les APK et archives publiés sans rien analyser.
# --stdout : INDISPENSABLE en CI. Sans cette option, clamscan n'écrit le détail
# par fichier (« …: OK ») que si sa sortie est un terminal ; redirigée vers un
# fichier (cas d'un runner), il ne produit QUE le résumé → le rapport affichait
# « non analysé » pour tous les fichiers alors que le scan avait bien eu lieu.
echo "[AV] Analyse de ${DIR} (moteur ${ENGINE}, base ${SIGNATURES})…"
clamscan --recursive \
  --max-filesize=650M \
  --max-scansize=2000M \
  --stdout \
  "$DIR" >"$LOG" 2>&1
CLAM_CODE=$?

write_status "$CLAM_CODE" "$ENGINE" "$SIGNATURES" "$SIGNATURE_DATE"

if [ "$CLAM_CODE" -eq 1 ]; then
  echo "::error::ClamAV a détecté au moins un fichier infecté — publication bloquée."
  grep -E "FOUND[[:space:]]*$" "$LOG" || true
  exit 1
fi

if [ "$CLAM_CODE" -ne 0 ]; then
  echo "::warning::clamscan a échoué (code ${CLAM_CODE}) → analyse marquée « non exécutée »."
  exit 0
fi

echo "[AV] ClamAV : aucun fichier infecté ($(grep -c ': OK' "$LOG" || true) fichier(s) analysé(s))."
exit 0
