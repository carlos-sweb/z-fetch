//! Layer 3 — Offline HTTP/1.1 WHATWG Fetch conformance suite against a real local `std.http.Server`.

const std = @import("std");
const zfetch = @import("zfetch");

// Authentic RFC 1952 gzip bytes for "hello gzip from z-fetch!"
const gzip_hello_bytes = [_]u8{
    0x1f, 0x8b, 0x08, 0x00, 0x00, 0x00, 0x00, 0x00, 0x02, 0xff, 0xcb, 0x48, 0xcd, 0xc9, 0xc9, 0x57,
    0x48, 0xaf, 0xca, 0x2c, 0x50, 0x48, 0x2b, 0xca, 0xcf, 0x55, 0xa8, 0xd2, 0x4d, 0x4b, 0x2d, 0x49,
    0xce, 0x50, 0x04, 0x00, 0x0d, 0xce, 0x10, 0x9c, 0x18, 0x00, 0x00, 0x00,
};

const TestServer = struct {
    io: std.Io,
    tcp: std.Io.net.Server,
    port: u16,
    max_requests: usize,
    thread: ?std.Thread = null,

    fn start(io: std.Io, max_requests: usize) !TestServer {
        const addr = try std.Io.net.IpAddress.parse("127.0.0.1", 0);
        const tcp = try addr.listen(io, .{ .reuse_address = true });
        return .{
            .io = io,
            .tcp = tcp,
            .port = tcp.socket.address.getPort(),
            .max_requests = max_requests,
        };
    }

    fn spawn(self: *TestServer) !void {
        self.thread = try std.Thread.spawn(.{}, serveLoop, .{self});
    }

    fn stop(self: *TestServer) void {
        if (self.thread) |t| t.join();
        self.tcp.deinit(self.io);
    }

    fn serveLoop(self: *TestServer) void {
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
                handleRequest(&req) catch break;
                if (!req.head.keep_alive) break;
            }
        }
    }
};

fn handleRequest(req: *std.http.Server.Request) !void {
    const target = req.head.target;
    const method_name = @tagName(req.head.method);

    // Read body if present
    var body_buf: [4096]u8 = undefined;
    var body_len: usize = 0;
    if (req.head.content_length) |cl| {
        const to_read = @min(@as(usize, @intCast(cl)), body_buf.len);
        var transfer_buf: [1024]u8 = undefined;
        const br = req.readerExpectNone(&transfer_buf);
        body_len = br.readSliceShort(body_buf[0..to_read]) catch 0;
    }

    if (std.mem.eql(u8, target, "/echo")) {
        var out: [512]u8 = undefined;
        const resp_body = std.fmt.bufPrint(&out, "{s}:{s}", .{ method_name, body_buf[0..body_len] }) catch "err";
        try req.respond(resp_body, .{
            .status = .ok,
            .extra_headers = &.{.{ .name = "content-type", .value = "text/plain" }},
        });
    } else if (std.mem.eql(u8, target, "/no-content")) {
        try req.respond("", .{ .status = .no_content });
    } else if (std.mem.eql(u8, target, "/cookies")) {
        try req.respond("cookies-ok", .{
            .status = .ok,
            .extra_headers = &.{
                .{ .name = "Set-Cookie", .value = "sid=abc; Path=/" },
                .{ .name = "Set-Cookie", .value = "theme=dark; HttpOnly" },
            },
        });
    } else if (std.mem.eql(u8, target, "/gzip")) {
        try req.respond(&gzip_hello_bytes, .{
            .status = .ok,
            .extra_headers = &.{
                .{ .name = "Content-Encoding", .value = "gzip" },
                .{ .name = "Content-Type", .value = "text/plain" },
            },
        });
    } else if (std.mem.eql(u8, target, "/redir-301")) {
        try req.respond("", .{
            .status = .moved_permanently,
            .extra_headers = &.{.{ .name = "Location", .value = "/echo" }},
        });
    } else if (std.mem.eql(u8, target, "/redir-302")) {
        try req.respond("", .{
            .status = .found,
            .extra_headers = &.{.{ .name = "Location", .value = "/echo" }},
        });
    } else if (std.mem.eql(u8, target, "/redir-303")) {
        try req.respond("", .{
            .status = .see_other,
            .extra_headers = &.{.{ .name = "Location", .value = "/echo" }},
        });
    } else if (std.mem.eql(u8, target, "/redir-307")) {
        try req.respond("", .{
            .status = .temporary_redirect,
            .extra_headers = &.{.{ .name = "Location", .value = "/echo" }},
        });
    } else if (std.mem.eql(u8, target, "/redir-308")) {
        try req.respond("", .{
            .status = .permanent_redirect,
            .extra_headers = &.{.{ .name = "Location", .value = "/echo" }},
        });
    } else if (std.mem.eql(u8, target, "/sub/rel-redir")) {
        try req.respond("", .{
            .status = .found,
            .extra_headers = &.{.{ .name = "Location", .value = "../echo" }},
        });
    } else {
        try req.respond("not found", .{ .status = .not_found });
    }
}

test "HTTP conformance: GET, HEAD, POST, PUT, PATCH, DELETE, OPTIONS, 204, Set-Cookie, gzip" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;

    var srv = try TestServer.start(io, 10);
    try srv.spawn();
    defer srv.stop();

    var client = zfetch.Client.init(gpa, io);
    defer client.deinit();

    var url_buf: [128]u8 = undefined;

    // 1. GET /echo
    {
        const url = std.fmt.bufPrint(&url_buf, "http://127.0.0.1:{d}/echo", .{srv.port}) catch unreachable;
        var resp = try client.fetch(url, .{});
        defer resp.deinit();
        try std.testing.expectEqual(@as(u16, 200), resp.status);
        try std.testing.expect(resp.ok());
        try std.testing.expect(!resp.redirected);
        try std.testing.expectEqualStrings("GET:", try resp.text());
    }

    // 2. HEAD /echo
    {
        const url = std.fmt.bufPrint(&url_buf, "http://127.0.0.1:{d}/echo", .{srv.port}) catch unreachable;
        var resp = try client.fetch(url, .{ .method = "HEAD" });
        defer resp.deinit();
        try std.testing.expectEqual(@as(u16, 200), resp.status);
        try std.testing.expectEqualStrings("", try resp.text());
    }

    // 3. POST /echo with body
    {
        const url = std.fmt.bufPrint(&url_buf, "http://127.0.0.1:{d}/echo", .{srv.port}) catch unreachable;
        var resp = try client.fetch(url, .{
            .method = "POST",
            .body = "hello-post",
            .headers = &.{.{ .name = "Content-Type", .value = "text/plain" }},
        });
        defer resp.deinit();
        try std.testing.expectEqualStrings("POST:hello-post", try resp.text());
    }

    // 4. PUT /echo
    {
        const url = std.fmt.bufPrint(&url_buf, "http://127.0.0.1:{d}/echo", .{srv.port}) catch unreachable;
        var resp = try client.fetch(url, .{ .method = "PUT", .body = "put-data" });
        defer resp.deinit();
        try std.testing.expectEqualStrings("PUT:put-data", try resp.text());
    }

    // 5. PATCH /echo
    {
        const url = std.fmt.bufPrint(&url_buf, "http://127.0.0.1:{d}/echo", .{srv.port}) catch unreachable;
        var resp = try client.fetch(url, .{ .method = "PATCH", .body = "patch-data" });
        defer resp.deinit();
        try std.testing.expectEqualStrings("PATCH:patch-data", try resp.text());
    }

    // 6. DELETE /echo
    {
        const url = std.fmt.bufPrint(&url_buf, "http://127.0.0.1:{d}/echo", .{srv.port}) catch unreachable;
        var resp = try client.fetch(url, .{ .method = "DELETE" });
        defer resp.deinit();
        try std.testing.expectEqualStrings("DELETE:", try resp.text());
    }

    // 7. OPTIONS /echo
    {
        const url = std.fmt.bufPrint(&url_buf, "http://127.0.0.1:{d}/echo", .{srv.port}) catch unreachable;
        var resp = try client.fetch(url, .{ .method = "OPTIONS" });
        defer resp.deinit();
        try std.testing.expectEqualStrings("OPTIONS:", try resp.text());
    }

    // 8. 204 No Content
    {
        const url = std.fmt.bufPrint(&url_buf, "http://127.0.0.1:{d}/no-content", .{srv.port}) catch unreachable;
        var resp = try client.fetch(url, .{});
        defer resp.deinit();
        try std.testing.expectEqual(@as(u16, 204), resp.status);
        try std.testing.expectEqualStrings("", try resp.text());
    }

    // 9. Multiple Set-Cookie via getSetCookie()
    {
        const url = std.fmt.bufPrint(&url_buf, "http://127.0.0.1:{d}/cookies", .{srv.port}) catch unreachable;
        var resp = try client.fetch(url, .{});
        defer resp.deinit();
        const cookies = try resp.headers.getSetCookie(gpa);
        defer gpa.free(cookies);
        try std.testing.expectEqual(@as(usize, 2), cookies.len);
        try std.testing.expectEqualStrings("sid=abc; Path=/", cookies[0]);
        try std.testing.expectEqualStrings("theme=dark; HttpOnly", cookies[1]);
    }

    // 10. Automatic gzip decompression
    {
        const url = std.fmt.bufPrint(&url_buf, "http://127.0.0.1:{d}/gzip", .{srv.port}) catch unreachable;
        var resp = try client.fetch(url, .{});
        defer resp.deinit();
        try std.testing.expectEqualStrings("hello gzip from z-fetch!", try resp.text());
    }
}

test "HTTP conformance: WHATWG redirects 301/302/303/307/308, relative Location, manual & error modes" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;

    // 6 follow redirects (2 reqs each = 12) + 1 manual + 1 error = 14 requests
    var srv = try TestServer.start(io, 14);
    try srv.spawn();
    defer srv.stop();

    var client = zfetch.Client.init(gpa, io);
    defer client.deinit();

    var url_buf: [128]u8 = undefined;

    // 301 POST -> rewritten to GET, body dropped
    {
        const url = std.fmt.bufPrint(&url_buf, "http://127.0.0.1:{d}/redir-301", .{srv.port}) catch unreachable;
        var resp = try client.fetch(url, .{ .method = "POST", .body = "secret" });
        defer resp.deinit();
        try std.testing.expect(resp.redirected);
        try std.testing.expectEqualStrings("GET:", try resp.text());
    }

    // 302 POST -> rewritten to GET, body dropped
    {
        const url = std.fmt.bufPrint(&url_buf, "http://127.0.0.1:{d}/redir-302", .{srv.port}) catch unreachable;
        var resp = try client.fetch(url, .{ .method = "POST", .body = "secret" });
        defer resp.deinit();
        try std.testing.expect(resp.redirected);
        try std.testing.expectEqualStrings("GET:", try resp.text());
    }

    // 303 PUT -> rewritten to GET, body dropped
    {
        const url = std.fmt.bufPrint(&url_buf, "http://127.0.0.1:{d}/redir-303", .{srv.port}) catch unreachable;
        var resp = try client.fetch(url, .{ .method = "PUT", .body = "put-body" });
        defer resp.deinit();
        try std.testing.expect(resp.redirected);
        try std.testing.expectEqualStrings("GET:", try resp.text());
    }

    // 307 POST -> preserves POST + body
    {
        const url = std.fmt.bufPrint(&url_buf, "http://127.0.0.1:{d}/redir-307", .{srv.port}) catch unreachable;
        var resp = try client.fetch(url, .{ .method = "POST", .body = "kept-307" });
        defer resp.deinit();
        try std.testing.expect(resp.redirected);
        try std.testing.expectEqualStrings("POST:kept-307", try resp.text());
    }

    // 308 POST -> preserves POST + body
    {
        const url = std.fmt.bufPrint(&url_buf, "http://127.0.0.1:{d}/redir-308", .{srv.port}) catch unreachable;
        var resp = try client.fetch(url, .{ .method = "POST", .body = "kept-308" });
        defer resp.deinit();
        try std.testing.expect(resp.redirected);
        try std.testing.expectEqualStrings("POST:kept-308", try resp.text());
    }

    // Relative Location: /sub/rel-redir -> ../echo -> /echo
    {
        const url = std.fmt.bufPrint(&url_buf, "http://127.0.0.1:{d}/sub/rel-redir", .{srv.port}) catch unreachable;
        var resp = try client.fetch(url, .{});
        defer resp.deinit();
        try std.testing.expect(resp.redirected);
        try std.testing.expectEqualStrings("GET:", try resp.text());
    }

    // redirect = .manual returns 302 directly without following
    {
        const url = std.fmt.bufPrint(&url_buf, "http://127.0.0.1:{d}/redir-302", .{srv.port}) catch unreachable;
        var resp = try client.fetch(url, .{ .redirect = .manual });
        defer resp.deinit();
        try std.testing.expectEqual(@as(u16, 302), resp.status);
        try std.testing.expect(!resp.redirected);
        try std.testing.expectEqualStrings("/echo", resp.headers.get("location").?);
    }

    // redirect = .@"error" fails with RedirectError
    {
        const url = std.fmt.bufPrint(&url_buf, "http://127.0.0.1:{d}/redir-302", .{srv.port}) catch unreachable;
        try std.testing.expectError(error.RedirectError, client.fetch(url, .{ .redirect = .@"error" }));
    }
}
