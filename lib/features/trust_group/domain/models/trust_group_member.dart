// lib/features/trust_group/domain/models/trust_group_member.dart
//
// Membre du groupe de confiance. Chaque membre est identifié par un
// « ID secondaire fixe » (stable, partagé hors-ligne avec ses amis),
// distinct de l'ID éphémère rotatif utilisé sur le réseau P2P.
//
// Chaque membre porte :
//   * `pseudo` : le pseudonyme PARTAGÉ par l'ami (diffusé avec sa photo et
//     ses positions, mis à jour automatiquement) ;
//   * `alias`  : un ALIAS LOCAL optionnel choisi par l'utilisateur (surnom),
//     qui prime sur le pseudo pour l'affichage.

/// Représente un ami de confiance ajouté au groupe.
class TrustGroupMember {
  const TrustGroupMember({
    required this.fixedId,
    this.pseudo = 'Ami',
    this.alias,
  });

  /// Désérialisation JSON.
  ///
  /// Migration : avant l'ajout du pseudo partagé, `alias` contenait le nom
  /// saisi localement à l'ajout → on le conserve comme alias local (et comme
  /// pseudo de repli) pour ne pas changer l'affichage existant.
  factory TrustGroupMember.fromJson(Map<String, dynamic> json) {
    final rawAlias = (json['alias'] as String?)?.trim() ?? '';
    final rawPseudo = (json['pseudo'] as String?)?.trim() ?? '';
    return TrustGroupMember(
      fixedId: (json['fixedId'] as String?) ?? '',
      pseudo: rawPseudo.isNotEmpty
          ? rawPseudo
          : (rawAlias.isNotEmpty ? rawAlias : 'Ami'),
      alias: rawAlias.isEmpty ? null : rawAlias,
    );
  }

  /// Identifiant secondaire fixe de l'ami (ex: `SP-ABCD-EFGH-JKLM-NPQR`).
  final String fixedId;

  /// Pseudonyme partagé par l'ami (reçu avec sa photo / ses positions).
  final String pseudo;

  /// Alias local (surnom choisi par l'utilisateur) ; prime sur [pseudo].
  /// `null` = aucun alias local → on affiche le pseudo partagé.
  final String? alias;

  /// Nom affiché : alias local → pseudo partagé → « Ami ».
  String get displayName {
    final a = alias?.trim() ?? '';
    if (a.isNotEmpty) return a;
    final p = pseudo.trim();
    return p.isEmpty ? 'Ami' : p;
  }

  /// Copie avec mise à jour du pseudo partagé et/ou de l'alias local.
  TrustGroupMember copyWith({
    String? pseudo,
    String? alias,
    bool clearAlias = false,
  }) {
    return TrustGroupMember(
      fixedId: fixedId,
      pseudo: pseudo ?? this.pseudo,
      alias: clearAlias ? null : (alias ?? this.alias),
    );
  }

  /// Sérialisation JSON (persistance SharedPreferences).
  Map<String, dynamic> toJson() => {
        'fixedId': fixedId,
        'pseudo': pseudo,
        if (alias != null && alias!.trim().isNotEmpty) 'alias': alias!.trim(),
      };
}
