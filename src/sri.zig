//! W3C Subresource Integrity (SRI) verifier (`sha256-...`, `sha384-...`, `sha512-...`).

const std = @import("std");
const types = @import("types.zig");

const Algo = enum(u8) {
    sha256 = 1,
    sha384 = 2,
    sha512 = 3,
};

/// Verify `body` against an SRI metadata string (space-separated tokens like
/// `"sha256-<b64> sha512-<b64>"`). Per W3C SRI §3.3, the strongest supported
/// hash algorithm present in the metadata is enforced; if at least one token
/// of that strongest algorithm matches, verification succeeds.
/// Empty or whitespace-only metadata succeeds (no integrity constraint).
pub fn verify(metadata: []const u8, body: []const u8) types.Error!void {
    const trimmed = std.mem.trim(u8, metadata, " \t\r\n");
    if (trimmed.len == 0) return;

    var strongest: ?Algo = null;
    var it1 = std.mem.tokenizeAny(u8, trimmed, " \t\r\n");
    while (it1.next()) |tok| {
        if (parseAlgo(tok)) |alg| {
            if (strongest == null or @backingInt(alg) > @backingInt(strongest.?)) {
                strongest = alg;
            }
        }
    }
    const target_algo = strongest orelse return; // No recognized algorithm -> per SRI spec, ignore

    var expected_b64_buf: [128]u8 = undefined;
    const expected_b64: []const u8 = switch (target_algo) {
        .sha256 => blk: {
            var digest: [32]u8 = undefined;
            std.crypto.hash.sha2.Sha256.hash(body, &digest, .{});
            break :blk std.base64.standard.Encoder.encode(&expected_b64_buf, &digest);
        },
        .sha384 => blk: {
            var digest: [48]u8 = undefined;
            std.crypto.hash.sha2.Sha384.hash(body, &digest, .{});
            break :blk std.base64.standard.Encoder.encode(&expected_b64_buf, &digest);
        },
        .sha512 => blk: {
            var digest: [64]u8 = undefined;
            std.crypto.hash.sha2.Sha512.hash(body, &digest, .{});
            break :blk std.base64.standard.Encoder.encode(&expected_b64_buf, &digest);
        },
    };

    var it2 = std.mem.tokenizeAny(u8, trimmed, " \t\r\n");
    while (it2.next()) |tok| {
        const alg = parseAlgo(tok) orelse continue;
        if (alg != target_algo) continue;
        const dash = std.mem.indexOfScalar(u8, tok, '-') orelse continue;
        const after_dash = tok[dash + 1 ..];
        // Strip optional ?options suffix per W3C SRI §3.2
        const digest_part = if (std.mem.indexOfScalar(u8, after_dash, '?')) |q|
            after_dash[0..q]
        else
            after_dash;
        if (std.mem.eql(u8, digest_part, expected_b64)) {
            return;
        }
    }
    return error.IntegrityMismatch;
}

fn parseAlgo(token: []const u8) ?Algo {
    if (std.mem.startsWith(u8, token, "sha256-")) return .sha256;
    if (std.mem.startsWith(u8, token, "sha384-")) return .sha384;
    if (std.mem.startsWith(u8, token, "sha512-")) return .sha512;
    return null;
}
