package com.orient.ortts.demo;
import android.Manifest;
import android.app.*;
import android.content.*;
import android.content.pm.PackageManager;
import android.media.*;
import android.net.Uri;
import android.os.*;
import android.view.*;
import android.widget.*;
import org.json.*;
import java.io.*;
import java.nio.ByteBuffer;
import java.nio.ByteOrder;
import java.nio.file.Files;
import java.util.*;
import java.util.concurrent.*;
import java.util.concurrent.atomic.AtomicBoolean;

 public class MainActivity extends Activity {
  static final ExecutorService worker=Executors.newSingleThreadExecutor();static final AtomicBoolean busy=new AtomicBoolean();
  private final Handler ui=new Handler(Looper.getMainLooper());private LinearLayout box;private TextView status;private Spinner model,variant,voice;private TextView modelHint;private JSONArray catalog=new JSONArray();private boolean modelSpinnerReady,manualPack,skipModelSelection,showingFourRoundPack;private EditText text,url;private CheckBox streaming;private MediaPlayer replay;
  private ScrollView orttsTab;private SpeechTabPanel ttsTab,asrTab;private final Button[] tabButtons=new Button[3];private int activeTab=0;private boolean tabsLocked;
  private static final class PlaybackTask {final AtomicBoolean cancelled=new AtomicBoolean();volatile StreamingPlayer player;}
 private static final class PlaybackCancelled extends IOException {PlaybackCancelled(){super("Playback cancelled");}}
 private volatile PlaybackTask activePlayback;private Button stopPlaybackButton;
 private Button exportVoiceButton;
 private void stopPlayback(){PlaybackTask task=activePlayback;if(task!=null){task.cancelled.set(true);StreamingPlayer p=task.player;if(p!=null)p.requestStop();stopPlaybackButton.setEnabled(false);message(UiLang.tr(this,"正在停止合成与播放…","Stopping synthesis & playback…"));}}
 private ModelManager manager;private File latest;private String catalogSelectionKey="";private JSONArray pendingCatalog;private boolean catalogRefreshing;
 private final ExecutorService catalogWorker=Executors.newSingleThreadExecutor();
 private interface Job {void run()throws Exception;}
 private void message(String s){ui.post(()->{if(status!=null)status.setText(s);});}
 private void button(String name,Job job){Button b=new Button(this);b.setText(name);b.setOnClickListener(v->submit(job,null));box.addView(b);}
 private void submit(Job job,String testId){if(!busy.compareAndSet(false,true)){message(UiLang.tr(this,"请等待当前任务完成","Please wait for current task"));return;}getWindow().addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON);for(int k=0;k<box.getChildCount();k++)setEnabledDeep(box.getChildAt(k),false);worker.execute(()->{JSONObject result=new JSONObject();try{job.run();result.put("ok",true);}catch(Exception e){String msg=e.getMessage();boolean cancelled=e instanceof PlaybackCancelled;message(cancelled?UiLang.tr(this,"已停止，可再次合成","Stopped, ready to synthesize"):ErrorMessages.display(msg));try{result.put("ok",false).put("status",cancelled?"cancelled":"error").put("error",String.valueOf(msg));}catch(Exception ignored){}}finally{if(testId!=null){try{File d=new File(getFilesDir(),"qa");d.mkdirs();Files.write(new File(d,testId+".json").toPath(),result.toString().getBytes(java.nio.charset.StandardCharsets.UTF_8));}catch(Exception ignored){}}busy.set(false);ui.post(()->{if(busy.get())return;getWindow().clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON);for(int k=0;k<box.getChildCount();k++)setEnabledDeep(box.getChildAt(k),true);if(stopPlaybackButton!=null)stopPlaybackButton.setEnabled(false);if(exportVoiceButton!=null)exportVoiceButton.setEnabled(hasClonedVoice());updateModelHint();if(pendingCatalog!=null){JSONArray ready=pendingCatalog;pendingCatalog=null;applyCatalog(ready);}});}});}
 private static void setEnabledDeep(View v,boolean enabled){v.setEnabled(enabled);if(v instanceof ViewGroup){ViewGroup vg=(ViewGroup)v;for(int i=0;i<vg.getChildCount();i++)setEnabledDeep(vg.getChildAt(i),enabled);}}
 private File clonedVoiceFile(){return new File(new File(getFilesDir(),"custom_voices"),"cloned.f32");}
 private boolean hasClonedVoice(){File f=clonedVoiceFile();return f.isFile()&&(f.length()==1024L*4L||f.length()==2048L*4L);}
 private void deleteDirRecursive(File f){if(f==null||!f.exists())return;File[] kids=f.listFiles();if(kids!=null)for(File k:kids)deleteDirRecursive(k);f.delete();}
 private ArrayAdapter<String> choiceAdapter(List<String> values){final boolean en=UiLang.isEn(this);return new ArrayAdapter<String>(this,android.R.layout.simple_spinner_dropdown_item,values){private View label(View v,int p){if(v instanceof TextView){String id=getItem(p);String label=id.equals("P3")?(en?"Light P3":"轻量版"):id.equals("P5")?(en?"Std P5":"标准版"):id.equals("female")?(en?"Female 1":"女声1"):id.equals("female_2")?(en?"Female 2":"女声2"):id.equals("male")?(en?"Male 1":"男声1"):id.equals("male_2")?(en?"Male 2":"男声2"):id.equals("cloned")?(en?"Cloned Voice":"克隆音色"):id;((TextView)v).setText(label);}return v;}public View getView(int p,View v,ViewGroup parent){return label(super.getView(p,v,parent),p);}public View getDropDownView(int p,View v,ViewGroup parent){return label(super.getDropDownView(p,v,parent),p);}};}
 private Spinner select(String[] values){Spinner s=new Spinner(this);s.setAdapter(choiceAdapter(Arrays.asList(values)));box.addView(s);return s;}
 private EditText input(String hint,String value){EditText e=new EditText(this);e.setHint(hint);e.setText(value);box.addView(e);return e;}
 private void switchTab(int index){
  if(tabsLocked||busy.get())return;
  if(activeTab==1&&ttsTab!=null)ttsTab.onTabDeactivated();
  if(activeTab==2&&asrTab!=null)asrTab.onTabDeactivated();
  activeTab=index;
  if(orttsTab!=null)orttsTab.setVisibility(index==0?View.VISIBLE:View.GONE);
  if(ttsTab!=null)ttsTab.root.setVisibility(index==1?View.VISIBLE:View.GONE);
  if(asrTab!=null)asrTab.root.setVisibility(index==2?View.VISIBLE:View.GONE);
  if(index==1&&ttsTab!=null)ttsTab.onTabActivated();
  if(index==2&&asrTab!=null)asrTab.onTabActivated();
  for(int i=0;i<tabButtons.length;i++){
   if(tabButtons[i]==null)continue;
   boolean selected=(i==index);
   tabButtons[i].setBackgroundTintList(android.content.res.ColorStateList.valueOf(selected?0xff2365df:0xffe9edf5));
   tabButtons[i].setTextColor(selected?android.graphics.Color.WHITE:0xff2d3748);
  }
 }
 private void setTabsLocked(boolean locked){
  tabsLocked=locked;
  ui.post(()->{for(Button tb:tabButtons)if(tb!=null)tb.setEnabled(!locked);});
 }
 @Override public void onCreate(Bundle b){super.onCreate(b);
  float density=getResources().getDisplayMetrics().density;
  LinearLayout root=new LinearLayout(this);root.setOrientation(LinearLayout.VERTICAL);root.setFitsSystemWindows(true);setContentView(root);
  LinearLayout header=new LinearLayout(this);header.setOrientation(LinearLayout.HORIZONTAL);header.setGravity(Gravity.CENTER_VERTICAL);
  int hPad=(int)(16*density),vPad=(int)(10*density);header.setPadding(hPad,vPad,hPad,vPad);header.setBackgroundColor(0xfff7f9fc);
  ImageView logo=new ImageView(this);logo.setImageResource(R.drawable.ortts_logo);logo.setScaleType(ImageView.ScaleType.FIT_CENTER);
  int logoSize=(int)(40*density);LinearLayout.LayoutParams lp=new LinearLayout.LayoutParams(logoSize,logoSize);lp.rightMargin=(int)(12*density);header.addView(logo,lp);
  LinearLayout titleCol=new LinearLayout(this);titleCol.setOrientation(LinearLayout.VERTICAL);
  TextView title=new TextView(this);title.setText("OrTTS "+BuildConfig.VERSION_NAME);title.setTextSize(22);title.setTextColor(0xff111827);titleCol.addView(title);
  TextView subTitle=new TextView(this);subTitle.setText(UiLang.tr(this,"本地离线语音合成与识别","Offline Neural TTS & ASR"));subTitle.setTextSize(12);subTitle.setTextColor(0xff6b7280);titleCol.addView(subTitle);
  header.addView(titleCol,new LinearLayout.LayoutParams(0,LinearLayout.LayoutParams.WRAP_CONTENT,1f));
  Button langBtn=new Button(this);langBtn.setText(UiLang.tr(this,"EN","中文"));langBtn.setTextSize(12);langBtn.setOnClickListener(v->{if(busy.get()||tabsLocked){message(UiLang.tr(this,"请等待当前任务完成","Please wait for current task"));return;}getPreferences(0).edit().putInt("active_tab",activeTab).apply();UiLang.toggle(this);});header.addView(langBtn);
  root.addView(header);

  LinearLayout nav=new LinearLayout(this);nav.setOrientation(LinearLayout.HORIZONTAL);nav.setBackgroundColor(0xfff7f9fc);
  int navPad=(int)(6*density);nav.setPadding(navPad,0,navPad,navPad);
  String[] tabLabels={"OrTTS",UiLang.tr(this,"其他合成","Other TTS"),UiLang.tr(this,"语音识别","ASR")};
  for(int i=0;i<3;i++){
   final int tabIndex=i;
   Button tb=new Button(this);tb.setText(tabLabels[i]);tb.setTextSize(13);
   LinearLayout.LayoutParams tbp=new LinearLayout.LayoutParams(0,LinearLayout.LayoutParams.WRAP_CONTENT,1f);
   tbp.leftMargin=(int)(4*density);tbp.rightMargin=(int)(4*density);
   tb.setOnClickListener(v->switchTab(tabIndex));
   tabButtons[i]=tb;nav.addView(tb,tbp);
  }
  root.addView(nav,new LinearLayout.LayoutParams(LinearLayout.LayoutParams.MATCH_PARENT,LinearLayout.LayoutParams.WRAP_CONTENT));

  FrameLayout content=new FrameLayout(this);
  root.addView(content,new LinearLayout.LayoutParams(LinearLayout.LayoutParams.MATCH_PARENT,0,1f));

  orttsTab=new ScrollView(this);box=new LinearLayout(this);box.setOrientation(LinearLayout.VERTICAL);int pad=(int)(16*density);box.setPadding(pad,pad,pad,pad);orttsTab.addView(box);
  content.addView(orttsTab);

  boolean en=UiLang.isEn(this);
  TextView section=new TextView(this);section.setText(UiLang.tr(this,"OrTTS语音合成\n选择模型和声音，即可离线朗读","OrTTS Synthesis\nChoose a model and voice for offline playback"));section.setTextSize(18);box.addView(section);loadCatalog();String[] modelNames=new String[catalog.length()];for(int n=0;n<modelNames.length;n++)modelNames[n]=OwnModelCatalog.title(catalog.optJSONObject(n),en);model=select(modelNames);model.setSelection(Math.max(0,Math.min(getPreferences(0).getInt("model_index",defaultModelIndex()),modelNames.length-1)));variant=select(new String[]{"P3","P5"});voice=select(new String[]{"female","female_2","male","male_2"});
  LinearLayout cloneRow=new LinearLayout(this);cloneRow.setOrientation(LinearLayout.HORIZONTAL);
  Button importCloneBtn=new Button(this);importCloneBtn.setText(UiLang.tr(this,"导入音频克隆","Import Audio"));importCloneBtn.setTextSize(12);importCloneBtn.setOnClickListener(v->{if(!busy.get())confirmCloneConsent(()->ui.post(()->{Intent intent=new Intent(Intent.ACTION_OPEN_DOCUMENT).setType("audio/*").addCategory(Intent.CATEGORY_OPENABLE);startActivityForResult(intent,101);}));});
  Button recordCloneBtn=new Button(this);recordCloneBtn.setText(UiLang.tr(this,"录音6秒克隆","Record 6s"));recordCloneBtn.setTextSize(12);recordCloneBtn.setOnClickListener(v->{if(!busy.get())confirmCloneConsent(this::startRecordClone);});
  exportVoiceButton=new Button(this);exportVoiceButton.setText(UiLang.tr(this,"导出 .f32","Export .f32"));exportVoiceButton.setTextSize(12);exportVoiceButton.setEnabled(hasClonedVoice());exportVoiceButton.setOnClickListener(v->{if(!busy.get()&&hasClonedVoice()){Intent intent=new Intent(Intent.ACTION_CREATE_DOCUMENT).setType("application/octet-stream").addCategory(Intent.CATEGORY_OPENABLE).putExtra(Intent.EXTRA_TITLE,"custom_voice.f32");startActivityForResult(intent,102);}});
  LinearLayout.LayoutParams cw=new LinearLayout.LayoutParams(0,LinearLayout.LayoutParams.WRAP_CONTENT,1f);
  cloneRow.addView(importCloneBtn,cw);cloneRow.addView(recordCloneBtn,cw);cloneRow.addView(exportVoiceButton,cw);box.addView(cloneRow);
  text=input(UiLang.tr(this,"输入要朗读的文字","Enter text to synthesize"),UiLang.tr(this,"你好，欢迎使用 OrTTS。本地语音合成，让交流更加自然。","Hello, welcome to OrTTS. Local neural speech synthesis."));modelHint=new TextView(this);modelHint.setText(UiLang.tr(this,"P3 轻量版 · P5 原生预测器","P3 Light · P5 Native Predictor"));box.addView(modelHint);streaming=new CheckBox(this);streaming.setText(UiLang.tr(this,"边生成边播放","Stream while generating"));streaming.setChecked(true);box.addView(streaming);manager=new ModelManager(this,this::message);
  button(UiLang.tr(this,"合成语音","Synthesize"),()->synthesize(variant.getSelectedItem().toString(),voice.getSelectedItem().toString(),text.getText().toString(),streaming.isChecked(),null));
  stopPlaybackButton=new Button(this);stopPlaybackButton.setText(UiLang.tr(this,"停止合成 / 播放","Stop"));stopPlaybackButton.setEnabled(false);stopPlaybackButton.setOnClickListener(v->stopPlayback());box.addView(stopPlaybackButton);
  button(UiLang.tr(this,"播放上一条","Replay Last"),()->{if(latest==null)throw new IOException(UiLang.tr(this,"请先合成语音","Synthesize audio first"));ui.post(()->{try{if(replay!=null)replay.release();replay=new MediaPlayer();replay.setDataSource(latest.getPath());replay.prepare();replay.start();}catch(Exception e){message(UiLang.tr(this,"播放失败：","Playback failed: ")+e.getMessage());}});});
  String address="";try(InputStream in=getAssets().open("defaults.json")){ByteArrayOutputStream data=new ByteArrayOutputStream();byte[] buffer=new byte[4096];int count;while((count=in.read(buffer))!=-1)data.write(buffer,0,count);address=new JSONObject(new String(data.toByteArray(),java.nio.charset.StandardCharsets.UTF_8)).getString("manifest_url");}catch(Exception ignored){}
  manualPack=getPreferences(0).getBoolean("manual_pack",false);address=getPreferences(0).getString("manifest_url",address);boolean builtin=address.equals("https://modelscope.cn/models/OrientLuna/OrTTS-Qwen3-LFM-0.6B/resolve/v0.2.0-preview/DOWNLOAD_MANIFEST.json");for(int n=0;n<catalog.length();n++)builtin|=address.equals(catalog.optJSONObject(n).optString("manifest_url"));if(builtin)address=selectedModel().optString("manifest_url");url=input(UiLang.tr(this,"模型下载清单地址（可修改）","Manifest URL (editable)"),address);url.setSingleLine(false);url.setVisibility(View.GONE);button(UiLang.tr(this,"更换下载地址","Edit Manifest URL"),()->ui.post(()->url.setVisibility(url.getVisibility()==View.VISIBLE?View.GONE:View.VISIBLE)));
  DownloadSources.addSelector(this,box);
  Button downloadButton=new Button(this);downloadButton.setText(UiLang.tr(this,"下载 / 检查所选模型","Download / Verify"));box.addView(downloadButton);downloadButton.setOnClickListener(v->{if(busy.get())return;DownloadNetworkPolicy.confirm(this,allowed->submit(()->DownloadNetworkPolicy.run(allowed,()->{NativeBridge.ensureLoaded();downloadSelected(variant.getSelectedItem().toString());NativeBridge.release();message(UiLang.tr(this,"模型已准备好\n","Model ready\n")+manager.downloadSummary());}),null));});
  button(UiLang.tr(this,"导入本地权重 ZIP","Import Local ZIP"),()->ui.post(()->{Intent i=new Intent(Intent.ACTION_OPEN_DOCUMENT).setType("*/*").addCategory(Intent.CATEGORY_OPENABLE);startActivityForResult(i,100);}));
  try{if(manager.hasBundled())button(UiLang.tr(this,"准备内置权重","Prepare Bundled Assets"),()->{manager.importBundled();NativeBridge.release();message(UiLang.tr(this,"模型已准备好 · 解码器：","Model ready · Decoder: ")+manager.decoderLabel());});}catch(Exception ignored){}
  button(UiLang.tr(this,"查看版本详情","Version Info"),()->ui.post(()->new AlertDialog.Builder(this).setTitle(OwnModelCatalog.title(selectedModel(),UiLang.isEn(this))).setMessage(UiLang.tr(this,"模型：","Model: ")+selectedModel().optString("id")+UiLang.tr(this,"\n版本：","\nRevision: ")+selectedModel().optString("revision")+UiLang.tr(this,"\n解码器：","\nDecoder: ")+selectedModel().optString("decoder","liquidcodec")+UiLang.tr(this,"\n调度：","\nSchedule: ")+selectedModel().optString("schedule","serial")).setPositiveButton(UiLang.tr(this,"关闭","Close"),null).show()));button(UiLang.tr(this,"释放模型","Unload Model"),()->{NativeBridge.release();message(UiLang.tr(this,"已释放运行内存","Engine memory released"));});status=new TextView(this);status.setTextIsSelectable(true);box.addView(status);message(manager.current()==null?UiLang.tr(this,"首次使用请下载所选模型，或导入本地包。共享文件只下载一次。","Download a model or import a local pack. Shared files download once."):UiLang.tr(this,"模型已准备好 · 解码器：","Model ready · Decoder: ")+manager.decoderLabel());model.setOnItemSelectedListener(new AdapterView.OnItemSelectedListener(){public void onNothingSelected(AdapterView<?> p){}public void onItemSelected(AdapterView<?> p,View v,int position,long id){if(!modelSpinnerReady){modelSpinnerReady=true;skipModelSelection=false;updateModelHint();return;}if(skipModelSelection){skipModelSelection=false;updateModelHint();return;}if(busy.get())return;String nextKey=OwnModelCatalog.key(selectedModel());if(nextKey.equals(catalogSelectionKey)){updateModelHint();return;}catalogSelectionKey=nextKey;manualPack=false;getPreferences(0).edit().putBoolean("manual_pack",false).putInt("model_index",position).apply();url.setText(selectedModel().optString("manifest_url"));NativeBridge.release();manager.selectInstalled(selectedModel().optString("id"),selectedModel().optString("revision"),selectedModel().optString("manifest_sha256"));updateModelHint();message(UiLang.tr(MainActivity.this,"所选模型：","Selected: ")+OwnModelCatalog.title(selectedModel(),UiLang.isEn(MainActivity.this))+" · "+manager.modelLabel());}});updateModelHint();catalogSelectionKey=OwnModelCatalog.key(selectedModel());variant.setOnItemSelectedListener(new AdapterView.OnItemSelectedListener(){public void onNothingSelected(AdapterView<?> p){}public void onItemSelected(AdapterView<?> p,View v,int position,long id){updateModelHint();}});Button refresh=new Button(this);refresh.setText(UiLang.tr(this,"更新可下载模型","Refresh Catalog"));refresh.setOnClickListener(v->refreshOwnCatalog());box.addView(refresh);
  ttsTab=new SpeechTabPanel(this,false,spoken->{},this::setTabsLocked);
  asrTab=new SpeechTabPanel(this,true,spoken->{switchTab(0);if(text!=null&&spoken.length()<=8192){text.setText(spoken);message(UiLang.tr(this,"识别结果已填入，可编辑后朗读","Transcription filled; edit and tap Synthesize"));}},this::setTabsLocked);
  ttsTab.root.setVisibility(View.GONE);
  asrTab.root.setVisibility(View.GONE);
  content.addView(ttsTab.root);
  content.addView(asrTab.root);
  switchTab(getPreferences(0).getInt("active_tab",0));applyInteractionText(getIntent());handleTest(getIntent());launchSpeechQA(getIntent());if(!BuildConfig.DEBUG||(!getIntent().hasExtra("qa_action")&&!getIntent().getBooleanExtra("speech_qa",false))){File cached=new File(getFilesDir(),"own-model-catalog.json");if(System.currentTimeMillis()-cached.lastModified()>6*60*60*1000L)refreshOwnCatalog();}
 }
 private void launchSpeechQA(Intent i){if(BuildConfig.DEBUG&&i.getBooleanExtra("speech_qa",false)){Intent speech=new Intent(this,SpeechActivity.class);speech.putExtras(i);startActivity(speech);}}
 private int defaultModelIndex(){for(int i=0;i<catalog.length();i++)if("s15".equals(catalog.optJSONObject(i).optString("tier")))return i;for(int i=0;i<catalog.length();i++)if(catalog.optJSONObject(i).optBoolean("p3_only"))return i;return 0;}
 private void loadCatalog(){try(InputStream in=getAssets().open("defaults.json")){ByteArrayOutputStream b=new ByteArrayOutputStream();byte[] buf=new byte[8192];int n;while((n=in.read(buf))!=-1)b.write(buf,0,n);catalog=new JSONObject(new String(b.toByteArray(),java.nio.charset.StandardCharsets.UTF_8)).getJSONArray("models");catalog=OwnModelCatalog.merge(catalog,OwnModelCatalog.cached(new File(getFilesDir(),"own-model-catalog.json")));if(catalog.length()==0)throw new IOException("empty model catalog");}catch(Exception e){throw new IllegalStateException("模型目录不可用",e);}}
 private void updateChoices(Spinner spinner,JSONArray values){updateChoices(spinner,values,false);}
 private void updateChoices(Spinner spinner,JSONArray values,boolean forceSelectCloned){ArrayList<String> names=new ArrayList<>();for(int i=0;i<values.length();i++)names.add(values.optString(i));if(spinner==voice&&hasClonedVoice()&&!names.contains("cloned"))names.add("cloned");boolean same=spinner.getCount()==names.size();for(int i=0;same&&i<names.size();i++)same=names.get(i).equals(spinner.getItemAtPosition(i));if(same&&!forceSelectCloned)return;if(names.isEmpty())return;String selected=forceSelectCloned&&names.contains("cloned")?"cloned":String.valueOf(spinner.getSelectedItem());if(!same)spinner.setAdapter(choiceAdapter(names));int index=names.indexOf(selected);spinner.setSelection(Math.max(0,index));}
 private void applyCatalog(JSONArray values){if(busy.get()){pendingCatalog=values;return;}boolean en=UiLang.isEn(this);String keep=OwnModelCatalog.key(selectedModel());catalog=OwnModelCatalog.merge(catalog,values);ArrayList<String> names=new ArrayList<>();int index=0;for(int i=0;i<catalog.length();i++){JSONObject m=catalog.optJSONObject(i);names.add(OwnModelCatalog.title(m,en));if(OwnModelCatalog.key(m).equals(keep))index=i;}skipModelSelection=true;model.setAdapter(new ArrayAdapter<>(this,android.R.layout.simple_spinner_dropdown_item,names));model.setSelection(index);catalogSelectionKey=OwnModelCatalog.key(selectedModel());updateModelHint();}
 private void refreshOwnCatalog(){if(catalogRefreshing)return;catalogRefreshing=true;JSONArray before=catalog;message("正在从ModelScope发现自研模型，仅获取目录…");catalogWorker.execute(()->{try{File cache=new File(getFilesDir(),"own-model-catalog.json");JSONArray found=OwnModelCatalog.refresh(OwnModelCatalog.merge(before,OwnModelCatalog.cached(cache)));OwnModelCatalog.save(cache,found);ui.post(()->{if(isDestroyed())return;applyCatalog(found);if(!busy.get())message("自研模型目录已更新 · "+found.length()+"项，选择后再下载权重");});}catch(Exception e){if(!busy.get())message("目录更新失败，保留离线列表："+e.getMessage());}finally{ui.post(()->catalogRefreshing=false);}});}
 private JSONObject selectedModel(){return catalog.optJSONObject(model==null?0:model.getSelectedItemPosition());}
 private boolean usesBuiltin(){return !manualPack&&url.getText().toString().trim().equals(selectedModel().optString("manifest_url"));}
 private void ensureSelected(){if(usesBuiltin()&&!manager.matchesCurrent(selectedModel().optString("id"),selectedModel().optString("revision"),selectedModel().optString("manifest_sha256"))){NativeBridge.release();manager.selectInstalled(selectedModel().optString("id"),selectedModel().optString("revision"),selectedModel().optString("manifest_sha256"));}}
 private void syncImportedModel(){try{JSONObject imported=ModelManager.manifest(manager.current());String id=imported.getString("model_id"),revision=imported.getString("revision"),tier=imported.optString("tier",""),srcSha=imported.optString("source_manifest_sha256","");for(int n=0;n<catalog.length();n++){JSONObject e=catalog.getJSONObject(n);if(id.equals(e.getString("id"))&&revision.equals(e.getString("revision"))&&(srcSha.isEmpty()||srcSha.equals(e.optString("manifest_sha256")))&&(tier.isEmpty()||tier.equals(e.optString("tier","")))){final int index=n;getPreferences(0).edit().putInt("model_index",index).putString("manifest_url",catalog.getJSONObject(index).getString("manifest_url")).apply();ui.post(()->{if(model.getSelectedItemPosition()!=index){skipModelSelection=true;model.setSelection(index);}url.setText(catalog.optJSONObject(index).optString("manifest_url"));updateModelHint();});return;}}ui.post(this::updateModelHint);}catch(Exception ignored){}}
 private JSONObject builtinForUrl(String address){for(int n=0;n<catalog.length();n++){JSONObject e=catalog.optJSONObject(n);if(address.equals(e.optString("manifest_url")))return e;}return null;}
 private File downloadSelected(String v)throws Exception{JSONObject entry=builtinForUrl(url.getText().toString().trim());File root=manager.download(url.getText().toString().trim(),v,entry);manualPack=entry==null;getPreferences(0).edit().putBoolean("manual_pack",manualPack).apply();if(manualPack)syncImportedModel();else ui.post(this::updateModelHint);return root;}
 private void updateModelHint(){if(busy.get())return;boolean en=UiLang.isEn(this);if(manualPack){String hint=en?"Local imported model":"本地导入模型";try{JSONObject meta=ModelManager.manifest(manager.current());if(meta.optString("model_id").equals("research-four-round-expanded-1235")){
    showingFourRoundPack=true;
    updateChoices(variant,new JSONArray(Arrays.asList("P3")));
    updateChoices(voice,new JSONArray(Arrays.asList("female","male")));
    hint+=en?"\n4-Round P3 · 0.6B Q4":"\n扩池四轮 P3 · 0.6B Q4";
   }else{
    if(showingFourRoundPack){
     showingFourRoundPack=false;
     updateChoices(variant,new JSONArray(Arrays.asList("P3","P5")));
     updateChoices(voice,new JSONArray(Arrays.asList("female","female_2","male","male_2")));
    }
    if(meta.has("research_policy"))hint+=en?"\nCompact · Light P3 only":"\n精简版 · 仅提供轻量版";
   }if("four_round".equals(ModelManager.predictorSchedule(manager.current()))){hint+=(en?"\nSchedule: four_round":"\n调度：four_round");if(!NativeBridge.supportsFourRound())hint+=(en?"\nNote: Fast G4 requires ortts-engine >= v0.5.0.":"\n提示：极速版 v0.5-g4 需要 ortts-engine >= v0.5.0，请升级引擎。");}}catch(Exception ignored){}modelHint.setText(hint);return;}showingFourRoundPack=false;JSONObject e=selectedModel();JSONArray variants=e.optJSONArray("supported_variants"),presets=e.optJSONArray("voices");if(variants==null)variants=new JSONArray(Arrays.asList("P3","P5"));if(presets==null)presets=new JSONArray(Arrays.asList("female","female_2","male","male_2"));updateChoices(variant,variants);updateChoices(voice,presets);long size=e.optLong(String.valueOf(variant.getSelectedItem())+"_bytes");String sch=e.optString("schedule","serial");boolean needUpgrade="four_round".equals(sch)&&!NativeBridge.supportsFourRound();modelHint.setText(OwnModelCatalog.title(e,en)+(size>0?String.format(Locale.ROOT,en?" · ~%.2f GB":" · 完整文件约 %.2f GB",size/1e9):"")+(en?"\nLight P3 uses a compact predictor; Std P5 uses the native predictor.\nShared files are reused automatically":"\\n轻量版 P3 需加装小预测器；标准版 P5 使用原生预测器。主模型共用。\\n相同文件自动复用，实际下载量会减少").replace("\\n","\n")+(e.optBoolean("p3_only")?(en?"\nLight P3 only":"\n仅提供轻量版"):"")+(needUpgrade?(en?"\nNote: Fast G4 (schedule=four_round) requires ortts-engine >= v0.5.0.":"\n提示：极速版 v0.5-g4（schedule=four_round）需要 ortts-engine >= v0.5.0，请升级 v0.5.0 引擎"):""));}

 private void confirmCloneConsent(Runnable onAgree){
  SharedPreferences prefs=getSharedPreferences("ui_settings",MODE_PRIVATE);
  if(prefs.getBoolean("clone_consent_skip",false)){onAgree.run();return;}
  ui.post(()->{
   float d=getResources().getDisplayMetrics().density;
   LinearLayout layout=new LinearLayout(this);layout.setOrientation(LinearLayout.VERTICAL);int p=(int)(18*d);layout.setPadding(p,p/2,p,0);
   TextView msg=new TextView(this);
   msg.setText(UiLang.tr(this,
     "使用音色克隆功能前，请仔细阅读：\n1. 严禁用于电信诈骗、冒充他人、虚假信息传播或任何违法违规用途；\n2. 仅可使用本人声音，或在事先取得声音权利人明确合法同意的情况下克隆他人音色；\n3. 合成与传播音频时应依法进行显著标识并承担相应责任。",
     "Before using Voice Cloning, please read carefully:\n1. Do NOT use cloned voices for fraud, impersonation, misinformation, or any unlawful purpose;\n2. Only clone your own voice or voice audio with explicit prior consent from the speaker;\n3. Label synthetic audio responsibly per applicable laws."));
   CheckBox skipBox=new CheckBox(this);
   skipBox.setText(UiLang.tr(this,"我承诺合法合规使用并已获授权，下次不再提醒","I promise lawful & authorized use; don't show again"));
   LinearLayout.LayoutParams lp=new LinearLayout.LayoutParams(LinearLayout.LayoutParams.MATCH_PARENT,LinearLayout.LayoutParams.WRAP_CONTENT);
   lp.topMargin=(int)(12*d);
   layout.addView(msg);layout.addView(skipBox,lp);
   new AlertDialog.Builder(this)
     .setTitle(UiLang.tr(this,"音色克隆合规与授权声明","Voice Cloning Compliance Notice"))
     .setView(layout)
     .setNegativeButton(UiLang.tr(this,"取消","Cancel"),null)
     .setPositiveButton(UiLang.tr(this,"我承诺并继续","Agree & Continue"),(dlg,w)->{
      if(skipBox.isChecked())prefs.edit().putBoolean("clone_consent_skip",true).apply();
      onAgree.run();
     }).show();
  });
 }
 private File ensureModelReadyForClone()throws Exception{
  String v=variant.getSelectedItem()!=null?variant.getSelectedItem().toString():"P3";
  NativeBridge.ensureLoaded();ensureSelected();manager.requireCompatibleDecoder();
  File root=manager.current();
  if(!manager.ready(v)){message(UiLang.tr(this,"正在准备所选模型…","Preparing selected model…"));root=manager.hasBundled()?manager.importBundled():downloadSelected(v);}
  return root;
 }
 private void startRecordClone(){
  if(checkSelfPermission(Manifest.permission.RECORD_AUDIO)!=PackageManager.PERMISSION_GRANTED){
   requestPermissions(new String[]{Manifest.permission.RECORD_AUDIO},201);return;
  }
  submit(()->{
   File root=ensureModelReadyForClone();
   AudioManager am=(AudioManager)getSystemService(Context.AUDIO_SERVICE);
   boolean hasUnprocessed=am!=null&&"true".equalsIgnoreCase(am.getProperty(AudioManager.PROPERTY_SUPPORT_AUDIO_SOURCE_UNPROCESSED));
   int[] sources=hasUnprocessed?new int[]{MediaRecorder.AudioSource.UNPROCESSED,MediaRecorder.AudioSource.MIC}:new int[]{MediaRecorder.AudioSource.MIC};
   int[] rates=new int[]{48000,24000};
   AudioRecord rec=null;int rate=24000;
   for(int src:sources){
    for(int candidateRate:rates){
     int minBuf=AudioRecord.getMinBufferSize(candidateRate,AudioFormat.CHANNEL_IN_MONO,AudioFormat.ENCODING_PCM_16BIT);
     if(minBuf<=0)continue;
     AudioRecord candidate=null;
     try{
      candidate=new AudioRecord(src,candidateRate,AudioFormat.CHANNEL_IN_MONO,AudioFormat.ENCODING_PCM_16BIT,Math.max(minBuf,candidateRate/2));
      if(candidate.getState()==AudioRecord.STATE_INITIALIZED){rec=candidate;rate=candidateRate;break;}
      candidate.release();
     }catch(Exception ignored){
      if(candidate!=null)try{candidate.release();}catch(Exception ignored2){}
     }
    }
    if(rec!=null)break;
   }
   if(rec==null)throw new IOException(UiLang.tr(this,"无法初始化麦克风录音","Cannot initialize microphone"));
   int totalSamples=rate*6;
   short[] sbuf=new short[totalSamples];int offset=0;
   message(UiLang.tr(this,"正在录音 6 秒，请自然朗读…","Recording 6s, speak naturally…"));
   rec.startRecording();
   try{
    while(offset<totalSamples){int n=rec.read(sbuf,offset,Math.min(4096,totalSamples-offset));if(n<0)throw new IOException("AudioRecord read error "+n);offset+=n;}
   }finally{try{rec.stop();}catch(Exception ignored){}rec.release();}
   float[] pcm=new float[offset];for(int i=0;i<offset;i++)pcm[i]=sbuf[i]/32768.0f;
   pcm=CloneAudioPreprocessor.preprocess(pcm,rate);
   message(UiLang.tr(this,"录音完成，正在提取音色特征…","Recording finished, extracting voice embedding…"));
   File outF32=clonedVoiceFile();
   NativeBridge.cloneSpeakerPcm(root.getAbsolutePath(),pcm,rate,1,4,outF32.getAbsolutePath());
   ui.post(()->{try{updateChoices(voice,new JSONArray(Arrays.asList("female","female_2","male","male_2")),true);}catch(Exception ignored){}if(exportVoiceButton!=null)exportVoiceButton.setEnabled(true);});
   message(UiLang.tr(this,"音色克隆完成，已保存 .f32 并切换至「克隆音色」","Voice cloned & saved (.f32); switched to Cloned Voice"));
  },null);
 }
 private void cloneFromAudioUri(Uri uri)throws Exception{
  File root=ensureModelReadyForClone();
  File tmp=new File(getCacheDir(),"clone_ref_tmp");
  try(InputStream in=getContentResolver().openInputStream(uri);OutputStream out=new FileOutputStream(tmp)){
   if(in==null)throw new IOException("Cannot open audio URI");
   byte[] buf=new byte[8192];int n;while((n=in.read(buf))!=-1)out.write(buf,0,n);
  }
  try{
   byte[] hdr=new byte[12];
   try(InputStream hin=new FileInputStream(tmp)){int r=hin.read(hdr);if(r==12&&hdr[0]=='R'&&hdr[1]=='I'&&hdr[2]=='F'&&hdr[3]=='F'&&hdr[8]=='W'&&hdr[9]=='A'&&hdr[10]=='V'&&hdr[11]=='E'){
    message(UiLang.tr(this,"正在从 WAV 提取音色特征…","Cloning voice from WAV…"));
    NativeBridge.cloneSpeakerWav(root.getAbsolutePath(),tmp.getAbsolutePath(),4,clonedVoiceFile().getAbsolutePath());
    ui.post(()->{try{updateChoices(voice,new JSONArray(Arrays.asList("female","female_2","male","male_2")),true);}catch(Exception ignored){}if(exportVoiceButton!=null)exportVoiceButton.setEnabled(true);});
    message(UiLang.tr(this,"音色克隆完成，已保存 .f32 并切换至「克隆音色」","Voice cloned & saved (.f32); switched to Cloned Voice"));
    return;
   }}
   message(UiLang.tr(this,"正在解码音频并提取音色特征…","Decoding audio & cloning voice…"));
   MediaExtractor extractor=new MediaExtractor();extractor.setDataSource(tmp.getAbsolutePath());
   int trackIdx=-1;MediaFormat fmt=null;
   for(int i=0;i<extractor.getTrackCount();i++){MediaFormat f=extractor.getTrackFormat(i);String mime=f.getString(MediaFormat.KEY_MIME);if(mime!=null&&mime.startsWith("audio/")){trackIdx=i;fmt=f;break;}}
   if(trackIdx<0||fmt==null){extractor.release();throw new IOException(UiLang.tr(this,"未在文件中找到音频轨","No audio track found"));}
   extractor.selectTrack(trackIdx);
   String mime=fmt.getString(MediaFormat.KEY_MIME);
   int sampleRate=fmt.getInteger(MediaFormat.KEY_SAMPLE_RATE);
   int channels=Math.max(1,Math.min(2,fmt.getInteger(MediaFormat.KEY_CHANNEL_COUNT)));
   MediaCodec codec=MediaCodec.createDecoderByType(mime);
   codec.configure(fmt,null,null,0);codec.start();
   ArrayList<float[]> chunks=new ArrayList<>();int totalFloats=0;int maxFloats=sampleRate*channels*60;
   MediaCodec.BufferInfo info=new MediaCodec.BufferInfo();boolean inDone=false,outDone=false;
   try{
    while(!outDone&&totalFloats<maxFloats){
     if(!inDone){int inIdx=codec.dequeueInputBuffer(10000);if(inIdx>=0){ByteBuffer ib=codec.getInputBuffer(inIdx);int sz=extractor.readSampleData(ib,0);if(sz<0){codec.queueInputBuffer(inIdx,0,0,0,MediaCodec.BUFFER_FLAG_END_OF_STREAM);inDone=true;}else{codec.queueInputBuffer(inIdx,0,sz,extractor.getSampleTime(),0);extractor.advance();}}}
     int outIdx=codec.dequeueOutputBuffer(info,10000);
     if(outIdx==MediaCodec.INFO_OUTPUT_FORMAT_CHANGED){MediaFormat of=codec.getOutputFormat();if(of.containsKey(MediaFormat.KEY_SAMPLE_RATE))sampleRate=of.getInteger(MediaFormat.KEY_SAMPLE_RATE);if(of.containsKey(MediaFormat.KEY_CHANNEL_COUNT))channels=Math.max(1,Math.min(2,of.getInteger(MediaFormat.KEY_CHANNEL_COUNT)));}
     else if(outIdx>=0){ByteBuffer ob=codec.getOutputBuffer(outIdx);if(ob!=null&&info.size>0){byte[] b=new byte[info.size];ob.position(info.offset);ob.get(b);int ns=b.length/2;float[] fc=new float[ns];java.nio.ShortBuffer sb=ByteBuffer.wrap(b).order(ByteOrder.LITTLE_ENDIAN).asShortBuffer();for(int k=0;k<ns;k++)fc[k]=sb.get(k)/32768.0f;chunks.add(fc);totalFloats+=ns;}codec.releaseOutputBuffer(outIdx,false);if((info.flags&MediaCodec.BUFFER_FLAG_END_OF_STREAM)!=0)outDone=true;}
    }
   }finally{try{codec.stop();}catch(Exception ignored){}codec.release();extractor.release();}
   if(totalFloats==0)throw new IOException(UiLang.tr(this,"未能从音频解码出有效采样","Decoded 0 samples from reference audio"));
   float[] pcm=new float[totalFloats];int pos=0;for(float[] c:chunks){System.arraycopy(c,0,pcm,pos,c.length);pos+=c.length;}
   NativeBridge.cloneSpeakerPcm(root.getAbsolutePath(),pcm,sampleRate,Math.min(2,channels),4,clonedVoiceFile().getAbsolutePath());
   ui.post(()->{try{updateChoices(voice,new JSONArray(Arrays.asList("female","female_2","male","male_2")),true);}catch(Exception ignored){}if(exportVoiceButton!=null)exportVoiceButton.setEnabled(true);});
   message(UiLang.tr(this,"音色克隆完成，已保存 .f32 并切换至「克隆音色」","Voice cloned & saved (.f32); switched to Cloned Voice"));
  }finally{tmp.delete();}
 }
 private void applyInteractionText(Intent i){String value=i.getStringExtra("interaction_text");if(value!=null&&!busy.get()&&value.length()<=8192){text.setText(value);message("识别结果已填入，可编辑后朗读");}}
 @Override protected void onNewIntent(Intent i){super.onNewIntent(i);setIntent(i);applyInteractionText(i);handleTest(i);launchSpeechQA(i);}
 @Override protected void onActivityResult(int request,int result,Intent data){super.onActivityResult(request,result,data);if(ttsTab!=null&&ttsTab.handleActivityResult(request,result,data))return;if(asrTab!=null&&asrTab.handleActivityResult(request,result,data))return;if(request==100&&result==RESULT_OK&&data!=null){Uri uri=data.getData();submit(()->{manager.importUri(uri);manualPack=true;getPreferences(0).edit().putBoolean("manual_pack",true).apply();syncImportedModel();NativeBridge.release();message("模型已准备好 · 解码器："+manager.decoderLabel());},null);}else if(request==101&&result==RESULT_OK&&data!=null){Uri uri=data.getData();submit(()->cloneFromAudioUri(uri),null);}else if(request==102&&result==RESULT_OK&&data!=null){Uri uri=data.getData();submit(()->{try(InputStream in=new FileInputStream(clonedVoiceFile());OutputStream out=getContentResolver().openOutputStream(uri)){if(out==null)throw new IOException("Cannot write destination");byte[] b=new byte[4096];int n;while((n=in.read(b))!=-1)out.write(b,0,n);}message(UiLang.tr(this,"已导出自定义音色 .f32","Exported custom voice .f32"));},null);}}
 @Override public void onRequestPermissionsResult(int request,String[] permissions,int[] results){super.onRequestPermissionsResult(request,permissions,results);if(request==201){if(results.length>0&&results[0]==PackageManager.PERMISSION_GRANTED)startRecordClone();else message(UiLang.tr(this,"需要麦克风权限以录制参考声音","Microphone permission is required to record reference audio"));return;}if(asrTab!=null)asrTab.handlePermissionResult(request,results);}
 private void synthesize(String v,String s,String t,boolean stream,String runId)throws Exception{if(t.trim().isEmpty())throw new IOException("请输入文字");NativeBridge.ensureLoaded();ensureSelected();manager.requireCompatibleDecoder();manager.requireCompatibleSchedule(v);File root=manager.current();if(!manager.ready(v)){message("正在准备所选模型…");root=manager.hasBundled()?manager.importBundled():downloadSelected(v);manager.requireCompatibleSchedule(v);}boolean isCloned="cloned".equals(s);String speakerArg=isCloned?clonedVoiceFile().getAbsolutePath():s;if(isCloned?!hasClonedVoice():(!Arrays.asList("female","female_2","male","male_2").contains(s)||!new File(root,"voices/"+s+".f32").isFile()))throw new IOException("该模型包未提供所选音色，请选择包内已有音色。");message("正在合成与缓冲 · 解码器："+manager.decoderLabel());File outputs=new File(getFilesDir(),"outputs");outputs.mkdirs();if(runId==null){File[] kids=outputs.listFiles();if(kids!=null)for(File k:kids)if(!k.getName().equals("latest"))deleteDirRecursive(k);}File out=new File(outputs,runId==null?"latest":runId);if(runId!=null&&out.exists())throw new IOException("输出已存在");out.mkdirs();JSONObject report;
  PlaybackTask operation=new PlaybackTask();activePlayback=operation;
  try(StreamingPlayer player=new StreamingPlayer(stream,t.codePointCount(0,t.length()))){operation.player=player;ui.post(()->{if(activePlayback==operation)stopPlaybackButton.setEnabled(true);});String ref=BuildConfig.DEBUG?getIntent().getStringExtra("qa_ref_path"):null;String refText=BuildConfig.DEBUG?getIntent().getStringExtra("qa_ref_text"):null;boolean icl=BuildConfig.DEBUG&&getIntent().getBooleanExtra("qa_icl",false);
   if(ref!=null&&!ref.isEmpty())ref=ModelManager.child(getFilesDir(),ref).getAbsolutePath();
   List<String> chunks=TextChunker.split(t,TextChunker.DEFAULT_MAX_CHARS);
   report=(chunks.size()<=1)
     ?runSingleChunkWithRecovery(root,v,speakerArg,chunks.isEmpty()?t:chunks.get(0),stream,player,out,operation,ref,refText,icl)
     :synthesizeChunked(root,v,speakerArg,chunks,stream,player,out,operation,ref,refText,icl,true);
   player.drain();if(operation.cancelled.get())throw new PlaybackCancelled();report.put("playback",player.metrics());
  }catch(Exception ex){if(operation.cancelled.get())throw new PlaybackCancelled();throw ex;}finally{operation.player=null;if(activePlayback==operation)activePlayback=null;ui.post(()->{if(activePlayback==null)stopPlaybackButton.setEnabled(false);});}
  Files.write(new File(out,"report.json").toPath(),report.toString(2).getBytes(java.nio.charset.StandardCharsets.UTF_8));latest=new File(out,"sample.wav");getSharedPreferences("speech",MODE_PRIVATE).edit().putString("last_tts_audio",latest.getPath()).apply();String lenientTag="eos".equals(report.optString("EOS"))?"":"（部分语句已自动平滑收尾）";message(String.format(Locale.ROOT,"合成完成 · %.2f 秒音频%s\n生成 RTF %.3f%s",report.getDouble("audio_s"),lenientTag,report.optDouble("generation_RTF",report.getDouble("RTF")),stream?String.format(Locale.ROOT," · 首块 %.0f ms",report.getDouble("first_pcm_ms")):""));
 }
 private static final long[] RECOVERY_SEEDS={20261029L,20262038L,20263058L};
 private static final String NON_EOS_USER_MESSAGE="该句语音生成未正常结束（可能因句子过长或模型偶发重复），建议微调标点或拆短后重试。";
 private static boolean isNonEosError(String msg){
  if(msg==null)return false;
  return msg.contains("LC requires real EOS")||msg.contains("LC refuses synthetic EOF")||msg.contains("LoopStop/max_tokens")||msg.contains("max_tokens/LoopStop");
 }
 private String callNativeRun(File root,String variantName,String speakerArg,String piece,long seed,boolean stream,StreamingPlayer player,File targetDir,String acousticId,String ref,String refText,boolean icl)throws Exception{
  return (ref!=null&&!ref.isEmpty())
    ?NativeBridge.runReference(root.getAbsolutePath(),variantName,speakerArg,piece,4,seed,stream,player,targetDir.getAbsolutePath(),acousticId,ref,refText==null?"":refText,icl)
    :NativeBridge.run(root.getAbsolutePath(),variantName,speakerArg,piece,4,seed,stream,player,targetDir.getAbsolutePath(),acousticId);
 }
 private JSONObject runSingleChunkWithRecovery(File root,String variantName,String speakerArg,String piece,boolean stream,StreamingPlayer player,File out,PlaybackTask operation,String ref,String refText,boolean icl)throws Exception{
  String acousticId=ModelManager.acousticIdentity(root);
  Exception lastNonEos=null;
  JSONObject bestLenient=null;
  for(long seed:RECOVERY_SEEDS){
   if(operation.cancelled.get())throw new PlaybackCancelled();
   try{
    JSONObject part=new JSONObject(callNativeRun(root,variantName,speakerArg,piece,seed,stream,player,out,acousticId,ref,refText,icl));
    if("eos".equals(part.optString("EOS"))||stream)return part;
    if(bestLenient==null)bestLenient=part;
   }catch(Exception ex){
    if(operation.cancelled.get()||!isNonEosError(ex.getMessage()))throw ex;
    lastNonEos=ex;
   }
  }
  if(piece.length()>30){
   List<String> sub=TextChunker.split(piece,Math.max(20,piece.length()/2));
   if(sub.size()>=2){
    try{
     JSONObject subMerged=synthesizeChunked(root,variantName,speakerArg,sub,stream,player,out,operation,ref,refText,icl,false);
     if("eos".equals(subMerged.optString("EOS"))||bestLenient==null)return subMerged;
     return bestLenient;
    }catch(Exception ex){
     if(operation.cancelled.get()||!isNonEosError(ex.getMessage()))throw ex;
     lastNonEos=ex;
    }
   }
  }
  if(bestLenient!=null)return bestLenient;
  throw lastNonEos instanceof IOException?(IOException)lastNonEos:new IOException(NON_EOS_USER_MESSAGE,lastNonEos);
 }
 private JSONObject synthesizeChunked(File root,String variantName,String speakerArg,List<String> chunks,boolean stream,StreamingPlayer player,File out,PlaybackTask operation,String ref,String refText,boolean icl,boolean allowSubSplit)throws Exception{
  ByteArrayOutputStream pcmOut=new ByteArrayOutputStream();
  byte[] silencePcm16=new byte[TextChunker.CHUNK_PAUSE_SAMPLES*2];
  float[] silenceFloat=new float[TextChunker.CHUNK_PAUSE_SAMPLES];
  double audioS=0.0,apiMs=0.0,genMs=0.0,firstPcmMs=-1.0;
  long totalSamples=0L;int totalChunks=0;boolean allEos=true;
  JSONObject lastReport=new JSONObject();
  String acousticId=ModelManager.acousticIdentity(root);
  List<File> chunkDirs=new ArrayList<>();
  int seedLimit=allowSubSplit?RECOVERY_SEEDS.length:2;
  int nextDirIndex=0;
  try{
   for(int idx=0;idx<chunks.size();idx++){
    if(operation.cancelled.get())throw new PlaybackCancelled();
    if(idx>0){
     pcmOut.write(silencePcm16);
     totalSamples+=TextChunker.CHUNK_PAUSE_SAMPLES;
     audioS+=(double)TextChunker.CHUNK_PAUSE_SAMPLES/24000.0;
     if(stream)player.onPcm(silenceFloat,24000);
    }
    String piece=chunks.get(idx);
    JSONObject resolvedPart=null;File resolvedDir=null;Exception lastNonEos=null;
    JSONObject bestLenientPart=null;File bestLenientDir=null;
    for(int s=0;s<seedLimit;s++){
     if(operation.cancelled.get())throw new PlaybackCancelled();
     File chunkDir=new File(out,"chunk-"+(nextDirIndex++));chunkDir.mkdirs();chunkDirs.add(chunkDir);
     try{
      JSONObject part=new JSONObject(callNativeRun(root,variantName,speakerArg,piece,RECOVERY_SEEDS[s],stream,player,chunkDir,acousticId,ref,refText,icl));
      if("eos".equals(part.optString("EOS"))||stream){resolvedPart=part;resolvedDir=chunkDir;break;}
      if(bestLenientPart==null){bestLenientPart=part;bestLenientDir=chunkDir;}
     }catch(Exception ex){
      if(operation.cancelled.get()||!isNonEosError(ex.getMessage()))throw ex;
      lastNonEos=ex;
     }
    }
    if(resolvedPart==null&&allowSubSplit&&piece.length()>30){
     List<String> sub=TextChunker.split(piece,Math.max(20,piece.length()/2));
     if(sub.size()>=2){
      File subDir=new File(out,"sub-"+idx);chunkDirs.add(subDir);
      try{
       JSONObject subMerged=synthesizeChunked(root,variantName,speakerArg,sub,stream,player,subDir,operation,ref,refText,icl,false);
       if("eos".equals(subMerged.optString("EOS"))||bestLenientPart==null){
        resolvedPart=subMerged;resolvedDir=subDir;
       }
      }catch(Exception ex){
       if(operation.cancelled.get()||!isNonEosError(ex.getMessage()))throw ex;
       lastNonEos=ex;
      }
     }
    }
    if(resolvedPart==null&&bestLenientPart!=null){resolvedPart=bestLenientPart;resolvedDir=bestLenientDir;}
    if(resolvedPart==null)throw new IOException(NON_EOS_USER_MESSAGE,lastNonEos);
    lastReport=resolvedPart;
    allEos=allEos&&"eos".equals(resolvedPart.optString("EOS"));
    audioS+=resolvedPart.optDouble("audio_s",0.0);
    apiMs+=resolvedPart.optDouble("api_ms",0.0);
    genMs+=resolvedPart.optDouble("generation_ms",0.0);
    totalChunks+=resolvedPart.optInt("chunks",0);
    totalSamples+=resolvedPart.optLong("samples",0L);
    if(idx==0)firstPcmMs=resolvedPart.optDouble("first_pcm_ms",-1.0);
    byte[] wavBytes=Files.readAllBytes(new File(resolvedDir,"sample.wav").toPath());
    if(wavBytes.length>44)pcmOut.write(wavBytes,44,wavBytes.length-44);
   }
   out.mkdirs();
   byte[] raw=pcmOut.toByteArray();
   ByteBuffer hdr=ByteBuffer.allocate(44).order(ByteOrder.LITTLE_ENDIAN);
   hdr.put(new byte[]{'R','I','F','F'}).putInt(36+raw.length).put(new byte[]{'W','A','V','E','f','m','t',' '}).putInt(16).putShort((short)1).putShort((short)1).putInt(24000).putInt(48000).putShort((short)2).putShort((short)16).put(new byte[]{'d','a','t','a'}).putInt(raw.length);
   try(FileOutputStream fos=new FileOutputStream(new File(out,"sample.wav"))){fos.write(hdr.array());fos.write(raw);}
   JSONObject merged=new JSONObject(lastReport.toString());
   merged.put("audio_s",audioS).put("api_ms",apiMs).put("generation_ms",genMs).put("RTF",audioS>0?apiMs/1000.0/audioS:0.0).put("generation_RTF",audioS>0?genMs/1000.0/audioS:0.0).put("first_pcm_ms",stream?firstPcmMs:JSONObject.NULL).put("chunks",totalChunks).put("samples",totalSamples).put("EOS",allEos?"eos":"UNKNOWN_OR_NON_EOS").put("chunk_count",chunks.size());
   return merged;
  }finally{
   for(File dir:chunkDirs)deleteDirRecursive(dir);
  }
 }
 private void handleTest(Intent i){if(!BuildConfig.DEBUG||!i.getBooleanExtra("qa",false))return;String id=i.getStringExtra("qa_id");if(id==null||!id.matches("[a-zA-Z0-9_-]{1,80}"))return;String action=i.getStringExtra("qa_action");submit(()->{
   if(i.hasExtra("qa_cpu_module"))NativeBridge.cpuModuleForQA(i.getStringExtra("qa_cpu_module"));
   if("capabilities".equals(action)){NativeBridge.ensureLoaded();}
  else if("import".equals(action)){File zip=ModelManager.child(getFilesDir(),i.getStringExtra("zip"));manager.importZip(zip);manualPack=true;getPreferences(0).edit().putBoolean("manual_pack",true).apply();syncImportedModel();message("模型已准备好 · 解码器："+manager.decoderLabel());}
  else if("download".equals(action)){String address=i.getStringExtra("url");JSONObject entry=null;int selected=-1;for(int n=0;n<catalog.length();n++)if(address.equals(catalog.getJSONObject(n).getString("manifest_url"))){entry=catalog.getJSONObject(n);selected=n;}manager.download(address,i.getStringExtra("variant")==null?"P3":i.getStringExtra("variant"),entry);manualPack=entry==null;getPreferences(0).edit().putBoolean("manual_pack",manualPack).apply();final int index=selected;ui.post(()->{if(index>=0&&model.getSelectedItemPosition()!=index){skipModelSelection=true;model.setSelection(index);}url.setText(address);updateModelHint();});NativeBridge.release();message("模型已准备好 · 解码器："+manager.decoderLabel());}
  else if("bundled".equals(action)){manager.importBundled();NativeBridge.release();message("模型已准备好 · 解码器："+manager.decoderLabel());}
  else if("fetch".equals(action)){File f=new File(getFilesDir(),"qa-download-"+id);manager.downloadFile(i.getStringExtra("url"),i.hasExtra("download_urls")?new JSONArray(i.getStringExtra("download_urls")):null,f,i.getLongExtra("bytes",-1),i.getStringExtra("sha"),"下载测试");}
  else if("synth".equals(action)){synthesize(i.getStringExtra("variant"),i.getStringExtra("voice"),i.getStringExtra("text"),i.getBooleanExtra("stream",true),id);}
  else if("release".equals(action)){NativeBridge.release();}
  else throw new IOException("unknown QA action");
 },id);}
 @Override protected void onPause(){super.onPause();if(url!=null)getPreferences(0).edit().putString("manifest_url",url.getText().toString().trim()).apply();if(ttsTab!=null)ttsTab.onPause();if(asrTab!=null)asrTab.onPause();}
 @Override protected void onDestroy(){stopPlayback();if(ttsTab!=null)ttsTab.onDestroy();if(asrTab!=null)asrTab.onDestroy();catalogWorker.shutdownNow();if(replay!=null)replay.release();super.onDestroy();}
}
