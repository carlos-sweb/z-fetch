//! WHATWG Fetch `Client` orchestrator: `data:` URLs, 20-hop redirect loop,
//! method/body rewriting (301/302/303/307/308), cross-origin credential stripping,
//! SRI verification, and `AbortSignal`.

const std = @import("std");
const types = @import("types.zig");
const headers_mod = @import("headers.zig");
const url_util = @import("url_util.zig");
const data_url = @import("data_url.zig");
const sri = @import("sri.zig");
const request_mod = @import("request.zig");
const response_mod = @import("response.zig");
const transport_std = @import("transport_std.zig");

pub const Headers = headers_mod.Headers;
pub const Request = request_mod.Request;
pub const RequestInit = request_mod.RequestInit;
pub const Response = response_mod.Response;

pub const Client = struct {
    allocator: std.mem.Allocator,
    http_client: std.http.Client,

    pub fn init(allocator: std.mem.Allocator, io: std.Io) Client {
        return .{
            .allocator = allocator,
            .http_client = .{
                .allocator = allocator,
                .io = io,
            },
        };
    }

    pub fn deinit(self: *Client) void {
        self.http_client.deinit();
        self.* = undefined;
    }

    /// WHATWG `fetch(url, init)` convenience entry point.
    pub fn fetch(self: *Client, url: []const u8, options: RequestInit) types.Error!Response {
        var req = try Request.init(self.allocator, url, options);
        defer req.deinit();
        return self.fetchRequest(&req);
    }

    /// Execute a constructed `Request` according to the WHATWG Fetch Standard.
    pub fn fetchRequest(self: *Client, req: *const Request) types.Error!Response {
        if (req.signal) |sig| {
            if (sig.isAborted()) return error.Aborted;
        }

        // Scheme dispatch: `data:` URLs (RFC 2397)
        if (req.url.len >= 5 and std.ascii.eqlIgnoreCase(req.url[0..5], "data:")) {
            return self.handleDataUrl(req);
        }

        // Validate HTTP(S) scheme
        const initial_uri = std.Uri.parse(req.url) catch return error.InvalidUrl;
        if (!std.ascii.eqlIgnoreCase(initial_uri.scheme, "http") and
            !std.ascii.eqlIgnoreCase(initial_uri.scheme, "https"))
        {
            return error.UnsupportedScheme;
        }

        // Working state across redirect hops
        var current_url = self.allocator.dupe(u8, req.url) catch return error.OutOfMemory;
        defer self.allocator.free(current_url);

        var current_method = self.allocator.dupe(u8, req.method) catch return error.OutOfMemory;
        defer self.allocator.free(current_method);

        var current_headers = try req.headers.clone(self.allocator);
        defer current_headers.deinit();
        current_headers.guard = .none; // internal redirects may strip privileged headers

        var current_body: ?[]u8 = if (req.body) |b|
            self.allocator.dupe(u8, b) catch return error.OutOfMemory
        else
            null;
        defer if (current_body) |b| self.allocator.free(b);

        var redirect_count: u16 = 0;
        var was_redirected = false;

        while (true) {
            if (req.signal) |sig| {
                if (sig.isAborted()) return error.Aborted;
            }

            var resp = try transport_std.sendOnce(self.allocator, &self.http_client, .{
                .url = current_url,
                .method = current_method,
                .headers = &current_headers,
                .body = current_body,
                .signal = req.signal,
                .max_body_bytes = req.max_body_bytes,
            });
            errdefer resp.deinit();

            if (types.isRedirectStatus(resp.status)) {
                switch (req.redirect) {
                    .@"error" => {
                        resp.deinit();
                        return error.RedirectError;
                    },
                    .manual => {
                        resp.redirected = was_redirected;
                        return resp;
                    },
                    .follow => {
                        const loc_opt = resp.headers.get("location");
                        if (loc_opt == null or loc_opt.?.len == 0) {
                            // WHATWG Fetch §4.4: if Location is absent, return response as-is.
                            resp.redirected = was_redirected;
                            return resp;
                        }
                        if (redirect_count >= types.max_whatwg_redirects) {
                            resp.deinit();
                            return error.TooManyRedirects;
                        }

                        const next_url = try url_util.resolveRedirectUrl(self.allocator, current_url, loc_opt.?);
                        errdefer self.allocator.free(next_url);

                        // Ensure redirect target stays on HTTP(S)
                        const next_uri = std.Uri.parse(next_url) catch return error.InvalidUrl;
                        if (!std.ascii.eqlIgnoreCase(next_uri.scheme, "http") and
                            !std.ascii.eqlIgnoreCase(next_uri.scheme, "https"))
                        {
                            return error.UnsupportedScheme;
                        }

                        // WHATWG Fetch §4.4: strip sensitive credentials on cross-origin redirect
                        if (!url_util.isSameOrigin(current_url, next_url)) {
                            current_headers.delete("authorization") catch {};
                            current_headers.delete("cookie") catch {};
                            current_headers.delete("cookie2") catch {};
                            current_headers.delete("proxy-authorization") catch {};
                        }

                        // WHATWG Fetch §4.4: method & body rewriting
                        const rewrite_to_get =
                            ((resp.status == 301 or resp.status == 302) and std.mem.eql(u8, current_method, "POST")) or
                            (resp.status == 303 and !std.mem.eql(u8, current_method, "GET") and !std.mem.eql(u8, current_method, "HEAD"));

                        if (rewrite_to_get) {
                            const new_m = self.allocator.dupe(u8, "GET") catch return error.OutOfMemory;
                            self.allocator.free(current_method);
                            current_method = new_m;

                            if (current_body) |b| {
                                self.allocator.free(b);
                                current_body = null;
                            }
                            current_headers.delete("content-type") catch {};
                            current_headers.delete("content-length") catch {};
                            current_headers.delete("content-encoding") catch {};
                            current_headers.delete("content-language") catch {};
                            current_headers.delete("content-location") catch {};
                        }

                        resp.deinit();
                        self.allocator.free(current_url);
                        current_url = next_url;
                        redirect_count += 1;
                        was_redirected = true;
                        continue;
                    },
                }
            }

            // Final non-redirect response
            if (req.integrity.len > 0) {
                try sri.verify(req.integrity, resp.body);
            }
            resp.redirected = was_redirected;
            return resp;
        }
    }

    fn handleDataUrl(self: *Client, req: *const Request) types.Error!Response {
        var parsed = try data_url.parse(self.allocator, req.url);
        defer parsed.deinit(self.allocator);

        if (parsed.body.len > req.max_body_bytes) {
            return error.BodyTooLarge;
        }
        if (req.integrity.len > 0) {
            try sri.verify(req.integrity, parsed.body);
        }

        const body_out: []const u8 = if (std.mem.eql(u8, req.method, "HEAD")) "" else parsed.body;
        return Response.init(self.allocator, body_out, .{
            .status = 200,
            .status_text = "OK",
            .headers = &.{.{ .name = "content-type", .value = parsed.mime_type }},
            .url = req.url,
            .redirected = false,
            .response_type = .basic,
        });
    }
};
