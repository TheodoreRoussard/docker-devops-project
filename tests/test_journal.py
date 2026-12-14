from datetime import datetime, timedelta, timezone
from decimal import Decimal

import pytest

from app import database, journal

DECISION = {
    "decided_at": "2026-12-14T09:30:00.123456+01:00",
    "agent": "sim-agent-1",
    "model": "momentum-v2",
    "asset": "AAPL",
    "side": "BUY",
    "quantity": "10",
    "price": "190.25",
    "reason": "synthetic: 20-day momentum above threshold",
}


def build_chain(count: int) -> list[dict]:
    """Rows as PostgreSQL returns them: Decimal with 8 places, aware datetimes."""
    rows, previous = [], journal.GENESIS_HASH
    for number in range(1, count + 1):
        row = journal.validate_decision({**DECISION, "quantity": str(number)})
        row.update(id=number, prev_hash=previous)
        row["quantity"] = row["quantity"].quantize(Decimal("0.00000001"))
        row["price"] = row["price"].quantize(Decimal("0.00000001"))
        row["entry_hash"] = journal.entry_hash(row)
        row["recorded_at"] = datetime(2026, 12, 14, tzinfo=timezone.utc)
        previous = row["entry_hash"]
        rows.append(row)
    return rows


def test_hash_is_deterministic_and_covers_every_field():
    row = build_chain(1)[0]
    assert journal.entry_hash(row) == journal.entry_hash(dict(row))
    for field, value in (("side", "SELL"), ("price", Decimal("190.26")), ("reason", "edited")):
        assert journal.entry_hash({**row, field: value}) != row["entry_hash"]


def test_equal_values_hash_the_same_whatever_their_spelling():
    row = build_chain(1)[0]
    assert journal.entry_hash({**row, "quantity": Decimal("1.00000000")}) == journal.entry_hash(
        {**row, "quantity": Decimal("1")}
    )
    local = row["decided_at"].astimezone(timezone(timedelta(hours=5)))
    assert journal.entry_hash({**row, "decided_at": local}) == row["entry_hash"]


def test_intact_chain_verifies():
    result = journal.verify_chain(build_chain(5))
    assert result == {"status": "ok", "entries_checked": 5, "last_hash": build_chain(5)[-1]["entry_hash"]}
    assert journal.verify_chain([]) == {
        "status": "ok", "entries_checked": 0, "last_hash": journal.GENESIS_HASH,
    }


def test_edited_row_breaks_the_chain_at_that_row():
    rows = build_chain(5)
    rows[2]["side"] = "SELL"  # entry 3 rewritten directly in the database
    result = journal.verify_chain(rows)
    assert result["status"] == "broken"
    assert result["broken_at"] == 3
    assert result["entries_checked"] == 2
    assert "edited" in result["reason"]


def test_deleted_row_breaks_the_chain_at_the_next_row():
    rows = build_chain(5)
    del rows[2]
    result = journal.verify_chain(rows)
    assert (result["status"], result["broken_at"]) == ("broken", 4)
    assert "deleted" in result["reason"]


def test_rehashed_edit_is_still_detected_by_the_next_row():
    rows = build_chain(5)
    rows[2]["side"] = "SELL"
    rows[2]["entry_hash"] = journal.entry_hash(rows[2])  # attacker recomputes one hash
    result = journal.verify_chain(rows)
    assert (result["status"], result["broken_at"]) == ("broken", 4)


@pytest.mark.parametrize(
    "change, message",
    [
        ({"side": "SHORT"}, "side"),
        ({"quantity": 1.5}, "decimal string"),
        ({"quantity": "0.123456789"}, "decimals"),
        ({"quantity": "0"}, "positive"),
        ({"price": "-1"}, "price"),
        ({"price": "NaN"}, "finite"),
        ({"decided_at": "2026-12-14T09:30:00"}, "time zone"),
        ({"asset": "aapl"}, "asset"),
        ({"agent": "bad agent"}, "agent"),
        ({"reason": " "}, "reason"),
    ],
)
def test_invalid_decisions_are_rejected(change, message):
    with pytest.raises(journal.DecisionError, match=message):
        journal.validate_decision({**DECISION, **change})


def test_hold_may_have_zero_quantity():
    assert journal.validate_decision({**DECISION, "side": "HOLD", "quantity": "0"})["quantity"] == 0


def test_record_decision_returns_the_chained_entry(client, monkeypatch):
    stored = build_chain(1)[0]
    captured = {}

    def fake_append(_settings, decision):
        captured.update(decision)
        return stored

    monkeypatch.setattr(database, "append_decision", fake_append)
    response = client.post("/api/decisions", json=DECISION)
    assert response.status_code == 201
    body = response.get_json()
    assert body["id"] == 1
    assert body["prev_hash"] == journal.GENESIS_HASH
    assert body["entry_hash"] == stored["entry_hash"]
    assert body["quantity"] == "1" and body["price"] == "190.25"
    assert captured["decided_at"] == datetime(2026, 12, 14, 8, 30, 0, 123456, tzinfo=timezone.utc)


def test_invalid_decision_is_a_400_and_never_stored(client, monkeypatch):
    def must_not_store(*_args):
        raise AssertionError("an invalid decision reached the database")

    monkeypatch.setattr(database, "append_decision", must_not_store)
    response = client.post("/api/decisions", json={**DECISION, "side": "SHORT"})
    assert response.status_code == 400
    assert response.get_json()["error"] == "bad_request"


def test_verify_endpoint_reports_ok_and_broken(client, monkeypatch):
    rows = build_chain(3)
    monkeypatch.setattr(database, "all_decisions", lambda _settings: rows)
    assert client.get("/api/decisions/verify").status_code == 200

    rows[1]["reason"] = "rewritten after the fact"
    response = client.get("/api/decisions/verify")
    assert response.status_code == 409
    assert response.get_json()["broken_at"] == 2


def test_unknown_decision_is_404(client, monkeypatch):
    monkeypatch.setattr(database, "get_decision", lambda _settings, _id: None)
    assert client.get("/api/decisions/99").status_code == 404
