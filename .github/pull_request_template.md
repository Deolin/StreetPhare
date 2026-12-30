<!--
  Merci pour votre contribution ! Voir CONTRIBUTING.md pour les conventions
  (Dart/Flutter : `flutter analyze` 0 issue, `dart format`, tests ; commentaires
  en français ; aucune donnée personnelle).
-->

## Résumé

<!-- Que fait cette PR et pourquoi ? -->

## Type de changement

- [ ] Correctif (`fix`)
- [ ] Fonctionnalité (`feat`)
- [ ] Documentation (`docs`)
- [ ] CI / outillage (`ci`, `chore`)
- [ ] Changement de rupture (préciser ci-dessous)

## Vérifications effectuées

- [ ] `flutter analyze` → 0 issue
- [ ] `dart format --output=none --set-exit-if-changed .`
- [ ] `flutter test`
- [ ] `node scripts/sync_branding.js --check` (si assets de marque modifiés)
- [ ] `cd server && npm test` (si le serveur est modifié)
- [ ] `bash scripts/check_dart_sdk.sh` (si `environment: sdk:` / pubspec modifié)
- [ ] Entrée ajoutée dans `AppChangelog.entries` (si changement visible
      utilisateur — voir CONTRIBUTING.md §7)

## Cibles impactées

- [ ] Client Flutter (`lib/`)
- [ ] Serveur Node.js (`server/`)
- [ ] Site vitrine (`web_vitrine/`)
- [ ] Workflows / scripts (`.github/`, `scripts/`)
- [ ] Localisations (`lib/l10n/app_*.arb` — fr/en/nl/de)

## Notes pour la relecture

<!-- Points d'attention, décisions prises, questions ouvertes… -->
