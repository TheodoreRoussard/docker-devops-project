#!/usr/bin/env python3
"""Simulated AI trading agent: sends synthetic decisions to the audit journal.

Synthetic data only. No market data is read and no order is ever placed: the
script only POSTs decisions to the journal through the proxy.

Usage:
  python3 scripts/simulate_agent.py [--count 5] [--seed 42] [--url http://127.0.0.1:8080]
  python3 scripts/simulate_agent.py --verify-only
"""
from __future__ import annotations

import argparse
import json
import random
import sys
import urllib.error
import urllib.request
from datetime import datetime, timezone
from decimal import Decimal

ASSETS = {"AAPL": "190", "MSFT": "415", "BTC-USD": "61000", "EURUSD": "1.08", "TSLA": "245"}
MODELS = ("momentum-v2", "mean-revert-v1")
REASONS = {
    "BUY": "synthetic: short moving average crossed above long average",
    "SELL": "synthetic: drawdown limit reached on position",
    "HOLD": "synthetic: signal inside the no-trade band",
}


def call(method: str, url: str, body: dict | None = None) -> tuple[int, dict]:
    data = json.dumps(body).encode() if body is not None else None
    request = urllib.request.Request(
        url, data=data, method=method, headers={"Content-Type": "application/json"}
    )
    try:
        with urllib.request.urlopen(request, timeout=5) as response:
            return response.status, json.load(response)
    except urllib.error.HTTPError as error:
        return error.code, json.load(error)


def decision(rng: random.Random) -> dict:
    asset = rng.choice(sorted(ASSETS))
    side = rng.choice(("BUY", "SELL", "HOLD"))
    base = Decimal(ASSETS[asset])
    price = (base * (1 + Decimal(rng.randint(-200, 200)) / 10_000)).quantize(Decimal("0.0001"))
    quantity = "0" if side == "HOLD" else str(rng.randint(1, 50))
    return {
        "decided_at": datetime.now(timezone.utc).isoformat(),
        "agent": "sim-agent-1",
        "model": rng.choice(MODELS),
        "asset": asset,
        "side": side,
        "quantity": quantity,
        "price": str(price),
        "reason": REASONS[side],
    }


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--url", default="http://127.0.0.1:8080")
    parser.add_argument("--count", type=int, default=5)
    parser.add_argument("--seed", type=int, default=None)
    parser.add_argument("--verify-only", action="store_true")
    args = parser.parse_args()
    base = args.url.rstrip("/")

    if not args.verify_only:
        rng = random.Random(args.seed)
        for _ in range(args.count):
            status, entry = call("POST", f"{base}/api/decisions", decision(rng))
            if status != 201:
                print(f"FAIL POST /api/decisions -> {status} {entry}")
                return 1
            print(
                f"#{entry['id']:<4} {entry['side']:<4} {entry['quantity']:>3} {entry['asset']:<8} "
                f"@ {entry['price']:<10} prev {entry['prev_hash'][:8]}… hash {entry['entry_hash'][:8]}…"
            )

    status, result = call("GET", f"{base}/api/decisions/verify")
    print(f"verify -> HTTP {status} {json.dumps(result)}")
    return 0 if status == 200 else 2


if __name__ == "__main__":
    sys.exit(main())
