//! `z-fetch` — Pure-Zig 0.17 WHATWG Fetch Standard library (0 C dependencies).
//!
//! Provides WHATWG `Headers`, `Request`, `Response`, `FormData`, `URLSearchParams`,
//! `AbortController`/`AbortSignal`, `data:` URLs, Subresource Integrity (SRI),
//! HTTP/1.1 + TLS 1.2/1.3 transport, and a stable C-ABI v1.

pub const types = @import("types.zig");
pub const headers = @import("headers.zig");
pub const url_util = @import("url_util.zig");
pub const abort = @import("abort.zig");
pub const form_data = @import("form_data.zig");
pub const data_url = @import("data_url.zig");
pub const sri = @import("sri.zig");
pub const request = @import("request.zig");
pub const response = @import("response.zig");
pub const transport_std = @import("transport_std.zig");
pub const client = @import("client.zig");

pub const Error = types.Error;
pub const RedirectMode = types.RedirectMode;
pub const ResponseType = types.ResponseType;
pub const HeaderGuard = types.HeaderGuard;
pub const Headers = headers.Headers;
pub const URLSearchParams = url_util.URLSearchParams;
pub const AbortController = abort.AbortController;
pub const AbortSignal = abort.AbortSignal;
pub const FormData = form_data.FormData;
pub const Request = request.Request;
pub const RequestInit = request.RequestInit;
pub const HeaderPair = request.HeaderPair;
pub const Response = response.Response;
pub const ResponseInit = response.ResponseInit;
pub const Client = client.Client;

pub const version = "0.1.0";
pub const abi_version: u32 = 1;
