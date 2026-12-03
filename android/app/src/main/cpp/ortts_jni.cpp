#include <jni.h>
#include <cstdlib>

extern "C" JNIEXPORT void JNICALL Java_com_orient_ortts_demo_NativeBridge_cpuModuleForQANative(JNIEnv* env,jclass,jstring module){
#if defined(ORTTS_ANDROID_CPU_AUTO) && ORTTS_CPU_DISPATCH_QA
 const char* value=env->GetStringUTFChars(module,nullptr);
 if(value){setenv("ORTTS_QA_CPU_MODULE",value,1);env->ReleaseStringUTFChars(module,value);}
#else
 env->ThrowNew(env->FindClass("java/io/IOException"),"CPU override not compiled");
#endif
}
#include <audiocpp.h>
#if ORTTS_WITH_SPEECH
#include "ortts_speech.h"
#endif
#include "../../../../../runtime/src/model_pack.h"
#include "../../../../../runtime/src/inference_defaults.h"
#if defined(__has_include) && __has_include("ortts_speaker_switch_support.h")
#include "ortts_speaker_switch_support.h"
#endif
#include <chrono>
#include <cmath>
#include <cstdint>
#include <cstdlib>
#include <filesystem>
#include <fstream>
#include <sstream>
#include <stdexcept>
#include <string>
#include <vector>
#include <mutex>
#include <cstring>
#include <dlfcn.h>
#include <codecvt>
#include <locale>
#include <sys/resource.h>
#include "speech_pcm.h"
#include "../../../../../runtime/src/ptq_lazy_policy.h"
#include "../../../../../runtime/src/language_routing.h"
namespace {
using Clock=std::chrono::steady_clock;std::mutex mu;
audiocpp_registry*reg=nullptr;audiocpp_model*model=nullptr;audiocpp_session*session=nullptr;std::string active,active_model_root;
double ms(Clock::time_point t){return std::chrono::duration<double,std::milli>(Clock::now()-t).count();}
void check(audiocpp_status s){if(s!=AUDIOCPP_OK)throw std::runtime_error(audiocpp_last_error());}
std::string str(JNIEnv*e,jstring s){if(!s)return{};const jchar*p=e->GetStringChars(s,nullptr);if(!p)throw std::runtime_error("text allocation failed");std::u16string u((const char16_t*)p,e->GetStringLength(s));e->ReleaseStringChars(s,p);return std::wstring_convert<std::codecvt_utf8_utf16<char16_t>,char16_t>{}.to_bytes(u);}
void release(){audiocpp_session_free(session);session=nullptr;audiocpp_model_free(model);model=nullptr;audiocpp_registry_free(reg);reg=nullptr;active.clear();active_model_root.clear();unsetenv("ORTTS_LAZY_IMPORT_SCRATCH");unsetenv("ORTTS_QA_EXPECT_TALKER_TYPE");}
void writeSpeakerF32Atomic(const std::string&path,const float*vec,size_t dim){
 std::filesystem::path dst(path);if(!dst.parent_path().empty())std::filesystem::create_directories(dst.parent_path());
 std::filesystem::path tmp=dst;tmp+=".tmp";
 {std::ofstream out(tmp,std::ios::binary|std::ios::trunc);if(!out)throw std::runtime_error("Failed to open output .f32");out.write((const char*)vec,std::streamsize(dim*sizeof(float)));out.flush();if(!out)throw std::runtime_error("Failed to write .f32 bytes");}
 std::filesystem::rename(tmp,dst);
 ortts::pack::validate_speaker(path,dim);
}
void cloneSpeakerLocked(const std::string&root,const float*pcm,size_t frames,int32_t rate,int32_t channels,int32_t threads,const std::string&out_f32){
 if(root.empty()||!pcm||frames==0||rate<8000||rate>192000||(channels!=1&&channels!=2)||threads<1||threads>8||out_f32.empty())throw std::runtime_error("invalid voice clone arguments");
 size_t dim=ortts::pack::speaker_dimension(root);
 if(!model||active_model_root!=root){
  release();
  check(audiocpp_registry_create(nullptr,&reg));
  audiocpp_model_config mc{"qwen3_tts",nullptr,nullptr,nullptr};
  check(audiocpp_model_load(reg,(root+"/native/model.gguf").c_str(),&mc,nullptr,&model));
  active_model_root=root;
 }
 std::vector<float> vec(dim,0.0f);
 check(audiocpp_qwen3_extract_speaker_embedding(model,threads,pcm,frames,rate,channels,vec.data(),vec.size()));
 writeSpeakerF32Atomic(out_f32,vec.data(),vec.size());
 audiocpp_session_free(session);session=nullptr;active.clear();
}
void u32(std::ostream&f,uint32_t v){for(int i=0;i<4;i++)f.put(char(v>>(i*8)));}
void u16(std::ostream&f,uint16_t v){f.put(char(v));f.put(char(v>>8));}
void savewav(const std::string&p,const float*x,size_t n){std::ofstream f(p,std::ios::binary);f.write("RIFF",4);u32(f,uint32_t(36+n*4));f.write("WAVEfmt ",8);u32(f,16);u16(f,3);u16(f,1);u32(f,24000);u32(f,96000);u16(f,4);u16(f,32);f.write("data",4);u32(f,uint32_t(n*4));f.write((const char*)x,n*4);if(!f)throw std::runtime_error("WAV write failed");}
struct ReferenceAudio{std::vector<float>pcm;int rate=0,channels=0;};
ReferenceAudio referenceWav(const std::string&path){
 if(!std::filesystem::is_regular_file(path)||std::filesystem::file_size(path)>64*1024*1024)throw std::runtime_error("参考音频须为64MiB以内WAV");
 std::ifstream f(path,std::ios::binary);std::vector<unsigned char>b((std::istreambuf_iterator<char>(f)),{});
 auto u16=[&](size_t p){if(p+2>b.size())throw std::runtime_error("truncated reference WAV");return unsigned(b[p])|(unsigned(b[p+1])<<8);};
 auto u32=[&](size_t p){return uint32_t(u16(p))|(uint32_t(u16(p+2))<<16);};
 if(b.size()<44||b.size()>64*1024*1024||std::string((char*)b.data(),4)!="RIFF"||std::string((char*)b.data()+8,4)!="WAVE")throw std::runtime_error("reference must be RIFF PCM16/FLOAT WAV <=64MiB");
 unsigned fmt=0,bits=0;ReferenceAudio a;size_t data=0,n=0;
 for(size_t p=12;p+8<=b.size();){size_t z=u32(p+4),start=p+8;if(z>b.size()-start)throw std::runtime_error("truncated WAV chunk");std::string k((char*)b.data()+p,4);if(k=="fmt "){if(z<16)throw std::runtime_error("invalid WAV fmt");fmt=u16(start);a.channels=u16(start+2);a.rate=u32(start+4);bits=u16(start+14);}if(k=="data"){data=start;n=z;}p=start+z+(z&1);}
 if(a.rate<8000||a.rate>192000||a.channels<1||a.channels>2||!n||!((fmt==1&&bits==16)||(fmt==3&&bits==32))||n%(bits/8*a.channels))throw std::runtime_error("unsupported reference WAV geometry");
 a.pcm.resize(n/(bits/8));for(size_t i=0;i<a.pcm.size();++i){if(bits==16)a.pcm[i]=float(int16_t(u16(data+i*2)))/32768.0f;else std::memcpy(&a.pcm[i],b.data()+data+i*4,4);if(!std::isfinite(a.pcm[i]))throw std::runtime_error("nonfinite reference WAV");}return a;
}
struct Capture{JNIEnv*env;jobject sink;jmethodID method;Clock::time_point start;std::vector<float>pcm;size_t chunks=0;size_t first_chunk_samples=0;double first=-1,last=0,maxgap=0,callback_ms=0;bool failed=false;};
int callback(const audiocpp_event*event,void*data){auto&c=*(Capture*)data;auto sinkStart=Clock::now();try{const float*x=nullptr;size_t n=0;int sr=0,ch=0;check(audiocpp_result_audio(audiocpp_event_as_result(event),&x,&n,&sr,&ch));if(!n)return 0;if(sr!=24000||ch!=1||!x)throw std::runtime_error("callback schema");for(size_t i=0;i<n;i++)if(!std::isfinite(x[i]))throw std::runtime_error("nonfinite callback");double arrival=ms(c.start);if(c.first<0){c.first=arrival;c.first_chunk_samples=n;}if(c.chunks)c.maxgap=std::max(c.maxgap,arrival-c.last);c.last=arrival;c.chunks++;c.pcm.insert(c.pcm.end(),x,x+n);auto a=c.env->NewFloatArray((jsize)n);if(!a)throw std::runtime_error("audio allocation");c.env->SetFloatArrayRegion(a,0,(jsize)n,x);c.env->CallVoidMethod(c.sink,c.method,a,sr);c.env->DeleteLocalRef(a);c.callback_ms+=ms(sinkStart);if(c.env->ExceptionCheck()){c.failed=true;return 1;}return 0;}catch(...){c.failed=true;return 1;}}
}
extern "C" JNIEXPORT jboolean JNICALL Java_com_orient_ortts_demo_NativeBridge_supportsLiquidCodecNative(JNIEnv*,jclass){return ORTTS_WITH_LIQUIDCODEC?JNI_TRUE:JNI_FALSE;}
extern "C" JNIEXPORT jboolean JNICALL Java_com_orient_ortts_demo_NativeBridge_supportsFourRoundNative(JNIEnv*,jclass){return ORTTS_WITH_P3_FOUR_ROUND?JNI_TRUE:JNI_FALSE;}
extern "C" JNIEXPORT void JNICALL Java_com_orient_ortts_demo_NativeBridge_releaseNative(JNIEnv*,jclass){std::lock_guard<std::mutex>l(mu);release();}
extern "C" JNIEXPORT void JNICALL Java_com_orient_ortts_demo_NativeBridge_cloneSpeakerPcmNative(JNIEnv*e,jclass,jstring rootJ,jfloatArray pcmJ,jint rate,jint channels,jint threads,jstring outJ){std::lock_guard<std::mutex>l(mu);try{
 auto root=str(e,rootJ),out=str(e,outJ);if(!pcmJ)throw std::runtime_error("missing PCM buffer");jsize len=e->GetArrayLength(pcmJ);if(len<=0||(channels!=1&&channels!=2)||len%channels!=0)throw std::runtime_error("invalid PCM geometry");
 std::vector<float> buf((size_t)len);e->GetFloatArrayRegion(pcmJ,0,len,buf.data());
 cloneSpeakerLocked(root,buf.data(),(size_t)len/(size_t)channels,(int32_t)rate,(int32_t)channels,(int32_t)threads,out);
}catch(const std::exception&x){if(!e->ExceptionCheck())e->ThrowNew(e->FindClass("java/lang/IllegalStateException"),x.what());}}
extern "C" JNIEXPORT void JNICALL Java_com_orient_ortts_demo_NativeBridge_cloneSpeakerWavNative(JNIEnv*e,jclass,jstring rootJ,jstring wavJ,jint threads,jstring outJ){std::lock_guard<std::mutex>l(mu);try{
 auto root=str(e,rootJ),wav=str(e,wavJ),out=str(e,outJ);auto a=referenceWav(wav);
 cloneSpeakerLocked(root,a.pcm.data(),a.pcm.size()/(size_t)a.channels,a.rate,a.channels,(int32_t)threads,out);
}catch(const std::exception&x){if(!e->ExceptionCheck())e->ThrowNew(e->FindClass("java/lang/IllegalStateException"),x.what());}}
extern "C" JNIEXPORT jstring JNICALL Java_com_orient_ortts_demo_NativeBridge_runNative(JNIEnv*e,jclass,jstring rootJ,jstring variantJ,jstring voiceJ,jstring textJ,jint threads,jlong seed,jboolean stream,jobject sink,jstring outJ,jstring shaJ,jstring refJ,jstring refTextJ,jboolean icl){std::lock_guard<std::mutex>l(mu);try{
 auto root=str(e,rootJ),variant=str(e,variantJ),voice=str(e,voiceJ),text=str(e,textJ),out=str(e,outJ),sha=str(e,shaJ);bool customVoice=voice.size()>4&&voice.substr(voice.size()-4)==".f32";if((variant!="P3"&&variant!="P5")||(!customVoice&&voice!="female"&&voice!="female_2"&&voice!="male"&&voice!="male_2")||threads<1||threads>8||text.empty()||sha.size()!=64)throw std::runtime_error("invalid model, voice or input");std::filesystem::create_directories(out);const char*dbg=std::getenv("ORTTS_DEBUG_LOG");bool debugLog=dbg&&std::strcmp(dbg,"1")==0;std::string trace=out+"/trace.log";if(debugLog){check(audiocpp_ortts_trace_file(trace.c_str()));setenv("ORTTS_EXPORT_GENERATED_CODES_DIR",out.c_str(),1);}else{check(audiocpp_ortts_trace_file(nullptr));unsetenv("ORTTS_EXPORT_GENERATED_CODES_DIR");std::filesystem::remove(trace);}setenv("TMPDIR",out.c_str(),1);
 auto ref=str(e,refJ),refText=str(e,refTextJ);if(icl&&ref.empty())throw std::runtime_error("ICL requires reference audio");auto decoder=ortts::pack::resolve(root);auto ptq=ortts::ptq::policy(root,variant);
 ortts::pack::require_dependencies(root,decoder);auto speaker_dim=ortts::pack::speaker_dimension(root);std::string speakerPath=customVoice?voice:(root+"/voices/"+voice+".f32");ortts::pack::validate_speaker(speakerPath,speaker_dim);auto predictor_sha=ortts::pack::native_predictor_hash(root,variant);
 if(const char*env_lazy=std::getenv("ORTTS_LAZY_IMPORT_SCRATCH");env_lazy&&*env_lazy) {
  if(std::strcmp(env_lazy,"1")==0)ptq.lazy=true;
  else if(std::strcmp(env_lazy,"0")==0)ptq.lazy=false;
  else throw std::invalid_argument("ORTTS_LAZY_IMPORT_SCRATCH must be 0 or 1");
 }
 auto p3_schedule=ortts::pack::resolve_p3_schedule(root,variant);
 if(p3_schedule=="four_round"){
#if ORTTS_WITH_P3_FOUR_ROUND
  if(variant!="P3" || speaker_dim!=1024)
   throw std::invalid_argument("四轮 P3 需要匹配的 0.6B P3");
#else
  throw std::invalid_argument("极速版 v0.5-g4（schedule=four_round）需要 ortts-engine >= v0.5.0，请升级 v0.5.0 引擎");
#endif
 }

 const auto setup=Clock::now();auto key=root+variant+voice+std::to_string(threads)+(stream?"stream":"offline")+decoder.cache_key()+p3_schedule+ref+refText+(icl?"icl":"speaker");bool reused=key==active&&session;
 if(!reused){release();ortts::ptq::apply(ptq);ortts::pack::environment(decoder,[](const char*k,const char*v){if(v)setenv(k,v,1);else unsetenv(k);});for(auto k:{"ORTTS_GROUPED_PREDICTOR_GGUF","ORTTS_GROUPED_PREDICTOR_PACKED","ORTTS_P3_PREDICTOR_SOURCE","ORTTS_P3_NATIVE_SHA256","ORTTS_P3_SCHEDULE","ORTTS_PRIVATE_NATIVE_BODY_Q4","ORTTS_PREDICTOR_CPU_REPACK","ORTTS_B0_STREAM_PREFIX_REFERENCE","ORTTS_B0_DISABLE_REPACK"})unsetenv(k);if(variant=="P3"){setenv("ORTTS_P3_PREDICTOR_SOURCE",(root+"/P3/predictor").c_str(),1);setenv("ORTTS_P3_SCHEDULE",p3_schedule.c_str(),1);}if(!predictor_sha.empty())setenv("ORTTS_P3_NATIVE_SHA256",predictor_sha.c_str(),1);setenv("ORTTS_FFN_PUREC_M1","0",1);setenv("ORTTS_NATIVE_PREDICTOR_PACKED","1",1);setenv("ORTTS_CPU_PERSISTENT_POOL","0",1);setenv("ORTTS_CPU_TCONV_GEMM","1",1);setenv("ORTTS_PRIVATE_FAST_BACKEND","cpu",1);setenv("ORTTS_PRIVATE_BASE_DETOK_GGUF",(decoder.dequant_bundle.empty()?root+"/native/tokenizer-LFM2.5-Audio-1.5B-Q4_0.gguf":std::string{}).c_str(),1);setenv("ORTTS_PRIVATE_BRIDGE_MANIFEST_SHA256",(decoder.dequant_bundle.empty()?sha:decoder.dequant_sha).c_str(),1);
 check(audiocpp_registry_create(nullptr,&reg));audiocpp_model_config mc{"qwen3_tts",nullptr,nullptr,nullptr};check(audiocpp_model_load(reg,(root+"/native/model.gguf").c_str(),&mc,nullptr,&model));active_model_root=root;auto*o=audiocpp_options_create();if(!o)throw std::runtime_error("options allocation");try{auto opt=[&](const char*k,const std::string&v){check(audiocpp_options_set(o,k,v.c_str()));};if(ref.empty())opt("qwen3_tts.fixed_speaker_f32",speakerPath);opt("qwen3_tts.lfm_b0_bundle",decoder.dequant_bundle.empty()?root+"/native/bridge":decoder.dequant_bundle);if(decoder.dequant_bundle.empty()){opt("qwen3_tts.lfm_b0_detokenizer_gguf",root+"/native/tokenizer-b260k-MIXED_Q4_0.gguf");opt("qwen3_tts.lfm_b0_vocoder_gguf",root+"/native/vocoder-LFM2.5-Audio-1.5B-Q4_0.gguf");opt("qwen3_tts.lfm_b0_base_detok_gguf",root+"/native/tokenizer-LFM2.5-Audio-1.5B-Q4_0.gguf");opt("qwen3_tts.lfm_b0_bridge_manifest_sha256",sha);}else{opt("qwen3_tts.lfm_b0_base_detok_gguf","");opt("qwen3_tts.lfm_b0_bridge_manifest_sha256",decoder.dequant_sha);}if(decoder.liquid()){opt("qwen3_tts.lc_variant",decoder.variant=="base"?"base100k":"expanded120k");opt("qwen3_tts.lc_assets",decoder.assets);}if(variant=="P3"){opt("qwen3_tts.p3_predictor_source",root+"/P3/predictor");opt("qwen3_tts.p3_schedule",p3_schedule);}if(!predictor_sha.empty())opt("qwen3_tts.p3_native_sha256",predictor_sha);opt("qwen3_tts.native_predictor_packed","1");opt("qwen3_tts.private_fast_backend","cpu");opt("qwen3_tts.b0_disable_repack","0");opt("qwen3_tts.lazy_import_scratch",ptq.lazy?"1":"0");if(ptq.present)opt("qwen3_tts.qa_expect_talker_type",std::to_string(ptq.type));for(auto p:ortts::inference::session_defaults)opt(p.first,p.second);audiocpp_backend_config bc{"cpu",0,threads};check(audiocpp_session_create(model,"tts",stream?"streaming":"offline",&bc,o,&session));}catch(...){audiocpp_options_free(o);release();throw;}audiocpp_options_free(o);active=key;
 }
 auto lang=ortts::language::resolve_language("auto",text);
 double setup_ms=ms(setup);auto*q=audiocpp_request_create();if(!q)throw std::runtime_error("request allocation");audiocpp_result*y=nullptr;try{check(audiocpp_request_set_text(q,text.c_str(),nullptr));for(auto p:{std::pair{"x_vector_only_mode","true"},{"language",lang.c_str()},{"max_tokens","513"},{"do_sample","true"},{"temperature","0.9"},{"top_k","50"},{"top_p","0.9"},{"repetition_penalty","1.05"},{"subtalker_do_sample","false"}})check(audiocpp_request_set_option(q,p.first,p.second));check(audiocpp_request_set_option(q,"seed",std::to_string(seed).c_str()));
 if(!ref.empty()){auto a=referenceWav(ref);check(audiocpp_request_set_voice_audio(q,a.pcm.data(),a.pcm.size()/a.channels,a.rate,a.channels));check(audiocpp_request_set_option(q,"x_vector_only_mode",icl?"false":"true"));if(icl)check(audiocpp_request_set_option(q,"reference_text",refText.c_str()));}
 Capture c{e,sink,nullptr,Clock::now()};if(stream){check(audiocpp_request_set_option(q,"stream_frames_per_event","3"));check(audiocpp_request_set_option(q,"stream_chunk_policy","fixed"));auto cl=e->GetObjectClass(sink);c.method=e->GetMethodID(cl,"onPcm","([FI)V");e->DeleteLocalRef(cl);if(!c.method)throw std::runtime_error("PCM sink unavailable");check(audiocpp_stream_set_callback(session,callback,&c));auto status=audiocpp_stream_start(session,q);std::string stream_error=status==AUDIOCPP_OK?std::string{}:std::string(audiocpp_last_error());auto cleanup_status=audiocpp_stream_set_callback(session,nullptr,nullptr);if(status!=AUDIOCPP_OK)throw std::runtime_error(stream_error.empty()?"语音合成失败，请检查所选模型与参考模式":stream_error);check(cleanup_status);check(audiocpp_stream_finish(session,&y));}else check(audiocpp_session_run(session,q,&y));double wall=ms(c.start);const float*pcm=nullptr;size_t n=0;int sr=0,ch=0;check(audiocpp_result_audio(y,&pcm,&n,&sr,&ch));if(!n||sr!=24000||ch!=1)throw std::runtime_error("result schema");for(size_t i=0;i<n;i++)if(!std::isfinite(pcm[i]))throw std::runtime_error("nonfinite PCM");if(stream){if(c.failed||c.chunks<2||c.pcm.size()!=n)throw std::runtime_error("incomplete incremental PCM");for(size_t i=0;i<n;i++)if(c.pcm[i]!=pcm[i])throw std::runtime_error("callback/final mismatch");}savewav(out+"/sample.wav",pcm,n);std::string eosStr=(n>0?"eos":"UNKNOWN_OR_NON_EOS");{using StopReasonFn=const char*(*)(void);if(auto* fn=reinterpret_cast<StopReasonFn>(dlsym(RTLD_DEFAULT,"audiocpp_ortts_last_stop_reason"))){const char* r=fn();if(r&&*r&&std::strcmp(r,"unknown")!=0)eosStr=r;}}if(eosStr=="eos"&&debugLog){std::ifstream f(trace);std::string log((std::istreambuf_iterator<char>(f)),{});auto p=log.rfind("observed_stop_reason ");if(p!=std::string::npos&&log.substr(p+21,3)!="eos")eosStr="UNKNOWN_OR_NON_EOS";}bool eos=(eosStr=="eos");double gen_ms=std::max(0.0,wall-c.callback_ms);double sust_rtf=(stream&&c.first>=0.0&&n>c.first_chunk_samples)?std::max(0.0,wall-c.first)/1000.0/(double(n-c.first_chunk_samples)/24000.0):-1.0;struct rusage usage{};getrusage(RUSAGE_SELF,&usage);std::ostringstream s;s<<"{\"variant\":\""<<variant<<"\",\"voice\":\""<<voice<<"\",\"language\":\""<<lang<<"\",\"streaming\":"<<(stream?"true":"false")<<",\"setup_ms\":"<<setup_ms<<",\"session_reused\":"<<(reused?"true":"false")<<",\"api_ms\":"<<wall<<",\"audio_s\":"<<double(n)/24000<<",\"RTF\":"<<wall/1000/(double(n)/24000)<<",\"sustained_RTF\":"<<(sust_rtf>=0.0?std::to_string(sust_rtf):std::string("null"))<<",\"first_chunk_samples\":"<<c.first_chunk_samples<<",\"pcm_sink_wall_ms\":"<<c.callback_ms<<",\"generation_ms\":"<<gen_ms<<",\"generation_RTF\":"<<gen_ms/1000/(double(n)/24000)<<",\"first_pcm_ms\":"<<(stream?std::to_string(c.first):"null")<<",\"chunks\":"<<c.chunks<<",\"samples\":"<<n<<",\"sample_rate\":24000,\"EOS\":\""<<eosStr<<"\",\"reached_eos\":"<<(eos?"true":"false")<<",\"callback_concat_exact\":"<<(stream?"true":"null")<<",\"peak_RSS_KiB\":"<<usage.ru_maxrss<<",\"threads\":"<<threads<<",\"backend\":\"CPU\"}";auto result=s.str();std::ofstream(out+"/native-report.json")<<result;audiocpp_result_free(y);audiocpp_request_free(q);return e->NewStringUTF(result.c_str());}catch(...){audiocpp_result_free(y);audiocpp_request_free(q);if(session){(void)audiocpp_stream_set_callback(session,nullptr,nullptr);(void)audiocpp_stream_reset(session);}throw;}
 }catch(const std::exception&x){if(!e->ExceptionCheck())e->ThrowNew(e->FindClass("java/lang/IllegalStateException"),x.what());return nullptr;}}

#if ORTTS_WITH_SPEECH
namespace {
std::mutex speechPointers;std::string speechTtsKey,speechAsrKey;uint64_t asrLoads=0,asrReuses=0;
ortts_tts *speechTts=nullptr;ortts_asr *speechAsr=nullptr;ortts_asr_stream *speechStream=nullptr;
void speechCheck(ortts_status s){if(s!=ORTTS_OK)throw std::runtime_error(ortts_last_error());}
jstring unicode(JNIEnv*e,const std::string&s){auto u=std::wstring_convert<std::codecvt_utf8_utf16<char16_t>,char16_t>{}.from_bytes(s);return e->NewString(reinterpret_cast<const jchar*>(u.data()),u.size());}
void speechError(JNIEnv*e,const std::exception&x){if(!e->ExceptionCheck())e->ThrowNew(e->FindClass("java/lang/IllegalStateException"),x.what());}
void speechClose(){
 std::lock_guard<std::mutex>guard(speechPointers);
 ortts_tts_free(speechTts);speechTts=nullptr;speechTtsKey.clear();speechAsrKey.clear();ortts_asr_free(speechAsr);speechAsr=nullptr;ortts_asr_stream_free(speechStream);speechStream=nullptr;
}
struct SpeechRuntimeScope {
 bool had_tmp=false;std::string old_tmp;
 SpeechRuntimeScope(){const char* value=std::getenv("TMPDIR");had_tmp=value!=nullptr;if(value)old_tmp=value;}
 ~SpeechRuntimeScope(){(void)audiocpp_ortts_trace_file(nullptr);if(had_tmp)(void)setenv("TMPDIR",old_tmp.c_str(),1);else (void)unsetenv("TMPDIR");}
};
std::string optionalMilliseconds(double value){if(value<0)return "null";std::ostringstream out;out<<value;return out.str();}
struct SpeechSink{JNIEnv*env;jobject object;jmethodID method;std::vector<float>pcm;size_t chunks=0;};
int speechPcm(void*user,const float*pcm,size_t n,int32_t rate,int32_t channels){
 auto&s=*static_cast<SpeechSink*>(user);if((channels!=1&&channels!=2)||n>INT32_MAX/size_t(channels))return 1;size_t count=n*channels;
 s.pcm.insert(s.pcm.end(),pcm,pcm+count);++s.chunks;
 jfloatArray a=s.env->NewFloatArray(count);if(!a)return 1;s.env->SetFloatArrayRegion(a,0,count,pcm);s.env->CallVoidMethod(s.object,s.method,a,rate,channels);s.env->DeleteLocalRef(a);return s.env->ExceptionCheck()?1:0;
}
int speechText(void*user,const ortts_asr_stream_event*v){
 auto&s=*static_cast<SpeechSink*>(user);jstring t=unicode(s.env,v->text);if(!t)return 1;s.env->CallVoidMethod(s.object,s.method,t,v->endpoint,jlong(v->segment_id));s.env->DeleteLocalRef(t);return s.env->ExceptionCheck()?1:0;
}
SpeechSink textSink(JNIEnv*e,jobject sink){auto c=e->GetObjectClass(sink);auto method=e->GetMethodID(c,"onText","(Ljava/lang/String;IJ)V");e->DeleteLocalRef(c);if(!method)throw std::runtime_error("ASR sink unavailable");return {e,sink,method};}
std::string speechAffinity(){std::ifstream f("/proc/thread-self/status");std::string line;while(std::getline(f,line))if(line.rfind("Cpus_allowed_list:",0)==0)return line.substr(line.find_first_not_of("\t ",18));return "UNKNOWN";}
}
#endif
extern "C" JNIEXPORT jboolean JNICALL Java_com_orient_ortts_demo_SpeechBridge_available(JNIEnv*,jclass){
#if ORTTS_WITH_SPEECH
 return ortts_speech_abi_version()==1&&ortts_asr_stream_abi_version()==1;
#else
 return JNI_FALSE;
#endif
}
extern "C" JNIEXPORT void JNICALL Java_com_orient_ortts_demo_SpeechBridge_cancel(JNIEnv*,jclass){
#if ORTTS_WITH_SPEECH
 std::lock_guard<std::mutex>guard(speechPointers);ortts_tts_cancel(speechTts);ortts_asr_cancel(speechAsr);ortts_asr_stream_cancel(speechStream);
#endif
}
extern "C" JNIEXPORT void JNICALL Java_com_orient_ortts_demo_SpeechBridge_close(JNIEnv*e,jclass){
#if ORTTS_WITH_SPEECH
 std::lock_guard<std::mutex>guard(mu);try{speechClose();}catch(const std::exception&x){speechError(e,x);}
#endif
}
extern "C" JNIEXPORT jstring JNICALL Java_com_orient_ortts_demo_SpeechBridge_environment(JNIEnv*e,jclass){
#if ORTTS_WITH_SPEECH
 return e->NewStringUTF(speechAffinity().c_str());
#else
 return e->NewStringUTF("Speech disabled");
#endif
}
extern "C" JNIEXPORT jstring JNICALL Java_com_orient_ortts_demo_SpeechBridge_synthesize(JNIEnv*e,jclass,jstring familyJ,jstring libraryJ,jstring dataJ,jstring identityJ,jstring pathJ,jstring voiceJ,jstring textJ,jboolean streaming,jobject sink,jstring outJ,jstring referenceJ,jstring referenceTextJ,jstring cacheJ,jint threads){
#if ORTTS_WITH_SPEECH
 std::lock_guard<std::mutex>guard(mu);ortts_speech_audio*audio=nullptr;
 try{
  release();auto family=str(e,familyJ),library=str(e,libraryJ),data=str(e,dataJ),identity=str(e,identityJ),path=str(e,pathJ),voice=str(e,voiceJ),text=str(e,textJ),out=str(e,outJ);
  SpeechRuntimeScope runtime_scope;bool moss=family=="moss_tts_nano";auto cache=str(e,cacheJ);if(cache.empty()||!std::filesystem::path(cache).is_absolute())throw std::runtime_error("Private cache required");std::filesystem::create_directories(cache);setenv("TMPDIR",cache.c_str(),1);check(audiocpp_ortts_trace_file(nullptr));{std::ofstream fresh(out+".trace.log",std::ios::trunc);if(!fresh)throw std::runtime_error("Private trace not writable");}check(audiocpp_ortts_trace_file((out+".trace.log").c_str()));
  speech_pcm::Audio reference;auto referenceText=str(e,referenceTextJ);if(moss){reference=speech_pcm::load(str(e,referenceJ));if(referenceText.empty())throw std::runtime_error("Missing reference transcript");}
  if(threads<1||threads>8)throw std::runtime_error("Invalid speech threads");auto affinity=speechAffinity();
  ortts_speech_option weight{"moss_tts_nano.weight_type","f32"};
  ortts_speech_config c{};c.struct_size=sizeof(c);c.family=family.c_str();c.espeak_library=library.empty()?nullptr:library.c_str();c.espeak_data=data.empty()?nullptr:data.c_str();c.model_path=path.c_str();c.threads=threads;c.streaming=streaming;if(moss){c.session_options=&weight;c.session_option_count=1;}
  auto setup=Clock::now();std::string key=family+"|"+path+"|"+library+"|"+data+"|"+identity+"|"+std::to_string(streaming)+"|"+std::to_string(threads);bool reused=speechTts&&speechTtsKey==key;
  if(!reused){speechClose();ortts_tts*created=nullptr;speechCheck(ortts_tts_create(&c,&created));std::lock_guard<std::mutex>p(speechPointers);speechTts=created;speechTtsKey=key;}ortts_tts*engine=speechTts;
  double setup_ms=ms(setup);auto cl=e->GetObjectClass(sink);auto method=e->GetMethodID(cl,"onPcm","([FII)V");e->DeleteLocalRef(cl);if(!method)throw std::runtime_error("PCM sink unavailable");SpeechSink receiver{e,sink,method};
  ortts_tts_request request{};request.struct_size=sizeof(request);request.text=text.c_str();request.language=moss?"auto":voice.size()&&voice[0]=='z'?"zh":"en";request.voice_id=(moss||family=="piper_tts")?nullptr:voice.c_str();request.seed_set=1;request.seed=moss?1234:42;ortts_speech_option maximum{"max_tokens","1024"};if(moss){request.reference_pcm=reference.samples.data();request.reference_frames=reference.frames();request.reference_sample_rate=reference.rate;request.reference_channels=reference.channels;request.reference_text=referenceText.c_str();request.options=&maximum;request.option_count=1;}
  speechCheck(ortts_tts_synthesize(engine,&request,streaming?speechPcm:nullptr,&receiver,&audio));
  const float*pcm=ortts_speech_audio_samples(audio);size_t n=ortts_speech_audio_frames(audio);int rate=ortts_speech_audio_sample_rate(audio),channels=ortts_speech_audio_channels(audio);
  if(!streaming&&speechPcm(&receiver,pcm,n,rate,channels))throw std::runtime_error("Playback callback failed");
  if(receiver.pcm.size()!=n*channels||!std::equal(receiver.pcm.begin(),receiver.pcm.end(),pcm))throw std::runtime_error("Callback/final PCM mismatch");
  speech_pcm::save(out,pcm,n,rate,channels);ortts_metrics metrics{};speechCheck(ortts_speech_audio_metrics(audio,&metrics));
  check(audiocpp_ortts_trace_file(nullptr));std::string stop="UNKNOWN";if(moss){auto log=speech_pcm::read(out+".trace.log");bool any=false,cap=false;std::istringstream lines(log);std::string line;while(std::getline(lines,line))if(line.find("moss_tts_nano.chunk.stop_reason")!=std::string::npos){any=true;if(line.find(" eoc")==std::string::npos&&line.find("=eoc")==std::string::npos)cap=true;}stop=cap?"max_new_frames":any?"eoc":"UNKNOWN";}
  rusage usage{};getrusage(RUSAGE_SELF,&usage);std::ostringstream report;report<<"{\"family\":\""<<family<<"\",\"engine_reused\":"<<(reused?"true":"false")<<",\"load_session_ms\":"<<setup_ms<<",\"audio_s\":"<<double(n)/rate<<",\"frames\":"<<n<<",\"channels\":"<<channels<<",\"samples\":"<<n*channels<<",\"api_ms\":"<<metrics.api_ms<<",\"sample_rate\":"<<rate<<",\"RTF\":"<<metrics.api_ms/(1000.0*n/rate)<<",\"first_pcm_ms\":"<<optionalMilliseconds(metrics.first_pcm_ms)<<",\"callback_chunks\":"<<receiver.chunks<<",\"callback_final_exact\":true,\"streaming\":"<<(streaming?"true":"false")<<",\"threads\":"<<threads<<",\"affinity\":\""<<affinity<<"\",\"peak_RSS_KiB\":"<<usage.ru_maxrss<<",\"stop_reason\":\""<<stop<<"\"}";
  ortts_speech_audio_free(audio);audio=nullptr;return unicode(e,report.str());
 }catch(const std::exception&x){ortts_speech_audio_free(audio);speechClose();speechError(e,x);return nullptr;}
#else
 e->ThrowNew(e->FindClass("java/lang/IllegalStateException"),"Speech feature disabled");return nullptr;
#endif
}
extern "C" JNIEXPORT void JNICALL Java_com_orient_ortts_demo_SpeechBridge_openAsrProfile(JNIEnv*e,jclass,jstring familyJ,jstring pathJ,jstring profileJ){
#if ORTTS_WITH_SPEECH
 std::lock_guard<std::mutex>guard(mu);try{
   auto family=str(e,familyJ),path=str(e,pathJ),profile=str(e,profileJ);auto key=family+"\n"+path+"\n"+profile;
  if(key==speechAsrKey&&(speechAsr||speechStream)){++asrReuses;if(speechStream)speechCheck(ortts_asr_stream_reset(speechStream));else speechCheck(ortts_asr_reset(speechAsr));return;}
  release();speechClose();bool streaming=family=="moonshine_asr"||family=="zipformer_bilingual"||family=="streaming_paraformer";
   ortts_speech_config c{};c.struct_size=sizeof(c);c.family=family.c_str();c.model_path=path.c_str();c.threads=family=="moonshine_asr"?4:2;c.streaming=streaming;
   ortts_speech_option decoder{"qwen3_asr.decoder_profile",profile.c_str()};if(family=="qwen3_asr"){c.session_options=&decoder;c.session_option_count=1;}
  if(streaming){ortts_asr_stream*engine=nullptr;ortts_asr_stream_config settings{sizeof(settings),400,1000,15000,0,0.003F};speechCheck(ortts_asr_stream_create(&c,family!="moonshine_asr"?&settings:nullptr,&engine));std::lock_guard<std::mutex>p(speechPointers);speechStream=engine;}
   else{if(family!="sense_asr"&&family!="qwen3_asr")throw std::runtime_error("Unsupported Demo ASR");ortts_asr*engine=nullptr;speechCheck(ortts_asr_create(&c,&engine));std::lock_guard<std::mutex>p(speechPointers);speechAsr=engine;}
  speechAsrKey=key;++asrLoads;
 }catch(const std::exception&x){speechClose();speechError(e,x);}
#endif
}
extern "C" JNIEXPORT void JNICALL Java_com_orient_ortts_demo_SpeechBridge_accept(JNIEnv*e,jclass,jfloatArray input,jint count,jobject sink){
#if ORTTS_WITH_SPEECH
 std::lock_guard<std::mutex>guard(mu);jfloat*p=nullptr;
 try{if(!input||count<=0||count>e->GetArrayLength(input)||count>32000)throw std::runtime_error("Invalid ASR chunk");p=e->GetFloatArrayElements(input,nullptr);if(!p)throw std::bad_alloc();auto receiver=textSink(e,sink);if(speechStream)speechCheck(ortts_asr_stream_accept(speechStream,p,count,speechText,&receiver));else if(speechAsr)speechCheck(ortts_asr_accept(speechAsr,p,count));else throw std::runtime_error("ASR is not open");e->ReleaseFloatArrayElements(input,p,JNI_ABORT);
 }catch(const std::exception&x){if(p)e->ReleaseFloatArrayElements(input,p,JNI_ABORT);speechError(e,x);}
#endif
}
extern "C" JNIEXPORT void JNICALL Java_com_orient_ortts_demo_SpeechBridge_finish(JNIEnv*e,jclass,jobject sink){
#if ORTTS_WITH_SPEECH
 std::lock_guard<std::mutex>guard(mu);ortts_transcript*result=nullptr;
 try{auto receiver=textSink(e,sink);if(speechStream)speechCheck(ortts_asr_stream_finish(speechStream,speechText,&receiver));else if(speechAsr){speechCheck(ortts_asr_finish(speechAsr,nullptr,&result));ortts_asr_stream_event event{sizeof(event),ORTTS_ASR_FLUSH,0,0,0,1,ortts_transcript_text(result),"auto"};speechText(&receiver,&event);ortts_transcript_free(result);result=nullptr;}else throw std::runtime_error("ASR is not open");
 }catch(const std::exception&x){ortts_transcript_free(result);speechError(e,x);}
#endif
}

extern "C" JNIEXPORT void JNICALL Java_com_orient_ortts_demo_SpeechBridge_endTask(JNIEnv*,jclass){
#if ORTTS_WITH_SPEECH
 std::lock_guard<std::mutex>guard(mu);std::lock_guard<std::mutex>p(speechPointers);
 // Retain the sole ASR model for bounded foreground reuse. close() owns release.
#endif
}

extern "C" JNIEXPORT void JNICALL Java_com_orient_ortts_demo_SpeechBridge_resetAsr(JNIEnv* e,jclass){
#if ORTTS_WITH_SPEECH
 std::lock_guard<std::mutex> guard(mu);try{
  if(speechStream)speechCheck(ortts_asr_stream_reset(speechStream));
  else if(speechAsr)speechCheck(ortts_asr_reset(speechAsr));
  else throw std::runtime_error("No ASR handle to reset");
 }catch(const std::exception&x){speechError(e,x);}
#endif
}

extern "C" JNIEXPORT jstring JNICALL Java_com_orient_ortts_demo_SpeechBridge_capabilities(JNIEnv*e,jclass){
#if ORTTS_WITH_SPEECH
 return e->NewStringUTF(ortts_speech_catalog_json());
#else
 return e->NewStringUTF(R"({"schema":1,"tts":[],"asr":[],"disabled":true})");
#endif
}

extern "C" JNIEXPORT jstring JNICALL Java_com_orient_ortts_demo_SpeechBridge_residency(JNIEnv*e,jclass){
#if ORTTS_WITH_SPEECH
 std::lock_guard<std::mutex>guard(mu);std::ostringstream s;s<<"{\"loads\":"<<asrLoads<<",\"reuses\":"<<asrReuses<<",\"asr_resident\":"<<((speechAsr||speechStream)?"true":"false")<<"}";return unicode(e,s.str());
#else
 return e->NewStringUTF("{\"disabled\":true}");
#endif
}
