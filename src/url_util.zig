//! URL helpers for WHATWG Fetch: relative `Location` resolution, same-origin
//! comparison (for cross-origin credential stripping), and `URLSearchParams`.

const std = @import("std");
const types = @import("types.zig");

pub const Origin = struct {
    scheme: []const u8,
    host: []const u8,
    port: u16,

    pub fn eql(a: Origin, b: Origin) bool {
        return std.ascii.eqlIgnoreCase(a.scheme, b.scheme) and
            std.ascii.eqlIgnoreCase(a.host, b.host) and
            a.port == b.port;
    }
};

pub fn defaultPort(scheme: []const u8) u16 {
    if (std.ascii.eqlIgnoreCase(scheme, "https")) return 443;
    if (std.ascii.eqlIgnoreCase(scheme, "http")) return 80;
    return 0;
}

pub fn extractOrigin(url_str: []const u8) types.Error!Origin {
    const uri = std.Uri.parse(url_str) catch return error.InvalidUrl;
    const host = if (uri.host) |h| switch (h) {
        .raw => |s| s,
        .percent_encoded => |s| s,
    } else return error.InvalidUrl;
    return .{
        .scheme = uri.scheme,
        .host = host,
        .port = uri.port orelse defaultPort(uri.scheme),
    };
}

pub fn isSameOrigin(url_a: []const u8, url_b: []const u8) bool {
    const a = extractOrigin(url_a) catch return false;
    const b = extractOrigin(url_b) catch return false;
    return a.eql(b);
}

/// Resolve a `Location` header value against `base_url` per RFC 3986 §5.2.
pub fn resolveRedirectUrl(allocator: std.mem.Allocator, base_url: []const u8, location: []const u8) types.Error![]u8 {
    const loc = std.mem.trim(u8, location, " \t");
    if (loc.len == 0) return error.InvalidUrl;

    // 1. Absolute URL with scheme (e.g., https://example.com/...)
    if (std.mem.indexOf(u8, loc, "://")) |idx| {
        if (idx > 0) {
            var valid_scheme = true;
            for (loc[0..idx]) |c| {
                if (!(std.ascii.isAlphanumeric(c) or c == '+' or c == '-' or c == '.')) {
                    valid_scheme = false;
                    break;
                }
            }
            if (valid_scheme) {
                return allocator.dupe(u8, loc) catch return error.OutOfMemory;
            }
        }
    }

    const base = std.Uri.parse(base_url) catch return error.InvalidUrl;
    const host = if (base.host) |h| switch (h) {
        .raw => |s| s,
        .percent_encoded => |s| s,
    } else return error.InvalidUrl;

    // 2. Protocol-relative URL (//other.host/path)
    if (std.mem.startsWith(u8, loc, "//")) {
        return std.fmt.allocPrint(allocator, "{s}:{s}", .{ base.scheme, loc }) catch return error.OutOfMemory;
    }

    // Build origin prefix: scheme://host[:port]
    const origin_prefix = if (base.port) |p|
        std.fmt.allocPrint(allocator, "{s}://{s}:{d}", .{ base.scheme, host, p }) catch return error.OutOfMemory
    else
        std.fmt.allocPrint(allocator, "{s}://{s}", .{ base.scheme, host }) catch return error.OutOfMemory;
    defer allocator.free(origin_prefix);

    // 3. Root-relative path (/foo/bar)
    if (loc[0] == '/') {
        return std.fmt.allocPrint(allocator, "{s}{s}", .{ origin_prefix, loc }) catch return error.OutOfMemory;
    }

    const base_path_raw = switch (base.path) {
        .raw => |s| s,
        .percent_encoded => |s| s,
    };
    const base_path = if (base_path_raw.len == 0) "/" else base_path_raw;

    // 4. Query-only (?a=1)
    if (loc[0] == '?') {
        return std.fmt.allocPrint(allocator, "{s}{s}{s}", .{ origin_prefix, base_path, loc }) catch return error.OutOfMemory;
    }

    // 5. Fragment-only (#frag)
    if (loc[0] == '#') {
        const query_part = if (base.query) |q| switch (q) {
            .raw => |s| s,
            .percent_encoded => |s| s,
        } else null;
        if (query_part) |q| {
            return std.fmt.allocPrint(allocator, "{s}{s}?{s}{s}", .{ origin_prefix, base_path, q, loc }) catch return error.OutOfMemory;
        }
        return std.fmt.allocPrint(allocator, "{s}{s}{s}", .{ origin_prefix, base_path, loc }) catch return error.OutOfMemory;
    }

    // 6. Relative path (foo/bar or ../bar)
    const dir_end = if (std.mem.lastIndexOfScalar(u8, base_path, '/')) |slash| slash + 1 else 0;
    const joined = std.fmt.allocPrint(allocator, "{s}{s}", .{ base_path[0..dir_end], loc }) catch return error.OutOfMemory;
    defer allocator.free(joined);

    // Split path from ?query/#fragment before dot-segment normalization
    const sep_idx = std.mem.indexOfAny(u8, joined, "?#") orelse joined.len;
    const norm_path = try removeDotSegments(allocator, joined[0..sep_idx]);
    defer allocator.free(norm_path);

    return std.fmt.allocPrint(allocator, "{s}{s}{s}", .{ origin_prefix, norm_path, joined[sep_idx..] }) catch return error.OutOfMemory;
}

fn removeDotSegments(allocator: std.mem.Allocator, path: []const u8) types.Error![]u8 {
    var segs: std.ArrayList([]const u8) = .empty;
    defer segs.deinit(allocator);

    var it = std.mem.splitScalar(u8, path, '/');
    while (it.next()) |seg| {
        if (seg.len == 0 or std.mem.eql(u8, seg, ".")) continue;
        if (std.mem.eql(u8, seg, "..")) {
            if (segs.items.len > 0) _ = segs.pop();
        } else {
            segs.append(allocator, seg) catch return error.OutOfMemory;
        }
    }

    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);
    if (segs.items.len == 0) {
        out.append(allocator, '/') catch return error.OutOfMemory;
    } else {
        for (segs.items) |s| {
            out.append(allocator, '/') catch return error.OutOfMemory;
            out.appendSlice(allocator, s) catch return error.OutOfMemory;
        }
        if (path.len > 0 and path[path.len - 1] == '/') {
            out.append(allocator, '/') catch return error.OutOfMemory;
        }
    }
    return out.toOwnedSlice(allocator) catch return error.OutOfMemory;
}

/// WHATWG `URLSearchParams` (`application/x-www-form-urlencoded`).
pub const URLSearchParams = struct {
    pub const Pair = struct {
        key: []u8,
        value: []u8,
    };

    allocator: std.mem.Allocator,
    pairs: std.ArrayList(Pair) = .empty,

    pub fn init(allocator: std.mem.Allocator) URLSearchParams {
        return .{ .allocator = allocator };
    }

    pub fn deinit(self: *URLSearchParams) void {
        for (self.pairs.items) |p| {
            self.allocator.free(p.key);
            self.allocator.free(p.value);
        }
        self.pairs.deinit(self.allocator);
        self.* = undefined;
    }

    pub fn parse(allocator: std.mem.Allocator, query: []const u8) types.Error!URLSearchParams {
        var params = URLSearchParams.init(allocator);
        errdefer params.deinit();

        const trimmed = if (query.len > 0 and query[0] == '?') query[1..] else query;
        if (trimmed.len == 0) return params;

        var it = std.mem.splitScalar(u8, trimmed, '&');
        while (it.next()) |part| {
            if (part.len == 0) continue;
            const eq = std.mem.indexOfScalar(u8, part, '=');
            const raw_k = if (eq) |i| part[0..i] else part;
            const raw_v = if (eq) |i| part[i + 1 ..] else "";
            const k = try percentDecodeForm(allocator, raw_k);
            errdefer allocator.free(k);
            const v = try percentDecodeForm(allocator, raw_v);
            params.pairs.append(allocator, .{ .key = k, .value = v }) catch {
                allocator.free(v);
                return error.OutOfMemory;
            };
        }
        return params;
    }

    pub fn append(self: *URLSearchParams, key: []const u8, value: []const u8) types.Error!void {
        const k = self.allocator.dupe(u8, key) catch return error.OutOfMemory;
        errdefer self.allocator.free(k);
        const v = self.allocator.dupe(u8, value) catch return error.OutOfMemory;
        self.pairs.append(self.allocator, .{ .key = k, .value = v }) catch {
            self.allocator.free(v);
            return error.OutOfMemory;
        };
    }

    pub fn get(self: *const URLSearchParams, key: []const u8) ?[]const u8 {
        for (self.pairs.items) |p| {
            if (std.mem.eql(u8, p.key, key)) return p.value;
        }
        return null;
    }

    pub fn toString(self: *const URLSearchParams, allocator: std.mem.Allocator) types.Error![]u8 {
        var out: std.ArrayList(u8) = .empty;
        errdefer out.deinit(allocator);

        for (self.pairs.items, 0..) |p, idx| {
            if (idx > 0) out.append(allocator, '&') catch return error.OutOfMemory;
            try appendFormEncoded(&out, allocator, p.key);
            out.append(allocator, '=') catch return error.OutOfMemory;
            try appendFormEncoded(&out, allocator, p.value);
        }
        return out.toOwnedSlice(allocator) catch return error.OutOfMemory;
    }
};

fn appendFormEncoded(out: *std.ArrayList(u8), allocator: std.mem.Allocator, s: []const u8) types.Error!void {
    const hex = "0123456789ABCDEF";
    for (s) |c| {
        if (c == ' ') {
            out.append(allocator, '+') catch return error.OutOfMemory;
        } else if (std.ascii.isAlphanumeric(c) or c == '*' or c == '-' or c == '.' or c == '_') {
            out.append(allocator, c) catch return error.OutOfMemory;
        } else {
            out.appendSlice(allocator, &.{ '%', hex[c >> 4], hex[c & 0x0F] }) catch return error.OutOfMemory;
        }
    }
}

pub fn percentDecodeForm(allocator: std.mem.Allocator, s: []const u8) types.Error![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);

    var i: usize = 0;
    while (i < s.len) {
        if (s[i] == '+') {
            out.append(allocator, ' ') catch return error.OutOfMemory;
            i += 1;
        } else if (s[i] == '%' and i + 2 < s.len) {
            if (hexVal(s[i + 1])) |hi| {
                if (hexVal(s[i + 2])) |lo| {
                    out.append(allocator, (hi << 4) | lo) catch return error.OutOfMemory;
                    i += 3;
                    continue;
                }
            }
            out.append(allocator, '%') catch return error.OutOfMemory;
            i += 1;
        } else {
            out.append(allocator, s[i]) catch return error.OutOfMemory;
            i += 1;
        }
    }
    return out.toOwnedSlice(allocator) catch return error.OutOfMemory;
}

pub fn percentDecodeRaw(allocator: std.mem.Allocator, s: []const u8) types.Error![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);

    var i: usize = 0;
    while (i < s.len) {
        if (s[i] == '%' and i + 2 < s.len) {
            if (hexVal(s[i + 1])) |hi| {
                if (hexVal(s[i + 2])) |lo| {
                    out.append(allocator, (hi << 4) | lo) catch return error.OutOfMemory;
                    i += 3;
                    continue;
                }
            }
            out.append(allocator, '%') catch return error.OutOfMemory;
            i += 1;
        } else {
            out.append(allocator, s[i]) catch return error.OutOfMemory;
            i += 1;
        }
    }
    return out.toOwnedSlice(allocator) catch return error.OutOfMemory;
}

fn hexVal(c: u8) ?u8 {
    return switch (c) {
        '0'...'9' => c - '0',
        'a'...'f' => c - 'a' + 10,
        'A'...'F' => c - 'A' + 10,
        else => null,
    };
}
