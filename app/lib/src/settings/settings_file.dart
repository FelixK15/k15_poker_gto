import 'dart:convert';
import 'dart:io';

/// `settings.json` in the app's support directory: one JSON object whose
/// top-level keys belong to different parts of the app. Readable and editable
/// by hand; every part leaves the other keys as they are.
class SettingsFile {
  SettingsFile(this._directory);

  /// Resolved on each use; the app's support directory by default.
  final Future<Directory> Function() _directory;

  /// The last write per file, across instances: writes run one after the
  /// other, so that two parts saving at once cannot drop each other's change.
  static final Map<String, Future<void>> _writes = {};

  Future<File> _file() async {
    final directory = await _directory();
    return File('${directory.path}${Platform.pathSeparator}settings.json');
  }

  static Future<Map<String, Object?>> _read(File file) async {
    try {
      if (!await file.exists()) return {};
      final decoded = jsonDecode(await file.readAsString());
      if (decoded is! Map) return {};
      return {for (final entry in decoded.entries) '${entry.key}': entry.value};
    } on FormatException {
      // A file someone broke by hand should not keep the app from starting.
      return {};
    } on FileSystemException {
      return {};
    }
  }

  /// The value under [key], or null when there is none or no file to read.
  Future<Object?> read(String key) async {
    try {
      return (await _read(await _file()))[key];
    } on Exception {
      return null;
    }
  }

  /// Sets [key] to [value], or removes it when [value] is null. Failing to
  /// write is not reported: settings are not worth an error message.
  Future<void> write(String key, Object? value) async {
    final File file;
    try {
      file = await _file();
    } on Exception {
      return;
    }
    final done = (_writes[file.path] ?? Future.value()).then((_) async {
      try {
        final all = await _read(file);
        if (value == null) {
          all.remove(key);
        } else {
          all[key] = value;
        }
        await file.parent.create(recursive: true);
        // Write next to the file and rename, so a crash cannot leave it half
        // written.
        final temporary = File('${file.path}.tmp');
        await temporary.writeAsString(
          const JsonEncoder.withIndent('  ').convert(all),
        );
        await temporary.rename(file.path);
      } on Exception {
        // The choice still holds for this run; it just will not be remembered.
      }
    });
    _writes[file.path] = done;
    await done;
  }
}
