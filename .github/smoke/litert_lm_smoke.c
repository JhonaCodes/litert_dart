// Smoke test for a LiteRT-LM C API library and the litert_dart stream proxy.
//
//   litert_lm_smoke <litert-lm library> <stream proxy library> [model]
//
// Loads both libraries the way the Dart bindings do (by path, through the
// system loader), resolves the C API functions litert_dart uses, checks the
// C API version and makes the engine reject a missing model. With a model, it
// also streams a short answer through the stream proxy on the CPU backend.
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#if defined(_WIN32)
#include <windows.h>
typedef HMODULE lib_t;
static lib_t open_lib(const char* path) { return LoadLibraryA(path); }
static void* sym(lib_t lib, const char* name) {
  return (void*)GetProcAddress(lib, name);
}
#define sleep_ms(ms) Sleep(ms)
#else
#include <dlfcn.h>
#include <unistd.h>
typedef void* lib_t;
static lib_t open_lib(const char* path) {
  lib_t lib = dlopen(path, RTLD_NOW | RTLD_LOCAL);
  if (lib == NULL) fprintf(stderr, "dlopen: %s\n", dlerror());
  return lib;
}
static void* sym(lib_t lib, const char* name) { return dlsym(lib, name); }
#define sleep_ms(ms) usleep((ms) * 1000)
#endif

static int failures = 0;
#define CHECK(cond, ...)                \
  do {                                  \
    if (!(cond)) {                      \
      fprintf(stderr, "FAIL: " __VA_ARGS__); \
      fprintf(stderr, "\n");            \
      failures++;                       \
    }                                   \
  } while (0)

// The C API functions lib/src/client/litert_lm_client.dart calls.
static const char* kRequired[] = {
    "litert_lm_get_api_version",
    "litert_lm_get_last_error_message",
    "litert_lm_set_min_log_level",
    "litert_lm_engine_settings_create",
    "litert_lm_engine_settings_delete",
    "litert_lm_engine_settings_set_max_num_tokens",
    "litert_lm_engine_settings_enable_benchmark",
    "litert_lm_engine_settings_set_cache_dir",
    "litert_lm_engine_settings_set_max_num_images",
    "litert_lm_engine_settings_set_enable_speculative_decoding",
    "litert_lm_engine_settings_set_litert_dispatch_lib_dir",
    "litert_lm_engine_create",
    "litert_lm_engine_delete",
    "litert_lm_session_config_create",
    "litert_lm_session_config_delete",
    "litert_lm_session_config_set_max_output_tokens",
    "litert_lm_session_config_set_sampler_params",
    "litert_lm_sampler_params_create",
    "litert_lm_sampler_params_delete",
    "litert_lm_sampler_params_set_top_k",
    "litert_lm_sampler_params_set_top_p",
    "litert_lm_sampler_params_set_temperature",
    "litert_lm_sampler_params_set_seed",
    "litert_lm_conversation_config_create",
    "litert_lm_conversation_config_delete",
    "litert_lm_conversation_config_set_session_config",
    "litert_lm_conversation_config_set_system_message",
    "litert_lm_conversation_config_set_tools",
    "litert_lm_conversation_config_set_messages",
    "litert_lm_conversation_config_set_enable_constrained_decoding",
    "litert_lm_conversation_create",
    "litert_lm_conversation_delete",
    "litert_lm_conversation_optional_args_create",
    "litert_lm_conversation_optional_args_delete",
    "litert_lm_conversation_send_message",
    "litert_lm_conversation_send_message_stream",
    "litert_lm_conversation_cancel_process",
    "litert_lm_conversation_get_benchmark_info",
    "litert_lm_json_response_get_string",
    "litert_lm_json_response_delete",
    "litert_lm_stream_chunk_get_text",
    "litert_lm_stream_chunk_is_final",
    "litert_lm_stream_chunk_get_error",
    "litert_lm_benchmark_info_delete",
    "litert_lm_benchmark_info_get_num_prefill_turns",
    "litert_lm_benchmark_info_get_num_decode_turns",
    "litert_lm_benchmark_info_get_prefill_token_count_at",
    "litert_lm_benchmark_info_get_decode_token_count_at",
    "litert_lm_benchmark_info_get_decode_tokens_per_sec_at",
    "litert_lm_benchmark_info_get_time_to_first_token",
    "litert_lm_benchmark_info_get_total_init_time_in_second",
};

typedef int (*get_api_version_fn)(int*, int*, int*);
typedef const char* (*last_error_fn)(void);
typedef int (*set_min_log_level_fn)(int);
typedef int (*settings_create_fn)(const char*, const char*, const char*,
                                  const char*, void**);
typedef int (*settings_set_int_fn)(void*, int);
typedef void (*delete_fn)(void*);
typedef int (*engine_create_fn)(const void*, void**);
typedef int (*create_fn)(void**);
typedef int (*conversation_create_fn)(void*, void*, void**);
typedef int (*send_stream_fn)(void*, const char*, const char*, const void*,
                              void (*)(void*, const void*), void*);
typedef int (*proxy_version_fn)(void);
typedef void (*chunk_cb)(void*, char*, uint8_t, char*);
typedef void* (*proxy_create_fn)(chunk_cb, void*, void*, void*, void*);
typedef void (*proxy_callback_fn)(void*, const void*);

static volatile int g_done = 0;
static volatile int g_chunks = 0;
static volatile int g_error = 0;
static void (*g_free_string)(char*) = NULL;

static void on_chunk(void* user, char* text, uint8_t is_final, char* error) {
  (void)user;
  if (text != NULL) {
    printf("chunk: %s\n", text);
    g_chunks++;
    g_free_string(text);
  }
  if (error != NULL) {
    fprintf(stderr, "stream error: %s\n", error);
    g_error = 1;
    g_free_string(error);
  }
  if (is_final) g_done = 1;
}

int main(int argc, char** argv) {
  if (argc < 3) {
    fprintf(stderr, "usage: %s <litert-lm library> <proxy library> [model]\n",
            argv[0]);
    return 2;
  }
  lib_t lm = open_lib(argv[1]);
  lib_t proxy_lib = open_lib(argv[2]);
  if (lm == NULL || proxy_lib == NULL) {
    fprintf(stderr, "FAIL: could not load the libraries\n");
    return 1;
  }
  for (size_t i = 0; i < sizeof(kRequired) / sizeof(kRequired[0]); i++) {
    CHECK(sym(lm, kRequired[i]) != NULL, "missing symbol %s", kRequired[i]);
  }
  if (failures) return 1;

  int major = -1, minor = -1, patch = -1;
  int status = ((get_api_version_fn)sym(lm, "litert_lm_get_api_version"))(
      &major, &minor, &patch);
  printf("LiteRT-LM C API %d.%d.%d\n", major, minor, patch);
  CHECK(status == 0 && major == 1 && minor >= 1, "unexpected C API version");
  ((set_min_log_level_fn)sym(lm, "litert_lm_set_min_log_level"))(1);

  proxy_version_fn proxy_version =
      (proxy_version_fn)sym(proxy_lib, "litert_dart_stream_proxy_version");
  CHECK(proxy_version != NULL && proxy_version() == 1, "stream proxy version");
  g_free_string = (void (*)(char*))sym(proxy_lib,
                                        "litert_dart_stream_proxy_free_string");
  CHECK(g_free_string != NULL, "missing litert_dart_stream_proxy_free_string");
  if (failures) return 1;

  settings_create_fn settings_create =
      (settings_create_fn)sym(lm, "litert_lm_engine_settings_create");
  engine_create_fn engine_create =
      (engine_create_fn)sym(lm, "litert_lm_engine_create");
  last_error_fn last_error =
      (last_error_fn)sym(lm, "litert_lm_get_last_error_message");
  delete_fn settings_delete =
      (delete_fn)sym(lm, "litert_lm_engine_settings_delete");

  // A missing model must fail cleanly, not crash.
  void* settings = NULL;
  status = settings_create("does-not-exist.litertlm", "cpu", NULL, NULL,
                           &settings);
  CHECK(status == 0 && settings != NULL, "engine_settings_create: %d", status);
  void* engine = NULL;
  status = engine_create(settings, &engine);
  printf("engine_create(missing model) = %d (%s)\n", status,
         last_error() ? last_error() : "");
  CHECK(status != 0 && engine == NULL, "missing model was accepted");
  settings_delete(settings);

  if (argc < 4) {
    printf(failures ? "FAILED\n" : "OK (no model given)\n");
    return failures ? 1 : 0;
  }

  // Short generation through the stream proxy.
  status = settings_create(argv[3], "cpu", NULL, NULL, &settings);
  CHECK(status == 0, "engine_settings_create(model): %d", status);
  ((settings_set_int_fn)sym(lm, "litert_lm_engine_settings_set_max_num_tokens"))(
      settings, 512);
  status = engine_create(settings, &engine);
  settings_delete(settings);
  CHECK(status == 0 && engine != NULL, "engine_create(model): %d (%s)", status,
        last_error() ? last_error() : "");
  if (failures) return 1;

  void* session_config = NULL;
  ((create_fn)sym(lm, "litert_lm_session_config_create"))(&session_config);
  ((settings_set_int_fn)sym(lm, "litert_lm_session_config_set_max_output_tokens"))(
      session_config, 8);
  void* conv_config = NULL;
  ((create_fn)sym(lm, "litert_lm_conversation_config_create"))(&conv_config);
  ((int (*)(void*, const void*))sym(
      lm, "litert_lm_conversation_config_set_session_config"))(conv_config,
                                                               session_config);
  void* conversation = NULL;
  status = ((conversation_create_fn)sym(lm, "litert_lm_conversation_create"))(
      engine, conv_config, &conversation);
  CHECK(status == 0 && conversation != NULL, "conversation_create: %d (%s)",
        status, last_error() ? last_error() : "");
  if (failures) return 1;

  void* proxy = ((proxy_create_fn)sym(
      proxy_lib, "litert_dart_stream_proxy_create"))(
      on_chunk, NULL, sym(lm, "litert_lm_stream_chunk_get_text"),
      sym(lm, "litert_lm_stream_chunk_is_final"),
      sym(lm, "litert_lm_stream_chunk_get_error"));
  CHECK(proxy != NULL, "stream proxy create");
  void* args = NULL;
  ((create_fn)sym(lm, "litert_lm_conversation_optional_args_create"))(&args);
  status = ((send_stream_fn)sym(
      lm, "litert_lm_conversation_send_message_stream"))(
      conversation,
      "{\"role\":\"user\",\"content\":[{\"type\":\"text\",\"text\":\"Hello\"}]}",
      NULL, args,
      (proxy_callback_fn)sym(proxy_lib, "litert_dart_stream_proxy_callback"),
      proxy);
  CHECK(status == 0, "send_message_stream: %d (%s)", status,
        last_error() ? last_error() : "");
  for (int i = 0; i < 1200 && !g_done && status == 0; i++) sleep_ms(100);
  CHECK(g_done, "stream did not finish");
  CHECK(!g_error, "stream reported an error");
  CHECK(g_chunks > 0, "no chunks");
  printf("streamed %d chunks\n", g_chunks);

  ((delete_fn)sym(lm, "litert_lm_conversation_optional_args_delete"))(args);
  ((delete_fn)sym(proxy_lib, "litert_dart_stream_proxy_destroy"))(proxy);
  ((delete_fn)sym(lm, "litert_lm_conversation_delete"))(conversation);
  ((delete_fn)sym(lm, "litert_lm_conversation_config_delete"))(conv_config);
  ((delete_fn)sym(lm, "litert_lm_session_config_delete"))(session_config);
  ((delete_fn)sym(lm, "litert_lm_engine_delete"))(engine);
  printf(failures ? "FAILED\n" : "OK\n");
  return failures ? 1 : 0;
}
