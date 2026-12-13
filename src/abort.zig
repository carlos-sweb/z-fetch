//! Thread-safe `AbortController` and `AbortSignal` per WHATWG DOM / Fetch.

const std = @import("std");

pub const AbortSignal = struct {
    aborted: std.atomic.Value(bool) = std.atomic.Value(bool).init(false),

    pub fn isAborted(self: *const AbortSignal) bool {
        return self.aborted.load(.acquire);
    }
};

pub const AbortController = struct {
    signal: AbortSignal = .{},

    pub fn init() AbortController {
        return .{};
    }

    pub fn abort(self: *AbortController) void {
        self.signal.aborted.store(true, .release);
    }

    pub fn getSignal(self: *const AbortController) *const AbortSignal {
        return &self.signal;
    }
};
