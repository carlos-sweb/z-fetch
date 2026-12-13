//! WHATWG `FormData` + RFC 7578 `multipart/form-data` serializer.

const std = @import("std");
const types = @import("types.zig");

pub const Field = struct {
    name: []u8,
    value: []u8,
    filename: ?[]u8 = null,
    content_type: ?[]u8 = null,
};

pub const SerializedFormData = struct {
    content_type: []u8,
    body: []u8,

    pub fn deinit(self: *SerializedFormData, allocator: std.mem.Allocator) void {
        allocator.free(self.content_type);
        allocator.free(self.body);
        self.* = undefined;
    }
};

var boundary_counter: std.atomic.Value(u64) = std.atomic.Value(u64).init(1);

pub const FormData = struct {
    allocator: std.mem.Allocator,
    fields: std.ArrayList(Field) = .empty,

    pub fn init(allocator: std.mem.Allocator) FormData {
        return .{ .allocator = allocator };
    }

    pub fn deinit(self: *FormData) void {
        for (self.fields.items) |f| {
            self.allocator.free(f.name);
            self.allocator.free(f.value);
            if (f.filename) |fnm| self.allocator.free(fnm);
            if (f.content_type) |ct| self.allocator.free(ct);
        }
        self.fields.deinit(self.allocator);
        self.* = undefined;
    }

    pub fn append(self: *FormData, name: []const u8, value: []const u8) types.Error!void {
        const n = self.allocator.dupe(u8, name) catch return error.OutOfMemory;
        errdefer self.allocator.free(n);
        const v = self.allocator.dupe(u8, value) catch return error.OutOfMemory;
        self.fields.append(self.allocator, .{ .name = n, .value = v }) catch {
            self.allocator.free(v);
            return error.OutOfMemory;
        };
    }

    pub fn appendFile(
        self: *FormData,
        name: []const u8,
        filename: []const u8,
        content_type: []const u8,
        data: []const u8,
    ) types.Error!void {
        const n = self.allocator.dupe(u8, name) catch return error.OutOfMemory;
        errdefer self.allocator.free(n);
        const v = self.allocator.dupe(u8, data) catch return error.OutOfMemory;
        errdefer self.allocator.free(v);
        const fnm = self.allocator.dupe(u8, filename) catch return error.OutOfMemory;
        errdefer self.allocator.free(fnm);
        const ct = self.allocator.dupe(u8, content_type) catch return error.OutOfMemory;
        self.fields.append(self.allocator, .{
            .name = n,
            .value = v,
            .filename = fnm,
            .content_type = ct,
        }) catch {
            self.allocator.free(ct);
            return error.OutOfMemory;
        };
    }

    pub fn set(self: *FormData, name: []const u8, value: []const u8) types.Error!void {
        self.delete(name);
        try self.append(name, value);
    }

    pub fn delete(self: *FormData, name: []const u8) void {
        var i: usize = 0;
        while (i < self.fields.items.len) {
            if (std.mem.eql(u8, self.fields.items[i].name, name)) {
                const removed = self.fields.orderedRemove(i);
                self.allocator.free(removed.name);
                self.allocator.free(removed.value);
                if (removed.filename) |fnm| self.allocator.free(fnm);
                if (removed.content_type) |ct| self.allocator.free(ct);
            } else {
                i += 1;
            }
        }
    }

    pub fn get(self: *const FormData, name: []const u8) ?[]const u8 {
        for (self.fields.items) |f| {
            if (std.mem.eql(u8, f.name, name)) return f.value;
        }
        return null;
    }

    pub fn has(self: *const FormData, name: []const u8) bool {
        return self.get(name) != null;
    }

    /// Serialize into RFC 7578 `multipart/form-data` with a unique boundary.
    pub fn serialize(self: *const FormData, allocator: std.mem.Allocator) types.Error!SerializedFormData {
        const seq = boundary_counter.fetchAdd(1, .monotonic);
        var hasher = std.crypto.hash.sha2.Sha256.init(.{});
        var seq_bytes: [8]u8 = undefined;
        std.mem.writeInt(u64, &seq_bytes, seq, .little);
        hasher.update(&seq_bytes);
        hasher.update("zfetch-form-boundary");
        for (self.fields.items) |f| {
            hasher.update(f.name);
            hasher.update(f.value);
        }
        var digest: [32]u8 = undefined;
        hasher.final(&digest);

        const hex_chars = "0123456789abcdef";
        var hex_buf: [24]u8 = undefined;
        for (0..12) |i| {
            hex_buf[i * 2] = hex_chars[digest[i] >> 4];
            hex_buf[i * 2 + 1] = hex_chars[digest[i] & 0x0F];
        }
        var boundary_buf: [40]u8 = undefined;
        const boundary = std.fmt.bufPrint(&boundary_buf, "----zfetchForm{s}", .{hex_buf}) catch unreachable;
        return self.serializeWithBoundary(allocator, boundary);
    }

    pub fn serializeWithBoundary(
        self: *const FormData,
        allocator: std.mem.Allocator,
        boundary: []const u8,
    ) types.Error!SerializedFormData {
        var out: std.ArrayList(u8) = .empty;
        errdefer out.deinit(allocator);

        for (self.fields.items) |f| {
            out.appendSlice(allocator, "--") catch return error.OutOfMemory;
            out.appendSlice(allocator, boundary) catch return error.OutOfMemory;
            out.appendSlice(allocator, "\r\nContent-Disposition: form-data; name=\"") catch return error.OutOfMemory;
            try appendEscapedParam(&out, allocator, f.name);
            out.append(allocator, '"') catch return error.OutOfMemory;
            if (f.filename) |fnm| {
                out.appendSlice(allocator, "; filename=\"") catch return error.OutOfMemory;
                try appendEscapedParam(&out, allocator, fnm);
                out.append(allocator, '"') catch return error.OutOfMemory;
            }
            out.appendSlice(allocator, "\r\n") catch return error.OutOfMemory;
            if (f.content_type) |ct| {
                out.appendSlice(allocator, "Content-Type: ") catch return error.OutOfMemory;
                out.appendSlice(allocator, ct) catch return error.OutOfMemory;
                out.appendSlice(allocator, "\r\n") catch return error.OutOfMemory;
            }
            out.appendSlice(allocator, "\r\n") catch return error.OutOfMemory;
            out.appendSlice(allocator, f.value) catch return error.OutOfMemory;
            out.appendSlice(allocator, "\r\n") catch return error.OutOfMemory;
        }
        out.appendSlice(allocator, "--") catch return error.OutOfMemory;
        out.appendSlice(allocator, boundary) catch return error.OutOfMemory;
        out.appendSlice(allocator, "--\r\n") catch return error.OutOfMemory;

        const ct_header = std.fmt.allocPrint(allocator, "multipart/form-data; boundary={s}", .{boundary}) catch
            return error.OutOfMemory;
        errdefer allocator.free(ct_header);
        const body = out.toOwnedSlice(allocator) catch return error.OutOfMemory;
        return .{ .content_type = ct_header, .body = body };
    }
};

/// WHATWG HTML §4.10.21.8 escaping for multipart field names/filenames.
fn appendEscapedParam(out: *std.ArrayList(u8), allocator: std.mem.Allocator, s: []const u8) types.Error!void {
    for (s) |c| {
        switch (c) {
            '\r' => out.appendSlice(allocator, "%0D") catch return error.OutOfMemory,
            '\n' => out.appendSlice(allocator, "%0A") catch return error.OutOfMemory,
            '"' => out.appendSlice(allocator, "%22") catch return error.OutOfMemory,
            else => out.append(allocator, c) catch return error.OutOfMemory,
        }
    }
}
