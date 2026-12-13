#include "zfetch.h"
#include <assert.h>
#include <stdio.h>
#include <string.h>

int main(void) {
    assert(zfetch_abi_version() == 1);
    const char *ver = zfetch_version();
    assert(ver != NULL && strlen(ver) > 0);
    printf("z-fetch C-ABI v%u (%s)\n", zfetch_abi_version(), ver);

    /* 1. Headers CRUD + getSetCookie */
    zfetch_headers_t *hdrs = zfetch_headers_new();
    assert(hdrs != NULL);
    assert(zfetch_headers_set(hdrs, "Content-Type", "application/json") == ZFETCH_OK);
    assert(zfetch_headers_append(hdrs, "X-Multi", "a") == ZFETCH_OK);
    assert(zfetch_headers_append(hdrs, "X-Multi", "b") == ZFETCH_OK);
    assert(zfetch_headers_get(hdrs, "content-type") != NULL);
    assert(strcmp(zfetch_headers_get(hdrs, "content-type"), "application/json") == 0);
    assert(strcmp(zfetch_headers_get(hdrs, "x-multi"), "a, b") == 0);
    assert(zfetch_headers_set(hdrs, "X-Bad", "a\r\nb") == ZFETCH_ERR_INVALID_HEADER);
    zfetch_headers_free(hdrs);

    /* 2. Client + offline data: URL fetch */
    zfetch_client_t *client = zfetch_client_new();
    assert(client != NULL);

    zfetch_response_t *resp = NULL;
    zfetch_error_t err = zfetch_fetch(
        client,
        "data:application/json;base64,eyJ6ZmV0Y2giOnRydWV9",
        NULL,
        &resp
    );
    assert(err == ZFETCH_OK);
    assert(resp != NULL);
    assert(zfetch_response_status(resp) == 200);
    assert(zfetch_response_ok(resp) == 1);
    assert(zfetch_response_redirected(resp) == 0);

    size_t body_len = 0;
    const uint8_t *body = zfetch_response_body(resp, &body_len);
    assert(body != NULL);
    assert(body_len == 15);
    assert(memcmp(body, "{\"zfetch\":true}", 15) == 0);

    const char *ct = zfetch_response_header_get(resp, "content-type");
    assert(ct != NULL && strcmp(ct, "application/json") == 0);

    zfetch_response_free(resp);

    /* 3. Forbidden method rejected via C-ABI */
    zfetch_request_init_t init = {0};
    init.method = "TRACE";
    resp = NULL;
    err = zfetch_fetch(client, "data:text/plain,hi", &init, &resp);
    assert(err == ZFETCH_ERR_FORBIDDEN_METHOD);
    assert(resp == NULL);

    zfetch_client_free(client);
    printf("z-fetch C-ABI assertions OK!\n");
    return 0;
}
