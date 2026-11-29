import 'dart:async';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path_provider/path_provider.dart';

import '../settings/settings_file.dart';

/// The server the user last connected to, so the connect screen can offer it
/// again. The password is only kept when the user asked for it.
class SavedServer {
  const SavedServer({required this.host, required this.port, this.password});

  final String host;
  final int port;

  /// Null when the password is not remembered.
  final String? password;

  Map<String, Object?> toJson() => {
    'host': host,
    'port': port,
    if (password != null) 'password': password,
  };

  /// Null for anything that is not a usable entry.
  static SavedServer? fromJson(Object? json) {
    if (json is! Map) return null;
    final host = json['host'];
    final port = json['port'];
    final password = json['password'];
    if (host is! String || host.isEmpty) return null;
    if (port is! int || port < 1 || port > 65535) return null;
    return SavedServer(
      host: host,
      port: port,
      password: password is String ? password : null,
    );
  }
}

/// Where the last server is kept between runs.
abstract class SavedServerStore {
  Future<SavedServer?> load();

  Future<void> save(SavedServer server);
}

/// Keeps it in memory only. For tests.
class MemorySavedServerStore implements SavedServerStore {
  MemorySavedServerStore([this.server]);

  SavedServer? server;

  @override
  Future<SavedServer?> load() async => server;

  @override
  Future<void> save(SavedServer server) async => this.server = server;
}

/// Keeps it under `server` in `settings.json`. A remembered password is
/// stored there as plain text.
class FileSavedServerStore implements SavedServerStore {
  FileSavedServerStore(Future<Directory> Function() directory)
    : _file = SettingsFile(directory);

  final SettingsFile _file;

  @override
  Future<SavedServer?> load() async =>
      SavedServer.fromJson(await _file.read('server'));

  @override
  Future<void> save(SavedServer server) =>
      _file.write('server', server.toJson());
}

/// Overridden in tests and by main().
final savedServerStoreProvider = Provider<SavedServerStore>(
  (ref) => FileSavedServerStore(getApplicationSupportDirectory),
);

/// What was saved when the app started; main() reads it before the first
/// frame so the connect screen opens filled in.
final initialSavedServerProvider = Provider<SavedServer?>((ref) => null);

/// The last server, kept current for this run and saved for the next.
class SavedServerNotifier extends Notifier<SavedServer?> {
  @override
  SavedServer? build() => ref.watch(initialSavedServerProvider);

  /// Not awaited by callers: a failed save only means retyping it next time.
  void save(SavedServer server) {
    state = server;
    unawaited(ref.read(savedServerStoreProvider).save(server));
  }
}

final savedServerProvider = NotifierProvider<SavedServerNotifier, SavedServer?>(
  SavedServerNotifier.new,
);
