#!/usr/bin/env python3
"""Independent replay of the trainer's schedule, used to produce the expected
numbers in src/kuhn.zig. Per deal, in place, regrets floored at zero, strategy
sum weighted by the acting player's own reach. Histories are strings here."""
NAMES = ("", "p", "b", "pb")
DEALS = ((0, 1), (0, 2), (1, 0), (1, 2), (2, 0), (2, 1))
regret = {(c, h): [0.0, 0.0] for c in range(3) for h in NAMES}
total = {key: [0.0, 0.0] for key in regret}


def walk(cards, history, reach):
    player = len(history) % 2
    key = (cards[player], history)
    positive = [max(0.0, r) for r in regret[key]]
    norm = sum(positive)
    sigma = [p / norm for p in positive] if norm > 0 else [0.5, 0.5]
    for a in range(2):
        total[key][a] += reach[player] * sigma[a]
    values = []
    for a, move in enumerate("pb"):
        line = history + move
        if line in ("pp", "bb", "pbb"):  # showdown, scored for the actor
            win = 1 if cards[player] > cards[1 - player] else -1
            value = win if line == "pp" else 2 * win
        elif line in ("bp", "pbp"):  # the actor folded
            value = -1
        else:
            child = list(reach)
            child[player] *= sigma[a]
            value = -walk(cards, line, child)
        values.append(value)
    node = sigma[0] * values[0] + sigma[1] * values[1]
    for a in range(2):
        regret[key][a] = max(0.0, regret[key][a] + reach[1 - player] * (values[a] - node))
    return node


for _ in range(2):
    for deal in DEALS:
        walk(deal, "", [1.0, 1.0])
for name, table in (("regret", regret), ("strategy", total)):
    print(name, ", ".join(".{{ {!r}, {!r} }}".format(*table[(c, h)]) for c in range(3) for h in NAMES))
