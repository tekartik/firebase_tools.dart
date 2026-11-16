@TestOn('vm')
library;

import 'package:path/path.dart' as p;
import 'package:tekartik_firebase_tools_common/firebase_emulator.dart';
import 'package:test/test.dart';

void main() {
  group('firebaseEmulatorPersistDirectory', () {
    test('no persistence', () {
      expect(firebaseEmulatorPersistDirectory('.', null), isNull);
      expect(
        firebaseEmulatorPersistDirectory('.', FirebaseEmulatorOptions()),
        isNull,
      );
      expect(
        firebaseEmulatorPersistDirectory(
          '.',
          FirebaseEmulatorOptions(persistPath: ''),
        ),
        isNull,
      );
    });

    test('relative to the firebase folder', () {
      expect(
        firebaseEmulatorPersistDirectory(
          '.',
          FirebaseEmulatorOptions(persistPath: '.local/emulator'),
        ),
        p.join('.local', 'emulator'),
      );
      expect(
        firebaseEmulatorPersistDirectory(
          'my_firebase',
          FirebaseEmulatorOptions(persistPath: '.local/emulator'),
        ),
        p.join('my_firebase', '.local', 'emulator'),
      );
    });

    test('absolute as is', () {
      var absolute = p.absolute('emulator_data');
      expect(
        firebaseEmulatorPersistDirectory(
          'my_firebase',
          FirebaseEmulatorOptions(persistPath: absolute),
        ),
        absolute,
      );
    });
  });
}
