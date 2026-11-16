import 'dart:io';

import 'package:dev_build/shell.dart';
import 'package:path/path.dart' as p;

import 'emulator_options.dart';
import 'emulator_service.dart';

/// The folder the emulator of [servicePath] imports and exports
/// ([FirebaseEmulatorOptions.persistPath], relative to [servicePath] where
/// the cli runs), null when [options] do not persist.
String? firebaseEmulatorPersistDirectory(
  String servicePath,
  FirebaseEmulatorOptions? options,
) {
  var persistPath = options?.persistPath;
  if (persistPath == null || persistPath.isEmpty) {
    return null;
  }
  return p.normalize(
    p.isAbsolute(persistPath) ? persistPath : p.join(servicePath, persistPath),
  );
}

/// Starts the emulator suite of [service] with [options] and keeps it
/// running until enter is pressed (the `tool/start_emulator.dart` of an
/// app), then stops it.
///
/// Returns false, without starting anything, when the firebase cli cannot
/// run it (not installed, too old: the script exits with 1), true otherwise;
/// an emulator already running is left as is. The persist folder
/// ([firebaseEmulatorPersistDirectory]) is created first: the cli refuses
/// to import a missing folder, and the first run has none yet.
/// [startedMessage] is written once started (the project id, the ports).
Future<bool> firebaseEmulatorRunUntilEnter(
  FirebaseEmulatorService service, {
  FirebaseEmulatorOptions? options,
  String? startedMessage,
}) async {
  var status = await service.checkStatus();
  if (!status.supported) {
    stderr.writeln('firebase emulator not supported ($status)');
    return false;
  }
  if (status.running) {
    stdout.writeln('An emulator is already running: $status');
    return true;
  }
  var persistDirectory = firebaseEmulatorPersistDirectory(
    service.path,
    options,
  );
  if (persistDirectory != null) {
    Directory(persistDirectory).createSync(recursive: true);
  }
  var emulator = await service.start(options: options);
  stdout.writeln(startedMessage ?? 'Emulator started');
  await prompt('Press enter to stop the emulator');
  await emulator.stop();
  stdout.writeln('Emulator stopped');
  await promptTerminate();
  return true;
}
