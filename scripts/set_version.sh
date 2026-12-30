#!/usr/bin/env bash
#
# scripts/set_version.sh
#
# Grave la version cible dans `pubspec.yaml` AVANT de lancer `flutter build`,
# afin que les exécutables (Windows, Linux, Android) embarquent la bonne
# version lue par `package_info_plus` et utilisée par le gestionnaire de
# mises à jour (voir lib/services/github_update_service.dart).
#
# Sans cette étape, un build déclenché via `.github/workflows/release.yml`
# (tag `v*` ou dispatch manuel `version`) conserverait l'ancienne version de
# `pubspec.yaml`, ce qui provoquerait des messages « mise à jour disponible »
# en boucle alors que l'application est déjà à jour.
#
# Usage :
#   bash scripts/set_version.sh <version>          # version explicite
#   bash scripts/set_version.sh                    # version non spécifiée → +1 mineure
#   bash scripts/set_version.sh --bump patch       # +1 patch (ou minor | major)
#   bash scripts/set_version.sh --print [...]      # affiche la version cible, sans écrire
#
# <version> accepte `v0.5.0-alpha`, `0.5.0-alpha`, `v2.3.0`, `2.3.0`…
#   - le préfixe `v`/`V` est retiré ;
#   - le suffixe pré-release (`-alpha`, `-beta.1`) est conservé ;
#   - si la version est vide, `0.0.0` ou `v0.0.0` (NON spécifiée), la version
#     MINEURE de `pubspec.yaml` est incrémentée de 1 (`--bump minor` par défaut) :
#     `0.6.1-alpha+7` → `0.7.0-alpha+8`. Une release déclenchée sans version
#     explicite produit donc toujours une NOUVELLE version, jamais un simple
#     rebuild de la version déjà publiée.
#
# Le numéro de build (`+N`) est incrémenté (+1) par rapport à la valeur
# courante pour garantir un versionCode Android croissant entre les releases.
#
# `--print` n'écrit rien dans `pubspec.yaml` et n'affiche QUE la version cible
# sur la sortie standard (ex. `0.7.0-alpha`) : utilisé par le job `release` de
# `.github/workflows/release.yml`, qui a besoin du tag mais pas du build.

set -euo pipefail

BUMP=""
PRINT_ONLY=false
VERSION_IN=""

usage() {
  cat <<'EOF'
Usage : bash scripts/set_version.sh [options] [<version>]

  <version>          Version cible (ex. 2.3.0, 0.7.0-alpha, v0.7.0-alpha).
                     Vide ou 0.0.0 → incrémente la version mineure de pubspec.yaml.
  --bump <part>      Incrémentation appliquée quand aucune version n'est fournie :
                     patch | minor (défaut) | major.
  --print            Affiche uniquement la version cible, sans modifier pubspec.yaml.
  -h, --help         Affiche cette aide.
EOF
}

while [ "$#" -gt 0 ]; do
  case "$1" in
    --bump)
      if [ "$#" -lt 2 ]; then
        echo "✗ --bump attend patch|minor|major" >&2
        exit 1
      fi
      BUMP="$2"
      shift 2
      ;;
    --bump=*)
      BUMP="${1#--bump=}"
      shift
      ;;
    --print)
      PRINT_ONLY=true
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      VERSION_IN="$1"
      shift
      ;;
  esac
done

case "$BUMP" in
  ""|patch|minor|major) ;;
  *)
    echo "✗ --bump invalide : $BUMP (attendu : patch, minor ou major)" >&2
    exit 1
    ;;
esac

# ── Version courante de pubspec.yaml ────────────────────────────────────────
CURRENT_LINE="$(grep -m1 '^version:' pubspec.yaml || true)"
CURRENT_VERSION="$(printf '%s' "$CURRENT_LINE" | sed -E 's/^version:[[:space:]]*([^+]+).*/\1/')"
CURRENT_BUILD="$(printf '%s' "$CURRENT_LINE" | sed -E 's/.*\+([0-9]+).*/\1/')"

CUR_MAJOR=0
CUR_MINOR=0
CUR_PATCH=0
CUR_PRE=""
if printf '%s' "$CURRENT_VERSION" | grep -Eq '^[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.-]+)?$'; then
  CUR_MAJOR="$(printf '%s' "$CURRENT_VERSION" | cut -d. -f1)"
  CUR_MINOR="$(printf '%s' "$CURRENT_VERSION" | cut -d. -f2)"
  CUR_PATCH="$(printf '%s' "$CURRENT_VERSION" | cut -d. -f3 | sed -E 's/^([0-9]+).*/\1/')"
  CUR_PRE="$(printf '%s' "$CURRENT_VERSION" | sed -E 's/^[0-9]+\.[0-9]+\.[0-9]+(-.*)?$/\1/; s/^-//')"
fi
if ! printf '%s' "$CURRENT_BUILD" | grep -Eq '^[0-9]+$'; then
  CURRENT_BUILD=0
fi

# ── Version cible ───────────────────────────────────────────────────────────
case "$VERSION_IN" in
  ""|"0.0.0"|"v0.0.0"|"V0.0.0")
    # Aucune version explicite → nouvelle version : incrémentation (mineure par
    # défaut, sauf --bump explicite). Jamais la réutilisation de la version
    # courante, sinon la release republierait la version déjà publiée.
    VERSION_IN=""
    BUMP="${BUMP:-minor}"
    ;;
esac

if [ -n "$VERSION_IN" ]; then
  # Version explicite (tag poussé ou input « version ») : prioritaire sur --bump.
  VERSION="$(printf '%s' "$VERSION_IN" | sed -E 's/^[vV]+//')"
  if ! printf '%s' "$VERSION" | grep -Eq '^[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.-]+)?$'; then
    echo "✗ Version invalide : $VERSION_IN (attendu : X.Y.Z ou X.Y.Z-prerelease, ex. 2.3.0 ou 0.7.0-alpha)" >&2
    exit 1
  fi
else
  MAJOR="$CUR_MAJOR"
  MINOR="$CUR_MINOR"
  PATCH="$CUR_PATCH"
  case "$BUMP" in
    major)
      MAJOR=$((CUR_MAJOR + 1))
      MINOR=0
      PATCH=0
      ;;
    minor)
      MINOR=$((CUR_MINOR + 1))
      PATCH=0
      ;;
    patch)
      PATCH=$((CUR_PATCH + 1))
      ;;
  esac
  VERSION="$MAJOR.$MINOR.$PATCH"
  # Le suffixe pré-release est conservé (0.6.1-alpha -> 0.7.0-alpha), comme
  # dans scripts/release.ps1 et scripts/bump_version.ps1.
  if [ -n "$CUR_PRE" ]; then
    VERSION="$VERSION-$CUR_PRE"
  fi
fi

BUILD=$((CURRENT_BUILD + 1))

# ── Sortie sans écriture (job `release` : tag seulement) ────────────────────
if [ "$PRINT_ONLY" = true ]; then
  printf '%s\n' "$VERSION"
  exit 0
fi

# ── Réécriture de la ligne `version:` (fins de ligne LF préservées) ─────────
sed -i -E "s/^version:.*/version: ${VERSION}+${BUILD}/" pubspec.yaml

echo "pubspec.yaml -> version: ${VERSION}+${BUILD}"
