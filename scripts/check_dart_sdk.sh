#!/usr/bin/env bash
#
# scripts/check_dart_sdk.sh
#
# Vérifie que le SDK Dart installé respecte la contrainte `environment: sdk:`
# déclarée dans `pubspec.yaml` (ex. `">=3.6.0 <4.0.0"` ou `"^3.6.0"`).
#
# Étape de la CI (`.github/workflows/ci.yml`) : donne un message d'erreur
# explicite si le SDK fourni par le runner (Flutter stable) est plus ancien
# (ou plus récent) que ce que le projet déclare, avant `flutter analyze` et
# `flutter test`.
#
# Usage :
#   bash scripts/check_dart_sdk.sh

set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
PUBSPEC="$ROOT_DIR/pubspec.yaml"

if [ ! -f "$PUBSPEC" ]; then
  echo "✗ pubspec.yaml introuvable : $PUBSPEC" >&2
  exit 1
fi

# ── Contrainte déclarée dans pubspec.yaml (bloc `environment:`) ─────────────
CONSTRAINT="$(awk '
  /^environment:/ { in_env = 1; next }
  in_env && /^[^[:space:]#]/ { in_env = 0 }
  in_env && /^[[:space:]]+sdk:/ {
    sub(/^[[:space:]]+sdk:[[:space:]]*/, "")
    gsub(/["'"'"']/, "")
    sub(/[[:space:]]+#.*$/, "")
    print
    exit
  }
' "$PUBSPEC" | tr ',' ' ')"

if [ -z "$CONSTRAINT" ]; then
  echo "✗ Contrainte Dart introuvable dans pubspec.yaml (bloc environment: sdk:)" >&2
  exit 1
fi

# ── Version du SDK installé ────────────────────────────────────────────────
RAW_DART_VERSION="$(dart --version 2>&1 || true)"
DART_VERSION="$(printf '%s' "$RAW_DART_VERSION" \
  | sed -E 's/.*version:[[:space:]]*([0-9]+(\.[0-9]+)*).*/\1/')"

if ! printf '%s' "$DART_VERSION" | grep -Eq '^[0-9]+(\.[0-9]+)*$'; then
  echo "✗ Impossible de déterminer la version du SDK Dart : $RAW_DART_VERSION" >&2
  exit 1
fi

echo "Contrainte pubspec.yaml : $CONSTRAINT"
echo "SDK Dart installé       : $DART_VERSION"

# ── Comparaison de versions (segment par segment, complétée à 3 segments) ──
pad3() {
  local v="$1"
  while [ "$(printf '%s' "$v" | tr -cd '.' | wc -c)" -lt 2 ]; do
    v="$v.0"
  done
  printf '%s' "$v"
}

# ver_lt A B → vrai si A < B (comparaison numérique, compatible « 3.9 » < « 3.14 »)
ver_lt() {
  local a b
  a="$(pad3 "$1")"
  b="$(pad3 "$2")"
  [ "$a" != "$b" ] && [ "$(printf '%s\n%s\n' "$a" "$b" | sort -V | head -n1)" = "$a" ]
}

# satisfies <token> <version installée>
# Tokens acceptés : >=X.Y.Z, >X.Y.Z, <=X.Y.Z, <X.Y.Z, ^X.Y.Z, X.Y.Z
satisfies() {
  local tok="$1" cur="$2" ver major op

  # Contrainte « caret » : ^X.Y.Z ⇒ >= X.Y.Z et < (X+1).0.0
  if [ "${tok#^}" != "$tok" ]; then
    ver="${tok#^}"
    major="${ver%%.*}"
    if ver_lt "$cur" "$ver"; then
      return 1
    fi
    if ver_lt "$cur" "$((major + 1)).0.0"; then
      return 0
    fi
    return 1
  fi

  case "$tok" in
    ">="*) op=">=" ; ver="${tok:2}" ;;
    "<="*) op="<=" ; ver="${tok:2}" ;;
    ">"*)  op=">"  ; ver="${tok:1}" ;;
    "<"*)  op="<"  ; ver="${tok:1}" ;;
    *)     op="="  ; ver="$tok" ;;
  esac

  # Un joker (ex. « 3.x ») ou un token non numérique n'est pas évalué ici.
  if ! printf '%s' "$ver" | grep -Eq '^[0-9]+(\.[0-9]+)*$'; then
    return 0
  fi

  case "$op" in
    ">=") [ "$cur" = "$ver" ] || ! ver_lt "$cur" "$ver" ;;
    ">")  ver_lt "$ver" "$cur" ;;
    "<=") [ "$cur" = "$ver" ] || ver_lt "$cur" "$ver" ;;
    "<")  ver_lt "$cur" "$ver" ;;
    "=")  [ "$cur" = "$ver" ] ;;
  esac
}

# ── Évaluation de chaque terme de la contrainte ────────────────────────────
STATUS=0
for TOKEN in $CONSTRAINT; do
  case "$TOKEN" in
    ">="*|"<="*|">"*|"<"*|"^"*|[0-9]*)
      if satisfies "$TOKEN" "$DART_VERSION"; then
        echo "  ✓ $TOKEN"
      else
        echo "  ✗ $TOKEN (SDK installé : $DART_VERSION)"
        STATUS=1
      fi
      ;;
    *)
      echo "  · $TOKEN (terme ignoré)"
      ;;
  esac
done

if [ "$STATUS" -ne 0 ]; then
  echo "✗ Le SDK Dart installé ($DART_VERSION) ne respecte pas la contrainte « $CONSTRAINT »." >&2
  echo "  Mettez à jour Flutter (canal stable) ou ajustez environment: sdk: dans pubspec.yaml." >&2
  exit 1
fi

echo "✅ SDK Dart $DART_VERSION compatible avec « $CONSTRAINT »."
