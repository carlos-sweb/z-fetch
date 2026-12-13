# z-fetch

Pure-Zig 0.17 implementation of the **WHATWG Fetch Standard** with **zero C dependencies** and a stable **C-ABI v1** (`libzfetch`).

## Features

- **Zero C dependencies** — Built directly on Zig 0.17 `std.http.Client` and `std.crypto.tls.Client` (TLS 1.2 & TLS 1.3 with native OS Root CA bundles on Linux, macOS, FreeBSD, and Windows).
- **WHATWG Fetch Standard**:
  - `Headers` (RFC 9110 token validation, CR/LF injection protection, case-insensitive lookup, `getSetCookie()`, lexicographical iteration, `guard` modes)
  - `Request` & `Response` (`ok`, `bodyUsed`, `clone()`, `Response.errorResponse()`, `Response.redirectResponse()`, `Response.jsonResponse()`)
  - `FormData` (`multipart/form-data` RFC 7578) & `URLSearchParams` (`application/x-www-form-urlencoded`)
  - `AbortController` / `AbortSignal` (thread-safe atomic cancellation)
  - `data:` URLs (RFC 2397, plain + percent-encoded + base64)
  - **Subresource Integrity (SRI)** (`sha256-`, `sha384-`, `sha512-`)
  - Strict **20-hop redirect loop** with `follow` / `manual` / `error` modes, 301/302/303/307/308 method & body rules, RFC 3986 relative `Location` resolution, and **cross-origin `Authorization` / `Cookie` stripping**
  - Automatic streaming decompression (`gzip`, `deflate`, `zstd`) with `max_body_bytes` cap
- **C-ABI v1** — Precompiled in a single unified `libzfetch-vX.Y.Z.tar.gz` archive covering **9 static targets** (Linux musl, macOS, FreeBSD, Windows x64/ARM64) and **5 dynamic targets** (Linux GNU `.so` + Windows `.dll`).

## Zig Usage

```zig
const std = @import("std");
const zfetch = @import("zfetch");

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    defer _ = gpa.deinit();
    var io_threaded: std.Io.Threaded = .init_single_threaded;
    defer io_threaded.deinit();

    var client = zfetch.Client.init(gpa.allocator(), io_threaded.io());
    defer client.deinit();

    var resp = try client.fetch("https://example.com/", .{});
    defer resp.deinit();

    if (resp.ok()) {
        std.debug.print("status={d} body={s}\n", .{ resp.status, try resp.text() });
    }
}
```

## C Usage

```c
#include "zfetch.h"
#include <stdio.h>

int main(void) {
    zfetch_client_t *client = zfetch_client_new();
    zfetch_response_t *resp = NULL;
    if (zfetch_fetch(client, "data:text/plain,Hello%20C!", NULL, &resp) == ZFETCH_OK) {
        size_t len = 0;
        const uint8_t *body = zfetch_response_body(resp, &len);
        printf("status=%u body=%.*s\n", zfetch_response_status(resp), (int)len, body);
        zfetch_response_free(resp);
    }
    zfetch_client_free(client);
    return 0;
}
```

## Building & Testing

```bash
# Run all 5 conformance test layers (100% offline, includes local HTTP server & C-ABI test)
zig build test

# Build static & dynamic C-ABI libraries
zig build lib -Dlinkage=both -Doptimize=ReleaseFast

# Build unified release archive (9 static + 5 dynamic targets)
bash scripts/build-release.sh
```

## License

MIT — see [LICENSE](LICENSE).
