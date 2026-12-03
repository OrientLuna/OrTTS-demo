#ifndef ORTTS_ENGINE_H
#define ORTTS_ENGINE_H
#include <stddef.h>
#include <stdint.h>
#if defined(_WIN32)
#define ORTTS_API __declspec(dllexport)
#else
#define ORTTS_API __attribute__((visibility("default")))
#endif
#ifdef __cplusplus
extern "C" {
#endif
#define ORTTS_ABI_VERSION 1u
typedef struct ortts_engine ortts_engine;
typedef struct ortts_audio ortts_audio;
typedef struct ortts_cancel_token ortts_cancel_token;
typedef enum ortts_status {
 ORTTS_OK=0, ORTTS_INVALID=1, ORTTS_RUNTIME_ERROR=2, ORTTS_BUSY=3, ORTTS_CANCELLED=4
} ortts_status;
typedef enum ortts_stop_reason {
 ORTTS_STOP_UNKNOWN=0,
 ORTTS_STOP_EOS=1,
 ORTTS_STOP_MAX_TOKENS=2,
 ORTTS_STOP_LOOP_STOP=3
} ortts_stop_reason;
typedef struct ortts_config {
 uint32_t struct_size;
 const char *asset_root; /* Installed native pack; caller verifies its download manifest. */
 const char *variant; /* P3 or P5. */
 const char *speaker_f32; /* Own-model 1024/2048 finite F32 values; NULL selects voices/female.f32. */
 const char *bridge_manifest_sha256; /* Trusted bridge/dequant manifest SHA (64 digits), not a self-computed trust root. */
 int32_t threads; /* 1..8. */
 int32_t streaming; /* 0 offline, 1 incremental PCM. Fixed for this engine. */
} ortts_config;
typedef struct ortts_request_v1 {
 uint32_t struct_size;
 const char *text; /* UTF-8, nonempty. */
 uint64_t seed;
 int32_t max_tokens; /* 1..513. */
} ortts_request_v1;
#define ORTTS_REQUEST_V1_SIZE ((uint32_t)sizeof(ortts_request_v1))
typedef struct ortts_request_v1_1 {
 uint32_t struct_size;
 const char *text; /* UTF-8, nonempty. */
 uint64_t seed;
 int32_t max_tokens; /* 1..513. */
 /* Additive v1.1 fields (struct_size == sizeof(ortts_request_v1_1)): */
 const char *speaker_f32; /* Optional per-request .f32 speaker path; NULL uses active engine speaker. */
 const float *speaker_vector; /* Optional per-request F32 speaker embedding; mutually exclusive with speaker_f32. */
 size_t speaker_dim; /* Element count (1024/2048) when speaker_vector is non-NULL; 0 otherwise. */
 float speed; /* Optional speech speed multiplier (0.0f = default 1.0f; valid 0.5f..=2.0f). Own model declares speed_control: false and ignores valid values. */
} ortts_request_v1_1;
#define ORTTS_REQUEST_V1_1_SIZE ((uint32_t)sizeof(ortts_request_v1_1))
typedef struct ortts_request_v1_2 {
 uint32_t struct_size;
 const char *text; /* UTF-8, nonempty. */
 uint64_t seed;
 int32_t max_tokens; /* 1..513. */
 /* Additive v1.1 fields (struct_size >= sizeof(ortts_request_v1_1)): */
 const char *speaker_f32; /* Optional per-request .f32 speaker path; NULL uses active engine speaker. */
 const float *speaker_vector; /* Optional per-request F32 speaker embedding; mutually exclusive with speaker_f32. */
 size_t speaker_dim; /* Element count (1024/2048) when speaker_vector is non-NULL; 0 otherwise. */
 float speed; /* Optional speech speed multiplier (0.0f = default 1.0f; valid 0.5f..=2.0f). Own model declares speed_control: false and ignores valid values. */
 /* Additive v1.2 fields (struct_size >= sizeof(ortts_request_v1_2)): */
 const char *language; /* Optional language override ("Chinese", "English", "Japanese", "Korean", ..., or "auto"); NULL/empty/"auto" routes via Unicode script. */
} ortts_request_v1_2;
#define ORTTS_REQUEST_V1_2_SIZE ((uint32_t)sizeof(ortts_request_v1_2))
typedef struct ortts_request {
 uint32_t struct_size;
 const char *text; /* UTF-8, nonempty. */
 uint64_t seed;
 int32_t max_tokens; /* 1..513. */
 /* Additive v1.1 fields (struct_size >= sizeof(ortts_request_v1_1)): */
 const char *speaker_f32; /* Optional per-request .f32 speaker path; NULL uses active engine speaker. */
 const float *speaker_vector; /* Optional per-request F32 speaker embedding; mutually exclusive with speaker_f32. */
 size_t speaker_dim; /* Element count (1024/2048) when speaker_vector is non-NULL; 0 otherwise. */
 float speed; /* Optional speech speed multiplier (0.0f = default 1.0f; valid 0.5f..=2.0f). Own model declares speed_control: false and ignores valid values. */
 /* Additive v1.2 fields (struct_size >= sizeof(ortts_request_v1_2)): */
 const char *language; /* Optional language override ("Chinese", "English", "Japanese", "Korean", ..., or "auto"); NULL/empty/"auto" routes via Unicode script. */
 /* Additive v1.3 fields (struct_size == sizeof(ortts_request)): */
 const float *reference_pcm; /* Optional per-request interleaved F32 reference audio for voice cloning; mutually exclusive with speaker_f32/speaker_vector. */
 size_t reference_frames; /* Frame count when reference_pcm is non-NULL; 0 otherwise. */
 int32_t reference_sample_rate; /* Reference sample rate in Hz (8000..=192000). */
 int32_t reference_channels; /* Reference channel count (1 or 2). */
 const char *save_speaker_f32; /* Optional output .f32 path to export the cloned speaker vector when reference_pcm != NULL. */
} ortts_request;
typedef struct ortts_metrics {
 double api_ms; /* Includes client callback time. */
 double callback_ms;
 double generation_ms; /* API minus callbacks; not isolated kernel time. */
 double first_pcm_ms; /* -1 if not observed; ready at callback, not audible onset. */
 size_t chunks;
} ortts_metrics;
typedef struct ortts_exec_policy {
 uint32_t struct_size;
 uint32_t timeout_ms; /* 0 = non-blocking try_lock; 1..30000 = max wait in ms for handle lock. */
 int32_t supersede;   /* 0 = wait only; 1 = cancel active op on this handle and wait (500ms default if timeout_ms==0). */
} ortts_exec_policy;
/* Called synchronously on the synthesize thread. PCM is borrowed for this call.
 * Copy/enqueue quickly. Return nonzero to cancel. Never unwind/reenter/free here.
 * No playback, filesystem writes or network operations are performed by the API. */
typedef int (*ortts_pcm_callback)(void *user, const float *pcm, size_t samples, int32_t sample_rate);
ORTTS_API uint32_t ortts_abi_version(void);
ORTTS_API const char *ortts_last_error(void); /* Borrowed, thread-local. */
ORTTS_API ortts_status ortts_engine_create(const ortts_config*, ortts_engine**);
/* Additive capability version for incremental features (4: v1.4 lenient non-EOS tail fade-out + audio stop reason; 3: v1.3 voice cloning + .f32 export; 2: v1.2 language routing + c0 plateau guard; 1: v1.1 per-request speaker switching & speed). */
ORTTS_API uint32_t ortts_engine_feature_version(void);
ORTTS_API size_t ortts_engine_speaker_dimension(const ortts_engine*);
/* Lightweight hot speaker switching without reloading weights (uses ExecPolicy handle lock).
 * Passing NULL speaker_f32 resets to default voices/female.f32 under asset_root. */
ORTTS_API ortts_status ortts_engine_set_speaker(ortts_engine*, const char *speaker_f32);
ORTTS_API ortts_status ortts_engine_set_speaker_ex(ortts_engine*, const char *speaker_f32, const ortts_exec_policy*);
ORTTS_API ortts_status ortts_engine_set_speaker_vector(ortts_engine*, const float *vector, size_t dim);
ORTTS_API ortts_status ortts_engine_set_speaker_vector_ex(ortts_engine*, const float *vector, size_t dim, const ortts_exec_policy*);
/* Extract speaker embedding or clone a voice from reference PCM / WAV and optionally save as custom .f32 + activate on the handle. */
ORTTS_API ortts_status ortts_engine_extract_speaker_vector(ortts_engine*, const float *pcm, size_t frames, int32_t sample_rate, int32_t channels, float *out_vector, size_t dim);
ORTTS_API ortts_status ortts_engine_extract_speaker_vector_ex(ortts_engine*, const float *pcm, size_t frames, int32_t sample_rate, int32_t channels, float *out_vector, size_t dim, const ortts_exec_policy*);
ORTTS_API ortts_status ortts_engine_clone_speaker(ortts_engine*, const float *pcm, size_t frames, int32_t sample_rate, int32_t channels, const char *out_speaker_f32, int32_t activate);
ORTTS_API ortts_status ortts_engine_clone_speaker_ex(ortts_engine*, const float *pcm, size_t frames, int32_t sample_rate, int32_t channels, const char *out_speaker_f32, int32_t activate, const ortts_exec_policy*);
ORTTS_API ortts_status ortts_engine_clone_speaker_wav(ortts_engine*, const char *wav_path, const char *out_speaker_f32, int32_t activate);
ORTTS_API ortts_status ortts_engine_clone_speaker_wav_ex(ortts_engine*, const char *wav_path, const char *out_speaker_f32, int32_t activate, const ortts_exec_policy*);
/* Additive capability: 1 means cooperative Qwen CPU graph/step cancellation.
 * 0 retains legacy compute-then-discard behavior. ABI1 structs are unchanged. */
ORTTS_API uint32_t ortts_cooperative_cancel_version(void);
/* Sticky token for synchronous creation. Caller owns it until create returns;
 * request is thread-safe. Never free concurrently with request/create. */
ORTTS_API ortts_cancel_token *ortts_cancel_token_create(void);
ORTTS_API void ortts_cancel_token_request(ortts_cancel_token*);
ORTTS_API void ortts_cancel_token_free(ortts_cancel_token*);
ORTTS_API ortts_status ortts_engine_create_cancellable(const ortts_config*, ortts_cancel_token*, ortts_engine**);
ORTTS_API ortts_status ortts_engine_synthesize(ortts_engine*, const ortts_request*, ortts_pcm_callback, void*, ortts_audio**);
/* Per-operation sticky cancellation, including before execution starts. Use a
 * fresh token for every invocation; do not reset/reuse or free it while in use.
 * Older libraries may lack this additive symbol. The execution gate is unchanged. */
ORTTS_API ortts_status ortts_engine_synthesize_cancellable(ortts_engine*, const ortts_request*, ortts_cancel_token*, ortts_pcm_callback, void*, ortts_audio**);
ORTTS_API ortts_status ortts_engine_synthesize_ex(ortts_engine*, const ortts_request*, const ortts_exec_policy*, ortts_cancel_token*, ortts_pcm_callback, void*, ortts_audio**);
/* Thread-safe while handle is alive. Cooperative builds stop at CPU graph/step
 * checkpoints; a running kernel or blocking read may still need to return.
 * Legacy builds may only discard the result after offline compute returns.
 * Cancellation resets request state, keeping loaded weights/session resident.
 * Calling cancel while idle has no effect. */
ORTTS_API void ortts_engine_cancel(ortts_engine*);
/* Do not free a handle concurrently with synthesis/cancel. */
ORTTS_API void ortts_engine_free(ortts_engine*);
ORTTS_API const float *ortts_audio_samples(const ortts_audio*);
ORTTS_API size_t ortts_audio_sample_count(const ortts_audio*);
ORTTS_API int32_t ortts_audio_sample_rate(const ortts_audio*);
ORTTS_API ortts_status ortts_audio_metrics(const ortts_audio*, ortts_metrics*);
ORTTS_API ortts_stop_reason ortts_audio_stop_reason(const ortts_audio*);
ORTTS_API int32_t ortts_audio_reached_eos(const ortts_audio*);
ORTTS_API void ortts_audio_free(ortts_audio*);
#ifdef __cplusplus
}
#endif
#endif
