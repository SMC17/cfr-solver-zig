//! Kuhn poker CFR prototype with CFR+ regret flooring and uniform averaging.
//! Historical external proof references follow; this package does not replay
//! their Lean proofs.
//!
//! The formal anchor (aristotle-toolkit, Poker_KuhnTwoSided.lean, project a52066c0):
//!   kuhnT1_value        : valueQ eqP1Q kuhnT1 = -1/18   (native_decide, exact ℚ)
//!   kuhnT1_certified    : certifyEpsNashIS 6 eqP1Q kuhnT1 0
//!   kuhnT1_p1_cannot_improve : lifted to ℝ — no behavioral deviation improves.
//! Manifest keys: kuhnT1_value / kuhnT1_certified (axiom_closure: native) in
//! aristotle-pipeline/signals/proof_manifest_v3.json.

const std = @import("std");
const gate = @import("main.zig");

pub const PASS: usize = 0;
pub const BET: usize = 1;

const Infoset = struct {
    regret_sum: [2]f64 = .{ 0, 0 },
    strategy_sum: [2]f64 = .{ 0, 0 },

    fn strategy(self: *Infoset, reach_weight: f64) [2]f64 {
        var s: [2]f64 = .{ @max(0.0, self.regret_sum[0]), @max(0.0, self.regret_sum[1]) };
        const total = s[0] + s[1];
        if (total > 0) {
            s[0] /= total;
            s[1] /= total;
        } else {
            s = .{ 0.5, 0.5 };
        }
        self.strategy_sum[0] += reach_weight * s[0];
        self.strategy_sum[1] += reach_weight * s[1];
        return s;
    }

    pub fn average(self: *const Infoset) [2]f64 {
        const total = self.strategy_sum[0] + self.strategy_sum[1];
        if (total > 0)
            return .{ self.strategy_sum[0] / total, self.strategy_sum[1] / total };
        return .{ 0.5, 0.5 };
    }
};

/// 12 infosets: card (0..2 = J,Q,K) × history_id in 0..3 representing {"", "p", "b", "pb"}.
pub const Trainer = struct {
    isets: [12]Infoset = .{Infoset{}} ** 12,

    pub fn key(card: u8, history_id: usize) usize {
        return @as(usize, card) * 4 + history_id;
    }

    /// Returns utility for the player to act, optimized integer-based CFR recursion.
    fn cfr(self: *Trainer, cards: [2]u8, history_id: usize, p0: f64, p1: f64) f64 {
        const player: usize = if (history_id == 0 or history_id == 3) 0 else 1;
        const opp: usize = 1 - player;

        const higher = cards[player] > cards[opp];

        const k = key(cards[player], history_id);
        const reach_w = if (player == 0) p0 else p1;
        const strat = self.isets[k].strategy(reach_w);

        var util: [2]f64 = .{ 0, 0 };
        var node_util: f64 = 0;

        // branch action PASS (0) or BET (1)
        for (0..2) |a| {
            if (history_id == 0) {
                // P0 acts first
                const next_hist = if (a == PASS) @as(usize, 1) else @as(usize, 2);
                util[a] = -self.cfr(cards, next_hist, p0 * (if (a == PASS) strat[PASS] else strat[BET]), p1);
            } else if (history_id == 1) {
                // P1 acts after P0 pass
                if (a == PASS) {
                    // Showdown (pp)
                    util[a] = if (higher) 1.0 else -1.0;
                } else {
                    // P1 bets (pb)
                    util[a] = -self.cfr(cards, 3, p0, p1 * strat[BET]);
                }
            } else if (history_id == 2) {
                // P1 acts after P0 bet
                if (a == PASS) {
                    // P1 folds (bp) -> P0 wins 1.0 (P1 loses 1.0)
                    util[a] = -1.0;
                } else {
                    // P1 calls (bb) -> Showdown
                    util[a] = if (higher) 2.0 else -2.0;
                }
            } else {
                // P0 acts after P0 pass, P1 bet (pb)
                if (a == PASS) {
                    // P0 folds (pbp) -> P1 wins 1.0 (P0 loses 1.0)
                    util[a] = -1.0;
                } else {
                    // P0 calls (pbb) -> Showdown
                    util[a] = if (higher) 2.0 else -2.0;
                }
            }
            node_util += strat[a] * util[a];
        }

        const opp_reach = if (player == 0) p1 else p0;
        for (0..2) |a| {
            // CFR+ regret update (floored to 0)
            const regret = util[a] - node_util;
            self.isets[k].regret_sum[a] = @max(0.0, self.isets[k].regret_sum[a] + opp_reach * regret);
        }
        return node_util;
    }

    /// Train over all 6 deals per iteration (deterministic full enumeration).
    pub fn train(self: *Trainer, iterations: usize) f64 {
        const deals = [6][2]u8{
            .{ 0, 1 }, .{ 0, 2 }, .{ 1, 0 }, .{ 1, 2 }, .{ 2, 0 }, .{ 2, 1 },
        };
        var total: f64 = 0;
        for (0..iterations) |_| {
            for (deals) |d| {
                total += self.cfr(d, 0, 1.0, 1.0);
            }
        }
        return total / (6.0 * @as(f64, @floatFromInt(iterations)));
    }
};

/// Historical name for the known Kuhn reference value; not a fresh kernel result.
pub const certified_value_p1: f64 = -1.0 / 18.0;

test "CFR trajectory approaches the known Kuhn reference value" {
    _ = gate.Gate(.cfr_convergence_rate){};
    var t = Trainer{};
    const v = t.train(20_000);
    try std.testing.expectApproxEqAbs(certified_value_p1, v, 0.005);
}

test "average strategy properties: bluff ratio alpha in [0,1/3], K always calls" {
    var t = Trainer{};
    _ = t.train(20_000);
    // Kuhn equilibria: the first player bets J (bluffs) with alpha in [0,1/3].
    const j_open = t.isets[Trainer.key(0, 0)].average();
    const alpha = j_open[BET];
    try std.testing.expect(alpha >= -0.02 and alpha <= 1.0 / 3.0 + 0.02);
    // The second player with K facing a bet always calls.
    const k_facing_bet = t.isets[Trainer.key(2, 2)].average();
    try std.testing.expect(k_facing_bet[BET] > 0.97);
}

// The convergence checks above pass with several different algorithms, and with
// an accumulator weighted by the wrong player's reach. These tests pin the one
// actually implemented. Expected numbers: scripts/reference_schedule.py.
const reference_regret = [12][2]f64{
    .{ 1.0, 0.375 },
    .{ 0.0, 0.125 },
    .{ 0.25, 0.0 },
    .{ 0.25, 0.0 },
    .{ 0.6850367024280067, 0.2600367024280068 },
    .{ 0.8, 0.125 },
    .{ 0.2, 2.4642857142857144 },
    .{ 0.5, 1.9500000000000002 },
    .{ 1.0, 0.25 },
    .{ 0.0, 0.2292490118577075 },
    .{ 0.0, 1.5 },
    .{ 0.0, 1.5 },
};
const reference_strategy = [12][2]f64{
    .{ 0.5, 3.5 },
    .{ 0.5, 3.5 },
    .{ 3.5, 0.5 },
    .{ 0.25, 0.25 },
    .{ 1.5299265951439864, 2.470073404856014 },
    .{ 0.5, 3.5 },
    .{ 1.0714285714285714, 2.928571428571429 },
    .{ 0.47857142857142854, 1.0513551665725578 },
    .{ 1.3, 2.7 },
    .{ 2.0, 2.0 },
    .{ 0.5, 3.5 },
    .{ 0.25, 1.05 },
};

test "two iterations match the independent replay of the schedule" {
    var t = Trainer{};
    _ = t.train(2);
    for (&t.isets, reference_regret, reference_strategy) |*info, regret, strategy| {
        for (0..2) |a| {
            try std.testing.expectApproxEqAbs(regret[a], info.regret_sum[a], 1e-12);
            try std.testing.expectApproxEqAbs(strategy[a], info.strategy_sum[a], 1e-12);
        }
        const sum = strategy[0] + strategy[1];
        try std.testing.expectApproxEqAbs(strategy[1] / sum, info.average()[BET], 1e-12);
    }
}

test "the strategy sum is weighted by the acting player's own reach" {
    var t = Trainer{};
    // Make the first player check a jack with probability 2/3.
    t.isets[Trainer.key(0, 0)].regret_sum = .{ 2, 1 };
    _ = t.cfr(.{ 0, 1 }, 0, 1.0, 1.0);
    const after = t.isets[Trainer.key(0, 3)].strategy_sum;
    try std.testing.expectApproxEqAbs(@as(f64, 2.0 / 3.0), after[0] + after[1], 1e-12);
}

test "optional stored proof-manifest metadata" {
    const io = std.testing.io;
    const allocator = std.testing.allocator;
    const path = "proof_manifest.json";
    const bytes = std.Io.Dir.cwd().readFileAlloc(io, path, allocator, .unlimited) catch
        return error.SkipZigTest;
    defer allocator.free(bytes);
    var parsed = try std.json.parseFromSlice(std.json.Value, allocator, bytes, .{});
    defer parsed.deinit();
    const keys = parsed.value.object.get("keys").?.object;
    for ([_][]const u8{ "kuhnT1_value", "kuhnT1_certified" }) |k| {
        const entry = keys.get(k) orelse return error.MissingCertifiedKey;
        try std.testing.expect(entry.object.get("proved").?.bool);
        const closure = entry.object.get("axiom_closure").?.string;
        try std.testing.expect(std.mem.eql(u8, closure, "native") or
            std.mem.eql(u8, closure, "clean"));
    }
}
