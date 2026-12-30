import 'dart:io';
import 'dart:convert';
import 'dart:typed_data';

import 'package:csv/csv.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:sqflite/sqflite.dart';

import '../protocol/whoop_fd4b.dart';

class AppDatabase {
  AppDatabase._(this._db, this._filePath);
  Database _db;
  final String _filePath;
  static Future<AppDatabase>? _opening;

  static Future<AppDatabase> open() =>
      _opening ??= _open().catchError((Object error) {
        _opening = null;
        throw error;
      });

  static Future<AppDatabase> _open() async {
    final directory = await getApplicationDocumentsDirectory();
    final path = p.join(directory.path, 'whoop_companion.sqlite');
    final db = await openDatabase(
      path,
      version: 3,
      onConfigure: (db) async {
        await db.execute('PRAGMA journal_mode=WAL');
        await db.execute('PRAGMA synchronous=FULL');
        await db.execute('PRAGMA foreign_keys=ON');
      },
      onCreate: (db, version) async {
        await db.execute('''
          CREATE TABLE sensor_ticks(
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            device_id TEXT NOT NULL,
            hardware_timestamp_ms INTEGER NOT NULL,
            hardware_subsecond_raw INTEGER NOT NULL,
            record_index INTEGER NOT NULL,
            heart_rate_bpm INTEGER,
            rr_intervals_json TEXT NOT NULL,
            skin_temperature_c REAL,
            spo2_percent INTEGER,
            gravity_x REAL, gravity_y REAL, gravity_z REAL,
            dynamic_acceleration_g REAL,
            acceleration_variance REAL,
            raw_frame BLOB NOT NULL,
            received_at_ms INTEGER NOT NULL,
            UNIQUE(device_id, hardware_timestamp_ms, hardware_subsecond_raw)
          )
        ''');
        await db.execute('''
          CREATE TABLE realtime_hr(
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            device_id TEXT NOT NULL, sample_timestamp_ms INTEGER NOT NULL,
            heart_rate_bpm INTEGER NOT NULL, rr_intervals_json TEXT NOT NULL,
            raw_measurement BLOB NOT NULL,
            UNIQUE(device_id, sample_timestamp_ms)
          )
        ''');
        await db.execute('''
          CREATE TABLE sync_checkpoints(
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            device_id TEXT NOT NULL,
            hardware_timestamp_ms INTEGER NOT NULL,
            hardware_subsecond_raw INTEGER NOT NULL,
            record_index INTEGER NOT NULL,
            batch_end_data BLOB NOT NULL,
            committed_at_ms INTEGER NOT NULL,
            UNIQUE(device_id, hardware_timestamp_ms, hardware_subsecond_raw)
          )
        ''');
        await db.execute('''
          CREATE TABLE sleep_epochs(
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            device_id TEXT NOT NULL, hardware_timestamp_ms INTEGER NOT NULL,
            duration_seconds INTEGER NOT NULL, stage TEXT NOT NULL,
            UNIQUE(device_id, hardware_timestamp_ms)
          )
        ''');
        await db.execute('''
          CREATE TABLE workouts(
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            source TEXT NOT NULL, external_id TEXT,
            start_ms INTEGER NOT NULL, end_ms INTEGER NOT NULL,
            activity TEXT NOT NULL, payload_json TEXT NOT NULL,
            UNIQUE(source, external_id)
          )
        ''');
        await db.execute('''
          CREATE TABLE journal_entries(
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            created_at_ms INTEGER NOT NULL, category TEXT NOT NULL,
            value TEXT NOT NULL, note TEXT NOT NULL
          )
        ''');
        await db.execute('''
          CREATE TABLE caffeine_logs(
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            hardware_timestamp_ms INTEGER NOT NULL,
            caffeine_mg REAL NOT NULL, note TEXT NOT NULL
          )
        ''');
        await db.execute('''
          CREATE TABLE imported_csv_rows(
            id INTEGER PRIMARY KEY AUTOINCREMENT, imported_at_ms INTEGER NOT NULL,
            row_json TEXT NOT NULL
          )
        ''');
        await db.execute('''
          CREATE TABLE strength_sets(
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            created_at_ms INTEGER NOT NULL,
            exercise TEXT NOT NULL,
            set_number INTEGER NOT NULL,
            reps INTEGER NOT NULL,
            weight_kg REAL NOT NULL,
            volume_kg_reps REAL NOT NULL,
            acceleration_rms_g REAL NOT NULL,
            muscular_load REAL NOT NULL,
            cardiovascular_trimp REAL NOT NULL,
            combined_load REAL NOT NULL
          )
        ''');
        await _createBatchTwoTables(db);
        for (final table in [
          'sensor_ticks',
          'realtime_hr',
          'sync_checkpoints',
          'sleep_epochs',
          'journal_entries',
          'caffeine_logs',
          'imported_csv_rows',
          'strength_sets',
          'lab_biomarkers',
          'supplement_stacks',
          'performance_measurements',
        ]) {
          await db.execute('''
            CREATE TRIGGER ${table}_no_update BEFORE UPDATE ON $table
            BEGIN SELECT RAISE(ABORT, 'append-only table'); END
          ''');
          await db.execute('''
            CREATE TRIGGER ${table}_no_delete BEFORE DELETE ON $table
            BEGIN SELECT RAISE(ABORT, 'append-only table'); END
          ''');
        }

        await db.execute(
            'CREATE INDEX sensor_ticks_time ON sensor_ticks(hardware_timestamp_ms)');
        await db.execute(
            'CREATE INDEX journal_time ON journal_entries(created_at_ms)');
        await db.execute(
            'CREATE INDEX strength_sets_time ON strength_sets(created_at_ms)');
      },
      onUpgrade: (db, oldVersion, newVersion) async {
        if (oldVersion < 2) {
          await db.execute('''
            CREATE TABLE strength_sets(
              id INTEGER PRIMARY KEY AUTOINCREMENT,
              created_at_ms INTEGER NOT NULL,
              exercise TEXT NOT NULL,
              set_number INTEGER NOT NULL,
              reps INTEGER NOT NULL,
              weight_kg REAL NOT NULL,
              volume_kg_reps REAL NOT NULL,
              acceleration_rms_g REAL NOT NULL,
              muscular_load REAL NOT NULL,
              cardiovascular_trimp REAL NOT NULL,
              combined_load REAL NOT NULL
            )
          ''');
          await db.execute('''
            CREATE TRIGGER strength_sets_no_update BEFORE UPDATE ON strength_sets
            BEGIN SELECT RAISE(ABORT, 'append-only table'); END
          ''');
          await db.execute('''
            CREATE TRIGGER strength_sets_no_delete BEFORE DELETE ON strength_sets
            BEGIN SELECT RAISE(ABORT, 'append-only table'); END
          ''');
          await db.execute(
              'CREATE INDEX strength_sets_time ON strength_sets(created_at_ms)');
        }
        if (oldVersion < 3) {
          await _createBatchTwoTables(db);
          for (final table in [
            'lab_biomarkers',
            'supplement_stacks',
            'performance_measurements',
          ]) {
            await db.execute('''
              CREATE TRIGGER ${table}_no_update BEFORE UPDATE ON $table
              BEGIN SELECT RAISE(ABORT, 'append-only table'); END
            ''');
            await db.execute('''
              CREATE TRIGGER ${table}_no_delete BEFORE DELETE ON $table
              BEGIN SELECT RAISE(ABORT, 'append-only table'); END
            ''');
          }
        }
      },
    );
    return AppDatabase._(db, path);
  }

  Future<void> exportSnapshot(String destinationPath) async {
    final destination = File(destinationPath);
    if (await destination.exists()) {
      throw FileSystemException(
          'Backup snapshot destination already exists', destinationPath);
    }
    final escapedPath = destinationPath.replaceAll("'", "''");
    await _db.execute("VACUUM INTO '$escapedPath'");
  }

  Future<void> replaceWithSnapshot(File snapshot) async {
    if (!await snapshot.exists()) {
      throw FileSystemException(
          'Database snapshot was not found', snapshot.path);
    }
    if (p.equals(p.normalize(snapshot.path), p.normalize(_filePath))) {
      throw ArgumentError('Snapshot cannot be the active database file');
    }
    final validation = await openDatabase(snapshot.path, readOnly: true);
    try {
      final integrity = await validation.rawQuery('PRAGMA integrity_check');
      if (integrity.isEmpty ||
          integrity.first.values.first?.toString().toLowerCase() != 'ok') {
        throw const FormatException('Backup SQLite integrity check failed');
      }
      final versionRows = await validation.rawQuery('PRAGMA user_version');
      final version = versionRows.isEmpty
          ? null
          : (versionRows.first.values.first as num?)?.toInt();
      if (version != 3) {
        throw FormatException(
            'Unsupported backup schema version: ${version ?? 'unknown'}');
      }
      final tables = await validation
          .rawQuery("SELECT name FROM sqlite_master WHERE type = 'table'");
      final tableNames =
          tables.map((row) => row['name']).whereType<String>().toSet();
      const requiredTables = {
        'sensor_ticks',
        'realtime_hr',
        'sleep_epochs',
        'lab_biomarkers',
        'supplement_stacks',
        'performance_measurements',
      };
      if (!tableNames.containsAll(requiredTables)) {
        throw const FormatException('Backup is missing required app tables');
      }
    } finally {
      await validation.close();
    }

    final stamp = DateTime.now().microsecondsSinceEpoch;
    final staged = File('$_filePath.restore-$stamp');
    final previous = File('$_filePath.previous-$stamp');
    await snapshot.copy(staged.path);
    await _db.close();
    var previousMoved = false;
    var replacementInstalled = false;
    try {
      await File(_filePath).rename(previous.path);
      previousMoved = true;
      await staged.rename(_filePath);
      replacementInstalled = true;
      _db = await _openExistingDatabase();
      await previous.delete();
    } catch (error) {
      try {
        if (replacementInstalled && await File(_filePath).exists()) {
          await File(_filePath).delete();
        }
        if (previousMoved && await previous.exists()) {
          await previous.rename(_filePath);
        }
        _db = await _openExistingDatabase();
      } catch (restoreError) {
        throw StateError(
          'Database import failed ($error) and restoring the prior database failed ($restoreError)',
        );
      }
      rethrow;
    } finally {
      if (await staged.exists()) await staged.delete();
    }
  }

  Future<Database> _openExistingDatabase() => openDatabase(
        _filePath,
        version: 3,
        onConfigure: (db) async {
          await db.execute('PRAGMA journal_mode=WAL');
          await db.execute('PRAGMA synchronous=FULL');
          await db.execute('PRAGMA foreign_keys=ON');
        },
      );

  static Future<void> _createBatchTwoTables(Database db) async {
    await db.execute('''
      CREATE TABLE lab_biomarkers(
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        measured_at_ms INTEGER NOT NULL,
        biomarker TEXT NOT NULL,
        value REAL NOT NULL,
        unit TEXT NOT NULL,
        note TEXT NOT NULL
      )
    ''');
    await db.execute('''
      CREATE TABLE supplement_stacks(
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        started_at_ms INTEGER NOT NULL,
        stack_name TEXT NOT NULL,
        dose TEXT NOT NULL,
        notes TEXT NOT NULL
      )
    ''');
    await db.execute('''
      CREATE TABLE performance_measurements(
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        measured_at_ms INTEGER NOT NULL,
        vo2_max REAL NOT NULL
      )
    ''');
    await db.execute(
        'CREATE INDEX lab_biomarkers_time ON lab_biomarkers(measured_at_ms)');
    await db.execute(
        'CREATE INDEX supplement_stacks_time ON supplement_stacks(started_at_ms)');
    await db.execute(
        'CREATE INDEX performance_measurements_time ON performance_measurements(measured_at_ms)');
  }

  Future<int> commitHistoricalBatch({
    required String deviceId,
    required List<HistoricalRecord> records,
    required HistoryEndMarker marker,
  }) async {
    if (records.isEmpty) return 0;
    return _db.transaction((txn) async {
      var inserted = 0;
      for (final record in records) {
        final timestamp = record.unixSeconds * 1000;
        final values = record.gravityG;
        final id = await txn.rawInsert(
          '''INSERT INTO sensor_ticks(
            device_id, hardware_timestamp_ms, hardware_subsecond_raw, record_index, heart_rate_bpm,
            rr_intervals_json, skin_temperature_c, spo2_percent,
            gravity_x, gravity_y, gravity_z, dynamic_acceleration_g,
            acceleration_variance, raw_frame, received_at_ms
          ) VALUES(?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
          ON CONFLICT(device_id, hardware_timestamp_ms, hardware_subsecond_raw) DO NOTHING''',
          [
            deviceId,
            timestamp,
            record.subsecondRaw,
            record.recordIndex,
            record.heartRateBpm,
            jsonEncode(record.rrIntervalsMs),
            record.skinTemperatureC,
            record.spo2Percent,
            values?[0],
            values?[1],
            values?[2],
            record.dynamicAccelerationG,
            null,
            record.rawFrame,
            DateTime.now().toUtc().millisecondsSinceEpoch,
          ],
        );
        if (id > 0) inserted++;
      }
      final newest = records.reduce(
        (a, b) => a.unixSeconds > b.unixSeconds ||
                (a.unixSeconds == b.unixSeconds &&
                    a.subsecondRaw >= b.subsecondRaw)
            ? a
            : b,
      );
      await txn.rawInsert(
        '''INSERT INTO sync_checkpoints(
          device_id, hardware_timestamp_ms, hardware_subsecond_raw,
          record_index, batch_end_data, committed_at_ms
        ) VALUES(?, ?, ?, ?, ?, ?)
        ON CONFLICT(device_id, hardware_timestamp_ms, hardware_subsecond_raw) DO NOTHING''',
        [
          deviceId,
          newest.unixSeconds * 1000,
          newest.subsecondRaw,
          newest.recordIndex,
          marker.endData,
          DateTime.now().toUtc().millisecondsSinceEpoch,
        ],
      );
      return inserted;
    });
  }

  Future<void> appendRealtimeHeartRate({
    required String deviceId,
    required DateTime at,
    required int bpm,
    required List<int> rrIntervalsMs,
    required List<int> rawMeasurement,
  }) async {
    if (bpm < 1 || bpm > 255) throw ArgumentError.value(bpm, 'bpm');
    await _db.rawInsert(
      '''INSERT INTO realtime_hr(
        device_id, sample_timestamp_ms, heart_rate_bpm, rr_intervals_json, raw_measurement
      ) VALUES(?, ?, ?, ?, ?)
      ON CONFLICT(device_id, sample_timestamp_ms) DO NOTHING''',
      [
        deviceId,
        at.toUtc().millisecondsSinceEpoch ~/ 1000 * 1000,
        bpm,
        jsonEncode(rrIntervalsMs),
        rawMeasurement,
      ],
    );
  }

  Future<void> appendJournal({
    required String category,
    required String value,
    String note = '',
    DateTime? at,
  }) async {
    await _db.insert('journal_entries', {
      'created_at_ms': (at ?? DateTime.now()).toUtc().millisecondsSinceEpoch,
      'category': category,
      'value': value,
      'note': note,
    });
  }

  Future<void> appendCaffeine(double milligrams,
      {String note = '', DateTime? at}) async {
    if (!milligrams.isFinite || milligrams <= 0) {
      throw ArgumentError.value(
          milligrams, 'milligrams', 'Must be positive and finite');
    }
    await _db.insert('caffeine_logs', {
      'hardware_timestamp_ms':
          (at ?? DateTime.now()).toUtc().millisecondsSinceEpoch,
      'caffeine_mg': milligrams,
      'note': note,
    });
  }

  Future<List<Map<String, Object?>>> recentSensorTicks({int limit = 1000}) =>
      _db.query('sensor_ticks',
          orderBy: 'hardware_timestamp_ms DESC', limit: limit);

  Future<List<Map<String, Object?>>> recentRealtimeHeartRates(
          {int limit = 1000}) =>
      _db.query('realtime_hr',
          orderBy: 'sample_timestamp_ms DESC', limit: limit);

  Future<List<Map<String, Object?>>> recentWorkouts({int limit = 100}) =>
      _db.query('workouts', orderBy: 'start_ms DESC', limit: limit);

  Future<List<Map<String, Object?>>> recentSleepEpochs({int limit = 1000}) =>
      _db.query('sleep_epochs',
          orderBy: 'hardware_timestamp_ms DESC', limit: limit);

  Future<void> appendSleepEpoch({
    required String deviceId,
    required DateTime at,
    required int durationSeconds,
    required String stage,
  }) async {
    if (deviceId.trim().isEmpty ||
        durationSeconds <= 0 ||
        stage.trim().isEmpty) {
      throw ArgumentError('Sleep epoch fields must be valid');
    }
    await _db.insert(
      'sleep_epochs',
      {
        'device_id': deviceId.trim(),
        'hardware_timestamp_ms': at.toUtc().millisecondsSinceEpoch,
        'duration_seconds': durationSeconds,
        'stage': stage.trim(),
      },
      conflictAlgorithm: ConflictAlgorithm.ignore,
    );
  }

  Future<List<Map<String, Object?>>> recentJournalEntries({int limit = 100}) =>
      _db.query('journal_entries', orderBy: 'created_at_ms DESC', limit: limit);

  Future<List<Map<String, Object?>>> recentCaffeineLogs({int limit = 100}) =>
      _db.query('caffeine_logs',
          orderBy: 'hardware_timestamp_ms DESC', limit: limit);

  Future<void> appendStrengthSet({
    required DateTime at,
    required String exercise,
    required int setNumber,
    required int reps,
    required double weightKg,
    required double volumeKgReps,
    required double accelerationRmsG,
    required double muscularLoad,
    required double cardiovascularTrimp,
    required double combinedLoad,
  }) async {
    if (exercise.trim().isEmpty ||
        setNumber < 1 ||
        reps < 1 ||
        [
          weightKg,
          volumeKgReps,
          accelerationRmsG,
          muscularLoad,
          cardiovascularTrimp,
          combinedLoad,
        ].any((value) => !value.isFinite || value < 0)) {
      throw ArgumentError('Strength-set values must be valid and non-negative');
    }
    await _db.insert('strength_sets', {
      'created_at_ms': at.toUtc().millisecondsSinceEpoch,
      'exercise': exercise.trim(),
      'set_number': setNumber,
      'reps': reps,
      'weight_kg': weightKg,
      'volume_kg_reps': volumeKgReps,
      'acceleration_rms_g': accelerationRmsG,
      'muscular_load': muscularLoad,
      'cardiovascular_trimp': cardiovascularTrimp,
      'combined_load': combinedLoad,
    });
  }

  Future<List<Map<String, Object?>>> recentStrengthSets({int limit = 100}) =>
      _db.query('strength_sets', orderBy: 'created_at_ms DESC', limit: limit);

  Future<void> appendLabBiomarker({
    required DateTime at,
    required String biomarker,
    required double value,
    required String unit,
    String note = '',
  }) async {
    if (biomarker.trim().isEmpty || unit.trim().isEmpty || !value.isFinite) {
      throw ArgumentError('Biomarker, unit, and finite value are required');
    }
    await _db.insert('lab_biomarkers', {
      'measured_at_ms': at.toUtc().millisecondsSinceEpoch,
      'biomarker': biomarker,
      'value': value,
      'unit': unit.trim(),
      'note': note.trim(),
    });
  }

  Future<List<Map<String, Object?>>> recentLabBiomarkers({int limit = 100}) =>
      _db.query('lab_biomarkers', orderBy: 'measured_at_ms DESC', limit: limit);

  Future<void> appendSupplementStack({
    required DateTime startedAt,
    required String stackName,
    required String dose,
    String notes = '',
  }) async {
    if (stackName.trim().isEmpty || dose.trim().isEmpty) {
      throw ArgumentError('Supplement stack name and dose are required');
    }
    await _db.insert('supplement_stacks', {
      'started_at_ms': startedAt.toUtc().millisecondsSinceEpoch,
      'stack_name': stackName.trim(),
      'dose': dose.trim(),
      'notes': notes.trim(),
    });
  }

  Future<List<Map<String, Object?>>> recentSupplementStacks(
          {int limit = 100}) =>
      _db.query('supplement_stacks',
          orderBy: 'started_at_ms DESC', limit: limit);

  Future<void> appendVo2Measurement({
    required DateTime at,
    required double vo2Max,
  }) async {
    if (!vo2Max.isFinite || vo2Max <= 0) {
      throw ArgumentError.value(vo2Max, 'vo2Max');
    }
    await _db.insert('performance_measurements', {
      'measured_at_ms': at.toUtc().millisecondsSinceEpoch,
      'vo2_max': vo2Max,
    });
  }

  Future<List<Map<String, Object?>>> sensorSamplesBetween(
    DateTime start,
    DateTime end,
  ) =>
      _db.query(
        'sensor_ticks',
        columns: [
          'hardware_timestamp_ms',
          'heart_rate_bpm',
          'rr_intervals_json',
          'skin_temperature_c',
          'spo2_percent',
          'acceleration_variance',
          'dynamic_acceleration_g',
        ],
        where: 'hardware_timestamp_ms >= ? AND hardware_timestamp_ms < ?',
        whereArgs: [
          start.toUtc().millisecondsSinceEpoch,
          end.toUtc().millisecondsSinceEpoch,
        ],
        orderBy: 'hardware_timestamp_ms ASC',
      );

  Future<List<Map<String, Object?>>> realtimeSamplesBetween(
    DateTime start,
    DateTime end,
  ) =>
      _db.query(
        'realtime_hr',
        columns: [
          'sample_timestamp_ms',
          'heart_rate_bpm',
          'rr_intervals_json',
        ],
        where: 'sample_timestamp_ms >= ? AND sample_timestamp_ms < ?',
        whereArgs: [
          start.toUtc().millisecondsSinceEpoch,
          end.toUtc().millisecondsSinceEpoch,
        ],
        orderBy: 'sample_timestamp_ms ASC',
      );

  Future<List<Map<String, Object?>>> sleepSamplesBetween(
    DateTime start,
    DateTime end,
  ) =>
      _db.query(
        'sleep_epochs',
        columns: ['hardware_timestamp_ms', 'duration_seconds', 'stage'],
        where: 'hardware_timestamp_ms >= ? AND hardware_timestamp_ms < ?',
        whereArgs: [
          start.toUtc().millisecondsSinceEpoch,
          end.toUtc().millisecondsSinceEpoch,
        ],
        orderBy: 'hardware_timestamp_ms ASC',
      );

  Future<List<Map<String, Object?>>> vo2SamplesBetween(
    DateTime start,
    DateTime end,
  ) =>
      _db.query(
        'performance_measurements',
        columns: ['measured_at_ms', 'vo2_max'],
        where: 'measured_at_ms >= ? AND measured_at_ms < ?',
        whereArgs: [
          start.toUtc().millisecondsSinceEpoch,
          end.toUtc().millisecondsSinceEpoch,
        ],
        orderBy: 'measured_at_ms ASC',
      );

  Future<void> storeWorkout({
    required String source,
    required String externalId,
    required DateTime start,
    required DateTime end,
    required String activity,
    required Map<String, Object?> payload,
  }) async {
    if (!end.isAfter(start)) {
      throw ArgumentError('Workout end must follow start');
    }
    await _db.insert(
      'workouts',
      {
        'source': source,
        'external_id': externalId,
        'start_ms': start.toUtc().millisecondsSinceEpoch,
        'end_ms': end.toUtc().millisecondsSinceEpoch,
        'activity': activity,
        'payload_json': jsonEncode(payload),
      },
      conflictAlgorithm: ConflictAlgorithm.ignore,
    );
  }

  Future<int> importHistoricalCsv(
    String contents, {
    String sourceName = 'csv',
  }) async {
    final rows = const CsvToListConverter().convert(contents);
    if (rows.isEmpty) return 0;
    final headers = rows.first.map((value) => value.toString().trim()).toList();
    return _db.transaction((txn) async {
      var count = 0;
      for (final row in rows.skip(1)) {
        if (row.isEmpty) continue;
        final record = <String, Object?>{};
        for (var i = 0; i < headers.length && i < row.length; i++) {
          record[headers[i]] = row[i];
        }
        await txn.insert('imported_csv_rows', {
          'imported_at_ms': DateTime.now().toUtc().millisecondsSinceEpoch,
          'row_json': jsonEncode({
            '_source_name': sourceName,
            'record': record,
          }),
        });
        count++;
      }
      return count;
    });
  }

  Future<int> importSqliteBytes(List<int> bytes,
      {String sourceName = 'sqlite'}) async {
    if (bytes.isEmpty) throw ArgumentError('SQLite import file is empty');
    final temporary =
        File('$_filePath.import-${DateTime.now().microsecondsSinceEpoch}');
    await temporary.writeAsBytes(bytes, flush: true);
    Database? source;
    try {
      source = await openDatabase(temporary.path, readOnly: true);
      final tables = await source.rawQuery(
        "SELECT name FROM sqlite_master WHERE type='table' AND name NOT LIKE 'sqlite_%' ORDER BY name",
      );
      final tableNames = tables
          .map((row) => row['name'])
          .whereType<String>()
          .where((name) =>
              name != 'android_metadata' && name != 'room_master_table')
          .toList();
      if (tableNames.isEmpty) {
        throw const FormatException(
            'SQLite file contains no importable tables');
      }
      final imported = await _db.transaction((txn) async {
        var imported = 0;
        for (final table in tableNames) {
          final quotedTable = '"${table.replaceAll('"', '""')}"';
          final rows = await source!.rawQuery('SELECT * FROM $quotedTable');
          for (final row in rows) {
            await txn.insert('imported_csv_rows', {
              'imported_at_ms': DateTime.now().toUtc().millisecondsSinceEpoch,
              'row_json': jsonEncode({
                '_source_name': sourceName,
                '_source_table': table,
                'record': {
                  for (final entry in row.entries)
                    entry.key: entry.value is Uint8List
                        ? {
                            '_blob_base64':
                                base64Encode(entry.value as Uint8List)
                          }
                        : entry.value,
                },
              }),
            });
            imported++;
          }
        }
        return imported;
      });
      return imported;
    } finally {
      await source?.close();
      if (await temporary.exists()) await temporary.delete();
    }
  }

  Future<List<Map<String, Object?>>> recentImportedRows({int limit = 20}) =>
      _db.query(
        'imported_csv_rows',
        orderBy: 'imported_at_ms DESC',
        limit: limit,
      );

  Future<void> close() => _db.close();
}
