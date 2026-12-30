// lib/features/map/presentation/memoized_value.dart
//
// Mémoïsation d'une valeur dérivée d'une clé de signature.
//
// Extrait de `_MapScreenState` le 30/12/2026 (audit §2.1 — palier 8) : les
// marqueurs d'alertes, d'amis de confiance et de street-medics étaient
// mémoïsés à la main par deux champs chacun (`String? _xxxKey` +
// `List<Marker> _cachedXxx`), avec la même séquence recopiée trois fois :
// comparaison de clé, retour du cache, puis mise à jour des deux champs.
//
// `MemoizedValue` remplace ces paires de champs. Attention : **la clé doit
// capturer tout ce dont dépend la valeur** (données, thème, langue, heure
// courante…), sinon la valeur mémorisée devient obsolète.

/// Cache d'une valeur identifiée par une clé de signature.
///
/// Usage :
/// ```dart
/// final cached = memo.lookup(key);
/// if (cached != null) return cached;
/// final value = buildSomething();
/// memo.store(key, value);
/// return value;
/// ```
class MemoizedValue<T extends Object> {
  String? _key;
  T? _value;

  /// Valeur mémorisée si [key] est la clé courante, sinon `null`.
  T? lookup(String key) => _key == key ? _value : null;

  /// Mémorise [value] pour [key].
  void store(String key, T value) {
    _key = key;
    _value = value;
  }

  /// Oublie la valeur : le prochain `lookup` renverra `null` et la valeur
  /// sera reconstruite.
  void invalidate() {
    _key = null;
    _value = null;
  }

  /// `true` quand une valeur est mémorisée pour [key].
  bool isFresh(String key) => _key == key && _value != null;
}
