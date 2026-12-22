import 'package:agriconnect_ai/data/local/app_database.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('in-memory database works on the test host', () async {
    final db = AppDatabase.memory();
    await db.into(db.farms).insert(
          FarmsCompanion.insert(
            id: 'f1',
            name: 'Test Farm',
            createdAt: DateTime.utc(2026),
            updatedAt: DateTime.utc(2026),
          ),
        );
    final rows = await db.select(db.farms).get();
    expect(rows, hasLength(1));
    await db.close();
  });

  test('bundled assets can be loaded', () async {
    final raw = await rootBundle.loadString('assets/data/disease_references.json');
    expect(raw, contains('tomato'));
  });
}
