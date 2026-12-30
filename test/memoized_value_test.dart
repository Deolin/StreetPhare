// test/memoized_value_test.dart
//
// Cache mémoïsé « clé de signature → valeur » (extrait de l'écran carte le
// 30/12/2026, audit §2.1 palier 8), utilisé pour les marqueurs d'alertes,
// d'amis de confiance et de street-medics.

import 'package:flutter_streetphare/features/map/presentation/memoized_value.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('MemoizedValue', () {
    late MemoizedValue<List<String>> memo;

    setUp(() {
      memo = MemoizedValue<List<String>>();
    });

    test('lookup sans valeur mémorisée → null, jamais frais', () {
      expect(memo.lookup('k1'), isNull);
      expect(memo.isFresh('k1'), isFalse);
    });

    test('store puis lookup avec la même clé → valeur mémorisée', () {
      const value = ['a', 'b'];
      memo.store('k1', value);
      expect(memo.lookup('k1'), same(value));
      expect(memo.isFresh('k1'), isTrue);
    });

    test('une autre clé ne renvoie jamais la valeur mémorisée', () {
      memo.store('k1', const ['a']);
      expect(memo.lookup('k2'), isNull);
      expect(memo.isFresh('k2'), isFalse);
    });

    test('store avec une nouvelle clé remplace la valeur', () {
      memo.store('k1', const ['ancienne']);
      memo.store('k2', const ['nouvelle']);
      expect(memo.lookup('k1'), isNull);
      expect(memo.lookup('k2'), const ['nouvelle']);
    });

    test('invalidate() vide le cache', () {
      memo.store('k1', const ['a']);
      memo.invalidate();
      expect(memo.lookup('k1'), isNull);
      expect(memo.isFresh('k1'), isFalse);
    });

    test('une liste vide est une valeur valide (pas un cache vide)', () {
      final empty = <String>[];
      memo.store('k1', empty);
      expect(memo.lookup('k1'), same(empty));
      expect(memo.isFresh('k1'), isTrue);
    });

    test('motif d\'usage : le builder n\'est appelé que si la clé change', () {
      var builds = 0;
      List<String> resolve(String key) {
        final cached = memo.lookup(key);
        if (cached != null) return cached;
        builds++;
        final value = <String>['v$builds'];
        memo.store(key, value);
        return value;
      }

      expect(resolve('k1'), ['v1']);
      expect(resolve('k1'), ['v1']);
      expect(builds, 1);

      expect(resolve('k2'), ['v2']);
      expect(builds, 2);
    });

    test('le cache conserve l\'identité de la liste (pas de recopie)', () {
      final first = <String>['a'];
      memo.store('k1', first);
      final cached = memo.lookup('k1');
      expect(identical(cached, first), isTrue);
    });
  });
}
