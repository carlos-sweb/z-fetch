//! Stable C-ABI v1 export surface for `z-fetch` (`libzfetch.{a,lib,so,dll}`).
//! Uses `std.heap.smp_allocator` (zero libc dependency for static builds).

const std = @import("std");
const zfetch = @import("root.zig");

const gpa = std.heap.smp_allocator;

pub const ZFetchError = enum(c_int) {
    ok = 0,
    invalid_url = -1,
    unsupported_scheme = -2,
    forbidden_method = -3,
    invalid_method = -4,
    invalid_header = -5,
    immutable_headers = -6,
    body_used = -7,
    body_not_allowed = -8,
    too_many_redirects = -9,
    redirect_error = -10,
    integrity_mismatch = -11,
    body_too_large = -12,
    aborted = -13,
    timeout = -14,
    network = -15,
    tls = -16,
    decompression = -17,
    invalid_data_url = -18,
    invalid_arg = -19,
    oom = -20,
};

fn mapError(err: zfetch.Error) ZFetchError {
    return switch (err) {
        error.InvalidUrl => .invalid_url,
        error.UnsupportedScheme => .unsupported_scheme,
        error.ForbiddenMethod => .forbidden_method,
        error.InvalidMethod => .invalid_method,
        error.InvalidHeaderName, error.InvalidHeaderValue => .invalid_header,
        error.ImmutableHeaders => .immutable_headers,
        error.BodyAlreadyUsed => .body_used,
        error.BodyNotAllowed => .body_not_allowed,
        error.InvalidRedirectStatus, error.RedirectError, error.MissingRedirectLocation => .redirect_error,
        error.TooManyRedirects => .too_many_redirects,
        error.IntegrityMismatch => .integrity_mismatch,
        error.BodyTooLarge => .body_too_large,
        error.Aborted => .aborted,
        error.Timeout => .timeout,
        error.NetworkError => .network,
        error.TlsError => .tls,
        error.DecompressionError => .decompression,
        error.InvalidDataUrl => .invalid_data_url,
        error.InvalidArgument => .invalid_arg,
        error.OutOfMemory => .oom,
    };
}

const CClient = struct {
    io_threaded: std.Io.Threaded,
    client: zfetch.Client,
};

fn allocZ(s: []const u8) ?[:0]u8 {
    const buf = gpa.alloc(u8, s.len + 1) catch return null;
    @memcpy(buf[0..s.len], s);
    buf[s.len] = 0;
    return buf[0..s.len :0];
}

const CHeaders = struct {
    inner: zfetch.Headers,
    scratch: std.ArrayList([:0]u8) = .empty,

    fn deinit(self: *CHeaders) void {
        for (self.scratch.items) |s| gpa.free(s.ptr[0 .. s.len + 1]);
        self.scratch.deinit(gpa);
        self.inner.deinit();
    }

    fn dupeZ(self: *CHeaders, s: []const u8) ?[*:0]const u8 {
        const z = allocZ(s) orelse return null;
        self.scratch.append(gpa, z) catch {
            gpa.free(z.ptr[0 .. z.len + 1]);
            return null;
        };
        return z.ptr;
    }
};

const CResponse = struct {
    inner: zfetch.Response,
    scratch: std.ArrayList([:0]u8) = .empty,

    fn deinit(self: *CResponse) void {
        for (self.scratch.items) |s| gpa.free(s.ptr[0 .. s.len + 1]);
        self.scratch.deinit(gpa);
        self.inner.deinit();
    }

    fn dupeZ(self: *CResponse, s: []const u8) ?[*:0]const u8 {
        const z = allocZ(s) orelse return null;
        self.scratch.append(gpa, z) catch {
            gpa.free(z.ptr[0 .. z.len + 1]);
            return null;
        };
        return z.ptr;
    }
};

pub const CRequestInit = extern struct {
    method: ?[*:0]const u8 = null,
    headers: ?*const CHeaders = null,
    body: ?[*]const u8 = null,
    body_len: usize = 0,
    redirect: u8 = 0,
    integrity: ?[*:0]const u8 = null,
    timeout_ms: u32 = 0,
    max_body_bytes: usize = 0,
};

export fn zfetch_abi_version() u32 {
    return zfetch.abi_version;
}

export fn zfetch_version() [*:0]const u8 {
    return zfetch.version;
}

export fn zfetch_client_new() ?*CClient {
    const c = gpa.create(CClient) catch return null;
    c.io_threaded = .init_single_threaded;
    c.client = zfetch.Client.init(gpa, c.io_threaded.io());
    return c;
}

export fn zfetch_client_free(client: ?*CClient) void {
    const c = client orelse return;
    c.client.deinit();
    c.io_threaded.deinit();
    gpa.destroy(c);
}

export fn zfetch_headers_new() ?*CHeaders {
    const h = gpa.create(CHeaders) catch return null;
    h.* = .{ .inner = zfetch.Headers.init(gpa) };
    return h;
}

export fn zfetch_headers_free(headers: ?*CHeaders) void {
    const h = headers orelse return;
    h.deinit();
    gpa.destroy(h);
}

export fn zfetch_headers_set(headers: ?*CHeaders, name: ?[*:0]const u8, value: ?[*:0]const u8) ZFetchError {
    const h = headers orelse return .invalid_arg;
    const n = name orelse return .invalid_arg;
    const v = value orelse return .invalid_arg;
    h.inner.set(std.mem.span(n), std.mem.span(v)) catch |err| return mapError(err);
    return .ok;
}

export fn zfetch_headers_append(headers: ?*CHeaders, name: ?[*:0]const u8, value: ?[*:0]const u8) ZFetchError {
    const h = headers orelse return .invalid_arg;
    const n = name orelse return .invalid_arg;
    const v = value orelse return .invalid_arg;
    h.inner.append(std.mem.span(n), std.mem.span(v)) catch |err| return mapError(err);
    return .ok;
}

export fn zfetch_headers_delete(headers: ?*CHeaders, name: ?[*:0]const u8) ZFetchError {
    const h = headers orelse return .invalid_arg;
    const n = name orelse return .invalid_arg;
    h.inner.delete(std.mem.span(n)) catch |err| return mapError(err);
    return .ok;
}

export fn zfetch_headers_has(headers: ?*const CHeaders, name: ?[*:0]const u8) c_int {
    const h = headers orelse return 0;
    const n = name orelse return 0;
    return if (h.inner.has(std.mem.span(n))) 1 else 0;
}

export fn zfetch_headers_get(headers: ?*CHeaders, name: ?[*:0]const u8) ?[*:0]const u8 {
    const h = headers orelse return null;
    const n = name orelse return null;
    const val = h.inner.get(std.mem.span(n)) orelse return null;
    return h.dupeZ(val);
}

export fn zfetch_headers_count(headers: ?*const CHeaders) usize {
    const h = headers orelse return 0;
    return h.inner.count();
}

export fn zfetch_fetch(
    client: ?*CClient,
    url: ?[*:0]const u8,
    init_ptr: ?*const CRequestInit,
    out_response: ?*?*CResponse,
) ZFetchError {
    const c = client orelse return .invalid_arg;
    const u = url orelse return .invalid_arg;
    const out = out_response orelse return .invalid_arg;
    out.* = null;

    var req_init: zfetch.RequestInit = .{};
    var pair_list: std.ArrayList(zfetch.HeaderPair) = .empty;
    defer pair_list.deinit(gpa);

    if (init_ptr) |init| {
        if (init.method) |m| req_init.method = std.mem.span(m);
        if (init.headers) |ch| {
            for (ch.inner.entries.items) |e| {
                pair_list.append(gpa, .{ .name = e.name, .value = e.value }) catch return .oom;
            }
            req_init.headers = pair_list.items;
        }
        if (init.body) |b| {
            req_init.body = b[0..init.body_len];
        }
        req_init.redirect = zfetch.RedirectMode.fromByte(init.redirect) orelse return .invalid_arg;
        if (init.integrity) |integ| req_init.integrity = std.mem.span(integ);
        if (init.timeout_ms > 0) req_init.timeout_ms = init.timeout_ms;
        if (init.max_body_bytes > 0) req_init.max_body_bytes = init.max_body_bytes;
    }

    const resp = c.client.fetch(std.mem.span(u), req_init) catch |err| return mapError(err);
    const wrapped = gpa.create(CResponse) catch {
        var mut_resp = resp;
        mut_resp.deinit();
        return .oom;
    };
    wrapped.* = .{ .inner = resp };
    out.* = wrapped;
    return .ok;
}

export fn zfetch_response_free(response: ?*CResponse) void {
    const r = response orelse return;
    r.deinit();
    gpa.destroy(r);
}

export fn zfetch_response_status(response: ?*const CResponse) u16 {
    const r = response orelse return 0;
    return r.inner.status;
}

export fn zfetch_response_ok(response: ?*const CResponse) c_int {
    const r = response orelse return 0;
    return if (r.inner.ok()) 1 else 0;
}

export fn zfetch_response_redirected(response: ?*const CResponse) c_int {
    const r = response orelse return 0;
    return if (r.inner.redirected) 1 else 0;
}

export fn zfetch_response_url(response: ?*CResponse) ?[*:0]const u8 {
    const r = response orelse return null;
    return r.dupeZ(r.inner.url);
}

export fn zfetch_response_body(response: ?*const CResponse, out_len: ?*usize) ?[*]const u8 {
    const r = response orelse return null;
    const raw = r.inner.rawBody();
    if (out_len) |l| l.* = raw.len;
    return raw.ptr;
}

export fn zfetch_response_header_get(response: ?*CResponse, name: ?[*:0]const u8) ?[*:0]const u8 {
    const r = response orelse return null;
    const n = name orelse return null;
    const val = r.inner.headers.get(std.mem.span(n)) orelse return null;
    return r.dupeZ(val);
}

export fn zfetch_response_set_cookie_count(response: ?*const CResponse) usize {
    const r = response orelse return 0;
    var n: usize = 0;
    for (r.inner.headers.entries.items) |e| {
        if (std.mem.eql(u8, e.name, "set-cookie")) n += 1;
    }
    return n;
}

export fn zfetch_response_set_cookie_at(response: ?*CResponse, index: usize) ?[*:0]const u8 {
    const r = response orelse return null;
    var i: usize = 0;
    for (r.inner.headers.entries.items) |e| {
        if (std.mem.eql(u8, e.name, "set-cookie")) {
            if (i == index) return r.dupeZ(e.value);
            i += 1;
        }
    }
    return null;
}
