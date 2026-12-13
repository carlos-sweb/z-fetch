//! Native Zig 0.17 `std.http.Client` + `std.crypto.tls.Client` single-hop transport.
//! Redirects are handled one layer up by `client.zig` for strict WHATWG Fetch compliance.

const std = @import("std");
const types = @import("types.zig");
const headers_mod = @import("headers.zig");
const response_mod = @import("response.zig");
const abort_mod = @import("abort.zig");

pub const Headers = headers_mod.Headers;
pub const Response = response_mod.Response;
pub const AbortSignal = abort_mod.AbortSignal;

pub const SendParams = struct {
    url: []const u8,
    method: []const u8,
    headers: *const Headers,
    body: ?[]const u8,
    signal: ?*const AbortSignal,
    max_body_bytes: usize,
};

pub fn sendOnce(
    allocator: std.mem.Allocator,
    http_client: *std.http.Client,
    params: SendParams,
) types.Error!Response {
    if (params.signal) |sig| {
        if (sig.isAborted()) return error.Aborted;
    }

    const uri = std.Uri.parse(params.url) catch return error.InvalidUrl;
    const method = std.meta.stringToEnum(std.http.Method, params.method) orelse
        return error.InvalidMethod;

    // Separate standard overridable headers from extra_headers to avoid duplicates.
    var std_headers: std.http.Client.Request.Headers = .{
        .user_agent = .{ .override = "z-fetch/0.1.0" },
    };
    var extra_list: std.ArrayList(std.http.Header) = .empty;
    defer extra_list.deinit(allocator);

    for (params.headers.entries.items) |e| {
        if (std.mem.eql(u8, e.name, "host")) {
            std_headers.host = .{ .override = e.value };
        } else if (std.mem.eql(u8, e.name, "authorization")) {
            std_headers.authorization = .{ .override = e.value };
        } else if (std.mem.eql(u8, e.name, "user-agent")) {
            std_headers.user_agent = .{ .override = e.value };
        } else if (std.mem.eql(u8, e.name, "connection")) {
            std_headers.connection = .{ .override = e.value };
        } else if (std.mem.eql(u8, e.name, "accept-encoding")) {
            std_headers.accept_encoding = .{ .override = e.value };
        } else if (std.mem.eql(u8, e.name, "content-type")) {
            std_headers.content_type = .{ .override = e.value };
        } else {
            extra_list.append(allocator, .{ .name = e.name, .value = e.value }) catch
                return error.OutOfMemory;
        }
    }

    var req = http_client.request(method, uri, .{
        .redirect_behavior = .unhandled,
        .headers = std_headers,
        .extra_headers = extra_list.items,
        .keep_alive = true,
    }) catch |err| return mapRequestError(err);
    defer req.deinit();

    if (params.signal) |sig| {
        if (sig.isAborted()) return error.Aborted;
    }

    if (params.body) |payload| {
        req.transfer_encoding = .{ .content_length = payload.len };
        var body_writer = req.sendBodyUnflushed(&.{}) catch return error.NetworkError;
        body_writer.writer.writeAll(payload) catch return error.NetworkError;
        body_writer.end() catch return error.NetworkError;
        if (req.connection) |conn| {
            conn.flush() catch return error.NetworkError;
        }
    } else {
        req.sendBodiless() catch return error.NetworkError;
    }

    if (params.signal) |sig| {
        if (sig.isAborted()) return error.Aborted;
    }

    var http_resp = req.receiveHead(&.{}) catch |err| return mapReceiveHeadError(err);

    // IMPORTANT: copy status, reason, content_encoding, and all headers BEFORE
    // calling reader() / readerDecompressing(), which invalidates Head strings.
    const status_code: u16 = @backingInt(http_resp.head.status);
    const reason_copy = allocator.dupe(u8, http_resp.head.reason) catch return error.OutOfMemory;
    errdefer allocator.free(reason_copy);
    const content_encoding = http_resp.head.content_encoding;

    var resp_headers = Headers.init(allocator);
    errdefer resp_headers.deinit();
    var h_it = http_resp.head.iterateHeaders();
    while (h_it.next()) |h| {
        resp_headers.appendRaw(h.name, h.value) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => {}, // ignore malformed wire headers gracefully
        };
    }

    var body_buf: std.ArrayList(u8) = .empty;
    errdefer body_buf.deinit(allocator);

    const has_body = (method != .HEAD) and !types.isNullBodyStatus(status_code);
    if (has_body) {
        const decompress_buffer: []u8 = switch (content_encoding) {
            .identity => &.{},
            .zstd => allocator.alloc(u8, std.compress.zstd.default_window_len) catch
                return error.OutOfMemory,
            .deflate, .gzip => allocator.alloc(u8, std.compress.flate.max_window_len) catch
                return error.OutOfMemory,
            .compress => return error.DecompressionError,
        };
        defer if (decompress_buffer.len > 0) allocator.free(decompress_buffer);

        var transfer_buffer: [4096]u8 = undefined;
        var decompress: std.http.Decompress = undefined;
        const reader = http_resp.readerDecompressing(&transfer_buffer, &decompress, decompress_buffer);

        var chunk: [8192]u8 = undefined;
        while (true) {
            if (params.signal) |sig| {
                if (sig.isAborted()) return error.Aborted;
            }
            const n = reader.readSliceShort(&chunk) catch |err| switch (err) {
                error.ReadFailed => {
                    if (http_resp.bodyErr()) |berr| {
                        return mapBodyError(berr);
                    }
                    return error.NetworkError;
                },
            };
            if (n == 0) break;
            if (body_buf.items.len + n > params.max_body_bytes) {
                return error.BodyTooLarge;
            }
            body_buf.appendSlice(allocator, chunk[0..n]) catch return error.OutOfMemory;
        }
    }

    const owned_url = allocator.dupe(u8, params.url) catch return error.OutOfMemory;
    errdefer allocator.free(owned_url);
    const owned_body = body_buf.toOwnedSlice(allocator) catch return error.OutOfMemory;

    return .{
        .allocator = allocator,
        .status = status_code,
        .status_text = reason_copy,
        .url = owned_url,
        .redirected = false,
        .response_type = .basic,
        .headers = resp_headers,
        .body = owned_body,
        .body_used = false,
    };
}

fn mapRequestError(err: anyerror) types.Error {
    return switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        error.UnsupportedUriScheme => error.UnsupportedScheme,
        error.UriMissingHost, error.InvalidHostName => error.InvalidUrl,
        error.Canceled => error.Aborted,
        error.CertificateBundleLoadFailure,
        error.TlsInitializationFailed,
        error.TlsAlert,
        error.TlsFailure,
        => error.TlsError,
        else => error.NetworkError,
    };
}

fn mapReceiveHeadError(err: anyerror) types.Error {
    return switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        error.HttpContentEncodingUnsupported => error.DecompressionError,
        error.Canceled => error.Aborted,
        else => error.NetworkError,
    };
}

fn mapBodyError(err: anyerror) types.Error {
    return switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        error.Canceled => error.Aborted,
        else => error.NetworkError,
    };
}
