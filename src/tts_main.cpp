// OrTTS CPU offline entry point. Model assets and speaker vectors are external.
#include "audiocpp.h"
#include "../runtime/src/inference_defaults.h"
#include "../runtime/src/language_routing.h"
#include "../runtime/src/model_pack.h"
#include "../runtime/src/ptq_lazy_policy.h"
#include <chrono>
#include <cmath>
#include <cstdint>
#include <cstdlib>
#include <filesystem>
#include <fstream>
#include <iostream>
#include <map>
#include <stdexcept>
#include <string>
#include <vector>
#if defined(_WIN32)
// The CLI and runtime headers use POSIX setenv/unsetenv; map TMPDIR for code
// that resolves the standard Windows TMP/TEMP variables instead.
static int setenv(const char*name,const char*value,int){if(!value)return -1;_putenv_s(name,value);if(std::string(name)=="TMPDIR"){_putenv_s("TEMP",value);_putenv_s("TMP",value);}return 0;}
static int unsetenv(const char*name){_putenv_s(name,"");return 0;}
#endif
namespace fs=std::filesystem;
static std::string utf8_path(const fs::path&p){
#ifdef _WIN32
 return p.u8string();
#else
 return p.string();
#endif
}
void check(audiocpp_status s){if(s!=AUDIOCPP_OK)throw std::runtime_error(audiocpp_last_error());}
void u32(std::ostream&f,uint32_t x){for(int i=0;i<4;++i)f.put(char((x>>(8*i))&255));}
void u16(std::ostream&f,uint16_t x){f.put(char(x&255));f.put(char(x>>8));}
void save(const fs::path&p,const float*x,size_t n,int rate){
 if(n>(UINT32_MAX-36)/4)throw std::runtime_error("WAV exceeds RIFF limit");
 std::ofstream f(p,std::ios::binary);f.write("RIFF",4);u32(f,uint32_t(36+n*4));f.write("WAVEfmt ",8);u32(f,16);u16(f,3);u16(f,1);u32(f,rate);u32(f,rate*4);u16(f,4);u16(f,32);f.write("data",4);u32(f,uint32_t(n*4));f.write(reinterpret_cast<const char*>(x),n*4);if(!f)throw std::runtime_error("WAV write failed");
}
struct Handles{
 audiocpp_registry*r=nullptr;audiocpp_model*m=nullptr;audiocpp_options*o=nullptr;audiocpp_session*s=nullptr;
 ~Handles(){if(s)audiocpp_session_free(s);if(o)audiocpp_options_free(o);if(m)audiocpp_model_free(m);if(r)audiocpp_registry_free(r);}
};
int main(int argc,char**argv){try{
 if(argc==2&&std::string(argv[1])=="--help"){
  std::cout<<"Use tools/run.py --assets-manifest MANIFEST --binary ortts-tts --text TEXT --out NEW_DIRECTORY\nCPU offline whole-sentence; no automatic downloads or device access.\n";return 0;
 }
 std::map<std::string,std::string>a;for(int i=1;i<argc;i+=2){if(i+1>=argc||!a.emplace(argv[i],argv[i+1]).second)throw std::runtime_error("invalid/duplicate option");}
 if(a.count("--pack-root")) {
  auto root=a.at("--pack-root");auto d=ortts::pack::resolve(root);ortts::pack::require_dependencies(root,d);
  auto put=[&](const char*k,const std::string&v){if(!a.count(k))a.emplace(k,v);};
  put("--model",root+"/native/model.gguf");put("--speaker",root+"/voices/female.f32");
  put("--bridge",d.dequant_bundle.empty()?root+"/native/bridge":d.dequant_bundle);
  put("--manifest-sha",d.dequant_bundle.empty()?ortts_sha256::file(a.at("--bridge")+"/MANIFEST.json"):d.dequant_sha);
  put("--decoder",d.dequant_bundle.empty()?root+"/native/tokenizer-b260k-MIXED_Q4_0.gguf":"");
  put("--base-decoder",d.dequant_bundle.empty()?root+"/native/tokenizer-LFM2.5-Audio-1.5B-Q4_0.gguf":"");
  put("--vocoder",d.dequant_bundle.empty()?root+"/native/vocoder-LFM2.5-Audio-1.5B-Q4_0.gguf":"");
  put("--threads","4");put("--repeats","1");put("--seed","42");put("--max-tokens","513");
  if(!fs::exists(a.at("--speaker"))){
   auto cand=fs::path(root)/"voices"/(a.at("--speaker")+".f32");
   if(fs::is_regular_file(cand))a["--speaker"]=cand.string();
  }
  auto variant=a.count("--variant")?a.at("--variant"):std::string();
  if(variant.empty()) {
   variant=fs::exists(fs::path(root)/"P3/predictor")?"P3":"P5";
   for(auto name:{"model.json","download-manifest.json","DOWNLOAD_MANIFEST.json"}) {
    auto p=fs::path(root)/name;
    if(!fs::is_regular_file(p))continue;
    auto m=ortts::pack::json_io::parse_file(p);
    if(auto*dv=m.find("default_variant");dv&&dv->is_string()&&(dv->as_string()=="P3"||dv->as_string()=="P5"))variant=dv->as_string();
    break;
   }
  }
  if(variant!="P3"&&variant!="P5")throw std::invalid_argument("Invalid predictor variant");
  a["--variant"]=variant;
  if(variant=="P3")put("--p3-source",root+"/P3/predictor");
  ortts::pack::validate_speaker(a.at("--speaker"),ortts::pack::speaker_dimension(root));
 }
 auto variant=a.count("--variant")?a.at("--variant"):(a.count("--p3-source")?"P3":"P5");
 for(auto k:{"--model","--bridge","--decoder","--base-decoder","--vocoder","--speaker","--manifest-sha","--text","--out","--threads","--seed","--repeats","--max-tokens"})if(!a.count(k))throw std::runtime_error(std::string("missing ")+k);
 int threads=std::stoi(a.at("--threads")),repeats=std::stoi(a.at("--repeats")),max_tokens=std::stoi(a.at("--max-tokens"));if(threads<1||threads>8||repeats<1||repeats>3||max_tokens<1||max_tokens>513)throw std::runtime_error("threads/repeats/max-tokens out of supported range");
 if(a.at("--text").empty()||a.at("--manifest-sha").size()!=64)throw std::runtime_error("empty text/manifest identity");
 fs::path out=a.at("--out");if(fs::exists(out)||!fs::create_directories(out))throw std::runtime_error("output must be a fresh directory");
 auto pack_root=a.count("--pack-root")?fs::path(a.at("--pack-root")):fs::path(a.at("--model")).parent_path().parent_path();
 auto decoder=ortts::pack::resolve(pack_root.string());
 auto ptq=ortts::ptq::policy(pack_root.string(),variant);
 auto p3_schedule=ortts::pack::resolve_p3_schedule(pack_root.string(),variant);
 if(p3_schedule=="four_round"){
#if ORTTS_WITH_P3_FOUR_ROUND
  if(variant!="P3"||ortts::pack::speaker_dimension(pack_root.string())!=1024)
   throw std::invalid_argument("Four-round P3 requires 0.6B P3");
#else
  throw std::invalid_argument("极速版 v0.5-g4（schedule=four_round）需要 ortts-engine >= v0.5.0，请升级 v0.5.0 引擎");
#endif
 }
 ortts::ptq::apply(ptq);
 ortts::pack::environment(decoder,[](const char*k,const char*v){if(v)setenv(k,v,1);else unsetenv(k);});
 // Keep the validated CPU lineage; do not inherit experiment overrides.
 for(auto k:{"ORTTS_GROUPED_PREDICTOR_GGUF","ORTTS_GROUPED_PREDICTOR_PACKED","ORTTS_P3_PREDICTOR_SOURCE","ORTTS_P3_NATIVE_SHA256","ORTTS_P3_SCHEDULE","ORTTS_PRIVATE_NATIVE_BODY_Q4","ORTTS_PREDICTOR_CPU_REPACK","ORTTS_B0_DISABLE_REPACK"})unsetenv(k);
 if(variant=="P3"&&a.count("--p3-source"))setenv("ORTTS_P3_PREDICTOR_SOURCE",a.at("--p3-source").c_str(),1);
 if(variant=="P3"&&a.count("--p3-source")&&fs::exists(fs::path(a.at("--p3-source"))/"predictor.gguf")) {
  if(fs::weakly_canonical(a.at("--p3-source"))!=fs::weakly_canonical(pack_root/"P3/predictor"))throw std::invalid_argument("Native P3 must match selected model pack");
  auto sha=ortts::pack::native_predictor_hash(pack_root.string(),"P3");setenv("ORTTS_P3_NATIVE_SHA256",sha.c_str(),1);
  setenv("ORTTS_P3_SCHEDULE",p3_schedule.c_str(),1);
 }

 for(auto kv:ortts::inference::environment_defaults)setenv(kv.first,kv.second,1);setenv("ORTTS_PRIVATE_BASE_DETOK_GGUF",a.at("--base-decoder").c_str(),1);setenv("ORTTS_PRIVATE_BRIDGE_MANIFEST_SHA256",a.at("--manifest-sha").c_str(),1);setenv("ORTTS_EXPORT_GENERATED_CODES_DIR",utf8_path(out).c_str(),1);
 fs::create_directory(out/"tmp");setenv("TMPDIR",utf8_path(out/"tmp").c_str(),1);check(audiocpp_ortts_trace_file(utf8_path(out/"trace.log").c_str()));
 const auto load_start=std::chrono::steady_clock::now();Handles h;check(audiocpp_registry_create(nullptr,&h.r));audiocpp_model_config mc{"qwen3_tts",nullptr,nullptr,nullptr};check(audiocpp_model_load(h.r,a.at("--model").c_str(),&mc,nullptr,&h.m));h.o=audiocpp_options_create();if(!h.o)throw std::runtime_error("options allocation failed");
 auto option=[&](const char*k,const std::string&v){check(audiocpp_options_set(h.o,k,v.c_str()));};
 option("qwen3_tts.fixed_speaker_f32",a.at("--speaker"));option("qwen3_tts.lfm_b0_bundle",a.at("--bridge"));
 if(decoder.dequant_bundle.empty()){
  option("qwen3_tts.lfm_b0_detokenizer_gguf",a.at("--decoder"));
  option("qwen3_tts.lfm_b0_vocoder_gguf",a.at("--vocoder"));
  option("qwen3_tts.lfm_b0_base_detok_gguf",a.at("--base-decoder"));
  option("qwen3_tts.lfm_b0_bridge_manifest_sha256",a.at("--manifest-sha"));
 }else{
  option("qwen3_tts.lfm_b0_base_detok_gguf","");
  option("qwen3_tts.lfm_b0_bridge_manifest_sha256",decoder.dequant_sha);
 }
 if(decoder.liquid()){
  option("qwen3_tts.lc_variant",decoder.variant=="base"?"base100k":"expanded120k");
  option("qwen3_tts.lc_assets",decoder.assets);
 }
 if(variant=="P3"&&a.count("--p3-source")){
  option("qwen3_tts.p3_predictor_source",a.at("--p3-source"));
  option("qwen3_tts.p3_schedule",p3_schedule);
  if(fs::exists(fs::path(a.at("--p3-source"))/"predictor.gguf")){
   option("qwen3_tts.p3_native_sha256",ortts::pack::native_predictor_hash(pack_root.string(),"P3"));
  }
 }
 option("qwen3_tts.native_predictor_packed","1");
 option("qwen3_tts.private_fast_backend","cpu");
 option("qwen3_tts.b0_disable_repack","0");
 option("qwen3_tts.lazy_import_scratch",ptq.lazy?"1":"0");
 if(ptq.present)option("qwen3_tts.qa_expect_talker_type",std::to_string(ptq.type));
 for(auto p:ortts::inference::session_defaults)option(p.first,p.second);
 audiocpp_backend_config bc{"cpu",0,threads};check(audiocpp_session_create(h.m,"tts","offline",&bc,h.o,&h.s));double setup_ms=std::chrono::duration<double,std::milli>(std::chrono::steady_clock::now()-load_start).count();std::ofstream metrics(out/"metrics.jsonl");
 auto resolved_language=ortts::language::resolve_language("auto",a.at("--text"));
 for(int i=0;i<repeats;++i){
  struct Request{audiocpp_request*p=audiocpp_request_create();~Request(){if(p)audiocpp_request_free(p);}}q;
  check(audiocpp_request_set_text(q.p,a.at("--text").c_str(),nullptr));
  for(auto p:ortts::inference::request_defaults)check(audiocpp_request_set_option(q.p,p.first,p.second));
  check(audiocpp_request_set_option(q.p,"language",resolved_language.c_str()));
  check(audiocpp_request_set_option(q.p,"seed",a.at("--seed").c_str()));check(audiocpp_request_set_option(q.p,"max_tokens",a.at("--max-tokens").c_str()));
  const auto start=std::chrono::steady_clock::now();struct Result{audiocpp_result*p=nullptr;~Result(){if(p)audiocpp_result_free(p);}}y;check(audiocpp_session_run(h.s,q.p,&y.p));double ms=std::chrono::duration<double,std::milli>(std::chrono::steady_clock::now()-start).count();const float*pcm=nullptr;size_t n=0;int rate=0,ch=0;check(audiocpp_result_audio(y.p,&pcm,&n,&rate,&ch));if(!n||rate!=24000||ch!=1)throw std::runtime_error("unexpected audio schema");for(size_t j=0;j<n;++j)if(!std::isfinite(pcm[j]))throw std::runtime_error("nonfinite PCM");
  save(out/("request-"+std::to_string(i)+".wav"),pcm,n,rate);std::ofstream raw(out/("request-"+std::to_string(i)+".f32"),std::ios::binary);raw.write(reinterpret_cast<const char*>(pcm),n*4);if(!raw)throw std::runtime_error("PCM write failed");
  std::ifstream trace(out/"trace.log");std::string log((std::istreambuf_iterator<char>(trace)),{}),eos="UNKNOWN";const auto pos=log.rfind("observed_stop_reason ");if(pos!=std::string::npos){auto v=log.substr(pos+21);if(v.rfind("eos",0)==0)eos="eos";else eos="NON_EOS";}
  std::string row="{\"repeat\":"+std::to_string(i)+",\"setup_ms\":"+std::to_string(setup_ms)+",\"api_ms\":"+std::to_string(ms)+",\"samples\":"+std::to_string(n)+",\"audio_s\":"+std::to_string(double(n)/rate)+",\"RTF\":"+std::to_string(ms/1000/(double(n)/rate))+",\"threads\":"+std::to_string(threads)+",\"backend\":\"CPU\",\"mode\":\"offline_whole_sentence\",\"first_pcm_ms\":null,\"EOS\":\""+eos+"\"}";metrics<<row<<std::endl;std::cout<<row<<std::endl;if(eos!="eos")return 2;
 }
}catch(const std::exception&e){std::cerr<<e.what()<<'\n';return 1;}return 0;}
