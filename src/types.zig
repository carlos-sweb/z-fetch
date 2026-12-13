//! Core WHATWG Fetch types, enums, and error sets.

const std = @import("std");

pub const max_whatwg_redirects: u16 = 20;
pub const default_max_body_bytes: usize = 64 * 1024 * 1024; // 64 MiB
pub const default_timeout_ms: u32 = 30_000;

pub const Error = error{
    InvalidUrl,
    UnsupportedScheme,
    ForbiddenMethod,
    InvalidMethod,
    InvalidHeaderName,
    InvalidHeaderValue,
    ImmutableHeaders,
    BodyAlreadyUsed,
    BodyNotAllowed,
    InvalidRedirectStatus,
    TooManyRedirects,
    RedirectError,
    MissingRedirectLocation,
    IntegrityMismatch,
    BodyTooLarge,
    Aborted,
    Timeout,
    NetworkError,
    TlsError,
    DecompressionError,
    InvalidDataUrl,
    InvalidArgument,
    OutOfMemory,
};

pub const RedirectMode = enum(u8) {
    follow = 0,
    manual = 1,
    @"error" = 2,

    pub fn fromByte(b: u8) ?RedirectMode {
        return switch (b) {
            0 => .follow,
            1 => .manual,
            2 => .@"error",
            else => null,
        };
    }
};

pub const ResponseType = enum(u8) {
    basic = 0,
    default = 1,
    @"error" = 2,
    opaque_type = 3,
    opaqueredirect = 4,
};

pub const HeaderGuard = enum(u8) {
    none = 0,
    immutable = 1,
    request = 2,
    response = 3,
};

/// WHATWG Fetch §2.2.1: forbidden methods MUST be rejected.
pub fn isForbiddenMethod(method: []const u8) bool {
    return std.ascii.eqlIgnoreCase(method, "CONNECT") or
        std.ascii.eqlIgnoreCase(method, "TRACE") or
        std.ascii.eqlIgnoreCase(method, "TRACK");
}

/// WHATWG Fetch §2.2.1: normalize standard methods to uppercase; validate token bytes.
pub fn normalizeMethod(allocator: std.mem.Allocator, raw: []const u8) Error![]u8 {
    if (raw.len == 0) return error.InvalidMethod;
    for (raw) |c| {
        if (!isTokenChar(c)) return error.InvalidMethod;
    }
    if (isForbiddenMethod(raw)) return error.ForbiddenMethod;

    const standard = [_][]const u8{ "DELETE", "GET", "HEAD", "OPTIONS", "POST", "PUT" };
    for (standard) |m| {
        if (std.ascii.eqlIgnoreCase(raw, m)) {
            return allocator.dupe(u8, m) catch return error.OutOfMemory;
        }
    }
    return allocator.dupe(u8, raw) catch return error.OutOfMemory;
}

/// RFC 9110 §5.6.2 `tchar` token character.
pub fn isTokenChar(c: u8) bool {
    return switch (c) {
        '!', '#', '$', '%', '&', '\'', '*', '+', '-', '.', '^', '_', '`', '|', '~' => true,
        '0'...'9', 'A'...'Z', 'a'...'z' => true,
        else => false,
    };
}

/// Standard HTTP reason phrase for common status codes.
pub fn statusText(code: u16) []const u8 {
    return switch (code) {
        100 => "Continue",
        101 => "Switching Protocols",
        200 => "OK",
        201 => "Created",
        202 => "Accepted",
        204 => "No Content",
        206 => "Partial Content",
        301 => "Moved Permanently",
        302 => "Found",
        303 => "See Other",
        304 => "Not Modified",
        307 => "Temporary Redirect",
        308 => "Permanent Redirect",
        400 => "Bad Request",
        401 => "Unauthorized",
        403 => "Forbidden",
        404 => "Not Found",
        405 => "Method Not Allowed",
        408 => "Request Timeout",
        409 => "Conflict",
        413 => "Payload Too Large",
        415 => "Unsupported Media Type",
        429 => "Too Many Requests",
        500 => "Internal Server Error",
        502 => "Bad Gateway",
        503 => "Service Unavailable",
        504 => "Gateway Timeout",
        else => "",
    };
}

pub fn isRedirectStatus(code: u16) bool {
    return code == 301 or code == 302 or code == 303 or code == 307 or code == 308;
}

pub fn isNullBodyStatus(code: u16) bool {
    return code == 101 or code == 204 or code == 205 or code == 304;
}
