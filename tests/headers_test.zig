//! Layer 1 — WHATWG Fetch `Headers` conformance tests.

const std = @import("std");
const zfetch = @import("zfetch");
const Headers = zfetch.Headers;

test "Headers case-insensitive set/get/has/delete and value normalization" {
    const gpa = std.testing.allocator;
    var h = Headers.init(gpa);
    defer h.deinit();

    try h.set("Content-Type", "  application/json \t");
    try std.testing.expect(h.has("content-type"));
    try std.testing.expect(h.has("CONTENT-TYPE"));
    try std.testing.expectEqualStrings("application/json", h.get("content-type").?);

    try h.append("X-Custom", "one");
    try h.append("x-custom", "two");
    try std.testing.expectEqualStrings("one, two", h.get("X-CUSTOM").?);

    try h.set("X-Custom", "replaced");
    try std.testing.expectEqualStrings("replaced", h.get("x-custom").?);

    try h.delete("X-Custom");
    try std.testing.expect(!h.has("x-custom"));
    try std.testing.expect(h.get("x-custom") == null);
}

test "Headers getSetCookie keeps multiple Set-Cookie entries separate" {
    const gpa = std.testing.allocator;
    var h = Headers.init(gpa);
    defer h.deinit();

    try h.append("Set-Cookie", "a=1; Path=/");
    try h.append("set-cookie", "b=2; HttpOnly");
    try h.append("SET-COOKIE", "c=3; Secure");

    const cookies = try h.getSetCookie(gpa);
    defer gpa.free(cookies);

    try std.testing.expectEqual(@as(usize, 3), cookies.len);
    try std.testing.expectEqualStrings("a=1; Path=/", cookies[0]);
    try std.testing.expectEqualStrings("b=2; HttpOnly", cookies[1]);
    try std.testing.expectEqualStrings("c=3; Secure", cookies[2]);
}

test "Headers lexicographical sortedEntries iteration order" {
    const gpa = std.testing.allocator;
    var h = Headers.init(gpa);
    defer h.deinit();

    try h.set("Z-Last", "3");
    try h.set("A-First", "1");
    try h.set("M-Mid", "2");

    const entries = try h.sortedEntries(gpa);
    defer gpa.free(entries);

    try std.testing.expectEqual(@as(usize, 3), entries.len);
    try std.testing.expectEqualStrings("a-first", entries[0].name);
    try std.testing.expectEqualStrings("m-mid", entries[1].name);
    try std.testing.expectEqualStrings("z-last", entries[2].name);
}

test "Headers RFC 9110 validation and CR/LF header injection rejection" {
    const gpa = std.testing.allocator;
    var h = Headers.init(gpa);
    defer h.deinit();

    try std.testing.expectError(error.InvalidHeaderName, h.set("", "x"));
    try std.testing.expectError(error.InvalidHeaderName, h.set("Bad Name", "x"));
    try std.testing.expectError(error.InvalidHeaderName, h.set("Bad:Name", "x"));

    try std.testing.expectError(error.InvalidHeaderValue, h.set("X-Test", "val\r\nEvil: 1"));
    try std.testing.expectError(error.InvalidHeaderValue, h.set("X-Test", "val\nEvil: 1"));
    try std.testing.expectError(error.InvalidHeaderValue, h.set("X-Test", "val\x00null"));
}

test "Headers guard modes: immutable, request, response" {
    const gpa = std.testing.allocator;

    // immutable guard rejects all mutations
    var imm = Headers.initWithGuard(gpa, .immutable);
    defer imm.deinit();
    try std.testing.expectError(error.ImmutableHeaders, imm.set("X-A", "1"));
    try std.testing.expectError(error.ImmutableHeaders, imm.append("X-A", "1"));
    try std.testing.expectError(error.ImmutableHeaders, imm.delete("X-A"));

    // request guard silently drops forbidden headers
    var req_h = Headers.initWithGuard(gpa, .request);
    defer req_h.deinit();
    try req_h.set("Host", "evil.com");
    try req_h.set("Cookie", "sid=1");
    try req_h.set("Sec-Fetch-Mode", "cors");
    try req_h.set("Proxy-Authorization", "Basic xxx");
    try req_h.set("X-Allowed", "ok");
    try std.testing.expect(!req_h.has("host"));
    try std.testing.expect(!req_h.has("cookie"));
    try std.testing.expect(!req_h.has("sec-fetch-mode"));
    try std.testing.expect(!req_h.has("proxy-authorization"));
    try std.testing.expectEqualStrings("ok", req_h.get("x-allowed").?);

    // response guard silently drops set-cookie
    var resp_h = Headers.initWithGuard(gpa, .response);
    defer resp_h.deinit();
    try resp_h.append("Set-Cookie", "a=1");
    try std.testing.expect(!resp_h.has("set-cookie"));
    // appendRaw bypasses guard for transport layer
    try resp_h.appendRaw("Set-Cookie", "a=1");
    try std.testing.expect(resp_h.has("set-cookie"));
}
