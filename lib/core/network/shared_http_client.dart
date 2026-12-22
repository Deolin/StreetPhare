// lib/core/network/shared_http_client.dart
//
// Client HTTP partagé de l'application.
//
// Les fonctions top-level `http.get` / `http.post` / ... de `package:http`
// créent un client JETABLE à chaque appel : nouvelle connexion + handshake
// TLS à chaque requête. Ce client partagé réutilise le pool de connexions
// (keep-alive) entre toutes les requêtes ponctuelles (JSON/API, pings,
// mises à jour…), ce qui réduit la latence et la consommation radio/batterie.

import 'package:http/http.dart' as http;

/// Client HTTP partagé (pool de connexions keep-alive).
///
/// À utiliser pour toutes les requêtes ponctuelles (GET/POST/PUT/DELETE) :
/// `sharedHttpClient.get(uri)`, etc. Ne JAMAIS appeler `close()` dessus : il
/// vit toute la durée de l'application.
///
/// Les flux de longue durée (tuiles, WebSocket, heartbeat dédié) conservent
/// leur propre client avec leur cycle de vie propre.
final http.Client sharedHttpClient = http.Client();
