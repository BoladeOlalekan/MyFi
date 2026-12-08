import '../../domain/entities/data_balance.dart';
import '../../domain/entities/diagnostic_entry.dart';
import 'local_database.dart';

/// Persists carrier balance history snapshots and redacted diagnostic logs.
class BalanceHistoryRepository {
  BalanceHistoryRepository({required LocalDatabase localDatabase})
      : _localDatabase = localDatabase;

  final LocalDatabase _localDatabase;

  Future<DataBalance> insertBalance(DataBalance balance) async {
    final db = await _localDatabase.database;
    final id = await db.insert('balance_history', balance.toDbMap());
    return balance.copyWith(id: id);
  }

  Future<DataBalance?> getLatestBalance(String profileId) async {
    final db = await _localDatabase.database;
    final rows = await db.query(
      'balance_history',
      where: 'profile_id = ?',
      whereArgs: [profileId],
      orderBy: 'synced_at DESC, id DESC',
      limit: 1,
    );
    if (rows.isEmpty) return null;
    return DataBalance.fromDbMap(rows.first);
  }

  Future<List<DataBalance>> getHistory(
    String profileId, {
    int limit = 25,
  }) async {
    final db = await _localDatabase.database;
    final rows = await db.query(
      'balance_history',
      where: 'profile_id = ?',
      whereArgs: [profileId],
      orderBy: 'synced_at DESC, id DESC',
      limit: limit,
    );
    return rows.map(DataBalance.fromDbMap).toList();
  }

  Future<void> addDiagnosticLog(DiagnosticEntry entry) async {
    final db = await _localDatabase.database;
    await db.insert('diagnostic_logs', entry.toDbMap());
    // Keep table bounded to last 200 entries
    await db.rawDelete('''
      DELETE FROM diagnostic_logs
      WHERE id NOT IN (
        SELECT id FROM diagnostic_logs ORDER BY id DESC LIMIT 200
      )
    ''');
  }

  Future<List<DiagnosticEntry>> getDiagnosticLogs({int limit = 80}) async {
    final db = await _localDatabase.database;
    final rows = await db.query(
      'diagnostic_logs',
      orderBy: 'id DESC',
      limit: limit,
    );
    return rows.map(DiagnosticEntry.fromDbMap).toList();
  }

  Future<void> clearDiagnosticLogs() async {
    final db = await _localDatabase.database;
    await db.delete('diagnostic_logs');
  }
}
