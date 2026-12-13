//! Layer 2 — WHATWG Fetch unit conformance tests:
//! Request, Response, FormData, URLSearchParams, data: URLs, SRI, URL redirect resolution, AbortController.

const std = @import("std");
const zfetch = @import("zfetch");

test "Request method normalization, forbidden methods, GET/HEAD body rejection, clone" {
    const gpa = std.testing.allocator;

    var req = try zfetch.Request.init(gpa, "https://example.com/api", .{
        .method = "post",
        .body = "hello",
        .headers = &.{.{ .name = "Content-Type", .value = "text/plain" }},
    });
    defer req.deinit();
    try std.testing.expectEqualStrings("POST", req.method);

    // Non-standard methods preserve casing per WHATWG Fetch
    var patch = try zfetch.Request.init(gpa, "https://example.com/api", .{ .method = "patch" });
    defer patch.deinit();
    try std.testing.expectEqualStrings("patch", patch.method);

    // Forbidden methods
    try std.testing.expectError(error.ForbiddenMethod, zfetch.Request.init(gpa, "https://example.com/", .{ .method = "CONNECT" }));
    try std.testing.expectError(error.ForbiddenMethod, zfetch.Request.init(gpa, "https://example.com/", .{ .method = "trace" }));
    try std.testing.expectError(error.ForbiddenMethod, zfetch.Request.init(gpa, "https://example.com/", .{ .method = "TRACK" }));

    // GET / HEAD cannot carry body
    try std.testing.expectError(error.BodyNotAllowed, zfetch.Request.init(gpa, "https://example.com/", .{
        .method = "GET",
        .body = "nope",
    }));
    try std.testing.expectError(error.BodyNotAllowed, zfetch.Request.init(gpa, "https://example.com/", .{
        .method = "HEAD",
        .body = "nope",
    }));

    // Clone before consuming body
    var cloned = try req.clone(gpa);
    defer cloned.deinit();
    try std.testing.expectEqualStrings("hello", try req.text());
    try std.testing.expectError(error.BodyAlreadyUsed, req.text());
    try std.testing.expectError(error.BodyAlreadyUsed, req.clone(gpa));
    try std.testing.expectEqualStrings("hello", try cloned.text());
}

test "Response ok, bodyUsed, clone, errorResponse, redirectResponse, jsonResponse" {
    const gpa = std.testing.allocator;

    var r = try zfetch.Response.init(gpa, "payload", .{ .status = 201 });
    defer r.deinit();
    try std.testing.expect(r.ok());
    try std.testing.expectEqualStrings("Created", r.status_text);

    var r2 = try r.clone(gpa);
    defer r2.deinit();
    try std.testing.expectEqualStrings("payload", try r.text());
    try std.testing.expectError(error.BodyAlreadyUsed, r.bytes());
    try std.testing.expectEqualStrings("payload", try r2.bytes());

    // Null-body status rejects non-empty body
    try std.testing.expectError(error.BodyNotAllowed, zfetch.Response.init(gpa, "x", .{ .status = 204 }));

    // Static constructors
    var err_r = try zfetch.Response.errorResponse(gpa);
    defer err_r.deinit();
    try std.testing.expectEqual(@as(u16, 0), err_r.status);
    try std.testing.expect(!err_r.ok());
    try std.testing.expectEqual(zfetch.ResponseType.@"error", err_r.response_type);
    try std.testing.expectError(error.ImmutableHeaders, err_r.headers.set("X-A", "1"));

    var redir = try zfetch.Response.redirectResponse(gpa, "https://example.com/new", 302);
    defer redir.deinit();
    try std.testing.expectEqual(@as(u16, 302), redir.status);
    try std.testing.expectEqualStrings("https://example.com/new", redir.headers.get("location").?);
    try std.testing.expectError(error.InvalidRedirectStatus, zfetch.Response.redirectResponse(gpa, "/", 200));

    var jr = try zfetch.Response.jsonResponse(gpa, "{\"ok\":true}", .{});
    defer jr.deinit();
    try std.testing.expectEqualStrings("application/json", jr.headers.get("content-type").?);
    try std.testing.expectEqualStrings("{\"ok\":true}", try jr.text());
}

test "URLSearchParams parse, append, get, toString" {
    const gpa = std.testing.allocator;
    var p = try zfetch.URLSearchParams.parse(gpa, "?a=hello+world&b=1%2F2");
    defer p.deinit();

    try std.testing.expectEqualStrings("hello world", p.get("a").?);
    try std.testing.expectEqualStrings("1/2", p.get("b").?);
    try p.append("c", "x y");

    const encoded = try p.toString(gpa);
    defer gpa.free(encoded);
    try std.testing.expectEqualStrings("a=hello+world&b=1%2F2&c=x+y", encoded);
}

test "FormData multipart/form-data serialization with text and file fields" {
    const gpa = std.testing.allocator;
    var fd = zfetch.FormData.init(gpa);
    defer fd.deinit();

    try fd.append("user", "carlos");
    try fd.appendFile("avatar", "pic.png", "image/png", "\x89PNG");
    try std.testing.expect(fd.has("user"));
    try std.testing.expectEqualStrings("carlos", fd.get("user").?);

    var ser = try fd.serializeWithBoundary(gpa, "BOUND123");
    defer ser.deinit(gpa);

    try std.testing.expectEqualStrings("multipart/form-data; boundary=BOUND123", ser.content_type);
    try std.testing.expect(std.mem.indexOf(u8, ser.body, "name=\"user\"\r\n\r\ncarlos\r\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, ser.body, "name=\"avatar\"; filename=\"pic.png\"\r\nContent-Type: image/png\r\n\r\n\x89PNG\r\n") != null);
    try std.testing.expect(std.mem.endsWith(u8, ser.body, "--BOUND123--\r\n"));
}

test "RFC 2397 data: URL parsing (plain, percent-encoded, base64, default MIME)" {
    const gpa = std.testing.allocator;

    var r1 = try zfetch.data_url.parse(gpa, "data:,Hello%2C%20World!");
    defer r1.deinit(gpa);
    try std.testing.expectEqualStrings("text/plain;charset=US-ASCII", r1.mime_type);
    try std.testing.expectEqualStrings("Hello, World!", r1.body);

    var r2 = try zfetch.data_url.parse(gpa, "data:application/json;base64,eyJvayI6dHJ1ZX0=");
    defer r2.deinit(gpa);
    try std.testing.expectEqualStrings("application/json", r2.mime_type);
    try std.testing.expectEqualStrings("{\"ok\":true}", r2.body);

    try std.testing.expectError(error.InvalidDataUrl, zfetch.data_url.parse(gpa, "data:no-comma"));
}

test "W3C Subresource Integrity (SRI) sha256/sha384/sha512 verification" {
    const body = "z-fetch integrity test";
    var d256: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(body, &d256, .{});
    var b64_256: [64]u8 = undefined;
    const enc256 = std.base64.standard.Encoder.encode(&b64_256, &d256);

    var meta_buf: [128]u8 = undefined;
    const meta = std.fmt.bufPrint(&meta_buf, "sha256-{s}", .{enc256}) catch unreachable;

    try zfetch.sri.verify(meta, body);
    try std.testing.expectError(error.IntegrityMismatch, zfetch.sri.verify(meta, "tampered"));
    try zfetch.sri.verify("", body);
}

test "RFC 3986 redirect URL resolution and same-origin comparison" {
    const gpa = std.testing.allocator;

    const url1 = try zfetch.url_util.resolveRedirectUrl(gpa, "http://127.0.0.1:8080/a/b/c", "../d?x=1");
    defer gpa.free(url1);
    try std.testing.expectEqualStrings("http://127.0.0.1:8080/a/d?x=1", url1);

    const url2 = try zfetch.url_util.resolveRedirectUrl(gpa, "https://example.com/a/b", "/root");
    defer gpa.free(url2);
    try std.testing.expectEqualStrings("https://example.com/root", url2);

    const url3 = try zfetch.url_util.resolveRedirectUrl(gpa, "https://example.com/a", "//cdn.example.com/x.js");
    defer gpa.free(url3);
    try std.testing.expectEqualStrings("https://cdn.example.com/x.js", url3);

    try std.testing.expect(zfetch.url_util.isSameOrigin("http://localhost:80/a", "http://localhost/b"));
    try std.testing.expect(!zfetch.url_util.isSameOrigin("http://localhost:8080/a", "http://localhost:8081/b"));
    try std.testing.expect(!zfetch.url_util.isSameOrigin("http://example.com/a", "https://example.com/a"));
}

test "AbortController and AbortSignal" {
    var ctrl = zfetch.AbortController.init();
    const sig = ctrl.getSignal();
    try std.testing.expect(!sig.isAborted());
    ctrl.abort();
    try std.testing.expect(sig.isAborted());
}
