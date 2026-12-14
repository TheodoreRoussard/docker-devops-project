from __future__ import annotations

from typing import Any

import psycopg
from psycopg.rows import dict_row

from .config import Settings


def _connection_parameters(settings: Settings) -> dict[str, Any]:
    return {
        "host": settings.database_host,
        "port": settings.database_port,
        "dbname": settings.postgres_db,
        "user": settings.postgres_user,
        "password": settings.postgres_password,
        "connect_timeout": 3,
        "application_name": settings.application_name,
        "row_factory": dict_row,
    }


def check_database(settings: Settings) -> bool:
    try:
        with psycopg.connect(**_connection_parameters(settings)) as connection:
            with connection.cursor() as cursor:
                cursor.execute("SELECT 1")
                cursor.fetchone()
        return True
    except psycopg.Error:
        return False


def list_items(settings: Settings) -> list[dict[str, Any]]:
    with psycopg.connect(**_connection_parameters(settings)) as connection:
        with connection.cursor() as cursor:
            cursor.execute(
                "SELECT id, name, created_at FROM items ORDER BY id ASC LIMIT 200"
            )
            return list(cursor.fetchall())


def get_item(settings: Settings, item_id: int) -> dict[str, Any] | None:
    with psycopg.connect(**_connection_parameters(settings)) as connection:
        with connection.cursor() as cursor:
            cursor.execute(
                "SELECT id, name, created_at FROM items WHERE id = %s",
                (item_id,),
            )
            return cursor.fetchone()


def create_item(settings: Settings, name: str) -> dict[str, Any]:
    with psycopg.connect(**_connection_parameters(settings)) as connection:
        with connection.cursor() as cursor:
            cursor.execute(
                "INSERT INTO items (name) VALUES (%s) RETURNING id, name, created_at",
                (name,),
            )
            item = cursor.fetchone()
        connection.commit()
    assert item is not None
    return item


# AI trading audit journal. The table is only ever extended (never altered or
# dropped), so an older release can still read it after a rollback. It is
# created here because db/init only runs on an empty volume.
DECISIONS_SCHEMA = """
CREATE TABLE IF NOT EXISTS decisions (
    id BIGINT PRIMARY KEY,
    decided_at TIMESTAMPTZ NOT NULL,
    agent VARCHAR(64) NOT NULL,
    model VARCHAR(64) NOT NULL,
    asset VARCHAR(16) NOT NULL,
    side VARCHAR(4) NOT NULL CHECK (side IN ('BUY', 'SELL', 'HOLD')),
    quantity NUMERIC(20, 8) NOT NULL CHECK (quantity >= 0),
    price NUMERIC(20, 8) NOT NULL CHECK (price > 0),
    reason VARCHAR(500) NOT NULL,
    prev_hash CHAR(64) NOT NULL,
    entry_hash CHAR(64) NOT NULL UNIQUE,
    recorded_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP
)
"""
DECISION_COLUMNS = (
    "id, decided_at, agent, model, asset, side, quantity, price, reason, "
    "prev_hash, entry_hash, recorded_at"
)
# Arbitrary constant: one transaction at a time may append to the chain.
JOURNAL_LOCK = 7_301_000_001
_schema_ready = False


def _ensure_decisions(connection) -> None:
    global _schema_ready
    if not _schema_ready:
        with connection.cursor() as cursor:
            cursor.execute("SELECT pg_advisory_xact_lock(%s)", (JOURNAL_LOCK,))
            cursor.execute(DECISIONS_SCHEMA)
        connection.commit()
        _schema_ready = True


def append_decision(settings: Settings, decision: dict[str, Any]) -> dict[str, Any]:
    from . import journal

    with psycopg.connect(**_connection_parameters(settings)) as connection:
        _ensure_decisions(connection)
        with connection.cursor() as cursor:
            # Serialise appends: two concurrent writers must not chain to the
            # same previous hash.
            cursor.execute("SELECT pg_advisory_xact_lock(%s)", (JOURNAL_LOCK,))
            cursor.execute("SELECT id, entry_hash FROM decisions ORDER BY id DESC LIMIT 1")
            last = cursor.fetchone()
            entry = dict(decision)
            entry["id"] = (last["id"] + 1) if last else 1
            entry["prev_hash"] = last["entry_hash"] if last else journal.GENESIS_HASH
            entry["entry_hash"] = journal.entry_hash(entry)
            cursor.execute(
                f"INSERT INTO decisions ({DECISION_COLUMNS.rsplit(', ', 1)[0]}) "
                "VALUES (%(id)s, %(decided_at)s, %(agent)s, %(model)s, %(asset)s, %(side)s, "
                "%(quantity)s, %(price)s, %(reason)s, %(prev_hash)s, %(entry_hash)s) "
                f"RETURNING {DECISION_COLUMNS}",
                entry,
            )
            stored = cursor.fetchone()
        connection.commit()
    assert stored is not None
    return stored


def list_decisions(settings: Settings, limit: int = 200) -> list[dict[str, Any]]:
    with psycopg.connect(**_connection_parameters(settings)) as connection:
        _ensure_decisions(connection)
        with connection.cursor() as cursor:
            cursor.execute(
                f"SELECT {DECISION_COLUMNS} FROM decisions ORDER BY id DESC LIMIT %s",
                (limit,),
            )
            return list(cursor.fetchall())


def get_decision(settings: Settings, decision_id: int) -> dict[str, Any] | None:
    with psycopg.connect(**_connection_parameters(settings)) as connection:
        _ensure_decisions(connection)
        with connection.cursor() as cursor:
            cursor.execute(
                f"SELECT {DECISION_COLUMNS} FROM decisions WHERE id = %s", (decision_id,)
            )
            return cursor.fetchone()


def all_decisions(settings: Settings) -> list[dict[str, Any]]:
    """Every entry in chain order, for verification."""
    with psycopg.connect(**_connection_parameters(settings)) as connection:
        _ensure_decisions(connection)
        with connection.cursor() as cursor:
            cursor.execute(f"SELECT {DECISION_COLUMNS} FROM decisions ORDER BY id ASC")
            return list(cursor.fetchall())
