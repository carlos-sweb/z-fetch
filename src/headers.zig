//! WHATWG Fetch `Headers` implementation (RFC 9110 validation, case-insensitive,
//! lexicographical iteration, `guard`, and multi-entry `getSetCookie`).

const std = @import("std");
const types = @import("types.zig");

pub const Entry = struct {
    name: []u8, // always lowercase
    value: []u8,
};

pub const Headers = struct {
    allocator: std.mem.Allocator,
    entries: std.ArrayList(Entry) = .empty,
    guard: types.HeaderGuard = .none,

    pub fn init(allocator: std.mem.Allocator) Headers {
        return .{ .allocator = allocator };
    }

    pub fn initWithGuard(allocator: std.mem.Allocator, guard: types.HeaderGuard) Headers {
        return .{ .allocator = allocator, .guard = guard };
    }

    pub fn deinit(self: *Headers) void {
        for (self.entries.items) |e| {
            self.allocator.free(e.name);
            self.allocator.free(e.value);
        }
        self.entries.deinit(self.allocator);
        self.* = undefined;
    }

    pub fn clone(self: *const Headers, allocator: std.mem.Allocator) types.Error!Headers {
        var copy = Headers.initWithGuard(allocator, self.guard);
        errdefer copy.deinit();
        for (self.entries.items) |e| {
            const n = allocator.dupe(u8, e.name) catch return error.OutOfMemory;
            errdefer allocator.free(n);
            const v = allocator.dupe(u8, e.value) catch return error.OutOfMemory;
            copy.entries.append(allocator, .{ .name = n, .value = v }) catch {
                allocator.free(v);
                return error.OutOfMemory;
            };
        }
        return copy;
    }

    /// Validate header name per RFC 9110 §5.6.2 (non-empty token).
    pub fn validateName(name: []const u8) types.Error!void {
        if (name.len == 0) return error.InvalidHeaderName;
        for (name) |c| {
            if (!types.isTokenChar(c)) return error.InvalidHeaderName;
        }
    }

    /// Validate header value per WHATWG Fetch §2.2.2 (no NUL, CR, or LF — prevents header injection).
    pub fn validateValue(value: []const u8) types.Error!void {
        for (value) |c| {
            if (c == 0x00 or c == '\r' or c == '\n') return error.InvalidHeaderValue;
        }
    }

    fn normalizeValue(raw: []const u8) []const u8 {
        return std.mem.trim(u8, raw, " \t");
    }

    fn toLowerAlloc(allocator: std.mem.Allocator, s: []const u8) types.Error![]u8 {
        const out = allocator.alloc(u8, s.len) catch return error.OutOfMemory;
        for (s, 0..) |c, i| out[i] = std.ascii.toLower(c);
        return out;
    }

    /// WHATWG Fetch §2.2.2: forbidden request-header names (silently ignored when guard == .request).
    pub fn isForbiddenRequestHeader(lower_name: []const u8) bool {
        if (std.mem.startsWith(u8, lower_name, "proxy-") or std.mem.startsWith(u8, lower_name, "sec-")) {
            return true;
        }
        const forbidden = [_][]const u8{
            "accept-charset",
            "accept-encoding",
            "access-control-request-headers",
            "access-control-request-method",
            "connection",
            "content-length",
            "cookie",
            "cookie2",
            "date",
            "dnt",
            "expect",
            "host",
            "keep-alive",
            "origin",
            "referer",
            "set-cookie",
            "te",
            "trailer",
            "transfer-encoding",
            "upgrade",
            "via",
        };
        for (forbidden) |f| {
            if (std.mem.eql(u8, lower_name, f)) return true;
        }
        return false;
    }

    pub fn isForbiddenResponseHeader(lower_name: []const u8) bool {
        return std.mem.eql(u8, lower_name, "set-cookie") or std.mem.eql(u8, lower_name, "set-cookie2");
    }

    fn checkGuard(self: *const Headers, lower_name: []const u8) types.Error!bool {
        switch (self.guard) {
            .none => return true,
            .immutable => return error.ImmutableHeaders,
            .request => return !isForbiddenRequestHeader(lower_name),
            .response => return !isForbiddenResponseHeader(lower_name),
        }
    }

    /// Append a header value. Per WHATWG Fetch:
    /// - `set-cookie` is always kept as a separate entry (for `getSetCookie()`).
    /// - All other headers combine duplicates with `", "` on `get()`.
    pub fn append(self: *Headers, name: []const u8, value: []const u8) types.Error!void {
        try validateName(name);
        try validateValue(value);
        const lower = try toLowerAlloc(self.allocator, name);
        errdefer self.allocator.free(lower);

        if (!try self.checkGuard(lower)) {
            self.allocator.free(lower);
            return;
        }

        const norm_val = normalizeValue(value);
        if (!std.mem.eql(u8, lower, "set-cookie")) {
            for (self.entries.items) |*e| {
                if (std.mem.eql(u8, e.name, lower)) {
                    const combined = std.fmt.allocPrint(self.allocator, "{s}, {s}", .{ e.value, norm_val }) catch
                        return error.OutOfMemory;
                    self.allocator.free(e.value);
                    e.value = combined;
                    self.allocator.free(lower);
                    return;
                }
            }
        }

        const owned_val = self.allocator.dupe(u8, norm_val) catch return error.OutOfMemory;
        self.entries.append(self.allocator, .{ .name = lower, .value = owned_val }) catch {
            self.allocator.free(owned_val);
            return error.OutOfMemory;
        };
    }

    /// Replace all existing entries for `name` with a single entry.
    pub fn set(self: *Headers, name: []const u8, value: []const u8) types.Error!void {
        try validateName(name);
        try validateValue(value);
        const lower = try toLowerAlloc(self.allocator, name);
        errdefer self.allocator.free(lower);

        if (!try self.checkGuard(lower)) {
            self.allocator.free(lower);
            return;
        }

        self.removeLower(lower);
        const owned_val = self.allocator.dupe(u8, normalizeValue(value)) catch return error.OutOfMemory;
        self.entries.append(self.allocator, .{ .name = lower, .value = owned_val }) catch {
            self.allocator.free(owned_val);
            return error.OutOfMemory;
        };
    }

    /// Internal bypass used by the HTTP transport when populating response headers
    /// (including `set-cookie`) regardless of user-facing guard.
    pub fn appendRaw(self: *Headers, name: []const u8, value: []const u8) types.Error!void {
        const saved = self.guard;
        self.guard = .none;
        defer self.guard = saved;
        try self.append(name, value);
    }

    pub fn delete(self: *Headers, name: []const u8) types.Error!void {
        try validateName(name);
        const lower = try toLowerAlloc(self.allocator, name);
        defer self.allocator.free(lower);
        if (!try self.checkGuard(lower)) return;
        self.removeLower(lower);
    }

    fn removeLower(self: *Headers, lower_name: []const u8) void {
        var i: usize = 0;
        while (i < self.entries.items.len) {
            if (std.mem.eql(u8, self.entries.items[i].name, lower_name)) {
                const removed = self.entries.orderedRemove(i);
                self.allocator.free(removed.name);
                self.allocator.free(removed.value);
            } else {
                i += 1;
            }
        }
    }

    pub fn has(self: *const Headers, name: []const u8) bool {
        for (self.entries.items) |e| {
            if (std.ascii.eqlIgnoreCase(e.name, name)) return true;
        }
        return false;
    }

    /// Returns the combined value for `name`, or `null` if absent.
    /// For `set-cookie`, returns the first entry; use `getSetCookie()` to retrieve all.
    pub fn get(self: *const Headers, name: []const u8) ?[]const u8 {
        for (self.entries.items) |e| {
            if (std.ascii.eqlIgnoreCase(e.name, name)) return e.value;
        }
        return null;
    }

    /// WHATWG Fetch `Headers.prototype.getSetCookie()`: returns every `set-cookie` value in order.
    /// Caller owns the returned slice (values are borrowed from `self`).
    pub fn getSetCookie(self: *const Headers, allocator: std.mem.Allocator) types.Error![][]const u8 {
        var list: std.ArrayList([]const u8) = .empty;
        errdefer list.deinit(allocator);
        for (self.entries.items) |e| {
            if (std.mem.eql(u8, e.name, "set-cookie")) {
                list.append(allocator, e.value) catch return error.OutOfMemory;
            }
        }
        return list.toOwnedSlice(allocator) catch return error.OutOfMemory;
    }

    /// Returns entries sorted lexicographically by lowercase name (WHATWG Fetch iteration order).
    /// Caller owns the returned slice (entries are borrowed from `self`).
    pub fn sortedEntries(self: *const Headers, allocator: std.mem.Allocator) types.Error![]Entry {
        const copy = allocator.dupe(Entry, self.entries.items) catch return error.OutOfMemory;
        std.mem.sort(Entry, copy, {}, struct {
            fn lessThan(_: void, a: Entry, b: Entry) bool {
                return std.mem.order(u8, a.name, b.name) == .lt;
            }
        }.lessThan);
        return copy;
    }

    pub fn count(self: *const Headers) usize {
        return self.entries.items.len;
    }
};
