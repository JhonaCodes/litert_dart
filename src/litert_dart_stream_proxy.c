// Copyright (c) 2026 the litert_dart authors. MIT license, see LICENSE.
//
// Tiny helper library that sits between LiteRT-LM's streaming callback and a
// Dart `NativeCallable.listener`.
//
// LiteRT-LM calls the stream callback on one of its own threads, and the
// `LiteRtLmStreamChunk*` it passes is only valid for the duration of that call.
// A listener callback runs later on the Dart isolate, after the native call
// has returned, so it cannot read the chunk. This proxy reads the chunk on the
// LiteRT-LM thread, copies the strings, and forwards the copies to Dart, which
// frees them with litert_dart_stream_proxy_free_string.
//
// The proxy does not link against LiteRT-LM. Dart passes the addresses of the
// three `litert_lm_stream_chunk_*` accessors it needs, so the same build works
// with any LiteRT-LM C API 1.x library (ours, upstream's prebuilt one, or a
// local build).

#include <stdbool.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

#if defined(_WIN32)
#define LITERT_DART_EXPORT __declspec(dllexport)
#else
#define LITERT_DART_EXPORT __attribute__((visibility("default")))
#endif

// LiteRtLmStatusCode is an int-sized enum; 0 is kLiteRtLmStatusOk.
typedef int (*litert_dart_get_text_fn)(const void* chunk, const char** out);
typedef int (*litert_dart_is_final_fn)(const void* chunk, bool* out);
typedef int (*litert_dart_get_error_fn)(const void* chunk, const char** out);

// Receives heap copies of the chunk text and error (either may be NULL).
typedef void (*litert_dart_chunk_fn)(void* user_data, char* text,
                                     uint8_t is_final, char* error);

typedef struct {
  litert_dart_chunk_fn dart_callback;
  void* user_data;
  litert_dart_get_text_fn get_text;
  litert_dart_is_final_fn is_final;
  litert_dart_get_error_fn get_error;
} litert_dart_stream_proxy;

static char* litert_dart_strdup(const char* s) {
  if (s == NULL) return NULL;
  size_t n = strlen(s) + 1;
  char* copy = (char*)malloc(n);
  if (copy != NULL) memcpy(copy, s, n);
  return copy;
}

// Returns the ABI version of this helper. Bump on any signature change.
LITERT_DART_EXPORT int32_t litert_dart_stream_proxy_version(void) { return 1; }

LITERT_DART_EXPORT void* litert_dart_stream_proxy_create(
    litert_dart_chunk_fn dart_callback, void* user_data,
    litert_dart_get_text_fn get_text, litert_dart_is_final_fn is_final,
    litert_dart_get_error_fn get_error) {
  if (dart_callback == NULL || get_text == NULL || is_final == NULL ||
      get_error == NULL) {
    return NULL;
  }
  litert_dart_stream_proxy* proxy =
      (litert_dart_stream_proxy*)calloc(1, sizeof(litert_dart_stream_proxy));
  if (proxy == NULL) return NULL;
  proxy->dart_callback = dart_callback;
  proxy->user_data = user_data;
  proxy->get_text = get_text;
  proxy->is_final = is_final;
  proxy->get_error = get_error;
  return proxy;
}

// Matches LiteRtLmStreamCallback: void (*)(void*, const LiteRtLmStreamChunk*).
// Pass this function as the callback and the proxy as the callback data.
LITERT_DART_EXPORT void litert_dart_stream_proxy_callback(void* callback_data,
                                                          const void* chunk) {
  litert_dart_stream_proxy* proxy = (litert_dart_stream_proxy*)callback_data;
  if (proxy == NULL) return;
  // Copy everything out of the proxy first: once the final chunk reaches
  // Dart, Dart may destroy the proxy while this function is still returning.
  litert_dart_chunk_fn dart_callback = proxy->dart_callback;
  void* user_data = proxy->user_data;

  const char* text = NULL;
  const char* error = NULL;
  bool is_final = false;
  if (chunk == NULL) {
    dart_callback(user_data, NULL, 1,
                  litert_dart_strdup("INTERNAL: null stream chunk"));
    return;
  }
  if (proxy->get_text(chunk, &text) != 0) text = NULL;
  if (proxy->get_error(chunk, &error) != 0) error = NULL;
  if (proxy->is_final(chunk, &is_final) != 0) is_final = false;
  // Errors end the stream.
  if (error != NULL) is_final = true;
  dart_callback(user_data, litert_dart_strdup(text), is_final ? 1 : 0,
                litert_dart_strdup(error));
}

LITERT_DART_EXPORT void litert_dart_stream_proxy_destroy(void* proxy) {
  free(proxy);
}

LITERT_DART_EXPORT void litert_dart_stream_proxy_free_string(char* s) {
  free(s);
}
