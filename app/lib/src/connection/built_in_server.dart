import 'package:flutter_riverpod/flutter_riverpod.dart';

/// A server whose address and password were compiled into this build, so
/// that a private build connects without typing anything in.
///
/// Set with `--dart-define-from-file` (see tools/server.defines.example.json):
/// GTO_BUILTIN_HOST, GTO_BUILTIN_PORT and GTO_BUILTIN_PASSWORD.
///
/// Anyone who has such a build can read the password out of it. Only make
/// one for yourself, and never commit the defines file.
class BuiltInServer {
  const BuiltInServer({
    required this.host,
    this.port = 50051,
    this.password = '',
  });

  final String host;
  final int port;
  final String password;

  /// The server compiled into this build, or null when there is none.
  static BuiltInServer? fromEnvironment() {
    const host = String.fromEnvironment('GTO_BUILTIN_HOST');
    const port = int.fromEnvironment('GTO_BUILTIN_PORT', defaultValue: 50051);
    const password = String.fromEnvironment('GTO_BUILTIN_PASSWORD');
    if (host.isEmpty) return null;
    return const BuiltInServer(host: host, port: port, password: password);
  }
}

/// Overridden in tests.
final builtInServerProvider = Provider<BuiltInServer?>(
  (ref) => BuiltInServer.fromEnvironment(),
);
