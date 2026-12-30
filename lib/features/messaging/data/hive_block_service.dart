// lib/features/messaging/data/hive_block_service.dart
//
// Gestion locale des utilisateurs bloqués et des fils temporaires.
// Les UUID bloqués sont filtrés côté client uniquement (filtre local).

import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../domain/models/temp_thread.dart';

// Palette de couleurs pour les fils temporaires.
const _kThreadColors = [
  0xFFE91E63, // Rose
  0xFF9C27B0, // Violet
  0xFF3F51B5, // Indigo
  0xFF009688, // Teal
  0xFFFF5722, // Deep Orange
  0xFF795548, // Brown
];

class HiveBlockService extends ChangeNotifier {
  HiveBlockService._();
  static final HiveBlockService instance = HiveBlockService._();

  static const _kBlockedKey = 'hive_blocked_ids_v1';
  static const _kThreadDurationKey = 'hive_thread_duration_min_v1';
  static const _kThreadsKey = 'hive_threads_v2';

  final Set<String> _blockedIds = {};
  final List<TempThread> _threads = [];

  /// Durée des fils temporaires en minutes (configurable).
  int _threadDurationMinutes = 30;
  int get threadDurationMinutes => _threadDurationMinutes;

  SharedPreferences? _prefs;

  // ---------------------------------------------------------------------------
  // Chargement
  // ---------------------------------------------------------------------------

  Future<void> load() async {
    _prefs ??= await SharedPreferences.getInstance();
    final raw = _prefs!.getStringList(_kBlockedKey) ?? [];
    _blockedIds
      ..clear()
      ..addAll(raw);
    _threadDurationMinutes = _prefs!.getInt(_kThreadDurationKey) ?? 30;
    await _loadThreads();
    notifyListeners();
  }

  /// Restaure les fils temporaires depuis SharedPreferences.
  /// Seuls les fils encore actifs sont conservés (TTL strict).
  Future<void> _loadThreads() async {
    final raw = _prefs!.getStringList(_kThreadsKey) ?? [];
    _threads.clear();
    for (final entry in raw) {
      try {
        final thread = TempThread.fromJson(entry);
        if (thread.isActive) {
          _threads.add(thread);
        }
        // Les fils expirés sont silencieusement ignorés (TTL strict).
      } catch (e) {
        if (kDebugMode) {
          debugPrint('[HiveBlock] erreur restauration thread: $e');
        }
      }
    }
    if (kDebugMode && _threads.isNotEmpty) {
      debugPrint('[HiveBlock] ${_threads.length} fils restaurés');
    }
  }

  /// Persiste les fils actifs dans SharedPreferences.
  Future<void> _persistThreads() async {
    _prefs ??= await SharedPreferences.getInstance();
    final active = activeThreads.map((t) => t.toJson()).toList();
    await _prefs!.setStringList(_kThreadsKey, active);
  }

  // ---------------------------------------------------------------------------
  // Blocage
  // ---------------------------------------------------------------------------

  /// Bloque un utilisateur par son UUID éphémère.
  Future<void> blockUser(String ephemeralId) async {
    if (_blockedIds.contains(ephemeralId)) return;
    _blockedIds.add(ephemeralId);
    await _persistBlocked();
    notifyListeners();
    if (kDebugMode) debugPrint('[HiveBlock] Bloqué : $ephemeralId');
  }

  /// Débloque un utilisateur.
  Future<void> unblockUser(String ephemeralId) async {
    if (!_blockedIds.remove(ephemeralId)) return;
    await _persistBlocked();
    notifyListeners();
  }

  /// Liste des IDs éphémères actuellement bloqués (lecture seule).
  List<String> get blockedIds => List.unmodifiable(_blockedIds);

  /// `true` si l'utilisateur est bloqué.
  bool isBlocked(String ephemeralId) => _blockedIds.contains(ephemeralId);

  Future<void> _persistBlocked() async {
    _prefs ??= await SharedPreferences.getInstance();
    await _prefs!.setStringList(_kBlockedKey, _blockedIds.toList());
  }

  /// Efface les utilisateurs bloqués et les fils temporaires (mémoire +
  /// SharedPreferences). Utilisé par l'effacement d'urgence (PANIC) : aucune
  /// trace des conversations (participants, identifiants éphémères) ne doit
  /// subsister sur l'appareil.
  Future<void> wipeAll() async {
    _blockedIds.clear();
    _threads.clear();
    _prefs ??= await SharedPreferences.getInstance();
    await _prefs!.remove(_kBlockedKey);
    await _prefs!.remove(_kThreadsKey);
    notifyListeners();
    if (kDebugMode) {
      debugPrint('[HiveBlock] effacement d\'urgence — blocages et fils purgés');
    }
  }

  // ---------------------------------------------------------------------------
  // Configuration durée des fils
  // ---------------------------------------------------------------------------

  Future<void> setThreadDuration(int minutes) async {
    _threadDurationMinutes = minutes.clamp(5, 240);
    _prefs ??= await SharedPreferences.getInstance();
    await _prefs!.setInt(_kThreadDurationKey, _threadDurationMinutes);
    notifyListeners();
  }

  // ---------------------------------------------------------------------------
  // Fils temporaires
  // ---------------------------------------------------------------------------

  /// Liste des fils actifs uniquement.
  List<TempThread> get activeThreads =>
      _threads.where((t) => t.isActive).toList();

  /// Crée un nouveau fil temporaire pour [participantIds]. L'appelant DOIT
  /// inclure l'ID éphémère local (ex: {selfId, targetId}).
  TempThread createThread({required Set<String> participantIds}) {
    _pruneExpired();
    final id = _generateThreadId();
    final colorIdx = _threads.length % _kThreadColors.length;
    final thread = TempThread(
      id: id,
      createdAt: DateTime.now().toUtc(),
      durationMinutes: _threadDurationMinutes,
      participantIds: Set<String>.from(participantIds),
      color: _kThreadColors[colorIdx],
    );
    _threads.add(thread);
    unawaited(_persistThreads());
    notifyListeners();
    if (kDebugMode) {
      debugPrint('[HiveBlock] Fil temporaire créé : $id '
          '(${participantIds.length} participant(s), $_threadDurationMinutes min)');
    }
    return thread;
  }

  /// Ajoute un participant à un fil existant ou au premier fil actif.
  /// Retourne le fil modifié ou null si aucun fil actif.
  TempThread? addParticipant(String ephemeralId) {
    _pruneExpired();
    final actives = activeThreads;
    if (actives.isEmpty) return null;
    final thread = actives.first;
    final idx = _threads.indexWhere((t) => t.id == thread.id);
    if (idx == -1) return null;
    final updated = thread.copyWith(
      participantIds: {...thread.participantIds, ephemeralId},
    );
    _threads[idx] = updated;
    unawaited(_persistThreads());
    notifyListeners();
    return updated;
  }

  /// Ajoute plusieurs participants à un fil existant (union).
  TempThread? addParticipants(String threadId, Iterable<String> ephemeralIds) {
    _pruneExpired();
    final idx = _threads.indexWhere((t) => t.id == threadId);
    if (idx == -1) return null;
    final updated = _threads[idx].copyWith(
      participantIds: {..._threads[idx].participantIds, ...ephemeralIds},
    );
    _threads[idx] = updated;
    unawaited(_persistThreads());
    notifyListeners();
    return updated;
  }

  /// Insère (ou fusionne) un fil reçu depuis le réseau. Retourne le fil local.
  TempThread upsertThread(TempThread incoming) {
    _pruneExpired();
    final idx = _threads.indexWhere((t) => t.id == incoming.id);
    if (idx == -1) {
      _threads.add(incoming);
    } else {
      final old = _threads[idx];
      final merged = old.copyWith(
        participantIds: {...old.participantIds, ...incoming.participantIds},
        label: old.label ?? incoming.label,
      );
      _threads[idx] = merged;
    }
    unawaited(_persistThreads());
    notifyListeners();
    final storedIdx = _threads.indexWhere((t) => t.id == incoming.id);
    return _threads[storedIdx];
  }

  /// Retourne le fil actif correspondant à [id], ou null.
  TempThread? threadById(String id) {
    _pruneExpired();
    for (final t in _threads) {
      if (t.id == id) return t;
    }
    return null;
  }

  /// Couleur suggérée pour un fil reconstruit sans métadonnées d'origine
  /// (ex: invitation perdue, message découvert via son `threadId`).
  int get nextAutoColor =>
      _kThreadColors[_threads.length % _kThreadColors.length];

  /// Retourne le fil actif auquel appartient un utilisateur (ou null).
  TempThread? threadForUser(String ephemeralId) {
    return activeThreads
        .where((t) => t.participantIds.contains(ephemeralId))
        .firstOrNull;
  }

  /// `true` si l'utilisateur est dans un fil actif.
  bool isInActiveThread(String ephemeralId) =>
      threadForUser(ephemeralId) != null;

  void _pruneExpired() {
    final before = _threads.length;
    _threads.removeWhere((t) => !t.isActive);
    if (_threads.length != before) {
      unawaited(_persistThreads());
      notifyListeners();
    }
  }

  static String _generateThreadId() {
    final rng = Random.secure();
    final bytes = List<int>.generate(6, (_) => rng.nextInt(256));
    return 'th_${bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join()}';
  }
}
