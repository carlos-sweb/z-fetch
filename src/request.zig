//! WHATWG Fetch `Request` and `RequestInit`.

const std = @import("std");
const types = @import("types.zig");
const headers_mod = @import("headers.zig");
const abort_mod = @import("abort.zig");

pub const Headers = headers_mod.Headers;
pub const AbortSignal = abort_mod.AbortSignal;

pub const HeaderPair = struct {
    name: []const u8,
    value: []const u8,
};

pub const RequestInit = struct {
    method: []const u8 = "GET",
    headers: []const HeaderPair = &.{},
    body: ?[]const u8 = null,
    redirect: types.RedirectMode = .follow,
    integrity: []const u8 = "",
    signal: ?*const AbortSignal = null,
    timeout_ms: u32 = types.default_timeout_ms,
    max_body_bytes: usize = types.default_max_body_bytes,
    header_guard: types.HeaderGuard = .none,
};

pub const Request = struct {
    allocator: std.mem.Allocator,
    url: []u8,
    method: []u8,
    headers: Headers,
    body: ?[]u8 = null,
    body_used: bool = false,
    redirect: types.RedirectMode = .follow,
    integrity: []u8,
    signal: ?*const AbortSignal = null,
    timeout_ms: u32 = types.default_timeout_ms,
    max_body_bytes: usize = types.default_max_body_bytes,

    pub fn init(allocator: std.mem.Allocator, url: []const u8, options: RequestInit) types.Error!Request {
        if (url.len == 0) return error.InvalidUrl;
        const norm_method = try types.normalizeMethod(allocator, options.method);
        errdefer allocator.free(norm_method);

        // WHATWG Fetch §5.4: GET / HEAD requests cannot have a body.
        if (options.body != null and
            (std.mem.eql(u8, norm_method, "GET") or std.mem.eql(u8, norm_method, "HEAD")))
        {
            return error.BodyNotAllowed;
        }

        const owned_url = allocator.dupe(u8, url) catch return error.OutOfMemory;
        errdefer allocator.free(owned_url);

        var hdrs = Headers.initWithGuard(allocator, options.header_guard);
        errdefer hdrs.deinit();
        for (options.headers) |h| {
            try hdrs.append(h.name, h.value);
        }

        const owned_body: ?[]u8 = if (options.body) |b|
            allocator.dupe(u8, b) catch return error.OutOfMemory
        else
            null;
        errdefer if (owned_body) |b| allocator.free(b);

        const owned_integrity = allocator.dupe(u8, options.integrity) catch return error.OutOfMemory;

        return .{
            .allocator = allocator,
            .url = owned_url,
            .method = norm_method,
            .headers = hdrs,
            .body = owned_body,
            .body_used = false,
            .redirect = options.redirect,
            .integrity = owned_integrity,
            .signal = options.signal,
            .timeout_ms = options.timeout_ms,
            .max_body_bytes = options.max_body_bytes,
        };
    }

    pub fn deinit(self: *Request) void {
        self.allocator.free(self.url);
        self.allocator.free(self.method);
        self.headers.deinit();
        if (self.body) |b| self.allocator.free(b);
        self.allocator.free(self.integrity);
        self.* = undefined;
    }

    pub fn clone(self: *const Request, allocator: std.mem.Allocator) types.Error!Request {
        if (self.body_used) return error.BodyAlreadyUsed;
        const u = allocator.dupe(u8, self.url) catch return error.OutOfMemory;
        errdefer allocator.free(u);
        const m = allocator.dupe(u8, self.method) catch return error.OutOfMemory;
        errdefer allocator.free(m);
        var h = try self.headers.clone(allocator);
        errdefer h.deinit();
        const b: ?[]u8 = if (self.body) |raw|
            allocator.dupe(u8, raw) catch return error.OutOfMemory
        else
            null;
        errdefer if (b) |buf| allocator.free(buf);
        const integ = allocator.dupe(u8, self.integrity) catch return error.OutOfMemory;

        return .{
            .allocator = allocator,
            .url = u,
            .method = m,
            .headers = h,
            .body = b,
            .body_used = false,
            .redirect = self.redirect,
            .integrity = integ,
            .signal = self.signal,
            .timeout_ms = self.timeout_ms,
            .max_body_bytes = self.max_body_bytes,
        };
    }

    pub fn bytes(self: *Request) types.Error![]const u8 {
        if (self.body_used) return error.BodyAlreadyUsed;
        self.body_used = true;
        return self.body orelse "";
    }

    pub fn text(self: *Request) types.Error![]const u8 {
        return self.bytes();
    }
};
