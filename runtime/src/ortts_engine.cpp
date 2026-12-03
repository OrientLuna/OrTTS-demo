#include "ortts_engine.h"
#include "runtime_internal.h"
#include "audiocpp.h"
#include "inference_defaults.h"
#include "language_routing.h"
#include "model_pack.h"
#include "ptq_lazy_policy.h"
#include <algorithm>
#include <atomic>
#include <chrono>
#include <cmath>
#include <cstdint>
#include <cstdlib>
#include <cstring>
#include <filesystem>
#include <fstream>
#include <memory>
#include <mutex>
#include <stdexcept>
#include <string>
#include <utility>
#include <vector>
#ifndef ORTTS_WITH_COOPERATIVE_CANCEL
#define ORTTS_WITH_COOPERATIVE_CANCEL 0
#endif
#ifndef ORTTS_WITH_P3_FOUR_ROUND
#define ORTTS_WITH_P3_FOUR_ROUND 0
#endif
#if defined(__has_include)
#if __has_include("ortts_speaker_switch_support.h")
#include "ortts_speaker_switch_support.h"
#endif
#endif
#ifndef ORTTS_AUDIOCPP_PER_REQUEST_SPEAKER
#define ORTTS_AUDIOCPP_PER_REQUEST_SPEAKER 0
#endif
#ifndef ORTTS_AUDIOCPP_C0_GUARD
#define ORTTS_AUDIOCPP_C0_GUARD 0
#endif
#if ORTTS_AUDIOCPP_C0_GUARD
extern "C" const char* ortts_lc_stop_reason(void);
#endif
#if ORTTS_WITH_COOPERATIVE_CANCEL
#include "engine/framework/core/ortts_cancellation.h"
#endif

namespace ortts::detail {
thread_local std::string error;
std::mutex execution_gate;
}

namespace {
#if ORTTS_WITH_COOPERATIVE_CANCEL
using CancelScope = engine::core::ortts_cancel::Scope;
#else
struct CancelScope { explicit CancelScope(const std::atomic<bool>*, const std::atomic<bool>* = nullptr) {} };
#endif
void cancellation_checkpoint(const ortts_cancel_token* token) {
 if(token && token->cancelled.load())throw std::runtime_error("Engine loading cancelled");
}
using Clock = std::chrono::steady_clock;
using ortts::detail::error;
using ortts::detail::execution_gate;
double elapsed(Clock::time_point start) {
 return std::chrono::duration<double,std::milli>(Clock::now()-start).count();
}
void check(audiocpp_status s) {
 if(s!=AUDIOCPP_OK) throw std::runtime_error(audiocpp_last_error());
}
std::string child(const std::string& root,const char* path) {
 return (std::filesystem::path(root)/path).string();
}
std::string encode_speaker_vector_hex(const float* vec, size_t dim, size_t expected_dim) {
 if (!vec || dim != expected_dim || (expected_dim != 1024 && expected_dim != 2048)) {
  throw std::invalid_argument("Speaker vector must match own model dimensions");
 }
 double energy = 0.0;
 for (size_t i = 0; i < dim; ++i) {
  if (!std::isfinite(vec[i])) throw std::invalid_argument("Nonfinite speaker vector");
  energy += double(vec[i]) * double(vec[i]);
 }
 if (!(energy > 0.0)) throw std::invalid_argument("Speaker vector cannot be zero");
 static constexpr char kHex[] = "0123456789abcdef";
 const uint8_t* bytes = reinterpret_cast<const uint8_t*>(vec);
 std::string out(dim * sizeof(float) * 2, '\0');
 for (size_t i = 0; i < dim * sizeof(float); ++i) {
  out[2 * i] = kHex[(bytes[i] >> 4) & 0xf];
  out[2 * i + 1] = kHex[bytes[i] & 0xf];
 }
 return out;
}
void validate_request_speed(float speed) {
 if (speed == 0.0f) return;
 if (!std::isfinite(speed) || speed < 0.5f || speed > 2.0f) {
  throw std::invalid_argument("Speech speed must be finite within 0.5..=2.0 (or 0 for default)");
 }
}
struct DecodedRefWav {
 std::vector<float> pcm;
 int32_t sample_rate = 0;
 int32_t channels = 0;
};
DecodedRefWav load_reference_wav(const std::string& path) {
 namespace fs = std::filesystem;
 if (path.empty() || !fs::is_regular_file(path)) {
  throw std::invalid_argument("Reference WAV file not found");
 }
 const auto bytes_len = fs::file_size(path);
 if (bytes_len < 44 || bytes_len > 64ull * 1024ull * 1024ull) {
  throw std::invalid_argument("Reference WAV must be 44 B..=64 MiB");
 }
 std::ifstream f(path, std::ios::binary);
 std::vector<uint8_t> b((std::istreambuf_iterator<char>(f)), {});
 if (b.size() < 44 || std::memcmp(b.data(), "RIFF", 4) != 0 || std::memcmp(b.data() + 8, "WAVE", 4) != 0) {
  throw std::invalid_argument("Reference audio must be RIFF WAVE");
 }
 auto u16 = [&](size_t p) -> uint16_t {
  if (p + 2 > b.size()) throw std::invalid_argument("Truncated WAV header");
  return uint16_t(b[p]) | (uint16_t(b[p + 1]) << 8);
 };
 auto u32 = [&](size_t p) -> uint32_t {
  return uint32_t(u16(p)) | (uint32_t(u16(p + 2)) << 16);
 };
 uint16_t fmt = 0, bits = 0;
 int32_t rate = 0, ch = 0;
 size_t data_off = 0, data_bytes = 0;
 for (size_t p = 12; p + 8 <= b.size();) {
  uint32_t sz = u32(p + 4);
  size_t start = p + 8;
  if (sz > b.size() - start) throw std::invalid_argument("Truncated WAV chunk");
  if (std::memcmp(b.data() + p, "fmt ", 4) == 0) {
   if (sz < 16) throw std::invalid_argument("Invalid WAV fmt chunk");
   fmt = u16(start);
   ch = int32_t(u16(start + 2));
   rate = int32_t(u32(start + 4));
   bits = u16(start + 14);
   if (fmt == 0xFFFEu && sz >= 40) {
    fmt = u16(start + 24);
   }
  } else if (std::memcmp(b.data() + p, "data", 4) == 0) {
   data_off = start;
   data_bytes = sz;
  }
  p = start + sz + (sz & 1u);
 }
 if (rate < 8000 || rate > 192000 || ch < 1 || ch > 2 || data_bytes == 0) {
  throw std::invalid_argument("Unsupported reference WAV format");
 }
 const bool pcm_ok = (fmt == 1 && (bits == 16 || bits == 24 || bits == 32));
 const bool f32_ok = (fmt == 3 && bits == 32);
 if (!pcm_ok && !f32_ok) {
  throw std::invalid_argument("Reference WAV must be PCM16/24/32 or IEEE Float32");
 }
 const size_t bps = size_t(bits / 8);
 if (data_bytes % (bps * size_t(ch)) != 0) {
  throw std::invalid_argument("Misaligned reference WAV data size");
 }
 const size_t total_samples = data_bytes / bps;
 DecodedRefWav out;
 out.sample_rate = rate;
 out.channels = ch;
 out.pcm.resize(total_samples);
 for (size_t i = 0; i < total_samples; ++i) {
  const uint8_t* ptr = b.data() + data_off + i * bps;
  if (fmt == 1 && bits == 16) {
   int16_t v = int16_t(uint16_t(ptr[0]) | (uint16_t(ptr[1]) << 8));
   out.pcm[i] = float(v) / 32768.0f;
  } else if (fmt == 1 && bits == 24) {
   int32_t v = int32_t(uint32_t(ptr[0]) | (uint32_t(ptr[1]) << 8) | (uint32_t(ptr[2]) << 16));
   if (v & 0x800000) v |= ~0xFFFFFF;
   out.pcm[i] = float(v) / 8388608.0f;
  } else if (fmt == 1 && bits == 32) {
   int32_t v = int32_t(uint32_t(ptr[0]) | (uint32_t(ptr[1]) << 8) | (uint32_t(ptr[2]) << 16) | (uint32_t(ptr[3]) << 24));
   out.pcm[i] = float(double(v) / 2147483648.0);
  } else {
   std::memcpy(&out.pcm[i], ptr, sizeof(float));
   if (!std::isfinite(out.pcm[i])) throw std::invalid_argument("Reference WAV contains non-finite float samples");
  }
 }
 return out;
}
void write_speaker_f32_atomic(const std::string& path, const float* vec, size_t dim) {
 namespace fs = std::filesystem;
 if (path.empty()) throw std::invalid_argument("Output speaker path cannot be empty");
 fs::path dst(path);
 if (dst.has_parent_path()) {
  fs::create_directories(dst.parent_path());
 }
 fs::path tmp = dst;
 tmp += ".tmp";
 {
  std::ofstream out(tmp, std::ios::binary | std::ios::trunc);
  if (!out) throw std::runtime_error("Failed to open output speaker .f32 for writing");
  out.write(reinterpret_cast<const char*>(vec), std::streamsize(dim * sizeof(float)));
  out.flush();
  if (!out) throw std::runtime_error("Failed to write speaker .f32 bytes");
 }
 fs::rename(tmp, dst);
 ortts::pack::validate_speaker(path, dim);
}
struct RequestOwner {
 audiocpp_request* p=audiocpp_request_create();
 ~RequestOwner(){audiocpp_request_free(p);}
};
struct ResultOwner {
 audiocpp_result* p=nullptr;
 ~ResultOwner(){audiocpp_result_free(p);}
};
struct OptionsOwner {
 audiocpp_options* p=audiocpp_options_create();
 ~OptionsOwner(){audiocpp_options_free(p);}
};
}

struct ortts_engine {
 std::string root, variant, speaker, manifest, predictor_sha, active_speaker_hex, p3_schedule="serial";
 size_t speaker_dim=1024;
 bool speaker_overridden=false;
 ortts::pack::Decoder decoder;
 ortts::ptq::PTQPolicy ptq;
 int threads=4;
 bool streaming=true;
 audiocpp_registry* registry=nullptr;
 audiocpp_model* model=nullptr;
 audiocpp_session* session=nullptr;
 std::timed_mutex execution;
 std::atomic<bool> running{false}, cancelled{false};
 ~ortts_engine() {
  audiocpp_session_free(session);
  audiocpp_model_free(model);
  audiocpp_registry_free(registry);
 }
};
struct ortts_audio {
 std::vector<float> samples;
 ortts_metrics metrics{};
 ortts_stop_reason stop_reason = ORTTS_STOP_UNKNOWN;
};

namespace {
std::vector<float> extract_speaker_locked(ortts_engine* e, const float* pcm, size_t frames, int32_t sample_rate, int32_t channels) {
 if (!e || !e->model) throw std::runtime_error("Model is not loaded");
 if (!pcm || frames == 0 || sample_rate < 8000 || sample_rate > 192000 || channels < 1 || channels > 2) {
  throw std::invalid_argument("Invalid reference audio parameters");
 }
 std::vector<float> out(e->speaker_dim, 0.0f);
 audiocpp_status s = audiocpp_qwen3_extract_speaker_embedding(
     e->model, e->threads, pcm, frames, sample_rate, channels, out.data(), out.size());
 if (s != AUDIOCPP_OK) {
  throw std::runtime_error(audiocpp_last_error());
 }
 return out;
}
struct Running {
 ortts_engine& e;
 explicit Running(ortts_engine& engine):e(engine){e.cancelled=false;e.running=true;}
 ~Running(){e.running=false;}
};
struct Capture {
 ortts_engine* engine;
 ortts_pcm_callback sink;
 void* user;
 Clock::time_point start;
 ortts_metrics metrics{0,0,0,-1,0};
 bool failed=false;
 size_t samples=0;
 const ortts_cancel_token* token=nullptr;
};
int capture(const audiocpp_event* event,void* user) noexcept {
 auto& c=*static_cast<Capture*>(user);
  if(c.engine->cancelled.load() || (c.token && c.token->cancelled.load())) return 1;
 try {
  const float* pcm=nullptr;size_t n=0;int rate=0,channels=0;
  check(audiocpp_result_audio(audiocpp_event_as_result(event),&pcm,&n,&rate,&channels));
  if(!n)return 0;
  if(!pcm||rate!=24000||channels!=1)throw std::runtime_error("Invalid PCM chunk");
  for(size_t i=0;i<n;++i)if(!std::isfinite(pcm[i]))throw std::runtime_error("Nonfinite PCM chunk");
  if(c.metrics.first_pcm_ms<0)c.metrics.first_pcm_ms=elapsed(c.start);
  ++c.metrics.chunks;c.samples+=n;
  if(c.sink) {
   auto begin=Clock::now();int stop=c.sink(c.user,pcm,n,rate);
   c.metrics.callback_ms+=elapsed(begin);
   if(stop)c.engine->cancelled=true;
  }
  return c.engine->cancelled?1:0;
 } catch(...) {c.failed=true;return 1;}
}
}

extern "C" {
uint32_t ortts_abi_version(void){return ORTTS_ABI_VERSION;}
uint32_t ortts_engine_feature_version(void){return ORTTS_AUDIOCPP_PER_REQUEST_SPEAKER ? 4u : 0u;}
size_t ortts_engine_speaker_dimension(const ortts_engine* e){return e?e->speaker_dim:0u;}
const char* ortts_last_error(void){return error.c_str();}
uint32_t ortts_cooperative_cancel_version(void) { return ORTTS_WITH_COOPERATIVE_CANCEL ? 1u : 0u; }
ortts_cancel_token* ortts_cancel_token_create(void) {
 try { return new ortts_cancel_token(); } catch(...) { return nullptr; }
}
void ortts_cancel_token_request(ortts_cancel_token* token) { if(token)token->cancelled=true; }
void ortts_cancel_token_free(ortts_cancel_token* token) { delete token; }
ortts_status ortts_engine_create(const ortts_config* cfg,ortts_engine** out) {
 return ortts_engine_create_cancellable(cfg,nullptr,out);
}
ortts_status ortts_engine_create_cancellable(const ortts_config* cfg,ortts_cancel_token* token,ortts_engine** out) {
 if(out)*out=nullptr;
 error.clear();
 if(!cfg||!out||cfg->struct_size!=sizeof(*cfg)||!cfg->asset_root||!cfg->variant||
    !cfg->bridge_manifest_sha256||cfg->threads<1||cfg->threads>8||
    (cfg->streaming!=0&&cfg->streaming!=1)) {error="Invalid engine configuration";return ORTTS_INVALID;}
 try {
  CancelScope cancellation(token?&token->cancelled:nullptr);
  cancellation_checkpoint(token);
  auto e=std::make_unique<ortts_engine>();
  e->root=std::filesystem::absolute(cfg->asset_root).string();e->variant=cfg->variant;
  e->speaker=cfg->speaker_f32?cfg->speaker_f32:child(e->root,"voices/female.f32");
  e->decoder=ortts::pack::resolve(e->root);
  e->manifest=cfg->bridge_manifest_sha256;e->threads=cfg->threads;e->streaming=cfg->streaming!=0;
  if((e->variant!="P3"&&e->variant!="P5")||e->manifest.size()!=64||
     e->manifest.find_first_not_of("0123456789abcdefABCDEF")!=std::string::npos)
   throw std::invalid_argument("Invalid variant/manifest identity");
  if(!e->decoder.dequant_bundle.empty() && e->manifest!=e->decoder.dequant_sha)throw std::invalid_argument("Caller dequant manifest identity mismatch");
  ortts::pack::require_dependencies(e->root,e->decoder);
  e->speaker_dim=ortts::pack::speaker_dimension(e->root);
  ortts::pack::validate_speaker(e->speaker,e->speaker_dim);
  e->predictor_sha=ortts::pack::native_predictor_hash(e->root,e->variant);
  e->ptq=ortts::ptq::policy(e->root,e->variant);
  if(const char*env_lazy=std::getenv("ORTTS_LAZY_IMPORT_SCRATCH");env_lazy&&*env_lazy) {
   if(std::strcmp(env_lazy,"1")==0)e->ptq.lazy=true;
   else if(std::strcmp(env_lazy,"0")==0)e->ptq.lazy=false;
   else throw std::invalid_argument("ORTTS_LAZY_IMPORT_SCRATCH must be 0 or 1");
  }
  e->p3_schedule=ortts::pack::resolve_p3_schedule(e->root,e->variant);
  if(e->p3_schedule=="four_round"){
#if ORTTS_WITH_P3_FOUR_ROUND
   if(e->variant!="P3" || e->speaker_dim!=1024)
    throw std::invalid_argument("Four-round P3 requires 0.6B P3");
#else
   throw std::invalid_argument("极速版 v0.5-g4（schedule=four_round）需要 ortts-engine >= v0.5.0，请升级 v0.5.0 引擎");
#endif
  }
  cancellation_checkpoint(token);
  check(audiocpp_registry_create(nullptr,&e->registry));
  audiocpp_model_config model{"qwen3_tts",nullptr,nullptr,nullptr};
  check(audiocpp_model_load(e->registry,child(e->root,"native/model.gguf").c_str(),&model,nullptr,&e->model));
  cancellation_checkpoint(token);
  OptionsOwner options;if(!options.p)throw std::runtime_error("Options allocation failed");
  auto opt=[&](const char* k,const std::string& v){check(audiocpp_options_set(options.p,k,v.c_str()));};
  opt("qwen3_tts.fixed_speaker_f32",e->speaker);opt("qwen3_tts.lfm_b0_bundle",e->decoder.dequant_bundle.empty()?child(e->root,"native/bridge"):e->decoder.dequant_bundle);
  if(e->decoder.dequant_bundle.empty()){
   opt("qwen3_tts.lfm_b0_detokenizer_gguf",child(e->root,"native/tokenizer-b260k-MIXED_Q4_0.gguf"));
   opt("qwen3_tts.lfm_b0_vocoder_gguf",child(e->root,"native/vocoder-LFM2.5-Audio-1.5B-Q4_0.gguf"));
   opt("qwen3_tts.lfm_b0_base_detok_gguf",child(e->root,"native/tokenizer-LFM2.5-Audio-1.5B-Q4_0.gguf"));
   opt("qwen3_tts.lfm_b0_bridge_manifest_sha256",e->manifest);
  }else{
   opt("qwen3_tts.lfm_b0_base_detok_gguf","");
   opt("qwen3_tts.lfm_b0_bridge_manifest_sha256",e->decoder.dequant_sha);
  }
  if(e->decoder.liquid()){
   opt("qwen3_tts.lc_variant",e->decoder.variant=="base"?"base100k":"expanded120k");
   opt("qwen3_tts.lc_assets",e->decoder.assets);
  }
  if(e->variant=="P3"){
   opt("qwen3_tts.p3_predictor_source",child(e->root,"P3/predictor"));
   opt("qwen3_tts.p3_schedule",e->p3_schedule);
  }
  if(!e->predictor_sha.empty())opt("qwen3_tts.p3_native_sha256",e->predictor_sha);
  const char* pred_packed=std::getenv("ORTTS_NATIVE_PREDICTOR_PACKED");
  if(pred_packed&&*pred_packed&&std::strcmp(pred_packed,"0")!=0&&std::strcmp(pred_packed,"1")!=0)
   throw std::invalid_argument("ORTTS_NATIVE_PREDICTOR_PACKED must be 0 or 1");
  opt("qwen3_tts.native_predictor_packed",(pred_packed&&*pred_packed)?pred_packed:"1");
  opt("qwen3_tts.private_fast_backend","cpu");
  opt("qwen3_tts.b0_disable_repack","0");
  opt("qwen3_tts.lazy_import_scratch",e->ptq.lazy?"1":"0");
  if(e->ptq.present)opt("qwen3_tts.qa_expect_talker_type",std::to_string(e->ptq.type));
  for(auto kv:ortts::inference::session_defaults)opt(kv.first,kv.second);
  if(const char* v=std::getenv("ORTTS_PACKED_PROJECTIONS");v&&*v)opt("qwen3_tts.packed_projections",v);
  if(const char* v=std::getenv("ORTTS_KV_CACHE_TYPE");v&&*v)opt("qwen3_tts.kv_cache_type",v);
  audiocpp_backend_config backend{"cpu",0,e->threads};
  check(audiocpp_session_create(e->model,"tts",e->streaming?"streaming":"offline",&backend,options.p,&e->session));
  cancellation_checkpoint(token);
  *out=e.release();return ORTTS_OK;
 }catch(const std::invalid_argument& x){error=x.what();return token&&token->cancelled?ORTTS_CANCELLED:ORTTS_INVALID;}
 catch(const std::exception& x){error=x.what();return token&&token->cancelled?ORTTS_CANCELLED:ORTTS_RUNTIME_ERROR;}
 catch(...){error="Unknown engine load failure";return token&&token->cancelled?ORTTS_CANCELLED:ORTTS_RUNTIME_ERROR;}
}
ortts_status ortts_engine_set_speaker(ortts_engine* e, const char* speaker_f32) {
 return ortts_engine_set_speaker_ex(e, speaker_f32, nullptr);
}
ortts_status ortts_engine_set_speaker_ex(ortts_engine* e, const char* speaker_f32, const ortts_exec_policy* policy) {
 error.clear();
 if(!e) { error="Invalid engine handle"; return ORTTS_INVALID; }
 if(speaker_f32 && !*speaker_f32) { error="Speaker path cannot be empty"; return ORTTS_INVALID; }
 ortts_status lock_status=ORTTS_BUSY;
 auto lock=ortts::detail::try_acquire_execution(e->execution,e->running,e->cancelled,policy,lock_status);
 if(!lock.owns_lock()) return lock_status;
 try {
#if !ORTTS_AUDIOCPP_PER_REQUEST_SPEAKER
  throw std::invalid_argument("Per-request speaker switching requires speaker-switch runtime patch");
#endif
  std::string target = speaker_f32 ? std::string(speaker_f32) : child(e->root, "voices/female.f32");
  ortts::pack::validate_speaker(target, e->speaker_dim);
  e->speaker = std::move(target);
  e->active_speaker_hex.clear();
  e->speaker_overridden = true;
  return ORTTS_OK;
 } catch(const std::invalid_argument& x) { error=x.what(); return ORTTS_INVALID; }
 catch(const std::exception& x) { error=x.what(); return ORTTS_RUNTIME_ERROR; }
 catch(...) { error="Unknown speaker update failure"; return ORTTS_RUNTIME_ERROR; }
}
ortts_status ortts_engine_set_speaker_vector(ortts_engine* e, const float* vector, size_t dim) {
 return ortts_engine_set_speaker_vector_ex(e, vector, dim, nullptr);
}
ortts_status ortts_engine_set_speaker_vector_ex(ortts_engine* e, const float* vector, size_t dim, const ortts_exec_policy* policy) {
 error.clear();
 if(!e) { error="Invalid engine handle"; return ORTTS_INVALID; }
 ortts_status lock_status=ORTTS_BUSY;
 auto lock=ortts::detail::try_acquire_execution(e->execution,e->running,e->cancelled,policy,lock_status);
 if(!lock.owns_lock()) return lock_status;
 try {
#if !ORTTS_AUDIOCPP_PER_REQUEST_SPEAKER
  throw std::invalid_argument("Per-request speaker switching requires speaker-switch runtime patch");
#endif
  std::string hex = encode_speaker_vector_hex(vector, dim, e->speaker_dim);
  e->active_speaker_hex = std::move(hex);
  e->speaker_overridden = true;
  return ORTTS_OK;
 } catch(const std::invalid_argument& x) { error=x.what(); return ORTTS_INVALID; }
 catch(const std::exception& x) { error=x.what(); return ORTTS_RUNTIME_ERROR; }
 catch(...) { error="Unknown speaker vector update failure"; return ORTTS_RUNTIME_ERROR; }
}
ortts_status ortts_engine_extract_speaker_vector(ortts_engine* e, const float* pcm, size_t frames, int32_t sample_rate, int32_t channels, float* out_vector, size_t dim) {
 return ortts_engine_extract_speaker_vector_ex(e, pcm, frames, sample_rate, channels, out_vector, dim, nullptr);
}
ortts_status ortts_engine_extract_speaker_vector_ex(ortts_engine* e, const float* pcm, size_t frames, int32_t sample_rate, int32_t channels, float* out_vector, size_t dim, const ortts_exec_policy* policy) {
 error.clear();
 if (!e || !pcm || !out_vector) { error="Invalid speaker extraction arguments"; return ORTTS_INVALID; }
 if (dim != e->speaker_dim) { error="Output vector dimension mismatch"; return ORTTS_INVALID; }
 ortts_status lock_status = ORTTS_BUSY;
 auto lock = ortts::detail::try_acquire_execution(e->execution, e->running, e->cancelled, policy, lock_status);
 if (!lock.owns_lock()) return lock_status;
 try {
  auto vec = extract_speaker_locked(e, pcm, frames, sample_rate, channels);
  std::copy(vec.begin(), vec.end(), out_vector);
  return ORTTS_OK;
 } catch(const std::invalid_argument& x) { error=x.what(); return ORTTS_INVALID; }
 catch(const std::exception& x) { error=x.what(); return ORTTS_RUNTIME_ERROR; }
 catch(...) { error="Unknown speaker extraction failure"; return ORTTS_RUNTIME_ERROR; }
}
ortts_status ortts_engine_clone_speaker(ortts_engine* e, const float* pcm, size_t frames, int32_t sample_rate, int32_t channels, const char* out_speaker_f32, int32_t activate) {
 return ortts_engine_clone_speaker_ex(e, pcm, frames, sample_rate, channels, out_speaker_f32, activate, nullptr);
}
ortts_status ortts_engine_clone_speaker_ex(ortts_engine* e, const float* pcm, size_t frames, int32_t sample_rate, int32_t channels, const char* out_speaker_f32, int32_t activate, const ortts_exec_policy* policy) {
 error.clear();
 if (!e || !pcm) { error="Invalid clone_speaker arguments"; return ORTTS_INVALID; }
 const bool has_out = out_speaker_f32 != nullptr && *out_speaker_f32 != '\0';
 if (out_speaker_f32 != nullptr && !*out_speaker_f32) { error="Output speaker path cannot be empty"; return ORTTS_INVALID; }
 if (!has_out && !activate) { error="Specify out_speaker_f32 and/or activate=1"; return ORTTS_INVALID; }
 ortts_status lock_status = ORTTS_BUSY;
 auto lock = ortts::detail::try_acquire_execution(e->execution, e->running, e->cancelled, policy, lock_status);
 if (!lock.owns_lock()) return lock_status;
 try {
  auto vec = extract_speaker_locked(e, pcm, frames, sample_rate, channels);
  std::string hex = encode_speaker_vector_hex(vec.data(), vec.size(), e->speaker_dim);
  if (has_out) {
   write_speaker_f32_atomic(out_speaker_f32, vec.data(), vec.size());
  }
  if (activate) {
   e->active_speaker_hex = std::move(hex);
   if (has_out) e->speaker = out_speaker_f32;
   e->speaker_overridden = true;
  }
  return ORTTS_OK;
 } catch(const std::invalid_argument& x) { error=x.what(); return ORTTS_INVALID; }
 catch(const std::exception& x) { error=x.what(); return ORTTS_RUNTIME_ERROR; }
 catch(...) { error="Unknown clone speaker failure"; return ORTTS_RUNTIME_ERROR; }
}
ortts_status ortts_engine_clone_speaker_wav(ortts_engine* e, const char* wav_path, const char* out_speaker_f32, int32_t activate) {
 return ortts_engine_clone_speaker_wav_ex(e, wav_path, out_speaker_f32, activate, nullptr);
}
ortts_status ortts_engine_clone_speaker_wav_ex(ortts_engine* e, const char* wav_path, const char* out_speaker_f32, int32_t activate, const ortts_exec_policy* policy) {
 error.clear();
 if (!e || !wav_path || !*wav_path) { error="Invalid WAV path for voice cloning"; return ORTTS_INVALID; }
 try {
  auto decoded = load_reference_wav(wav_path);
  const size_t frames = decoded.pcm.size() / size_t(decoded.channels);
  return ortts_engine_clone_speaker_ex(
      e, decoded.pcm.data(), frames, decoded.sample_rate, decoded.channels, out_speaker_f32, activate, policy);
 } catch(const std::invalid_argument& x) { error=x.what(); return ORTTS_INVALID; }
 catch(const std::exception& x) { error=x.what(); return ORTTS_RUNTIME_ERROR; }
 catch(...) { error="Unknown WAV decode failure"; return ORTTS_RUNTIME_ERROR; }
}
ortts_status ortts_engine_synthesize(ortts_engine* e,const ortts_request* req,ortts_pcm_callback sink,void* user,ortts_audio** out) {
 return ortts_engine_synthesize_ex(e,req,nullptr,nullptr,sink,user,out);
}
ortts_status ortts_engine_synthesize_cancellable(ortts_engine* e,const ortts_request* req,ortts_cancel_token* token,ortts_pcm_callback sink,void* user,ortts_audio** out) {
 return ortts_engine_synthesize_ex(e,req,nullptr,token,sink,user,out);
}
ortts_status ortts_engine_synthesize_ex(ortts_engine* e,const ortts_request* req,const ortts_exec_policy* policy,ortts_cancel_token* token,ortts_pcm_callback sink,void* user,ortts_audio** out) {
 const auto api_start=Clock::now();
 if(out)*out=nullptr;
 error.clear();
 if(!e||!req||!out||(req->struct_size!=ORTTS_REQUEST_V1_SIZE&&req->struct_size!=ORTTS_REQUEST_V1_1_SIZE&&req->struct_size!=ORTTS_REQUEST_V1_2_SIZE&&req->struct_size!=sizeof(*req))||!req->text||!*req->text||req->max_tokens<1||req->max_tokens>513) {
  error="Invalid synthesis request";return ORTTS_INVALID;
 }
 if(!e->streaming&&sink){error="PCM callbacks require a streaming engine";return ORTTS_INVALID;}
 const bool has_v11 = req->struct_size >= ORTTS_REQUEST_V1_1_SIZE;
 const bool has_v12 = req->struct_size >= ORTTS_REQUEST_V1_2_SIZE;
 const bool has_v13 = req->struct_size == sizeof(*req);
 std::string req_speaker_hex;
 std::string req_speaker_path;
 std::string resolved_language;
 bool use_req_hex = false;
 bool use_req_path = false;
 bool use_req_ref = false;
 try {
  resolved_language = ortts::language::resolve_language(has_v12 ? req->language : nullptr, req->text);
  if (has_v11) {
   validate_request_speed(req->speed);
   const bool has_path = req->speaker_f32 != nullptr;
   const bool has_vec = req->speaker_vector != nullptr;
   const bool has_ref = has_v13 && req->reference_pcm != nullptr;
   if (has_path && !*req->speaker_f32) {
    throw std::invalid_argument("Per-request speaker path cannot be empty");
   }
   if (!has_vec && req->speaker_dim != 0) {
    throw std::invalid_argument("speaker_dim must be 0 when speaker_vector is NULL");
   }
   if (has_v13 && !has_ref && req->reference_frames != 0) {
    throw std::invalid_argument("reference_frames must be 0 when reference_pcm is NULL");
   }
   if (has_v13 && req->save_speaker_f32 != nullptr && (!*req->save_speaker_f32 || !has_ref)) {
    throw std::invalid_argument("save_speaker_f32 requires non-NULL reference_pcm and non-empty path");
   }
   if (int(has_path) + int(has_vec) + int(has_ref) > 1) {
    throw std::invalid_argument("Specify at most one of speaker_f32, speaker_vector, or reference_pcm");
   }
   if (has_ref) {
    if (req->reference_frames == 0 || req->reference_sample_rate < 8000 || req->reference_sample_rate > 192000 ||
        (req->reference_channels != 1 && req->reference_channels != 2)) {
     throw std::invalid_argument("Invalid per-request reference_pcm audio geometry");
    }
    use_req_ref = true;
   } else if (has_vec) {
#if !ORTTS_AUDIOCPP_PER_REQUEST_SPEAKER
    throw std::invalid_argument("Per-request speaker switching requires speaker-switch runtime patch");
#endif
    req_speaker_hex = encode_speaker_vector_hex(req->speaker_vector, req->speaker_dim, e->speaker_dim);
    use_req_hex = true;
   } else if (has_path) {
#if !ORTTS_AUDIOCPP_PER_REQUEST_SPEAKER
    throw std::invalid_argument("Per-request speaker switching requires speaker-switch runtime patch");
#endif
    ortts::pack::validate_speaker(req->speaker_f32, e->speaker_dim);
    req_speaker_path = req->speaker_f32;
    use_req_path = true;
   }
  }
 } catch(const std::invalid_argument& x) {
  error=x.what(); return ORTTS_INVALID;
 } catch(const std::exception& x) {
  error=x.what(); return ORTTS_RUNTIME_ERROR;
 }
 ortts_status lock_status=ORTTS_BUSY;
 auto lock=ortts::detail::try_acquire_execution(e->execution,e->running,e->cancelled,policy,lock_status);
 if(!lock.owns_lock())return lock_status;
 const auto cancelled=[&] { return e->cancelled.load() || (token && token->cancelled.load()); };
 try {
  Running running(*e);
  CancelScope cancellation(&e->cancelled,token?&token->cancelled:nullptr);
  cancellation_checkpoint(token);
  if (use_req_ref) {
   auto vec = extract_speaker_locked(
       e, req->reference_pcm, req->reference_frames, req->reference_sample_rate, req->reference_channels);
   if (req->save_speaker_f32 && *req->save_speaker_f32) {
    write_speaker_f32_atomic(req->save_speaker_f32, vec.data(), vec.size());
   }
   req_speaker_hex = encode_speaker_vector_hex(vec.data(), vec.size(), e->speaker_dim);
   use_req_hex = true;
  }
  RequestOwner q;if(!q.p)throw std::runtime_error("Request allocation failed");
  check(audiocpp_request_set_text(q.p,req->text,nullptr));
  for(auto kv:ortts::inference::request_defaults)check(audiocpp_request_set_option(q.p,kv.first,kv.second));
  check(audiocpp_request_set_option(q.p,"language",resolved_language.c_str()));
  check(audiocpp_request_set_option(q.p,"seed",std::to_string(req->seed).c_str()));
  check(audiocpp_request_set_option(q.p,"max_tokens",std::to_string(req->max_tokens).c_str()));
  if (use_req_hex) {
   check(audiocpp_request_set_option(q.p,"qwen3_tts.fixed_speaker_hex",req_speaker_hex.c_str()));
  } else if (use_req_path) {
   check(audiocpp_request_set_option(q.p,"qwen3_tts.fixed_speaker_f32",req_speaker_path.c_str()));
  } else if (e->speaker_overridden) {
   if (!e->active_speaker_hex.empty()) {
    check(audiocpp_request_set_option(q.p,"qwen3_tts.fixed_speaker_hex",e->active_speaker_hex.c_str()));
   } else {
    check(audiocpp_request_set_option(q.p,"qwen3_tts.fixed_speaker_f32",e->speaker.c_str()));
   }
  }
  Capture c{e,sink,user,api_start};c.token=token;ResultOwner result;
  if(e->streaming) {
   check(audiocpp_request_set_option(q.p,"stream_frames_per_event","3"));
   check(audiocpp_request_set_option(q.p,"stream_chunk_policy","fixed"));
   check(audiocpp_stream_set_callback(e->session,capture,&c));
   auto status=audiocpp_stream_start(e->session,q.p);
   const char* raw_error=status==AUDIOCPP_OK?nullptr:audiocpp_last_error();
   const std::string stream_error=raw_error?raw_error:"Stream generation failed";
   (void)audiocpp_stream_set_callback(e->session,nullptr,nullptr);
   if(cancelled()||c.failed) {
    (void)audiocpp_stream_reset(e->session);
    error=c.failed?"PCM callback failed":"Generation cancelled";
    return c.failed?ORTTS_RUNTIME_ERROR:ORTTS_CANCELLED;
   }
   if(status!=AUDIOCPP_OK)throw std::runtime_error(stream_error);
   check(audiocpp_stream_finish(e->session,&result.p));
  }else check(audiocpp_session_run(e->session,q.p,&result.p));
  if(cancelled())throw std::runtime_error("Generation cancelled");
  const float* pcm=nullptr;size_t n=0;int rate=0,channels=0;
  check(audiocpp_result_audio(result.p,&pcm,&n,&rate,&channels));
  if(!n||!pcm||rate!=24000||channels!=1||(e->streaming&&c.samples!=n))throw std::runtime_error("Invalid/incomplete result PCM");
  for(size_t i=0;i<n;++i)if(!std::isfinite(pcm[i]))throw std::runtime_error("Nonfinite result PCM");
  auto audio=std::make_unique<ortts_audio>();audio->samples.assign(pcm,pcm+n);
#if ORTTS_AUDIOCPP_C0_GUARD
  const char* reason = ortts_lc_stop_reason();
  if (reason && std::strcmp(reason, "eos") == 0) {
   audio->stop_reason = ORTTS_STOP_EOS;
  } else if (reason && std::strcmp(reason, "max_tokens") == 0) {
   audio->stop_reason = ORTTS_STOP_MAX_TOKENS;
  } else if (reason && std::strcmp(reason, "c0_repeat_loop_stop") == 0) {
   audio->stop_reason = ORTTS_STOP_LOOP_STOP;
  } else {
   audio->stop_reason = ORTTS_STOP_UNKNOWN;
  }
#endif
  const double wall=elapsed(api_start);
  audio->metrics=c.metrics;audio->metrics.api_ms=wall;
  audio->metrics.generation_ms=std::max(0.0,wall-c.metrics.callback_ms);
  if(cancelled())throw std::runtime_error("Generation cancelled");
  *out=audio.release();return ORTTS_OK;
 }catch(const std::invalid_argument& x){error=x.what();return cancelled()?ORTTS_CANCELLED:ORTTS_INVALID;}
 catch(const std::exception& x) {
#if ORTTS_AUDIOCPP_C0_GUARD
  const char* reason = ortts_lc_stop_reason();
  if (reason && std::strcmp(reason, "c0_repeat_loop_stop") == 0) {
   error = std::string("Talker c0 repeat loop stop (c0_repeat_loop_stop): ") + x.what();
  } else {
   error = x.what();
  }
#else
  error=x.what();
#endif
 }
 catch(...) {error="Unknown synthesis failure";}
 if(e->streaming) {
  (void)audiocpp_stream_set_callback(e->session,nullptr,nullptr);
  (void)audiocpp_stream_reset(e->session);
 }
 if(cancelled()){error="Generation cancelled; model remains loaded";return ORTTS_CANCELLED;}
 return ORTTS_RUNTIME_ERROR;
}
void ortts_engine_cancel(ortts_engine* e){if(e&&e->running.load())e->cancelled=true;}
void ortts_engine_free(ortts_engine* e){if(!e)return;{std::lock_guard<std::timed_mutex> lock(e->execution);}delete e;}
const float* ortts_audio_samples(const ortts_audio* a){return a?a->samples.data():nullptr;}
size_t ortts_audio_sample_count(const ortts_audio* a){return a?a->samples.size():0;}
int32_t ortts_audio_sample_rate(const ortts_audio* a){return a?24000:0;}
ortts_status ortts_audio_metrics(const ortts_audio* a,ortts_metrics* out){if(!a||!out){error="Invalid audio/metrics output";return ORTTS_INVALID;}*out=a->metrics;return ORTTS_OK;}
ortts_stop_reason ortts_audio_stop_reason(const ortts_audio* a){return a?a->stop_reason:ORTTS_STOP_UNKNOWN;}
int32_t ortts_audio_reached_eos(const ortts_audio* a){return (a&&a->stop_reason==ORTTS_STOP_EOS)?1:0;}
void ortts_audio_free(ortts_audio* a){delete a;}
}
