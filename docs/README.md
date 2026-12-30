# Documentation — StreetPhare

Index des documents du dépôt. Les documents **vivants** sont maintenus à jour ; les
documents d'**archive** décrivent un état passé du projet et ne doivent pas servir de
référence (ils portent un bandeau le rappelant).

## Documents vivants

| Document | Contenu |
| --- | --- |
| [`../README.md`](../README.md) | Présentation, architecture, build, releases, sécurité — point d'entrée |
| [`../SECURITY.md`](../SECURITY.md) | Politique de sécurité, modèle de menace, versions supportées |
| [`../CONTRIBUTING.md`](../CONTRIBUTING.md) / [`../CONTRIBUTING.en.md`](../CONTRIBUTING.en.md) | Conventions, workflow de contribution, processus de release |
| [`../server/README.md`](../server/README.md) | API, déploiement, configuration du serveur Node.js |
| [`../server/deploy/README.md`](../server/deploy/README.md) | Déploiement (PM2 / systemd), Caddy, sauvegardes |
| [`SIGNING.md`](SIGNING.md) | Clé de signature Android (mises à jour en place) |
| [`TESTS_HUMAINS_ANDROID.md`](TESTS_HUMAINS_ANDROID.md) / [`.csv`](TESTS_HUMAINS_ANDROID.csv) | Plan de tests manuels Android |
| [`AUDIT_TECHNIQUE_2026-12-30.md`](AUDIT_TECHNIQUE_2026-12-30.md) | Dernier audit technique : sécurité, structure, normes, mises à jour + plan d'action suivi |
| [`I18N.md`](I18N.md) | Internationalisation : décision, workflow ARB, garde-fous, reste à faire |

## Archives (ne pas utiliser comme référence)

| Document | Période décrite |
| --- | --- |
| [`archive/RAPPORT_PROJET.md`](archive/RAPPORT_PROJET.md) | 10/10/2026 — rapport d'avancement (alertes depuis corrigées) |
| [`audit_execution/01_audit_and_plan.md`](audit_execution/01_audit_and_plan.md) | 02/07/2026 — audit & plan d'action (révisions internes « v3.3.x ») |
| [`audit_execution/02_execution_report.md`](audit_execution/02_execution_report.md) | 02/07/2026 — rapport de clôture des correctifs |

> ℹ️ Deux audits plus anciens (**juin 2026**, anomalies `N1…N8`/`P2.1`/`A2…A4`, et **v2.2.0**,
> anomalies `E6`/`M8…M10`) sont cités dans des commentaires de code et des README de dossier,
> mais leurs fichiers ne sont plus conservés dans le dépôt. Les commentaires correspondants
> le mentionnent désormais explicitement (« document non conservé »).

## Conventions documentaires

- Toute nouvelle documentation « durable » va dans `docs/` ou dans le `README.md` du dossier
  concerné (`lib/**/README.md`) ; un lien mort n'est jamais accepté.
- Les documents qui ne décrivent plus l'état courant sont déplacés dans `docs/archive/` avec
  un bandeau d'archivage (date + raison) plutôt que supprimés.
- Aucun numéro de version « interne » : les sources de vérité sont `pubspec.yaml`
  (client Flutter) et `server/package.json` (serveur Node.js).
