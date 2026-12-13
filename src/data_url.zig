//! RFC 2397 / WHATWG Fetch `data:` URL processor (`data:[<mediatype>][;base64],<data>`).

const std = @import("std");
const types = @import("types.zig");
const url_util = @import("url_util.zig");

pub const DataUrlResult = struct {
    mime_type: []u8,
    body: []u8,

    pub fn deinit(self: *DataUrlResult, allocator: std.mem.Allocator) void {
        allocator.free(self.mime_type);
        allocator.free(self.body);
        self.* = undefined;
    }
};

/// Parse a `data:` URL into its MIME type and decoded byte payload.
pub fn parse(allocator: std.mem.Allocator, url_str: []const u8) types.Error!DataUrlResult {
    if (url_str.len < 5 or !std.ascii.eqlIgnoreCase(url_str[0..5], "data:")) {
        return error.InvalidDataUrl;
    }
    const rest = url_str[5..];
    const comma = std.mem.indexOfScalar(u8, rest, ',') orelse return error.InvalidDataUrl;
    const meta_raw = rest[0..comma];
    const payload_raw = rest[comma + 1 ..];

    // Strip fragment if present
    const payload_no_frag = if (std.mem.indexOfScalar(u8, payload_raw, '#')) |h|
        payload_raw[0..h]
    else
        payload_raw;

    var is_base64 = false;
    var mime_part = std.mem.trim(u8, meta_raw, " \t");

    if (std.mem.lastIndexOfScalar(u8, mime_part, ';')) |semi| {
        const tail = std.mem.trim(u8, mime_part[semi + 1 ..], " \t");
        if (std.ascii.eqlIgnoreCase(tail, "base64")) {
            is_base64 = true;
            mime_part = std.mem.trim(u8, mime_part[0..semi], " \t");
        }
    } else if (std.ascii.eqlIgnoreCase(mime_part, "base64")) {
        // Invalid without leading semicolon per WHATWG Fetch, but `;base64` with empty mime is handled above.
    }

    const mime_type = if (mime_part.len == 0)
        allocator.dupe(u8, "text/plain;charset=US-ASCII") catch return error.OutOfMemory
    else if (mime_part[0] == ';')
        std.fmt.allocPrint(allocator, "text/plain{s}", .{mime_part}) catch return error.OutOfMemory
    else
        allocator.dupe(u8, mime_part) catch return error.OutOfMemory;
    errdefer allocator.free(mime_type);

    if (is_base64) {
        // Forgiving base64: percent-decode first, then strip ASCII whitespace.
        const pct = try url_util.percentDecodeRaw(allocator, payload_no_frag);
        defer allocator.free(pct);

        var cleaned: std.ArrayList(u8) = .empty;
        defer cleaned.deinit(allocator);
        for (pct) |c| {
            if (c == ' ' or c == '\t' or c == '\n' or c == '\r' or c == 0x0C) continue;
            cleaned.append(allocator, c) catch return error.OutOfMemory;
        }

        // Pad if missing trailing '=' (forgiving base64 per WHATWG Infra)
        const rem = cleaned.items.len % 4;
        if (rem == 1) return error.InvalidDataUrl;
        if (rem == 2) {
            cleaned.appendSlice(allocator, "==") catch return error.OutOfMemory;
        } else if (rem == 3) {
            cleaned.append(allocator, '=') catch return error.OutOfMemory;
        }

        const dec_len = std.base64.standard.Decoder.calcSizeForSlice(cleaned.items) catch
            return error.InvalidDataUrl;
        const body = allocator.alloc(u8, dec_len) catch return error.OutOfMemory;
        errdefer allocator.free(body);
        std.base64.standard.Decoder.decode(body, cleaned.items) catch return error.InvalidDataUrl;
        return .{ .mime_type = mime_type, .body = body };
    } else {
        const body = try url_util.percentDecodeRaw(allocator, payload_no_frag);
        return .{ .mime_type = mime_type, .body = body };
    }
}
