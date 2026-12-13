//! Layer 4 — Security & edge-case tests:
//! >20 redirect loop, max_body_bytes cap, cross-origin Authorization/Cookie stripping,
//! AbortSignal pre-aborted fetch, data: URL with SRI, unsupported schemes, 0 leaks.

const std = @import("std");
const zfetch = @import("zfetch");

const SecServer = struct {
    io: std.Io,
    tcp: std.Io.net.Server,
    port: u16,
    max_requests: usize,
    redirect_to_port: u16 = 0,
    thread: ?std.Thread = null,

    fn start(io: std.Io, max_requests: usize) !SecServer {
        const addr = try std.Io.net.IpAddress.parse("127.0.0.1", 0);
        const tcp = try addr.listen(io, .{ .reuse_address = true });
        return .{
            .io = io,
            .tcp = tcp,
            .port = tcp.socket.address.getPort(),
            .max_requests = max_requests,
        };
    }

    fn spawn(self: *SecServer) !void {
        self.thread = try std.Thread.spawn(.{}, serveLoop, .{self});
    }

    fn stop(self: *SecServer) void {
        if (self.thread) |t| t.join();
        self.tcp.deinit(self.io);
    }

    fn serveLoop(self: *SecServer) void {
        var handled: usize = 0;
        while (handled < self.max_requests) {
            const stream = self.tcp.accept(self.io) catch break;
            defer stream.close(self.io);

            var read_buf: [8192]u8 = undefined;
            var write_buf: [8192]u8 = undefined;
            var r = stream.reader(self.io, &read_buf);
            var w = stream.writer(self.io, &write_buf);
            var http_srv = std.http.Server.init(&r.interface, &w.interface);

            while (handled < self.max_requests) {
                var req = http_srv.receiveHead() catch break;
                handled += 1;
                const target = req.head.target;

                if (std.mem.eql(u8, target, "/loop")) {
                    req.respond("", .{
                        .status = .found,
                        .extra_headers = &.{.{ .name = "Location", .value = "/loop" }},
                    }) catch break;
                } else if (std.mem.eql(u8, target, "/big")) {
                    const big: [2048]u8 = @splat('A');
                    req.respond(&big, .{ .status = .ok }) catch break;
                } else if (std.mem.eql(u8, target, "/xorigin-redir")) {
                    var loc_buf: [128]u8 = undefined;
                    const loc = std.fmt.bufPrint(&loc_buf, "http://127.0.0.1:{d}/check-auth", .{self.redirect_to_port}) catch break;
                    req.respond("", .{
                        .status = .found,
                        .extra_headers = &.{.{ .name = "Location", .value = loc }},
                    }) catch break;
                } else if (std.mem.eql(u8, target, "/check-auth")) {
                    var has_auth = false;
                    var has_cookie = false;
                    var has_custom = false;
                    var it = req.iterateHeaders();
                    while (it.next()) |h| {
                        if (std.ascii.eqlIgnoreCase(h.name, "authorization")) has_auth = true;
                        if (std.ascii.eqlIgnoreCase(h.name, "cookie")) has_cookie = true;
                        if (std.ascii.eqlIgnoreCase(h.name, "x-keep")) has_custom = true;
                    }
                    var out: [64]u8 = undefined;
                    const body = std.fmt.bufPrint(&out, "auth={d},cookie={d},keep={d}", .{
                        @intFromBool(has_auth),
                        @intFromBool(has_cookie),
                        @intFromBool(has_custom),
                    }) catch break;
                    req.respond(body, .{ .status = .ok }) catch break;
                } else {
                    req.respond("ok", .{ .status = .ok }) catch break;
                }

                if (!req.head.keep_alive) break;
            }
        }
    }
};

test "Security: >20 redirect loop returns TooManyRedirects" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;

    // 21 hops (initial + 20 redirects -> 21st hits limit)
    var srv = try SecServer.start(io, 21);
    try srv.spawn();
    defer srv.stop();

    var client = zfetch.Client.init(gpa, io);
    defer client.deinit();

    var url_buf: [128]u8 = undefined;
    const url = std.fmt.bufPrint(&url_buf, "http://127.0.0.1:{d}/loop", .{srv.port}) catch unreachable;
    try std.testing.expectError(error.TooManyRedirects, client.fetch(url, .{}));
}

test "Security: max_body_bytes cap returns BodyTooLarge" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;

    var srv = try SecServer.start(io, 1);
    try srv.spawn();
    defer srv.stop();

    var client = zfetch.Client.init(gpa, io);
    defer client.deinit();

    var url_buf: [128]u8 = undefined;
    const url = std.fmt.bufPrint(&url_buf, "http://127.0.0.1:{d}/big", .{srv.port}) catch unreachable;
    try std.testing.expectError(error.BodyTooLarge, client.fetch(url, .{ .max_body_bytes = 512 }));
}

test "Security: cross-origin redirect strips Authorization and Cookie but keeps non-privileged headers" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;

    var srv_b = try SecServer.start(io, 1);
    try srv_b.spawn();
    defer srv_b.stop();

    var srv_a = try SecServer.start(io, 1);
    srv_a.redirect_to_port = srv_b.port;
    try srv_a.spawn();
    defer srv_a.stop();

    var client = zfetch.Client.init(gpa, io);
    defer client.deinit();

    var url_buf: [128]u8 = undefined;
    const url = std.fmt.bufPrint(&url_buf, "http://127.0.0.1:{d}/xorigin-redir", .{srv_a.port}) catch unreachable;

    var resp = try client.fetch(url, .{
        .headers = &.{
            .{ .name = "Authorization", .value = "Bearer top-secret" },
            .{ .name = "Cookie", .value = "session=secret" },
            .{ .name = "X-Keep", .value = "public-tag" },
        },
    });
    defer resp.deinit();
    try std.testing.expect(resp.redirected);
    try std.testing.expectEqualStrings("auth=0,cookie=0,keep=1", try resp.text());
}

test "Security: pre-aborted AbortSignal, unsupported scheme, and data: URL with SRI" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;

    var client = zfetch.Client.init(gpa, io);
    defer client.deinit();

    // Pre-aborted signal never opens a socket
    var ctrl = zfetch.AbortController.init();
    ctrl.abort();
    try std.testing.expectError(error.Aborted, client.fetch("http://127.0.0.1:1/never", .{
        .signal = ctrl.getSignal(),
    }));

    // Unsupported scheme
    try std.testing.expectError(error.UnsupportedScheme, client.fetch("ftp://example.com/file", .{}));

    // data: URL + SRI mismatch
    try std.testing.expectError(error.IntegrityMismatch, client.fetch("data:text/plain,hello", .{
        .integrity = "sha256-AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=",
    }));

    // data: URL succeeds offline
    var resp = try client.fetch("data:text/plain;base64,aGVsbG8=", .{});
    defer resp.deinit();
    try std.testing.expectEqual(@as(u16, 200), resp.status);
    try std.testing.expectEqualStrings("hello", try resp.text());
}
