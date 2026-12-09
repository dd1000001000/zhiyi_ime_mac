/* Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
 *
 * Stand-ins for libonnxruntime.dylib that the engine must refuse (load_onnx_runtime,
 * engine/src/laya/reranker.h), built by CMakeLists.txt here as <build>/.../<mode>/libonnxruntime.dylib,
 * one per FAKE_ORT_MODE:
 *   1  a library that is not ONNX Runtime: no OrtGetApiBase
 *   2  OrtGetApiBase gives nothing (NULL)
 *   3  an older ONNX Runtime: GetApi gives NULL for every version above 1, its version "1.1.0-fake"
 *   4  a counting one (accepted, never used for a model): every OrtGetApiBase call is counted
 *      (fake_onnxruntime_calls) and takes 50 ms, so that calls from threads that race overlap;
 *      GetApi gives a non-NULL pointer for every version (nothing may call through it)
 * Its own declarations (no ONNX Runtime header): only the layout of OrtApiBase matters, two
 * function pointers, GetApi(uint32_t) and GetVersionString(). */
#include <stddef.h>
#include <stdint.h>
#if FAKE_ORT_MODE == 4
#include <stdatomic.h>
#include <unistd.h>
#endif

#define EXPORT __attribute__((visibility("default")))

EXPORT int fake_onnxruntime_marker = FAKE_ORT_MODE;

#if FAKE_ORT_MODE == 2 || FAKE_ORT_MODE == 3 || FAKE_ORT_MODE == 4
typedef struct {
    const void* (*GetApi)(uint32_t version);
    const char* (*GetVersionString)(void);
} FakeApiBase;

static const int fake_api_v1 = 1;

#if FAKE_ORT_MODE == 4
static const void* fake_get_api(uint32_t version) { (void)version; return (const void*)&fake_api_v1; }
static const char* fake_version(void) { return "1.24.4-counting-fake"; }
static atomic_int fake_calls;
EXPORT int fake_onnxruntime_calls(void) { return atomic_load(&fake_calls); }
#else
static const void* fake_get_api(uint32_t version) { return version <= 1 ? (const void*)&fake_api_v1 : NULL; }
static const char* fake_version(void) { return "1.1.0-fake"; }
#endif
static const FakeApiBase fake_base = {fake_get_api, fake_version};

EXPORT const FakeApiBase* OrtGetApiBase(void) {
#if FAKE_ORT_MODE == 2
    return NULL;
#elif FAKE_ORT_MODE == 4
    atomic_fetch_add(&fake_calls, 1);
    usleep(50000);
    return &fake_base;
#else
    return &fake_base;
#endif
}
#endif
