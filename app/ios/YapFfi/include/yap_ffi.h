#ifndef YAP_FFI_H
#define YAP_FFI_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/**
 * Execute one request against yap-core and return a heap-allocated response buffer.
 * The caller must release the returned buffer with yap_free(ptr, out_len).
 */
uint8_t *yap_call(const uint8_t *req, size_t len, size_t *out_len);

/**
 * Release a response buffer previously returned by yap_call.
 */
void yap_free(uint8_t *ptr, size_t len);

#ifdef __cplusplus
}
#endif

#endif /* YAP_FFI_H */
