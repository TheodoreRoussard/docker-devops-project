"""Tamper-evident journal of AI trading agent decisions.

Each entry stores the hash of the previous entry, and its own hash covers its
content plus that previous hash. Editing, deleting or reordering a stored row
breaks the chain at that row, which verify_chain reports.

Synthetic data only: the journal records decisions, it never places orders.
"""
from __future__ import annotations

import hashlib
import json
import re
from datetime import datetime, timezone
from decimal import Decimal, InvalidOperation
from typing import Any, Iterable

GENESIS_HASH = "0" * 64
SIDES = ("BUY", "SELL", "HOLD")
ASSET = re.compile(r"^[A-Z0-9.\-]{1,16}$")
LABEL = re.compile(r"^[A-Za-z0-9._:\-]{1,64}$")
MAX_DECIMALS = 8
MAX_REASON = 500


class DecisionError(ValueError):
    """The submitted decision does not meet the journal contract."""


def _decimal(value: Any, field: str, *, positive: bool) -> Decimal:
    if isinstance(value, bool) or not isinstance(value, (int, str)):
        # Floats are refused: 0.1 has no exact binary value, so its hash
        # would depend on how the client printed it.
        raise DecisionError(f"{field} must be a decimal string or an integer")
    try:
        number = Decimal(str(value).strip())
    except InvalidOperation as error:
        raise DecisionError(f"{field} is not a decimal number") from error
    if not number.is_finite():
        raise DecisionError(f"{field} must be finite")
    if number < 0 or (positive and number == 0):
        raise DecisionError(f"{field} must be {'positive' if positive else 'zero or more'}")
    if -number.as_tuple().exponent > MAX_DECIMALS:
        raise DecisionError(f"{field} has more than {MAX_DECIMALS} decimals")
    if number >= Decimal(10) ** 12:
        raise DecisionError(f"{field} is too large")
    return number


def _text(value: Decimal) -> str:
    """One spelling per value: 10, 10.0 and 10.00000000 all give '10'."""
    text = format(value.normalize(), "f")
    return "0" if text in ("-0", "") else text


def _timestamp(value: datetime) -> str:
    return value.astimezone(timezone.utc).isoformat(timespec="microseconds")


def validate_decision(payload: Any) -> dict[str, Any]:
    """Return the normalised decision or raise DecisionError."""
    if not isinstance(payload, dict):
        raise DecisionError("JSON object required")

    decided_at = payload.get("decided_at")
    if not isinstance(decided_at, str):
        raise DecisionError("decided_at must be an ISO 8601 string with a time zone")
    try:
        moment = datetime.fromisoformat(decided_at)
    except ValueError as error:
        raise DecisionError("decided_at is not an ISO 8601 timestamp") from error
    if moment.tzinfo is None:
        raise DecisionError("decided_at must include a time zone")

    agent, model = payload.get("agent"), payload.get("model")
    for field, value in (("agent", agent), ("model", model)):
        if not isinstance(value, str) or not LABEL.match(value):
            raise DecisionError(f"{field} must be 1-64 letters, digits or ._:-")

    asset = payload.get("asset")
    if not isinstance(asset, str) or not ASSET.match(asset):
        raise DecisionError("asset must be 1-16 upper-case letters, digits or .-")

    side = payload.get("side")
    if side not in SIDES:
        raise DecisionError(f"side must be one of {', '.join(SIDES)}")

    quantity = _decimal(payload.get("quantity"), "quantity", positive=False)
    price = _decimal(payload.get("price"), "price", positive=True)
    if side != "HOLD" and quantity == 0:
        raise DecisionError("quantity must be positive for BUY or SELL")

    reason = payload.get("reason")
    if not isinstance(reason, str) or not 1 <= len(reason.strip()) <= MAX_REASON:
        raise DecisionError(f"reason must contain between 1 and {MAX_REASON} characters")

    return {
        "decided_at": moment.astimezone(timezone.utc),
        "agent": agent,
        "model": model,
        "asset": asset,
        "side": side,
        "quantity": quantity,
        "price": price,
        "reason": reason.strip(),
    }


def canonical(entry: dict[str, Any]) -> bytes:
    """The exact bytes that are hashed: sorted keys, no spaces, UTF-8."""
    body = {
        "id": int(entry["id"]),
        "decided_at": _timestamp(entry["decided_at"]),
        "agent": entry["agent"],
        "model": entry["model"],
        "asset": entry["asset"],
        "side": entry["side"],
        "quantity": _text(Decimal(entry["quantity"])),
        "price": _text(Decimal(entry["price"])),
        "reason": entry["reason"],
        "prev_hash": entry["prev_hash"],
    }
    return json.dumps(body, sort_keys=True, separators=(",", ":"), ensure_ascii=False).encode("utf-8")


def entry_hash(entry: dict[str, Any]) -> str:
    return hashlib.sha256(canonical(entry)).hexdigest()


def verify_chain(entries: Iterable[dict[str, Any]]) -> dict[str, Any]:
    """Recompute every hash in id order and report the first break."""
    previous_hash = GENESIS_HASH
    previous_id = 0
    count = 0
    for entry in entries:
        broken = None
        if int(entry["id"]) <= previous_id:
            broken = "id out of order"
        elif entry["prev_hash"] != previous_hash:
            broken = "prev_hash does not match the previous entry (row deleted or reordered)"
        elif entry_hash(entry) != entry["entry_hash"]:
            broken = "entry_hash does not match the content (row edited)"
        if broken:
            return {
                "status": "broken",
                "entries_checked": count,
                "broken_at": int(entry["id"]),
                "reason": broken,
            }
        previous_hash = entry["entry_hash"]
        previous_id = int(entry["id"])
        count += 1
    return {"status": "ok", "entries_checked": count, "last_hash": previous_hash}


def to_json(entry: dict[str, Any]) -> dict[str, Any]:
    """API representation: exact decimals as strings, UTC timestamps."""
    return {
        "id": int(entry["id"]),
        "decided_at": _timestamp(entry["decided_at"]),
        "agent": entry["agent"],
        "model": entry["model"],
        "asset": entry["asset"],
        "side": entry["side"],
        "quantity": _text(Decimal(entry["quantity"])),
        "price": _text(Decimal(entry["price"])),
        "reason": entry["reason"],
        "prev_hash": entry["prev_hash"],
        "entry_hash": entry["entry_hash"],
        "recorded_at": _timestamp(entry["recorded_at"]) if entry.get("recorded_at") else None,
    }
