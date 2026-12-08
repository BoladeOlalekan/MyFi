import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart';

/// SQLite persistence layer for MiFi profiles, balance history, and diagnostic logs.
///
/// SECURITY: Admin passwords are NEVER stored in SQLite; they live exclusively
/// in [SecureCredentialStore] backed by Android Keystore.
class LocalDatabase {
  LocalDatabase({Database? overrideDatabase}) : _db = overrideDatabase;

  static const _dbName = 'mymifi_local.db';
  static const _dbVersion = 1;

  Database? _db;

  Future<Database> get database async {
    if (_db != null) return _db!;
    final dbPath = await getDatabasesPath();
    final fullPath = p.join(dbPath, _dbName);
    _db = await openDatabase(
      fullPath,
      version: _dbVersion,
      onCreate: _onCreate,
    );
    return _db!;
  }

  Future<void> _onCreate(Database db, int version) async {
    await db.execute('''
      CREATE TABLE mifi_profiles (
        id TEXT PRIMARY KEY,
        name TEXT NOT NULL,
        ssid TEXT NOT NULL,
        gateway_ip TEXT NOT NULL,
        driver_type TEXT NOT NULL,
        carrier TEXT NOT NULL,
        carrier_manual_override INTEGER NOT NULL DEFAULT 0,
        username TEXT NOT NULL DEFAULT 'admin',
        has_credentials INTEGER NOT NULL DEFAULT 0,
        is_mock INTEGER NOT NULL DEFAULT 0,
        device_model TEXT,
        created_at TEXT NOT NULL,
        last_connected_at TEXT
      )
    ''');

    await db.execute('''
      CREATE TABLE balance_history (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        profile_id TEXT NOT NULL,
        carrier TEXT NOT NULL,
        main_data_mb REAL,
        bonus_data_mb REAL,
        airtime_naira REAL,
        plan_name TEXT,
        expires_at TEXT,
        expiry_label TEXT,
        raw_text TEXT NOT NULL,
        source TEXT NOT NULL,
        synced_at TEXT NOT NULL,
        is_unparsed INTEGER NOT NULL DEFAULT 0
      )
    ''');

    await db.execute('''
      CREATE INDEX idx_balance_profile_synced
      ON balance_history (profile_id, synced_at DESC)
    ''');

    await db.execute('''
      CREATE TABLE diagnostic_logs (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        timestamp TEXT NOT NULL,
        category TEXT NOT NULL,
        message TEXT NOT NULL,
        payload_snippet TEXT,
        severity TEXT NOT NULL
      )
    ''');
  }

  Future<void> close() async {
    await _db?.close();
    _db = null;
  }
}
