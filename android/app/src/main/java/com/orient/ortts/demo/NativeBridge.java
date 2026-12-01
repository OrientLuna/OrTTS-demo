package com.orient.ortts.demo;
final class NativeBridge {
 private static boolean loaded;
 static synchronized void ensureLoaded()throws java.io.IOException{
  if(loaded)return;
  try{
   String profile=BuildConfig.NATIVE_CPU_PROFILE;
   if(!profile.equals("arm64-auto")&&!profile.equals("arm64-baseline")&&!DeviceSupport.supportsCurrentRuntime()){
    String required=profile.equals("arm64-dotprod")?"DotProd、FP16":"DotProd、I8MM、FP16";
    throw new java.io.IOException("当前设备不支持此安装包需要的 CPU 指令集（"+required+"）。");
   }
   System.loadLibrary("ortts_jni");loaded=true;
  }catch(LinkageError e){throw new java.io.IOException("无法加载语音引擎："+e.getMessage(),e);}
 }
  interface PcmSink {
    void onPcm(float[] pcm,int rate);
    default void onPcm(float[] pcm,int rate,int channels){if(channels!=1)throw new IllegalArgumentException("Sink requires mono");onPcm(pcm,rate);}
  }
 static String run(String root,String variant,String voice,String text,int threads,long seed,boolean streaming,PcmSink sink,String out,String bridgeSha)throws java.io.IOException{ensureLoaded();return runNative(root,variant,voice,text,threads,seed,streaming,sink,out,bridgeSha,"","",false);}
 static synchronized void release(){if(loaded)releaseNative();}
 static boolean supportsLiquidCodec()throws java.io.IOException{ensureLoaded();return supportsLiquidCodecNative();}
 private static native boolean supportsLiquidCodecNative();
 static boolean supportsFourRound(){try{ensureLoaded();return supportsFourRoundNative();}catch(Throwable ignored){return false;}}
 private static native boolean supportsFourRoundNative();
 static void cloneSpeakerPcm(String root,float[] pcm,int rate,int channels,int threads,String outF32)throws java.io.IOException{ensureLoaded();cloneSpeakerPcmNative(root,pcm,rate,channels,threads,outF32);}
 static void cloneSpeakerWav(String root,String wavPath,int threads,String outF32)throws java.io.IOException{ensureLoaded();cloneSpeakerWavNative(root,wavPath,threads,outF32);}
 private static native void cloneSpeakerPcmNative(String root,float[] pcm,int rate,int channels,int threads,String outF32);
 private static native void cloneSpeakerWavNative(String root,String wavPath,int threads,String outF32);
 static String runReference(String root,String variant,String voice,String text,int threads,long seed,boolean streaming,PcmSink sink,String out,String bridgeSha,String ref,String refText,boolean icl)throws java.io.IOException{ensureLoaded();return runNative(root,variant,voice,text,threads,seed,streaming,sink,out,bridgeSha,ref,refText,icl);}
 private static native String runNative(String root,String variant,String voice,String text,int threads,long seed,boolean streaming,PcmSink sink,String out,String bridgeSha,String ref,String refText,boolean icl);
  private static native void releaseNative();
  static void cpuModuleForQA(String module)throws java.io.IOException{
   if(!BuildConfig.DEBUG||!BuildConfig.NATIVE_CPU_PROFILE.equals("arm64-auto"))throw new java.io.IOException("CPU override is QA auto-only");
   ensureLoaded();cpuModuleForQANative(module);
  }
  private static native void cpuModuleForQANative(String module);
}
