# features/panic/

> **⚠️ DOSSIER DOCUMENTAIRE — aucun code ici.**
> La logique « panic » vit ailleurs (voir la liste ci-dessous) ; ce README décrit une
> extraction **cible**, pas encore planifiée (aucune ligne du plan d'action de
> `docs/AUDIT_TECHNIQUE_2026-12-30.md` ne la couvre à ce jour).
>
> **TODO: Module Panic — À extraire**
>
> Ce dossier est prévu pour le module de déclenchement d'alerte panique.
> Actuellement, la logique « panic » est implémentée de façon éparse :
> - `network/collective_panic_service.dart` — détection de panique collective
> - `features/settings/data/panic_contact_store.dart` — contacts d'urgence
> - `features/settings/data/panic_contact.dart` — modèle contact
>
> **Plan** : Extraire la logique panique vers `features/panic/` :
> ```
> features/panic/
> ├── domain/
> │   └── models/panic_alert.dart
> ├── data/
> │   └── panic_contact_repository.dart
> └── presentation/
>     ├── panic_screen.dart
>     └── widgets/panic_button.dart
> ```
>
> Références :
> - audit de juin 2026 (document non conservé) — Anomalie N2
> - reste à faire (document non conservé)