"""Work out, with Beancount itself, the parts of GoldenTests' answers that Beancount defines, and compare them with
expected.json (or write them into it):

    uv run tools/fixtures/golden_expected.py LedgerKit/Tests/LedgerKitTests/Fixtures            # compare
    uv run tools/fixtures/golden_expected.py LedgerKit/Tests/LedgerKitTests/Fixtures --write    # take Beancount's

For each set (full, errors, realistic): the transactions in LedgerKit's order (date, kind, then as read) as
GoldenTests' rows, the balance assertions, the final units of each account and its lots. A posting's row is
[account, units, currency, interpolated (no units written), cost number, price number per unit]; a reduction that
Beancount splits over several lots is one row, at their average cost, as LedgerKit holds it. Numbers are rounded to 6
places as `r6` does. `final` and `inventory` are LedgerKit's sums of the booked postings (AdzukiLoad.swift). The fields the app derives (errors in its words, classify, complex, templates and so on) are not
Beancount's and are left alone.
"""
import json
import math
import os
import re
import sys
from collections import defaultdict
from decimal import Decimal

from beancount import loader
from beancount.core import data
from beancount.ops.balance import BalanceError

SETS = ["full", "errors", "realistic"]
FIELDS = ["txns", "balanceResults", "final", "inventory"]


def r6(x):
    """GoldenTests' r6: JS Math.round(x * 1e6) / 1e6."""
    if x is None:
        return None
    v = math.floor(float(x) * 1e6 + 0.5) / 1e6
    return int(v) if v == int(v) else v


def sort_order(e):
    return {data.Open: -2, data.Balance: -1, data.Document: 1, data.Close: 2}.get(type(e), 0)


def written_units(line: str, account: str) -> bool:
    """Whether a posting line writes its units (a number or an expression after the account)."""
    rest = line.split(account, 1)[1] if account in line else ""
    rest = rest.split(";", 1)[0].strip()
    return bool(re.match(r"[-+(.\d]", rest))


def rows(set_dir):
    entries, errors, options = loader.load_file(os.path.join(set_dir, "main.bean"))
    order = {f: i for i, f in enumerate(options["include"])}
    texts = {}

    def line(meta):
        f = meta["filename"]
        if f not in texts:
            texts[f] = open(f, encoding="utf-8").read().split("\n")
        return texts[f][meta["lineno"] - 1]

    def key(e):
        return (e.date, sort_order(e), order.get(e.meta["filename"], len(order)), e.meta["lineno"])

    txns = sorted((e for e in entries if isinstance(e, data.Transaction)), key=key)
    out_txns = []
    for t in txns:
        synthetic = t.flag == "P"
        merged = []  # [account, units, currency, interpolated, cost total, cost units, price, lineno]
        for p in t.postings:
            ln = p.meta.get("lineno") if p.meta else None
            interp = 0 if synthetic else (0 if written_units(line(p.meta), p.account) else 1)
            price = p.price.number if p.price else None
            prev = merged[-1] if merged else None
            if prev and p.cost and prev[7] == ln and prev[0] == p.account and prev[2] == p.units.currency and ln is not None:
                prev[1] += p.units.number
                prev[4] += p.units.number * p.cost.number
                prev[5] += p.units.number
                continue
            merged.append([p.account, p.units.number, p.units.currency, interp,
                           p.units.number * p.cost.number if p.cost else None,
                           p.units.number if p.cost else None, price, ln])
        # as written: Beancount's booking moves the postings it fills in after the others
        merged.sort(key=lambda m: m[7] if m[7] is not None else math.inf)
        postings = [[a, r6(u), c, i, r6(ct / cu) if ct is not None and cu else None, r6(pr)]
                    for a, u, c, i, ct, cu, pr, _ in merged]
        out_txns.append([str(t.date), t.flag, t.payee or "", t.narration, sorted(t.tags or []),
                         sorted(t.links or []), 1 if synthetic else 0, postings])

    failed = {(e.entry.date, e.entry.account, e.entry.amount.currency) for e in errors if isinstance(e, BalanceError)}
    balances = []
    running = defaultdict(Decimal)
    stream = sorted((e for e in entries if isinstance(e, (data.Transaction, data.Balance))), key=key)
    for e in stream:
        if isinstance(e, data.Transaction):
            for p in e.postings:
                running[(p.account, p.units.currency)] += p.units.number
        else:
            # a balance holds at the start of its day: Balance sorts before the day's transactions
            got = sum((v for (a, c), v in running.items() if c == e.amount.currency and (a == e.account or a.startswith(e.account + ":"))), Decimal(0))
            ok = 0 if (e.date, e.account, e.amount.currency) in failed else 1
            balances.append([str(e.date), e.account, ok, r6(got)])

    # as LedgerKit holds them (AdzukiLoad.swift): Beancount's booked postings summed per account and currency, a
    # currency kept when it comes to zero; lots in the order first held, a lot with a cost gone once it is emptied
    final, inventory = {}, {}
    for t in txns:
        for p in t.postings:
            units = final.setdefault(p.account, {})
            units[p.units.currency] = units.get(p.units.currency, Decimal(0)) + p.units.number
            cost = (p.cost.number, p.cost.currency, p.cost.date, p.cost.label) if p.cost else None
            held = inventory.setdefault(p.account, [])
            hit = next((l for l in held if l[0] == p.units.currency and l[2] == cost), None)
            if hit:
                hit[1] += p.units.number
            else:
                held.append([p.units.currency, p.units.number, cost])
            held[:] = [l for l in held if l[2] is None or abs(l[1]) >= Decimal("1e-9")]
    final = {a: {c: r6(n) for c, n in cs.items()} for a, cs in final.items()}
    inventory = {a: [[r6(n), c, r6(k[0]) if k else None, k[1] if k else None,
                      str(k[2]) if k and k[2] else None, k[3] if k else None] for c, n, k in held]
                 for a, held in inventory.items()}
    return {"txns": out_txns, "balanceResults": balances, "final": final, "inventory": inventory}, errors


def same(a, b):
    if isinstance(a, (int, float)) and isinstance(b, (int, float)) and not isinstance(a, bool):
        return abs(a - b) < 1e-6
    if isinstance(a, list) and isinstance(b, list):
        return len(a) == len(b) and all(same(x, y) for x, y in zip(a, b))
    if isinstance(a, dict) and isinstance(b, dict):
        return a.keys() == b.keys() and all(same(a[k], b[k]) for k in a)
    return a == b


def as_written(new, old):
    """Beancount holds tags and links as sets; take the written order from the old answer when they agree."""
    for t in new:
        for o in old:
            if o[:4] == t[:4] and o[6] == t[6]:
                for k in (4, 5):
                    if sorted(o[k]) == t[k]:
                        t[k] = o[k]
                break
    return new


def main():
    root = sys.argv[1]
    path = os.path.join(root, "expected.json")
    expected = json.load(open(path, encoding="utf-8"))
    for name in SETS:
        got, errors = rows(os.path.join(root, name))
        got["txns"] = as_written(got["txns"], expected[name]["txns"])
        for f in FIELDS:
            if f == "txns":
                old = expected[name][f]
                bad = [i for i in range(max(len(old), len(got[f]))) if i >= len(old) or i >= len(got[f]) or not same(old[i], got[f][i])]
                print(f"{name} {f}: {len(old)} → {len(got[f])}, differ at {bad[:20]}")
            else:
                print(f"{name} {f}: {'same' if same(expected[name][f], got[f]) else 'DIFFERS'}")
            if "--write" in sys.argv:
                expected[name][f] = got[f]
        print(f"{name} Beancount errors:")
        for e in errors:
            print(f"  {os.path.basename(e.source['filename'])}:{e.source['lineno']} {type(e).__name__}: {e.message.splitlines()[0]}")
    if "--write" in sys.argv:
        with open(path, "w", encoding="utf-8") as f:
            json.dump(expected, f, ensure_ascii=False, separators=(",", ":"))


if __name__ == "__main__":
    main()
