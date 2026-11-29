import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path_provider/path_provider.dart';

import 'settings_file.dart';
import 'theme_settings.dart';

/// Where the chosen look is kept between runs.
abstract class ThemeStore {
  /// The saved settings, or the defaults if nothing usable was saved.
  Future<ThemeSettings> load();

  Future<void> save(ThemeSettings settings);
}

/// Keeps the settings in memory only. For tests.
class MemoryThemeStore implements ThemeStore {
  MemoryThemeStore([this.settings = const ThemeSettings()]);

  ThemeSettings settings;

  @override
  Future<ThemeSettings> load() async => settings;

  @override
  Future<void> save(ThemeSettings settings) async => this.settings = settings;
}

/// Keeps the settings under `theme` in `settings.json`.
class FileThemeStore implements ThemeStore {
  FileThemeStore(Future<Directory> Function() directory)
    : _file = SettingsFile(directory);

  final SettingsFile _file;

  @override
  Future<ThemeSettings> load() async {
    try {
      return ThemeSettings.fromJson(await _file.read('theme'));
    } on Exception {
      // The look is not worth failing to start over.
      return const ThemeSettings();
    }
  }

  @override
  Future<void> save(ThemeSettings settings) =>
      _file.write('theme', settings.toJson());
}

/// Where the app keeps the chosen look. Overridden in tests.
final themeStoreProvider = Provider<ThemeStore>(
  (ref) => FileThemeStore(getApplicationSupportDirectory),
);
