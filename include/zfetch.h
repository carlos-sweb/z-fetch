/*
 * z-fetch — Pure-Zig WHATWG Fetch Standard C-ABI v1
 * Zero C dependencies (native HTTP/1.1 + TLS 1.2/1.3 + gzip/deflate/zstd + SRI + data: URLs).
 * License: MIT
 */

#ifndef ZFETCH_H
#define ZFETCH_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct zfetch_client_t zfetch_client_t;
typedef struct zfetch_headers_t zfetch_headers_t;
typedef struct zfetch_response_t zfetch_response_t;

typedef enum zfetch_error_t {
    ZFETCH_OK = 0,
    ZFETCH_ERR_INVALID_URL = -1,
    ZFETCH_ERR_UNSUPPORTED_SCHEME = -2,
    ZFETCH_ERR_FORBIDDEN_METHOD = -3,
    ZFETCH_ERR_INVALID_METHOD = -4,
    ZFETCH_ERR_INVALID_HEADER = -5,
    ZFETCH_ERR_IMMUTABLE_HEADERS = -6,
    ZFETCH_ERR_BODY_USED = -7,
    ZFETCH_ERR_BODY_NOT_ALLOWED = -8,
    ZFETCH_ERR_TOO_MANY_REDIRECTS = -9,
    ZFETCH_ERR_REDIRECT_ERROR = -10,
    ZFETCH_ERR_INTEGRITY_MISMATCH = -11,
    ZFETCH_ERR_BODY_TOO_LARGE = -12,
    ZFETCH_ERR_ABORTED = -13,
    ZFETCH_ERR_TIMEOUT = -14,
    ZFETCH_ERR_NETWORK = -15,
    ZFETCH_ERR_TLS = -16,
    ZFETCH_ERR_DECOMPRESSION = -17,
    ZFETCH_ERR_INVALID_DATA_URL = -18,
    ZFETCH_ERR_INVALID_ARG = -19,
    ZFETCH_ERR_OOM = -20
} zfetch_error_t;

typedef enum zfetch_redirect_t {
    ZFETCH_REDIRECT_FOLLOW = 0,
    ZFETCH_REDIRECT_MANUAL = 1,
    ZFETCH_REDIRECT_ERROR = 2
} zfetch_redirect_t;

typedef struct zfetch_request_init_t {
    const char *method;            /* NULL defaults to "GET" */
    const zfetch_headers_t *headers; /* NULL for no extra headers */
    const uint8_t *body;           /* NULL for no body */
    size_t body_len;
    uint8_t redirect;              /* zfetch_redirect_t (0=follow, 1=manual, 2=error) */
    const char *integrity;         /* NULL or SRI string ("sha256-...") */
    uint32_t timeout_ms;           /* 0 defaults to 30000 ms */
    size_t max_body_bytes;         /* 0 defaults to 64 MiB */
} zfetch_request_init_t;

/* Version & ABI */
uint32_t zfetch_abi_version(void);
const char *zfetch_version(void);

/* Client lifecycle */
zfetch_client_t *zfetch_client_new(void);
void zfetch_client_free(zfetch_client_t *client);

/* Headers API */
zfetch_headers_t *zfetch_headers_new(void);
void zfetch_headers_free(zfetch_headers_t *headers);
zfetch_error_t zfetch_headers_set(zfetch_headers_t *headers, const char *name, const char *value);
zfetch_error_t zfetch_headers_append(zfetch_headers_t *headers, const char *name, const char *value);
zfetch_error_t zfetch_headers_delete(zfetch_headers_t *headers, const char *name);
int zfetch_headers_has(const zfetch_headers_t *headers, const char *name);
const char *zfetch_headers_get(zfetch_headers_t *headers, const char *name);
size_t zfetch_headers_count(const zfetch_headers_t *headers);

/* Fetch execution */
zfetch_error_t zfetch_fetch(
    zfetch_client_t *client,
    const char *url,
    const zfetch_request_init_t *init,
    zfetch_response_t **out_response
);

/* Response inspection */
void zfetch_response_free(zfetch_response_t *response);
uint16_t zfetch_response_status(const zfetch_response_t *response);
int zfetch_response_ok(const zfetch_response_t *response);
int zfetch_response_redirected(const zfetch_response_t *response);
const char *zfetch_response_url(zfetch_response_t *response);
const uint8_t *zfetch_response_body(const zfetch_response_t *response, size_t *out_len);
const char *zfetch_response_header_get(zfetch_response_t *response, const char *name);
size_t zfetch_response_set_cookie_count(const zfetch_response_t *response);
const char *zfetch_response_set_cookie_at(zfetch_response_t *response, size_t index);

#ifdef __cplusplus
}
#endif

#endif /* ZFETCH_H */
