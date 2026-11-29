import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../api/gto_api.dart';
import 'local_server.dart';

/// A server the user asked to connect to.
class RemoteTarget {
  const RemoteTarget({
    required this.host,
    required this.port,
    this.password = '',
  });

  final String host;
  final int port;

  /// Empty for a server without a password.
  final String password;
}

typedef RemoteConnector = Future<GtoApi> Function(RemoteTarget target);
typedef LocalConnector = Future<GtoApi> Function();

/// How the app reaches a remote server. Overridden in tests.
final remoteConnectorProvider = Provider<RemoteConnector>(
  (ref) =>
      (target) => GrpcGtoApi.connect(
        host: target.host,
        port: target.port,
        password: target.password,
      ),
);

/// How the app starts a server on this computer. Overridden in tests.
final localConnectorProvider = Provider<LocalConnector>(
  (ref) => LocalServer.start,
);

/// The server the app is connected to, or null on the connect screen.
class ConnectionNotifier extends Notifier<GtoApi?> {
  @override
  GtoApi? build() => null;

  void connected(GtoApi api) {
    state = api;
    ref.read(connectionLostProvider.notifier).clear();
    // A server we started may stop on its own; do not leave the user on
    // screens that can no longer do anything.
    api.lost?.then((message) {
      if (!identical(state, api)) return;
      state = null;
      ref.read(connectionLostProvider.notifier).set(message);
    });
  }

  Future<void> disconnect() async {
    final api = state;
    state = null;
    await api?.close();
  }
}

final connectionProvider = NotifierProvider<ConnectionNotifier, GtoApi?>(
  ConnectionNotifier.new,
);

/// Why the last connection ended, if it ended on its own.
class ConnectionLostNotifier extends Notifier<String?> {
  @override
  String? build() => null;

  void set(String message) => state = message;
  void clear() => state = null;
}

final connectionLostProvider =
    NotifierProvider<ConnectionLostNotifier, String?>(
      ConnectionLostNotifier.new,
    );
