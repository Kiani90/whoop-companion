import sqlite3
import tempfile
from contextlib import closing
from pathlib import Path

import pytest


SCHEMA_PATH = Path(__file__).resolve().parents[1] / "storage" / "schema.sql"


def test_schema_enables_wal_and_enforces_append_only_timestamp_deduplication() -> None:
    with tempfile.TemporaryDirectory() as temporary_directory:
        database_path = Path(temporary_directory) / "whoop.sqlite3"
        with closing(sqlite3.connect(database_path)) as connection:
            with connection:
                connection.executescript(SCHEMA_PATH.read_text(encoding="utf-8"))
                assert connection.execute("PRAGMA journal_mode").fetchone()[0] == "wal"

                connection.execute(
                    """
                    INSERT INTO heart_rate_1s (device_id, hardware_timestamp, heart_rate_bpm)
                    VALUES ('device-a', 1234, 72)
                    """
                )
                with pytest.raises(sqlite3.IntegrityError):
                    connection.execute(
                        """
                        INSERT INTO heart_rate_1s (device_id, hardware_timestamp, heart_rate_bpm)
                        VALUES ('device-a', 1234, 73)
                        """
                    )
                with pytest.raises(sqlite3.IntegrityError, match="append-only"):
                    connection.execute(
                        "UPDATE heart_rate_1s SET heart_rate_bpm = 73 WHERE device_id = 'device-a'"
                    )
                with pytest.raises(sqlite3.IntegrityError, match="append-only"):
                    connection.execute(
                        "DELETE FROM heart_rate_1s WHERE device_id = 'device-a'"
                    )
