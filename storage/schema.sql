PRAGMA journal_mode = WAL;
PRAGMA synchronous = FULL;

CREATE TABLE IF NOT EXISTS raw_rr_intervals (
    id INTEGER PRIMARY KEY,
    device_id TEXT NOT NULL,
    hardware_timestamp INTEGER NOT NULL,
    interval_ms REAL NOT NULL CHECK (interval_ms > 0),
    UNIQUE (device_id, hardware_timestamp)
);

CREATE TABLE IF NOT EXISTS heart_rate_1s (
    id INTEGER PRIMARY KEY,
    device_id TEXT NOT NULL,
    hardware_timestamp INTEGER NOT NULL,
    heart_rate_bpm REAL NOT NULL CHECK (heart_rate_bpm > 0),
    UNIQUE (device_id, hardware_timestamp)
);

CREATE TABLE IF NOT EXISTS skin_temperature (
    id INTEGER PRIMARY KEY,
    device_id TEXT NOT NULL,
    hardware_timestamp INTEGER NOT NULL,
    temperature_c REAL NOT NULL,
    UNIQUE (device_id, hardware_timestamp)
);

CREATE TABLE IF NOT EXISTS accelerometer_variance_1s (
    id INTEGER PRIMARY KEY,
    device_id TEXT NOT NULL,
    hardware_timestamp INTEGER NOT NULL,
    variance_x REAL NOT NULL CHECK (variance_x >= 0),
    variance_y REAL NOT NULL CHECK (variance_y >= 0),
    variance_z REAL NOT NULL CHECK (variance_z >= 0),
    UNIQUE (device_id, hardware_timestamp)
);

CREATE TABLE IF NOT EXISTS spo2 (
    id INTEGER PRIMARY KEY,
    device_id TEXT NOT NULL,
    hardware_timestamp INTEGER NOT NULL,
    spo2_percent REAL NOT NULL CHECK (spo2_percent >= 0 AND spo2_percent <= 100),
    UNIQUE (device_id, hardware_timestamp)
);

CREATE TABLE IF NOT EXISTS sync_checkpoints (
    id INTEGER PRIMARY KEY,
    device_id TEXT NOT NULL,
    stream_name TEXT NOT NULL,
    hardware_timestamp INTEGER NOT NULL,
    UNIQUE (device_id, stream_name, hardware_timestamp)
);

CREATE INDEX IF NOT EXISTS raw_rr_intervals_by_device_time
    ON raw_rr_intervals (device_id, hardware_timestamp);
CREATE INDEX IF NOT EXISTS heart_rate_1s_by_device_time
    ON heart_rate_1s (device_id, hardware_timestamp);
CREATE INDEX IF NOT EXISTS skin_temperature_by_device_time
    ON skin_temperature (device_id, hardware_timestamp);
CREATE INDEX IF NOT EXISTS accelerometer_variance_by_device_time
    ON accelerometer_variance_1s (device_id, hardware_timestamp);
CREATE INDEX IF NOT EXISTS spo2_by_device_time
    ON spo2 (device_id, hardware_timestamp);

CREATE TRIGGER IF NOT EXISTS raw_rr_intervals_no_update
BEFORE UPDATE ON raw_rr_intervals BEGIN
    SELECT RAISE(ABORT, 'raw_rr_intervals is append-only');
END;
CREATE TRIGGER IF NOT EXISTS raw_rr_intervals_no_delete
BEFORE DELETE ON raw_rr_intervals BEGIN
    SELECT RAISE(ABORT, 'raw_rr_intervals is append-only');
END;

CREATE TRIGGER IF NOT EXISTS heart_rate_1s_no_update
BEFORE UPDATE ON heart_rate_1s BEGIN
    SELECT RAISE(ABORT, 'heart_rate_1s is append-only');
END;
CREATE TRIGGER IF NOT EXISTS heart_rate_1s_no_delete
BEFORE DELETE ON heart_rate_1s BEGIN
    SELECT RAISE(ABORT, 'heart_rate_1s is append-only');
END;

CREATE TRIGGER IF NOT EXISTS skin_temperature_no_update
BEFORE UPDATE ON skin_temperature BEGIN
    SELECT RAISE(ABORT, 'skin_temperature is append-only');
END;
CREATE TRIGGER IF NOT EXISTS skin_temperature_no_delete
BEFORE DELETE ON skin_temperature BEGIN
    SELECT RAISE(ABORT, 'skin_temperature is append-only');
END;

CREATE TRIGGER IF NOT EXISTS accelerometer_variance_1s_no_update
BEFORE UPDATE ON accelerometer_variance_1s BEGIN
    SELECT RAISE(ABORT, 'accelerometer_variance_1s is append-only');
END;
CREATE TRIGGER IF NOT EXISTS accelerometer_variance_1s_no_delete
BEFORE DELETE ON accelerometer_variance_1s BEGIN
    SELECT RAISE(ABORT, 'accelerometer_variance_1s is append-only');
END;

CREATE TRIGGER IF NOT EXISTS spo2_no_update
BEFORE UPDATE ON spo2 BEGIN
    SELECT RAISE(ABORT, 'spo2 is append-only');
END;
CREATE TRIGGER IF NOT EXISTS spo2_no_delete
BEFORE DELETE ON spo2 BEGIN
    SELECT RAISE(ABORT, 'spo2 is append-only');
END;

CREATE TRIGGER IF NOT EXISTS sync_checkpoints_no_update
BEFORE UPDATE ON sync_checkpoints BEGIN
    SELECT RAISE(ABORT, 'sync_checkpoints is append-only');
END;
CREATE TRIGGER IF NOT EXISTS sync_checkpoints_no_delete
BEFORE DELETE ON sync_checkpoints BEGIN
    SELECT RAISE(ABORT, 'sync_checkpoints is append-only');
END;
