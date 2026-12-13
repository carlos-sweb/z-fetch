//! WHATWG Fetch `Response` and `ResponseInit`.

const std = @import("std");
const types = @import("types.zig");
const headers_mod = @import("headers.zig");
const request_mod = @import("request.zig");

pub const Headers = headers_mod.Headers;
pub const HeaderPair = request_mod.HeaderPair;

pub const ResponseInit = struct {
    status: u16 = 200,
    status_text: ?[]const u8 = null,
    headers: []const HeaderPair = &.{},
    url: []const u8 = "",
    redirected: bool = false,
    response_type: types.ResponseType = .default,
};

pub const Response = struct {
    allocator: std.mem.Allocator,
    status: u16,
    status_text: []u8,
    url: []u8,
    redirected: bool,
    response_type: types.ResponseType,
    headers: Headers,
    body: []u8,
    body_used: bool = false,

    pub fn init(allocator: std.mem.Allocator, body_slice: ?[]const u8, options: ResponseInit) types.Error!Response {
        if (body_slice != null and body_slice.?.len > 0 and types.isNullBodyStatus(options.status)) {
            return error.BodyNotAllowed;
        }
        const st_src = options.status_text orelse types.statusText(options.status);
        const st = allocator.dupe(u8, st_src) catch return error.OutOfMemory;
        errdefer allocator.free(st);

        const u = allocator.dupe(u8, options.url) catch return error.OutOfMemory;
        errdefer allocator.free(u);

        var hdrs = Headers.init(allocator);
        errdefer hdrs.deinit();
        for (options.headers) |h| {
            try hdrs.append(h.name, h.value);
        }

        const owned_body = allocator.dupe(u8, body_slice orelse "") catch return error.OutOfMemory;

        return .{
            .allocator = allocator,
            .status = options.status,
            .status_text = st,
            .url = u,
            .redirected = options.redirected,
            .response_type = options.response_type,
            .headers = hdrs,
            .body = owned_body,
            .body_used = false,
        };
    }

    pub fn deinit(self: *Response) void {
        self.allocator.free(self.status_text);
        self.allocator.free(self.url);
        self.headers.deinit();
        self.allocator.free(self.body);
        self.* = undefined;
    }

    /// WHATWG Fetch §5.5: `response.ok` is true iff status is in 200..=299.
    pub fn ok(self: *const Response) bool {
        return self.status >= 200 and self.status <= 299;
    }

    /// Consume the response body as raw bytes. Enforces single-read `bodyUsed`.
    pub fn bytes(self: *Response) types.Error![]const u8 {
        if (self.body_used) return error.BodyAlreadyUsed;
        self.body_used = true;
        return self.body;
    }

    /// Consume the response body as UTF-8 text. Enforces single-read `bodyUsed`.
    pub fn text(self: *Response) types.Error![]const u8 {
        return self.bytes();
    }

    /// Read-only peek without mutating `body_used` (useful for C-ABI / inspection).
    pub fn rawBody(self: *const Response) []const u8 {
        return self.body;
    }

    /// WHATWG Fetch `Response.prototype.clone()`. Fails if `bodyUsed` is true.
    pub fn clone(self: *const Response, allocator: std.mem.Allocator) types.Error!Response {
        if (self.body_used) return error.BodyAlreadyUsed;
        const st = allocator.dupe(u8, self.status_text) catch return error.OutOfMemory;
        errdefer allocator.free(st);
        const u = allocator.dupe(u8, self.url) catch return error.OutOfMemory;
        errdefer allocator.free(u);
        var h = try self.headers.clone(allocator);
        errdefer h.deinit();
        const b = allocator.dupe(u8, self.body) catch return error.OutOfMemory;

        return .{
            .allocator = allocator,
            .status = self.status,
            .status_text = st,
            .url = u,
            .redirected = self.redirected,
            .response_type = self.response_type,
            .headers = h,
            .body = b,
            .body_used = false,
        };
    }

    /// WHATWG Fetch `Response.error()`.
    pub fn errorResponse(allocator: std.mem.Allocator) types.Error!Response {
        var r = try Response.init(allocator, null, .{
            .status = 0,
            .status_text = "",
            .response_type = .@"error",
        });
        r.headers.guard = .immutable;
        return r;
    }

    /// WHATWG Fetch `Response.redirect(url, status)`.
    pub fn redirectResponse(allocator: std.mem.Allocator, location: []const u8, status: u16) types.Error!Response {
        if (!types.isRedirectStatus(status)) return error.InvalidRedirectStatus;
        var r = try Response.init(allocator, null, .{
            .status = status,
            .headers = &.{.{ .name = "location", .value = location }},
            .response_type = .default,
        });
        r.headers.guard = .immutable;
        return r;
    }

    /// WHATWG Fetch `Response.json(data, init)`.
    pub fn jsonResponse(allocator: std.mem.Allocator, json_bytes: []const u8, options: ResponseInit) types.Error!Response {
        var r = try Response.init(allocator, json_bytes, options);
        errdefer r.deinit();
        if (!r.headers.has("content-type")) {
            try r.headers.set("content-type", "application/json");
        }
        return r;
    }
};
