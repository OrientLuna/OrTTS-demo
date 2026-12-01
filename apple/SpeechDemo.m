#import "DownloadChannels.h"
#import "AppLang.h"
#import "ModelDownloadUI.h"
#import "SpeechDemo.h"
#import <mach/mach.h>
#import <sys/sysctl.h>
#if ORTTS_ASR_NATIVE_BENCHMARK
extern int ortts_asr_lite_native_test(int argc,char**argv);
#endif
#import "StreamPlayback.h"
#import "WorkQueue.h"
#import "ortts_speech.h"
#import <AVFoundation/AVFoundation.h>
#import <CommonCrypto/CommonDigest.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#import <dlfcn.h>

typedef struct {
    ortts_status (*tts_create)(const ortts_speech_config*, ortts_tts**);
    ortts_status (*tts_synthesize)(ortts_tts*, const ortts_tts_request*, ortts_speech_pcm_callback, void*, ortts_speech_audio**);
    void (*tts_cancel)(ortts_tts*);
    void (*tts_free)(ortts_tts*);
    const float *(*speech_audio_samples)(const ortts_speech_audio*);
    size_t (*speech_audio_frames)(const ortts_speech_audio*);
    int32_t (*speech_audio_sample_rate)(const ortts_speech_audio*);
    ortts_status (*speech_audio_metrics)(const ortts_speech_audio*, ortts_metrics*);
    void (*speech_audio_free)(ortts_speech_audio*);
    ortts_status (*asr_create)(const ortts_speech_config*, ortts_asr**);
    ortts_status (*asr_accept)(ortts_asr*, const float*, size_t);
    ortts_status (*asr_finish)(ortts_asr*, const char*, ortts_transcript**);
    void (*asr_cancel)(ortts_asr*);
    void (*asr_free)(ortts_asr*);
    const char *(*transcript_text)(const ortts_transcript*);
    void (*transcript_free)(ortts_transcript*);
    ortts_status (*asr_stream_create)(const ortts_speech_config*, const ortts_asr_stream_config*, ortts_asr_stream**);
    ortts_status (*asr_stream_accept)(ortts_asr_stream*, const float*, size_t, ortts_asr_stream_callback, void*);
    ortts_status (*asr_stream_finish)(ortts_asr_stream*, ortts_asr_stream_callback, void*);
    void (*asr_stream_cancel)(ortts_asr_stream*);
    void (*asr_stream_free)(ortts_asr_stream*);
} OrTTSSpeechAPI;

static const OrTTSSpeechAPI *SpeechAPI(void) {
    static OrTTSSpeechAPI api;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        api.tts_create = dlsym(RTLD_DEFAULT, "ortts_tts_create");
        api.tts_synthesize = dlsym(RTLD_DEFAULT, "ortts_tts_synthesize");
        api.tts_cancel = dlsym(RTLD_DEFAULT, "ortts_tts_cancel");
        api.tts_free = dlsym(RTLD_DEFAULT, "ortts_tts_free");
        api.speech_audio_samples = dlsym(RTLD_DEFAULT, "ortts_speech_audio_samples");
        api.speech_audio_frames = dlsym(RTLD_DEFAULT, "ortts_speech_audio_frames");
        api.speech_audio_sample_rate = dlsym(RTLD_DEFAULT, "ortts_speech_audio_sample_rate");
        api.speech_audio_metrics = dlsym(RTLD_DEFAULT, "ortts_speech_audio_metrics");
        api.speech_audio_free = dlsym(RTLD_DEFAULT, "ortts_speech_audio_free");
        api.asr_create = dlsym(RTLD_DEFAULT, "ortts_asr_create");
        api.asr_accept = dlsym(RTLD_DEFAULT, "ortts_asr_accept");
        api.asr_finish = dlsym(RTLD_DEFAULT, "ortts_asr_finish");
        api.asr_cancel = dlsym(RTLD_DEFAULT, "ortts_asr_cancel");
        api.asr_free = dlsym(RTLD_DEFAULT, "ortts_asr_free");
        api.transcript_text = dlsym(RTLD_DEFAULT, "ortts_transcript_text");
        api.transcript_free = dlsym(RTLD_DEFAULT, "ortts_transcript_free");
        api.asr_stream_create = dlsym(RTLD_DEFAULT, "ortts_asr_stream_create");
        api.asr_stream_accept = dlsym(RTLD_DEFAULT, "ortts_asr_stream_accept");
        api.asr_stream_finish = dlsym(RTLD_DEFAULT, "ortts_asr_stream_finish");
        api.asr_stream_cancel = dlsym(RTLD_DEFAULT, "ortts_asr_stream_cancel");
        api.asr_stream_free = dlsym(RTLD_DEFAULT, "ortts_asr_stream_free");
    });
    return &api;
}

static NSURL *SpeechRoot(void) { return [[NSFileManager.defaultManager URLsForDirectory:NSDocumentDirectory inDomains:NSUserDomainMask].firstObject URLByAppendingPathComponent:@"speech-models"]; }
static NSError *SpeechError(NSString *message) { return [NSError errorWithDomain:@"OrTTSSpeechDemo" code:1 userInfo:@{NSLocalizedDescriptionKey:message ?: @"操作失败"}]; }
static BOOL SpeechCheck(ortts_status status,NSError **error) { if(status==ORTTS_OK)return YES;if(error)*error=SpeechError(status==ORTTS_CANCELLED?@"已停止":[NSString stringWithUTF8String:ortts_last_error()]);return NO; }
static NSURL *SpeechAsset(NSString *path) {
    if(![path isKindOfClass:NSString.class]||[path hasPrefix:@"/"]||[path containsString:@"\\"]||[path.pathComponents containsObject:@".."])return nil;
    NSURL *file=[SpeechRoot() URLByAppendingPathComponent:path];
    if(![file.URLByResolvingSymlinksInPath.path hasPrefix:[SpeechRoot().URLByResolvingSymlinksInPath.path stringByAppendingString:@"/"]])return nil;
    return file;
}
static BOOL SpeechValid(NSURL *file,NSDictionary *asset,BOOL(^cancel)(void)) {
    NSNumber *bytes=nil;[file getResourceValue:&bytes forKey:NSURLFileSizeKey error:nil];if(!bytes||bytes.unsignedLongLongValue!=[asset[@"bytes"] unsignedLongLongValue])return NO;
    NSInputStream *stream=[NSInputStream inputStreamWithURL:file];[stream open];CC_SHA256_CTX hash;CC_SHA256_Init(&hash);uint8_t buffer[65536];NSInteger n;
    while((n=[stream read:buffer maxLength:sizeof(buffer)])>0){if(cancel()){[stream close];return NO;}CC_SHA256_Update(&hash,buffer,(CC_LONG)n);}[stream close];if(n<0)return NO;
    uint8_t digest[CC_SHA256_DIGEST_LENGTH];CC_SHA256_Final(digest,&hash);NSMutableString *hex=[NSMutableString new];for(int i=0;i<sizeof(digest);i++)[hex appendFormat:@"%02x",digest[i]];return [hex isEqual:asset[@"sha256"]];
}

@interface SpeechDemo () <UIDocumentPickerDelegate,UIGestureRecognizerDelegate> {
    NSLock *_nativeLock,*_captureLock;
    ortts_tts *_tts;ortts_asr *_asr;ortts_asr_stream *_incremental;
    dispatch_semaphore_t _captureSlots;
    NSString *_ttsCacheKey;NSUInteger _ttsEpoch;BOOL _reusedTts;BOOL _benchmarkNoPlayback;NSUInteger _smokeRemaining;NSMutableArray *_smokeRuns;double _lastApiMs,_lastAudioSeconds;
    double _asrLoadMs,_asrApiMs;uint64_t _asrPeakBytes;NSUInteger _asrMetricEpoch;dispatch_source_t _asrSampler;
    NSUInteger _frames;NSMutableDictionary<NSNumber*,NSString*> *_finals;
#if ORTTS_INTERACTION_QA
    BOOL _interactionRetry;
#endif
}
@property UISegmentedControl *task;
@property UIStackView *audioActions;
@property UIButton *channelButton;
@property UIButton *modelButton,*voiceButton,*downloadButton,*modelImportButton,*primaryButton,*importButton,*lastAudioButton,*stopButton;
@property BOOL importingModels;
@property UILabel *information,*status;
@property UITextView *input,*result;
@property NSArray<NSDictionary*> *catalog;
@property NSDictionary *selected;
@property NSString *voice;
@property BOOL busy,cancelled,recording;
@property NSURLSession *session;
@property NSURLSessionDownloadTask *downloadTask;
@property AVAudioEngine *capture;
@property AVAudioConverter *converter;
@property AVAudioPlayer *player;
@property StreamPlayback *playback;
- (int)receivePCM:(const float*)pcm frames:(size_t)n rate:(int32_t)rate channels:(int32_t)channels;
- (int)receiveText:(const ortts_asr_stream_event*)event;
@end
static int DemoSpeechPCM(void *user,const float*p,size_t n,int32_t rate,int32_t ch){@autoreleasepool{return [(__bridge SpeechDemo*)user receivePCM:p frames:n rate:rate channels:ch];}}
static int DemoSpeechText(void *user,const ortts_asr_stream_event*event){@autoreleasepool{return [(__bridge SpeechDemo*)user receiveText:event];}}

@implementation SpeechDemo
- (void)viewWillAppear:(BOOL)animated{[super viewWillAppear:animated];OrTTSRefreshDownloadChannelButton(self.channelButton);}
static UIView *OrTTSSpeechCard(NSArray<UIView *> *views) {
    UIView *card=[UIView new];
    card.backgroundColor=UIColor.secondarySystemGroupedBackgroundColor;
    card.layer.cornerRadius=16;
    UIStackView *inner=[[UIStackView alloc] initWithArrangedSubviews:views];
    inner.axis=UILayoutConstraintAxisVertical;
    inner.spacing=10;
    inner.translatesAutoresizingMaskIntoConstraints=NO;
    [card addSubview:inner];
    [NSLayoutConstraint activateConstraints:@[
        [inner.topAnchor constraintEqualToAnchor:card.topAnchor constant:16],
        [inner.bottomAnchor constraintEqualToAnchor:card.bottomAnchor constant:-16],
        [inner.leadingAnchor constraintEqualToAnchor:card.leadingAnchor constant:16],
        [inner.trailingAnchor constraintEqualToAnchor:card.trailingAnchor constant:-16],
    ]];
    return card;
}
static void OrTTSSpeechStyleSecondary(UIButton *b, UIColor *tint) {
    UIButtonConfiguration *cfg=UIButtonConfiguration.tintedButtonConfiguration;
    cfg.cornerStyle=UIButtonConfigurationCornerStyleMedium;
    cfg.baseForegroundColor=tint ?: UIColor.systemBlueColor;
    cfg.baseBackgroundColor=tint ?: UIColor.systemBlueColor;
    b.configuration=cfg;
}
- (UIButton*)button:(NSString*)title action:(SEL)selector {
    UIButton*b=[UIButton buttonWithType:UIButtonTypeSystem];[b setTitle:title forState:UIControlStateNormal];OrTTSSpeechStyleSecondary(b,nil);if(selector)[b addTarget:self action:selector forControlEvents:UIControlEventTouchUpInside];NSLayoutConstraint*h=[b.heightAnchor constraintGreaterThanOrEqualToConstant:44];h.priority=999;h.active=YES;return b;
}
- (void)message:(NSString*)value { dispatch_async(dispatch_get_main_queue(),^{self.status.text=value;NSLog(@"SpeechDemo: %@",value);}); }
- (void)working:(BOOL)value {
    self.busy=value;for(UIControl*c in @[self.task,self.modelButton,self.voiceButton,self.channelButton,self.downloadButton,self.modelImportButton,self.importButton,self.lastAudioButton])c.enabled=!value;
    self.input.editable=!value;self.primaryButton.enabled=!value||self.recording;
    [self.primaryButton setTitle:self.recording?OrTTSText(@"结束录音并识别",@"Stop & Transcribe"):self.task.selectedSegmentIndex==0?OrTTSText(@"合成并播放",@"Synthesize & Play"):OrTTSText(@"开始录音识别",@"Start Recording") forState:UIControlStateNormal];self.stopButton.enabled=value||self.playback.active;
}
- (void)viewDidLoad {
    [super viewDidLoad];_nativeLock=[NSLock new];_captureLock=[NSLock new];_captureSlots=dispatch_semaphore_create(8);_finals=[NSMutableDictionary new];self.view.backgroundColor=UIColor.systemGroupedBackgroundColor;
    NSURLSessionConfiguration*configuration=NSURLSessionConfiguration.ephemeralSessionConfiguration;configuration.URLCredentialStorage=nil;configuration.HTTPShouldSetCookies=NO;configuration.timeoutIntervalForRequest=15;configuration.timeoutIntervalForResource=1800;self.session=[NSURLSession sessionWithConfiguration:configuration];
    NSData*data=[NSData dataWithContentsOfURL:[NSBundle.mainBundle URLForResource:@"SpeechModels" withExtension:@"json"]];NSDictionary*document=data?[NSJSONSerialization JSONObjectWithData:data options:0 error:nil]:nil;
    self.catalog=[document[@"schema"] isEqual:@"ortts-speech-catalog-v1"]?document[@"models"]:@[];
    NSURL*streamCatalog=[NSBundle.mainBundle URLForResource:@"AppleStreamingModels" withExtension:@"json"];
    if(streamCatalog){NSData*streamData=[NSData dataWithContentsOfURL:streamCatalog];NSDictionary*streamDocument=streamData?[NSJSONSerialization JSONObjectWithData:streamData options:0 error:nil]:nil;if([streamDocument[@"schema"] isEqual:@"ortts-speech-catalog-v1"])self.catalog=[self.catalog arrayByAddingObjectsFromArray:streamDocument[@"models"] ?: @[]];}
    UIScrollView*scroll=[UIScrollView new];scroll.translatesAutoresizingMaskIntoConstraints=NO;scroll.keyboardDismissMode=UIScrollViewKeyboardDismissModeInteractive;[self.view addSubview:scroll];UIStackView*stack=[UIStackView new];stack.axis=UILayoutConstraintAxisVertical;stack.spacing=12;stack.translatesAutoresizingMaskIntoConstraints=NO;[scroll addSubview:stack];
    [NSLayoutConstraint activateConstraints:@[[scroll.topAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.topAnchor],[scroll.bottomAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.bottomAnchor],[scroll.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],[scroll.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],[stack.topAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.topAnchor constant:20],[stack.bottomAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.bottomAnchor constant:-20],[stack.leadingAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.leadingAnchor constant:20],[stack.trailingAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.trailingAnchor constant:-20],[stack.widthAnchor constraintEqualToAnchor:scroll.frameLayoutGuide.widthAnchor constant:-40]]];
    UILabel*title=[UILabel new];title.text=self.initialTask==1?OrTTSText(@"语音识别",@"Speech Recognition"):OrTTSText(@"其他语音合成",@"Other TTS Models");title.font=[UIFont systemFontOfSize:28 weight:UIFontWeightBold];[stack addArrangedSubview:title];
    UILabel*purpose=[UILabel new];purpose.text=self.initialTask==1?OrTTSText(@"录音或导入音频，转换为文字。",@"Record or import audio to transcribe."):OrTTSText(@"输入文字，使用其他开源模型合成语音。",@"Enter text to synthesize with third-party open models.");purpose.numberOfLines=0;purpose.textColor=UIColor.secondaryLabelColor;purpose.font=[UIFont preferredFontForTextStyle:UIFontTextStyleSubheadline];
    self.task=[[UISegmentedControl alloc]initWithItems:@[OrTTSText(@"文字转语音",@"TTS"),OrTTSText(@"语音转文字",@"ASR")]];self.task.selectedSegmentIndex=self.initialTask;self.task.hidden=YES;[self.task addTarget:self action:@selector(changeTask) forControlEvents:UIControlEventValueChanged];[stack addArrangedSubview:self.task];
    self.modelButton=[self button:OrTTSText(@"选择模型",@"Select Model") action:nil];self.modelButton.showsMenuAsPrimaryAction=YES;[stack addArrangedSubview:self.modelButton];
    self.voiceButton=[self button:OrTTSText(@"选择音色",@"Select Voice") action:nil];self.voiceButton.showsMenuAsPrimaryAction=YES;[stack addArrangedSubview:self.voiceButton];
    self.information=[UILabel new];self.information.numberOfLines=0;self.information.textColor=UIColor.secondaryLabelColor;self.information.font=[UIFont preferredFontForTextStyle:UIFontTextStyleFootnote];[stack addArrangedSubview:self.information];
    [stack addArrangedSubview:[self button:OrTTSText(@"模型许可与来源",@"Licenses & Sources") action:@selector(openLicense)]];
    self.channelButton=OrTTSDownloadChannelButton(self);OrTTSSpeechStyleSecondary(self.channelButton,nil);[self.channelButton.heightAnchor constraintGreaterThanOrEqualToConstant:44].active=YES;[stack addArrangedSubview:self.channelButton];
    self.downloadButton=[self button:OrTTSText(@"下载 / 检查所选模型",@"Download / Verify") action:@selector(downloadModel)];[stack addArrangedSubview:self.downloadButton];
    self.modelImportButton=[self button:OrTTSText(@"导入所选模型文件夹",@"Import Model Folder") action:@selector(importModels)];[stack addArrangedSubview:self.modelImportButton];
    self.input=[UITextView new];self.input.text=@"Hello, welcome to local speech synthesis.";self.input.font=[UIFont preferredFontForTextStyle:UIFontTextStyleBody];self.input.backgroundColor=UIColor.tertiarySystemGroupedBackgroundColor;self.input.layer.cornerRadius=12;self.input.textContainerInset=UIEdgeInsetsMake(12,12,12,12);NSLayoutConstraint*inputHeight=[self.input.heightAnchor constraintEqualToConstant:110];inputHeight.priority=999;inputHeight.active=YES;[stack addArrangedSubview:self.input];
    UIToolbar*bar=[UIToolbar new];[bar sizeToFit];bar.items=@[[[UIBarButtonItem alloc]initWithBarButtonSystemItem:UIBarButtonSystemItemFlexibleSpace target:nil action:nil],[[UIBarButtonItem alloc]initWithTitle:OrTTSText(@"完成",@"Done") style:UIBarButtonItemStyleDone target:self action:@selector(dismissKeyboard)]];self.input.inputAccessoryView=bar;
    UITapGestureRecognizer*tap=[[UITapGestureRecognizer alloc]initWithTarget:self action:@selector(dismissKeyboard)];tap.cancelsTouchesInView=NO;tap.delegate=self;[self.view addGestureRecognizer:tap];
    self.primaryButton=[self button:OrTTSText(@"合成并播放",@"Synthesize & Play") action:@selector(primary)];UIButtonConfiguration*primaryCfg=UIButtonConfiguration.filledButtonConfiguration;primaryCfg.cornerStyle=UIButtonConfigurationCornerStyleLarge;self.primaryButton.configuration=primaryCfg;[self.primaryButton.heightAnchor constraintGreaterThanOrEqualToConstant:48].active=YES;[stack addArrangedSubview:self.primaryButton];
    self.importButton=[self button:OrTTSText(@"导入音频识别（最多60秒）",@"Import Audio (<=60s)") action:@selector(importAudio)];[stack addArrangedSubview:self.importButton];
    self.lastAudioButton=[self button:OrTTSText(@"识别上次合成",@"Transcribe Last TTS") action:@selector(recognizeLast)];[stack addArrangedSubview:self.lastAudioButton];
    self.stopButton=[self button:OrTTSText(@"取消当前任务",@"Cancel") action:@selector(cancel)];OrTTSSpeechStyleSecondary(self.stopButton,UIColor.systemRedColor);[stack addArrangedSubview:self.stopButton];[stack addArrangedSubview:[self button:OrTTSText(@"重播上次合成",@"Replay Last") action:@selector(replay)]];
    self.result=[UITextView new];self.result.editable=NO;self.result.font=[UIFont preferredFontForTextStyle:UIFontTextStyleBody];self.result.backgroundColor=UIColor.tertiarySystemGroupedBackgroundColor;self.result.layer.cornerRadius=12;self.result.textContainerInset=UIEdgeInsetsMake(12,12,12,12);NSLayoutConstraint*resultHeight=[self.result.heightAnchor constraintEqualToConstant:130];resultHeight.priority=999;resultHeight.active=YES;[stack addArrangedSubview:self.result];
    self.status=[UILabel new];self.status.numberOfLines=0;self.status.textColor=UIColor.secondaryLabelColor;self.status.font=[UIFont preferredFontForTextStyle:UIFontTextStyleFootnote];[stack addArrangedSubview:self.status];[self changeTask];[self working:NO];
    // Keep the action and recognition result above secondary source/settings.
    for(UIView*v in stack.arrangedSubviews.copy){[stack removeArrangedSubview:v];[v removeFromSuperview];}
    stack.spacing=12;
    UIStackView*titleCol=[[UIStackView alloc]initWithArrangedSubviews:@[title,purpose]];titleCol.axis=UILayoutConstraintAxisVertical;titleCol.spacing=4;
    UIButton*langBtn=[self button:OrTTSText(@"EN",@"中文") action:@selector(toggleLanguage)];
    [langBtn setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    [langBtn setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    UIStackView*header=[[UIStackView alloc]initWithArrangedSubviews:@[titleCol,langBtn]];header.axis=UILayoutConstraintAxisHorizontal;header.alignment=UIStackViewAlignmentCenter;header.spacing=10;
    UIStackView*selection=[[UIStackView alloc]initWithArrangedSubviews:@[self.modelButton,self.voiceButton]];selection.spacing=8;selection.distribution=UIStackViewDistributionFillProportionally;
    [self.downloadButton setTitle:OrTTSText(@"下载 / 检查模型",@"Download / Verify") forState:UIControlStateNormal];[self.modelImportButton setTitle:OrTTSText(@"导入模型",@"Import Model") forState:UIControlStateNormal];
    UIStackView*models=[[UIStackView alloc]initWithArrangedSubviews:@[self.downloadButton,self.modelImportButton]];models.spacing=8;models.distribution=UIStackViewDistributionFillEqually;
    UIView*modelCard=OrTTSSpeechCard(@[selection,self.information,self.channelButton,models]);
    UIView*editorCard=OrTTSSpeechCard(@[self.initialTask==1?self.result:self.input]);
    UIStackView*audio=[[UIStackView alloc]initWithArrangedSubviews:@[self.importButton,self.lastAudioButton]];audio.spacing=8;audio.distribution=UIStackViewDistributionFillEqually;self.audioActions=audio;audio.hidden=self.task.selectedSegmentIndex==0;
    UIButton*replay=[self button:OrTTSText(@"重播上次合成",@"Replay Last") action:@selector(replay)];replay.hidden=self.initialTask==1;
    UIStackView*playback=[[UIStackView alloc]initWithArrangedSubviews:@[self.stopButton,replay]];playback.spacing=8;playback.distribution=UIStackViewDistributionFillEqually;
    UIButton*licenseButton=[self button:OrTTSText(@"模型许可与来源",@"Licenses & Sources") action:@selector(openLicense)];licenseButton.configuration=UIButtonConfiguration.plainButtonConfiguration;
    for(UIView*v in @[header,self.task,modelCard,editorCard,self.primaryButton,audio,self.status,playback,licenseButton])[stack addArrangedSubview:v];
    self.status.text=OrTTSText(@"下载或导入模型后即可开始。",@"Download or import a model to get started.");
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(interrupted:) name:UIApplicationWillResignActiveNotification object:nil];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(interrupted:) name:AVAudioSessionInterruptionNotification object:nil];
#if ORTTS_INTERACTION_QA
    if([NSProcessInfo.processInfo.arguments containsObject:@"--speech-lifecycle-qa"])
        [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(interactionResume:) name:UIApplicationDidBecomeActiveNotification object:nil];
#endif
    NSArray*args=NSProcessInfo.processInfo.arguments;_benchmarkNoPlayback=[args containsObject:@"--speech-no-playback"];
    if([args containsObject:@"--speech-smoke"])UIApplication.sharedApplication.idleTimerDisabled=YES;
    if([args containsObject:@"--speech-smoke"])dispatch_async(dispatch_get_main_queue(),^{if(self.tabBarController.selectedViewController==self)[self smoke];});
}
- (void)toggleLanguage {
    if (self.busy) { self.status.text = OrTTSText(@"请等待当前任务完成", @"Please wait for current task to finish"); return; }
    OrTTSToggleLanguage();
}
- (void)dismissKeyboard{[self.view endEditing:YES];}
- (BOOL)gestureRecognizer:(UIGestureRecognizer*)gesture shouldReceiveTouch:(UITouch*)touch{for(UIView*v=touch.view;v;v=v.superview)if(v==self.input||v==self.result)return NO;return YES;}
- (void)changeTask {
    if(self.busy)return;[self dismissKeyboard];BOOL asr=self.task.selectedSegmentIndex==1;NSMutableArray*actions=[NSMutableArray new];self.selected=nil;
    for(NSDictionary*m in self.catalog)if([m[@"demo_enabled"] boolValue]&&asr==[m[@"task"] isEqual:@"asr"]){if(!self.selected)self.selected=m;[actions addObject:[UIAction actionWithTitle:m[@"display_name"] image:nil identifier:nil handler:^(UIAction*a){if(!self.busy){self.selected=m;[self updateModel];}}]];}
    self.modelButton.menu=[UIMenu menuWithChildren:actions];self.input.hidden=asr;self.voiceButton.hidden=asr;self.importButton.hidden=!asr;self.lastAudioButton.hidden=!asr;self.result.hidden=!asr;self.audioActions.hidden=!asr;[self updateModel];[self working:NO];
}
- (void)updateModel {
    dispatch_async(OrTTSDemoQueue(),^{[self cleanup];});
    NSDictionary*m=self.selected;if(!m){self.status.text=@"模型目录不可用";return;}[self.modelButton setTitle:[m[@"display_name"] stringByAppendingString:@" ▾"] forState:UIControlStateNormal];NSArray*voices=m[@"voice_sample"];self.voice=voices.count?voices.firstObject:nil;NSMutableArray*actions=[NSMutableArray new];
    for(NSString*v in voices)[actions addObject:[UIAction actionWithTitle:v image:nil identifier:nil handler:^(UIAction*a){self.voice=v;[self.voiceButton setTitle:v forState:UIControlStateNormal];}]];
    self.voiceButton.menu=[UIMenu menuWithChildren:actions];[self.voiceButton setTitle:self.voice ?: @"默认" forState:UIControlStateNormal];unsigned long long bytes=0;for(NSDictionary*a in m[@"assets"])bytes+=[a[@"bytes"] unsignedLongLongValue];
    NSString*capability=[m[@"family"] isEqual:@"moonshine_asr"]?@"英语":[m[@"task"] isEqual:@"asr"]?@"中文 / 英语":@"请选择对应语言的音色";
    self.information.text=[NSString stringWithFormat:@"%@ · 模型 %.0f MB",capability,bytes/1e6];
}
- (void)openLicense{
    NSDictionary*review=self.selected[@"license_review"];NSString*source=review[@"source"];
    NSMutableString*text=[NSMutableString stringWithFormat:@"%@\n%@",review[@"weights_license"] ?: @"实验模型 · 许可信息见模型来源",source ?: review[@"notes"] ?: @""];
    if([self.selected[@"family"] isEqual:@"streaming_paraformer"])[text appendString:@"\n\n实验模型：英语与混合语言质量尚未达到项目验收标准。"];
    [text appendString:@"\n\neSpeak NG 1.52.0: GPL-3.0-or-later\n应用源码与构建说明：https://github.com/OrientLuna/OrTTS-demo\n模型与音色许可另行适用。"];
    for(NSDictionary*voice in self.selected[@"voice_origins"])[text appendFormat:@"\n\n%@ · %@\n%@",voice[@"voice"],voice[@"license"],voice[@"source"]];
    if([self.selected[@"family"] isEqual:@"pocket_tts"])[text appendString:@"\n音色音频已转换为模型嵌入；模型由Kyutai提供。"];
    UIAlertController*alert=[UIAlertController alertControllerWithTitle:@"模型与音色来源" message:text preferredStyle:UIAlertControllerStyleAlert];[alert addAction:[UIAlertAction actionWithTitle:@"关闭" style:UIAlertActionStyleCancel handler:nil]];if(source.length)[alert addAction:[UIAlertAction actionWithTitle:@"打开模型来源" style:UIAlertActionStyleDefault handler:^(UIAlertAction*a){[UIApplication.sharedApplication openURL:[NSURL URLWithString:source] options:@{} completionHandler:nil];}]];[self presentViewController:alert animated:YES completion:nil];
}
- (void)sampleASRMemory {
    task_vm_info_data_t info={0};mach_msg_type_number_t count=TASK_VM_INFO_COUNT;
    if(task_info(mach_task_self(),TASK_VM_INFO,(task_info_t)&info,&count)==KERN_SUCCESS)_asrPeakBytes=MAX(_asrPeakBytes,(uint64_t)info.phys_footprint);
}
- (void)startASRMetrics {
    if(![NSProcessInfo.processInfo.arguments containsObject:@"--speech-smoke"])return;
    @synchronized(self){_asrLoadMs=0;_asrApiMs=0;_asrPeakBytes=0;[self sampleASRMemory];NSUInteger token=++_asrMetricEpoch;
    _asrSampler=dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER,0,0,dispatch_get_global_queue(QOS_CLASS_UTILITY,0));dispatch_source_set_timer(_asrSampler,DISPATCH_TIME_NOW,20*NSEC_PER_MSEC,5*NSEC_PER_MSEC);__weak SpeechDemo*weak=self;
    dispatch_source_set_event_handler(_asrSampler,^{SpeechDemo*owner=weak;if(!owner)return;@synchronized(owner){if(owner->_asrSampler&&owner->_asrMetricEpoch==token)[owner sampleASRMemory];}});dispatch_resume(_asrSampler);}
}
- (void)stopASRMetrics {dispatch_source_t timer;@synchronized(self){timer=_asrSampler;if(timer)[self sampleASRMemory];_asrSampler=nil;++_asrMetricEpoch;}if(timer)dispatch_source_cancel(timer);}
- (void)cleanup {
    [self stopASRMetrics];
    const OrTTSSpeechAPI *api = SpeechAPI();
    ++_ttsEpoch;_ttsCacheKey=nil;[_nativeLock lock];
    if (_tts && api->tts_free) api->tts_free(_tts);
    _tts=NULL;
    if (_asr && api->asr_free) api->asr_free(_asr);
    _asr=NULL;
    if (_incremental && api->asr_stream_free) api->asr_stream_free(_incremental);
    _incremental=NULL;
    [_nativeLock unlock];self.converter=nil;
}
- (void)done:(NSString*)message {dispatch_async(dispatch_get_main_queue(),^{[self working:NO];self.status.text=message ?: @"完成";NSLog(@"SpeechDemo done: %@",self.status.text);
    if([NSProcessInfo.processInfo.arguments containsObject:@"--speech-smoke"]){NSDictionary*report=@{@"run_id":[self argument:@"--speech-run-id" fallback:@"smoke"],@"ok":@([message hasPrefix:@"完成"]||[message hasPrefix:@"识别完成"]||[message hasPrefix:@"模型已就绪"]),@"status":self.status.text,@"text":self.result.text ?: @"",@"model":self.selected[@"id"] ?: @"",@"input_frames":@(self->_frames)};NSMutableDictionary*details=[report mutableCopy];details[@"engine_reused"]=@(self->_reusedTts);details[@"api_ms"]=@(self->_lastApiMs);details[@"audio_s"]=@(self->_lastAudioSeconds);if([[self argument:@"--speech-smoke" fallback:@""]isEqual:@"asr"]){details[@"asr_load_ms"]=@(self->_asrLoadMs);details[@"native_api_ms"]=@(self->_asrApiMs);details[@"audio_s"]=@(self->_frames/16000.0);details[@"api_ms"]=@(self->_asrApiMs);details[@"rtf"]=self->_frames?@(self->_asrApiMs/1000/(self->_frames/16000.0)):(id)NSNull.null;details[@"peak_phys_footprint_bytes"]=@(self->_asrPeakBytes);details[@"memory_sampling_ms"]=@20;details[@"threads"]=@2;details[@"timing_scope"]=@"accelerated-file-input; load includes SHA verification; API excludes loading/conversion";details[@"hardware"]=({char h[128]={0};size_t n=sizeof(h);sysctlbyname("hw.machine",h,&n,NULL,0);[NSString stringWithUTF8String:h]?:@"unknown";});details[@"ram_bytes"]=@(NSProcessInfo.processInfo.physicalMemory);details[@"os_version"]=UIDevice.currentDevice.systemVersion;NSURL*identity=[NSBundle.mainBundle URLForResource:@"ASRBenchmarkIdentity" withExtension:@"json"];NSData*bytes=identity?[NSData dataWithContentsOfURL:identity]:nil;details[@"runtime_identity"]=bytes?[NSJSONSerialization JSONObjectWithData:bytes options:0 error:nil]:@{};}if(self->_smokeRuns){[self->_smokeRuns addObject:details];NSString*scenario=[self argument:@"--speech-scenario" fallback:@""];if(([report[@"ok"] boolValue]||[scenario isEqual:@"cancel"])&&self->_smokeRemaining>1){--self->_smokeRemaining;
if(([scenario isEqual:@"switch"]||[scenario isEqual:@"rate"])){NSString*target=self->_smokeRuns.count==1?([scenario isEqual:@"rate"]?@"piper-lessac-medium":@"pocket-english-q8"):@"kokoro-82m-q8";for(NSDictionary*m in self.catalog)if([m[@"id"] isEqual:target]){self.selected=m;[self updateModel];break;}self.voice=[target isEqual:@"pocket-english-q8"]?@"alba":@"af_heart";}
if([scenario isEqual:@"voice"])self.voice=self->_smokeRuns.count==1?@"am_adam":@"af_heart";
if([scenario isEqual:@"cancel"]&&self->_smokeRuns.count==1)dispatch_after(dispatch_time(DISPATCH_TIME_NOW,100*NSEC_PER_MSEC),dispatch_get_main_queue(),^{[self cancel];});
if([scenario isEqual:@"ttl"])dispatch_after(dispatch_time(DISPATCH_TIME_NOW,31*NSEC_PER_SEC),dispatch_get_main_queue(),^{[self synthesize];});else[self synthesize];return;}}details=[details mutableCopy];details[@"runs"]=[self->_smokeRuns copy] ?: @[];NSData*data=[NSJSONSerialization dataWithJSONObject:details options:NSJSONWritingPrettyPrinted error:nil];UIApplication.sharedApplication.idleTimerDisabled=[NSProcessInfo.processInfo.arguments containsObject:@"--speech-keep-awake"];[data writeToURL:[[NSFileManager.defaultManager URLsForDirectory:NSDocumentDirectory inDomains:NSUserDomainMask].firstObject URLByAppendingPathComponent:@"speech-smoke-result.json"] atomically:YES];}
});}
- (NSString*)argument:(NSString*)name fallback:(NSString*)fallback{NSArray*a=NSProcessInfo.processInfo.arguments;NSUInteger i=[a indexOfObject:name];return i!=NSNotFound&&i+1<a.count?a[i+1]:fallback;}
#if ORTTS_INTERACTION_QA
- (void)interactionRecord:(NSString*)phase {
    if(![NSProcessInfo.processInfo.arguments containsObject:@"--speech-lifecycle-qa"])return;
    NSDictionary*r=@{@"run_id":[self argument:@"--speech-run-id" fallback:@"qa"],@"phase":phase,@"busy":@(self.busy),@"cancelled":@(self.cancelled),@"pid":@(NSProcessInfo.processInfo.processIdentifier)};
    NSURL*documents=[NSFileManager.defaultManager URLsForDirectory:NSDocumentDirectory inDomains:NSUserDomainMask].firstObject;
    [[NSJSONSerialization dataWithJSONObject:r options:0 error:nil]writeToURL:[documents URLByAppendingPathComponent:[@"interaction-" stringByAppendingFormat:@"%@.json",phase]] atomically:YES];
}
- (void)interactionResume:(NSNotification*)note {
    if(!_interactionRetry)return;
    if(self.busy){dispatch_after(dispatch_time(DISPATCH_TIME_NOW,100*NSEC_PER_MSEC),dispatch_get_main_queue(),^{[self interactionResume:nil];});return;}
    _interactionRetry=NO;[self interactionRecord:@"retry"];
    NSURL*documents=[NSFileManager.defaultManager URLsForDirectory:NSDocumentDirectory inDomains:NSUserDomainMask].firstObject;
    [self importURL:[documents URLByAppendingPathComponent:[self argument:@"--speech-audio" fallback:@"speech-test-mixed.wav"]]];
}
#endif
#if ORTTS_ASR_NATIVE_BENCHMARK
- (void)nativeASRBenchmark {
    self.task.selectedSegmentIndex=1;[self changeTask];[self message:@"轻量中英候选 · 原生取消/恢复测试"];[self working:YES];UIApplication.sharedApplication.idleTimerDisabled=YES;
    dispatch_async(OrTTSDemoQueue(),^{[self cleanup];[self startASRMetrics];NSURL*documents=[NSFileManager.defaultManager URLsForDirectory:NSDocumentDirectory inDomains:NSUserDomainMask].firstObject;
        NSString*root=[documents URLByAppendingPathComponent:@"asr-lite-assets"].path,*input=[documents URLByAppendingPathComponent:@"asr-native-input.f32"].path,*text=[documents URLByAppendingPathComponent:@"asr-native-text.txt"].path,*report=[documents URLByAppendingPathComponent:@"asr-native-metrics.json"].path;
        [NSFileManager.defaultManager removeItemAtPath:report error:nil];char*argv[]={(char*)"asr-native-test",(char*)root.UTF8String,(char*)input.UTF8String,(char*)text.UTF8String,(char*)report.UTF8String};int status=ortts_asr_lite_native_test(5,argv);[self stopASRMetrics];
        NSData*data=[NSData dataWithContentsOfFile:report];NSMutableDictionary*r=data?[[NSJSONSerialization JSONObjectWithData:data options:NSJSONReadingMutableContainers error:nil]mutableCopy]:[NSMutableDictionary new];r[@"ok"]=@(status==0);r[@"run_id"]=[self argument:@"--speech-run-id" fallback:@"native-asr"];r[@"native_exit"]=@(status);r[@"scope"]=@"iPhone native C ABI functional/recovery; accelerated public mixed sample, not low-end/corpus certification";r[@"peak_phys_footprint_bytes"]=@(self->_asrPeakBytes);r[@"memory_sampling_ms"]=@20;r[@"ram_bytes"]=@(NSProcessInfo.processInfo.physicalMemory);char h[128]={0};size_t n=sizeof(h);sysctlbyname("hw.machine",h,&n,NULL,0);r[@"hardware"]=[NSString stringWithUTF8String:h]?:@"unknown";r[@"os_version"]=UIDevice.currentDevice.systemVersion;NSURL*identity=[NSBundle.mainBundle URLForResource:@"ASRBenchmarkIdentity" withExtension:@"json"];NSData*b=identity?[NSData dataWithContentsOfURL:identity]:nil;r[@"runtime_identity"]=b?[NSJSONSerialization JSONObjectWithData:b options:0 error:nil]:@{};
        [[NSJSONSerialization dataWithJSONObject:r options:NSJSONWritingPrettyPrinted error:nil]writeToURL:[documents URLByAppendingPathComponent:@"asr-native-report.json"]atomically:YES];[self done:status?@"ASR原生验收未通过":@"完成 · ASR原生验收"];});
}
#endif
- (void)smoke {
#if ORTTS_ASR_NATIVE_BENCHMARK
 if([NSProcessInfo.processInfo.arguments containsObject:@"--asr-native-benchmark"]){[self nativeASRBenchmark];return;}
#endif
    NSString*mode=[self argument:@"--speech-smoke" fallback:@"tts"],*identifier=[self argument:@"--speech-model" fallback:[mode isEqual:@"asr"]?@"moonshine-tiny-q8":@"pocket-english-q8"];
    self.task.selectedSegmentIndex=([mode isEqual:@"asr"]||[mode isEqual:@"last"])?1:0;[self changeTask];BOOL found=NO;for(NSDictionary*m in self.catalog)if([m[@"id"] isEqual:identifier]&&[m[@"demo_enabled"] boolValue]){self.selected=m;[self updateModel];found=YES;break;}if(!found){[self done:[NSString stringWithFormat:@"失败 · 未知测试模型 %@",identifier]];return;}
    if([mode isEqual:@"last"]){[self recognizeLast];return;}
    if([mode isEqual:@"download"]){[self downloadModel];return;}
    if([mode isEqual:@"asr"]){NSString*name=[self argument:@"--speech-audio" fallback:@"speech-test.wav"];NSURL*url=[[NSFileManager.defaultManager URLsForDirectory:NSDocumentDirectory inDomains:NSUserDomainMask].firstObject URLByAppendingPathComponent:name];[self importURL:url];return;}
    _smokeRemaining=MIN((NSUInteger)4,MAX((NSUInteger)1,(NSUInteger)[[self argument:@"--speech-repeat" fallback:@"1"] integerValue]));_smokeRuns=[NSMutableArray new];self.input.text=[self argument:@"--speech-text" fallback:@"At nine thirty, please check the train ticket and call the station."];self.voice=[self argument:@"--speech-voice" fallback:@"alba"];[self synthesize];NSUInteger delay=[[self argument:@"--speech-cancel-ms" fallback:@"0"] integerValue];if(delay)dispatch_after(dispatch_time(DISPATCH_TIME_NOW,delay*NSEC_PER_MSEC),dispatch_get_main_queue(),^{[self cancel];});
}
- (NSString*)identity:(NSDictionary*)model {
    NSMutableString*value=[NSMutableString stringWithString:model[@"id"]];
    for(NSDictionary*asset in model[@"assets"]){NSDictionary*attrs=[NSFileManager.defaultManager attributesOfItemAtPath:SpeechAsset(asset[@"path"]).path error:nil];[value appendFormat:@"|%@:%@:%@:%0.9f",asset[@"sha256"],attrs[NSFileSystemFileNumber],attrs[NSFileSize],[attrs[NSFileModificationDate] timeIntervalSince1970]];}
    return value;
}
- (BOOL)verify:(NSDictionary*)model error:(NSError**)error {
    for(NSDictionary*a in model[@"assets"])if(!SpeechValid(SpeechAsset(a[@"path"]),a,^BOOL{return self.cancelled;})){if(error)*error=SpeechError(self.cancelled?@"已停止":@"请先下载 / 检查所选模型");return NO;}return YES;
}
- (void)downloadModel {if(self.busy)return;OrTTSConfirmModelDownload(self,^(BOOL allow){if(!self.busy)[self downloadModelAllowMetered:allow];});}
- (void)downloadModelAllowMetered:(BOOL)allowMetered {
    if(self.busy)return;[self dismissKeyboard];NSDictionary*model=self.selected;if(!model)return;self.cancelled=NO;[self working:YES];
    [self.session invalidateAndCancel];self.session=[NSURLSession sessionWithConfiguration:OrTTSModelDownloadConfiguration(allowMetered)];
    dispatch_async(OrTTSDemoQueue(),^{NSError*error=nil;NSUInteger index=0;NSArray*assets=model[@"assets"];
        for(NSDictionary*a in assets){if(self.cancelled)break;NSURL*target=SpeechAsset(a[@"path"]);if(!target){error=SpeechError(@"模型路径无效");break;}[self message:[NSString stringWithFormat:@"%lu/%lu 检查 %@",(unsigned long)++index,(unsigned long)assets.count,target.lastPathComponent]];
            if(SpeechValid(target,a,^BOOL{return self.cancelled;}))continue;
            [NSFileManager.defaultManager createDirectoryAtURL:target.URLByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:&error];if(error)break;
            NSError*routeError=nil;NSArray<NSURL*>*candidates=OrTTSDownloadCandidates(a[@"url"],a[@"download_urls"],&routeError);BOOL installed=NO;
            for(NSURL*url in candidates){if(self.cancelled)break;dispatch_semaphore_t done=dispatch_semaphore_create(0);__block NSError*failure=nil;
                self.downloadTask=[self.session downloadTaskWithURL:url completionHandler:^(NSURL*temp,NSURLResponse*response,NSError*network){
                    if(network)failure=network;else if(((NSHTTPURLResponse*)response).statusCode!=200||![response.URL.scheme isEqual:@"https"])failure=SpeechError(@"模型下载HTTP失败");
                    else if(!SpeechValid(temp,a,^BOOL{return self.cancelled;}))failure=SpeechError(@"模型大小或SHA256不匹配，未安装");
                    else if(self.cancelled)failure=SpeechError(@"已停止");
                    else if([NSFileManager.defaultManager fileExistsAtPath:target.path]){[NSFileManager.defaultManager replaceItemAtURL:target withItemAtURL:temp backupItemName:nil options:0 resultingItemURL:nil error:&failure];}
                    else [NSFileManager.defaultManager moveItemAtURL:temp toURL:target error:&failure];dispatch_semaphore_signal(done);
                }];NSURLSessionDownloadTask*observed=self.downloadTask;dispatch_source_t meter=OrTTSObserveModelDownload(observed,[a[@"bytes"]longLongValue],^(NSString*text,double fraction){dispatch_async(dispatch_get_main_queue(),^{if(self.downloadTask==observed&&!self.cancelled)self.status.text=[NSString stringWithFormat:@"%@ · %@\n%@",OrTTSDownloadChannelName(url),target.lastPathComponent,text];});});[self.downloadTask resume];if(self.cancelled)[self.downloadTask cancel];dispatch_semaphore_wait(done,DISPATCH_TIME_FOREVER);dispatch_source_cancel(meter);self.downloadTask=nil;
                if(!failure&&!self.cancelled){OrTTSDownloadSucceeded(url);installed=YES;break;}routeError=failure;
            }
            if(!installed){error=routeError?:SpeechError(self.cancelled?@"已停止":@"所有可用下载通道均失败");break;}
        }
        [self.session finishTasksAndInvalidate];[self done:self.cancelled?@"下载已停止，已校验文件会保留":error.localizedDescription ?: @"模型已就绪，大小与SHA256均通过"];
    });
}
- (void)primary {
    if(self.recording){[self stopCapture:NO];return;}if(self.busy)return;[self dismissKeyboard];
    if(self.task.selectedSegmentIndex==0){[self synthesize];return;}
    [AVAudioSession.sharedInstance requestRecordPermission:^(BOOL granted){dispatch_async(dispatch_get_main_queue(),^{if(granted)[self startRecording];else self.status.text=@"未授予麦克风权限；仍可导入音频识别。";});}];
}
- (int)receivePCM:(const float*)pcm frames:(size_t)n rate:(int32_t)rate channels:(int32_t)channels {
    if(_benchmarkNoPlayback)return self.cancelled;
    if(self.cancelled||channels!=1||(rate!=24000&&rate!=22050)||n>UINT32_MAX)return 1;AVAudioFormat*format=[[AVAudioFormat alloc]initWithCommonFormat:AVAudioPCMFormatFloat32 sampleRate:rate channels:1 interleaved:NO];AVAudioPCMBuffer*buffer=[[AVAudioPCMBuffer alloc]initWithPCMFormat:format frameCapacity:(AVAudioFrameCount)n];buffer.frameLength=(AVAudioFrameCount)n;memcpy(buffer.floatChannelData[0],pcm,n*sizeof(float));dispatch_async(dispatch_get_main_queue(),^{if(!self.cancelled)[self.playback enqueue:buffer];});return self.cancelled;
}
- (void)synthesize {
    NSString*text=[self.input.text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];if(!text.length||text.length>500){self.status.text=@"请输入1–500字符；Kokoro 中文音色支持中文。";return;}
    NSDictionary*model=self.selected;NSString*voice=self.voice;[self.voiceButton setTitle:voice ?: @"默认" forState:UIControlStateNormal];self.cancelled=NO;[self.player stop];[self.playback stop];[self working:YES];[self message:@"正在校验并加载模型…"];
    dispatch_async(OrTTSDemoQueue(),^{OrTTSPerformWithStack(^{NSError*error=nil;ortts_speech_audio*audio=NULL;
        const OrTTSSpeechAPI *api = SpeechAPI();
        if (!api->tts_create || !api->tts_synthesize || !api->speech_audio_samples || !api->speech_audio_frames || !api->speech_audio_sample_rate || !api->speech_audio_metrics || !api->speech_audio_free) {
            [self done:@"当前引擎未内置该扩展语音模块"];
            return;
        }
        ortts_speech_config c={0};c.struct_size=sizeof(c);c.family=[model[@"family"] UTF8String];c.model_path=SpeechAsset(model[@"model_path"]).path.UTF8String;c.threads=4;c.streaming=![model[@"family"] isEqual:@"piper_tts"]&&![model[@"family"] isEqual:@"kitten_tts"];NSString*g2p=[NSBundle.mainBundle pathForResource:@"espeak-ng" ofType:@"framework" inDirectory:@"Frameworks"];NSString*lib=[g2p stringByAppendingPathComponent:@"espeak-ng"];NSString*data=[NSBundle.mainBundle.bundlePath stringByAppendingPathComponent:@"espeak-ng-data"];if([model[@"external_espeak"] boolValue]){c.espeak_library=lib.UTF8String;c.espeak_data=data.UTF8String;}
        NSString*key=[NSString stringWithFormat:@"%@|%@|%d",model[@"id"],[self identity:model],c.streaming];self->_reusedTts=self->_tts&&[self->_ttsCacheKey isEqual:key];++self->_ttsEpoch;
        if(!self->_reusedTts){[self cleanup];if(![self verify:model error:&error]){[self done:error.localizedDescription];return;}ortts_tts*created=NULL;if(!SpeechCheck(api->tts_create(&c,&created),&error)){[self done:error.localizedDescription];return;}[self->_nativeLock lock];self->_tts=created;self->_ttsCacheKey=key;[self->_nativeLock unlock];}ortts_tts*engine=self->_tts;
        __block NSError*playError=nil;dispatch_sync(dispatch_get_main_queue(),^{if(self->_benchmarkNoPlayback)return;if(!self.playback)self.playback=[StreamPlayback new];__weak SpeechDemo*weakSelf=self;self.playback.completion=^{weakSelf.stopButton.enabled=weakSelf.busy;};[self.playback prepareRate:[model[@"family"] isEqual:@"piper_tts"]?22050:24000 error:&playError];});
        ortts_tts_request r={0};r.struct_size=sizeof(r);r.text=text.UTF8String;r.language=[voice hasPrefix:@"z"]?"zh":"en";r.voice_id=[model[@"family"] isEqual:@"piper_tts"]?NULL:voice.UTF8String;r.seed_set=1;r.seed=42;
        if(self.cancelled)error=SpeechError(@"已停止");else if(playError)error=playError;else SpeechCheck(api->tts_synthesize(engine,&r,c.streaming?DemoSpeechPCM:NULL,(__bridge void*)self,&audio),&error);
        NSString*summary=nil;self->_lastApiMs=0;self->_lastAudioSeconds=0;if(!error&&audio){if(!c.streaming)DemoSpeechPCM((__bridge void*)self,api->speech_audio_samples(audio),api->speech_audio_frames(audio),api->speech_audio_sample_rate(audio),1);int rate=api->speech_audio_sample_rate(audio);size_t n=api->speech_audio_frames(audio);ortts_metrics metrics={0};api->speech_audio_metrics(audio,&metrics);self->_lastApiMs=metrics.api_ms;self->_lastAudioSeconds=(double)n/rate;AVAudioFormat*format=[[AVAudioFormat alloc]initWithCommonFormat:AVAudioPCMFormatFloat32 sampleRate:rate channels:1 interleaved:NO];AVAudioPCMBuffer*buffer=[[AVAudioPCMBuffer alloc]initWithPCMFormat:format frameCapacity:(AVAudioFrameCount)n];buffer.frameLength=(AVAudioFrameCount)n;memcpy(buffer.floatChannelData[0],api->speech_audio_samples(audio),n*sizeof(float));NSURL*file=[[NSFileManager.defaultManager URLsForDirectory:NSDocumentDirectory inDomains:NSUserDomainMask].firstObject URLByAppendingPathComponent:@"speech-last.caf"];AVAudioFile*output=[[AVAudioFile alloc]initForWriting:file settings:format.settings error:&error];if(output)[output writeFromBuffer:buffer error:&error];if(!error)[NSUserDefaults.standardUserDefaults setObject:@"speech-last.caf" forKey:@"ortts.lastTts"];summary=[NSString stringWithFormat:@"完成 · %.2fs · 接口RTF %.3f · %@",(double)n/rate,metrics.api_ms/(1000.0*n/rate),self->_reusedTts?@"复用引擎":@"首次构图"];}
        if (audio) api->speech_audio_free(audio);
        if(error||self.cancelled)[self cleanup];else{NSUInteger ticket=self->_ttsEpoch;dispatch_after(dispatch_time(DISPATCH_TIME_NOW,30*NSEC_PER_SEC),OrTTSDemoQueue(),^{if(self->_ttsEpoch==ticket)[self cleanup];});}dispatch_async(dispatch_get_main_queue(),^{if(!error&&!self.cancelled)[self.playback finish];else[self.playback stop];});[self done:self.cancelled?@"已停止":error.localizedDescription ?: summary];
    });});
}
- (BOOL)openASR:(NSDictionary*)model error:(NSError**)error {
    [self cleanup];[self startASRMetrics];double loadStart=NSProcessInfo.processInfo.systemUptime;
    const OrTTSSpeechAPI *api = SpeechAPI();
    BOOL incremental=[model[@"family"] isEqual:@"moonshine_asr"]||[model[@"family"] isEqual:@"streaming_paraformer"];
    if ((incremental && (!api->asr_stream_create || !api->asr_stream_accept || !api->asr_stream_finish)) ||
        (!incremental && (!api->asr_create || !api->asr_accept || !api->asr_finish || !api->transcript_text || !api->transcript_free))) {
        if (error) *error = SpeechError(@"当前引擎未内置该扩展语音模块");
        [self stopASRMetrics];
        return NO;
    }
    if(![self verify:model error:error]){[self stopASRMetrics];return NO;}ortts_speech_config c={0};c.struct_size=sizeof(c);c.family=[model[@"family"] UTF8String];c.model_path=SpeechAsset(model[@"model_path"]).path.UTF8String;c.threads=[NSProcessInfo.processInfo.arguments containsObject:@"--speech-smoke"]?2:4;c.streaming=incremental;
    ortts_asr_stream_config streamConfig={sizeof(streamConfig),200,400,15000,0,0.003f};const ortts_asr_stream_config*options=[model[@"family"] isEqual:@"streaming_paraformer"]?&streamConfig:NULL;
    ortts_asr*offline=NULL;ortts_asr_stream*stream=NULL;BOOL ok=SpeechCheck(incremental?api->asr_stream_create(&c,options,&stream):api->asr_create(&c,&offline),error);_asrLoadMs=(NSProcessInfo.processInfo.systemUptime-loadStart)*1000;if(!ok){[self stopASRMetrics];return NO;}
    [_nativeLock lock];_asr=offline;_incremental=stream;[_nativeLock unlock];_frames=0;[_finals removeAllObjects];dispatch_async(dispatch_get_main_queue(),^{self.result.text=@"";});return YES;
}
- (int)receiveText:(const ortts_asr_stream_event*)event {
    if(self.cancelled)return 1;NSString*text=[NSString stringWithUTF8String:event->text] ?: @"";if(event->endpoint&&text.length)_finals[@(event->segment_id)]=text;NSMutableArray*lines=[NSMutableArray new];for(NSNumber*key in [[_finals allKeys] sortedArrayUsingSelector:@selector(compare:)])[lines addObject:_finals[key]];if(!event->endpoint&&text.length)[lines addObject:[@"识别中：" stringByAppendingString:text]];NSString*value=[lines componentsJoinedByString:@"\n"];dispatch_async(dispatch_get_main_queue(),^{self.result.text=value;});return self.cancelled;
}
- (BOOL)acceptPCM:(const float*)pcm count:(NSUInteger)n error:(NSError**)error {
#if ORTTS_INTERACTION_QA
    if([NSProcessInfo.processInfo.arguments containsObject:@"--speech-lifecycle-qa"]&&!_interactionRetry){
        if(_frames)[self interactionRecord:@"active"];
        [NSThread sleepForTimeInterval:0.25]; // QA pacing only; lets the host background an active file task.
    }
#endif
    const OrTTSSpeechAPI *api = SpeechAPI();
    n=MIN(n,960000-_frames);for(NSUInteger at=0;at<n;at+=1600){NSUInteger take=MIN((NSUInteger)1600,n-at);if(self.cancelled){if(error)*error=SpeechError(@"已停止");return NO;}double apiStart=NSProcessInfo.processInfo.systemUptime;ortts_status status=_incremental?api->asr_stream_accept(_incremental,pcm+at,take,DemoSpeechText,(__bridge void*)self):api->asr_accept(_asr,pcm+at,take);_asrApiMs+=(NSProcessInfo.processInfo.systemUptime-apiStart)*1000;if(!SpeechCheck(status,error))return NO;_frames+=take;}return YES;
}
- (BOOL)convert:(AVAudioPCMBuffer*)buffer ending:(BOOL)ending error:(NSError**)error {
    if(!self.converter)return YES;AVAudioFormat*target=self.converter.outputFormat;AVAudioFrameCount capacity=buffer?(AVAudioFrameCount)ceil(buffer.frameLength*16000.0/buffer.format.sampleRate)+128:512;AVAudioPCMBuffer*output=[[AVAudioPCMBuffer alloc]initWithPCMFormat:target frameCapacity:capacity];__block BOOL consumed=NO;
    AVAudioConverterOutputStatus status=[self.converter convertToBuffer:output error:error withInputFromBlock:^AVAudioBuffer*(AVAudioPacketCount count,AVAudioConverterInputStatus*state){if(ending){*state=AVAudioConverterInputStatus_EndOfStream;return nil;}if(consumed){*state=AVAudioConverterInputStatus_NoDataNow;return nil;}consumed=YES;*state=AVAudioConverterInputStatus_HaveData;return buffer;}];
    if(status==AVAudioConverterOutputStatus_Error)return NO;return output.frameLength?[self acceptPCM:output.floatChannelData[0] count:output.frameLength error:error]:YES;
}
- (void)finishASR {
    const OrTTSSpeechAPI *api = SpeechAPI();
    NSError*error=nil;if(!self.cancelled&&_frames){[self convert:nil ending:YES error:&error];if(!error){double finishStart=NSProcessInfo.processInfo.systemUptime;if(_incremental)SpeechCheck(api->asr_stream_finish(_incremental,DemoSpeechText,(__bridge void*)self),&error);else{ortts_transcript*result=NULL;if(SpeechCheck(api->asr_finish(_asr,NULL,&result),&error)){ortts_asr_stream_event e={sizeof(e),ORTTS_ASR_FLUSH,0,0,_frames,1,api->transcript_text(result),"auto"};[self receiveText:&e];api->transcript_free(result);}}_asrApiMs+=(NSProcessInfo.processInfo.systemUptime-finishStart)*1000;}}
    NSString*message=self.cancelled?@"已取消":(error.localizedDescription ?: (_frames?[NSString stringWithFormat:@"识别完成 · 输入 %.2fs",_frames/16000.0]:@"未录到有效音频"));[self cleanup];dispatch_async(dispatch_get_main_queue(),^{[AVAudioSession.sharedInstance setActive:NO withOptions:AVAudioSessionSetActiveOptionNotifyOthersOnDeactivation error:nil];});[self done:message];
}
- (void)startRecording {
    if(self.busy)return;NSDictionary*model=self.selected;self.cancelled=NO;[self.player stop];[self.playback stop];[self working:YES];[self message:@"正在校验并加载识别模型…"];
    dispatch_async(OrTTSDemoQueue(),^{NSError*error=nil;if(![self openASR:model error:&error]){[self done:error.localizedDescription];return;}
        dispatch_async(dispatch_get_main_queue(),^{if(self.cancelled){dispatch_async(OrTTSDemoQueue(),^{[self cleanup];[self done:@"已停止"];});return;}NSError*error=nil;[AVAudioSession.sharedInstance setCategory:AVAudioSessionCategoryRecord mode:AVAudioSessionModeMeasurement options:0 error:&error];if(!error)[AVAudioSession.sharedInstance setActive:YES error:&error];
            self.capture=[AVAudioEngine new];AVAudioInputNode*node=self.capture.inputNode;AVAudioFormat*format=[node outputFormatForBus:0];AVAudioFormat*target=[[AVAudioFormat alloc]initWithCommonFormat:AVAudioPCMFormatFloat32 sampleRate:16000 channels:1 interleaved:NO];if(format.sampleRate<=0||format.channelCount<1||format.commonFormat!=AVAudioPCMFormatFloat32||format.interleaved)error=SpeechError(@"Unsupported microphone format");
            self.converter=error?nil:[[AVAudioConverter alloc]initFromFormat:format toFormat:target];if(!self.converter&&!error)error=SpeechError(@"麦克风格式不支持");
            if(error){dispatch_async(OrTTSDemoQueue(),^{[self cleanup];[self done:error.localizedDescription];});return;}
            [self->_captureLock lock];self.recording=YES;[self->_captureLock unlock];
            [node installTapOnBus:0 bufferSize:1024 format:format block:^(AVAudioPCMBuffer*buffer,AVAudioTime*time){
                [self->_captureLock lock];if(!self.recording){[self->_captureLock unlock];return;}
                if(dispatch_semaphore_wait(self->_captureSlots,DISPATCH_TIME_NOW)!=0){[self->_captureLock unlock];dispatch_async(dispatch_get_main_queue(),^{[self message:@"设备处理速度不足，录音已停止；可导入文件识别。"];[self stopCapture:YES];});return;}
                AVAudioPCMBuffer*copy=[[AVAudioPCMBuffer alloc]initWithPCMFormat:buffer.format frameCapacity:buffer.frameLength];copy.frameLength=buffer.frameLength;
                for(AVAudioChannelCount ch=0;ch<buffer.format.channelCount;ch++)memcpy(copy.floatChannelData[ch],buffer.floatChannelData[ch],buffer.frameLength*sizeof(float));
                dispatch_async(OrTTSDemoQueue(),^{NSError*failure=nil;if(!self.cancelled&&![self convert:copy ending:NO error:&failure]){self.cancelled=YES;[self message:failure.localizedDescription];dispatch_async(dispatch_get_main_queue(),^{[self stopCapture:YES];});}dispatch_semaphore_signal(self->_captureSlots);if(self->_frames>=960000)dispatch_async(dispatch_get_main_queue(),^{[self stopCapture:NO];});});[self->_captureLock unlock];
            }];[self.capture prepare];if(![self.capture startAndReturnError:&error]){[self stopCapture:YES];[self message:error.localizedDescription];return;}[self working:YES];self.status.text=@"正在录音 · 最长60秒；再次点击结束识别";
        });
    });
}
- (void)stopCapture:(BOOL)cancel {
    [_captureLock lock];BOOL wasRecording=self.recording;self.recording=NO;[_captureLock unlock];if(cancel)self.cancelled=YES;if(!wasRecording)return;
    [self.capture stop];[self.capture.inputNode removeTapOnBus:0];self.capture=nil;self.primaryButton.enabled=NO;[self message:@"正在完成识别…"];dispatch_async(OrTTSDemoQueue(),^{[self finishASR];});
}
- (void)importAudio {if(self.busy)return;UIDocumentPickerViewController*picker=[[UIDocumentPickerViewController alloc]initForOpeningContentTypes:@[UTTypeAudio] asCopy:NO];picker.delegate=self;[self presentViewController:picker animated:YES completion:nil];}
- (void)importModels{if(self.busy)return;self.importingModels=YES;UIDocumentPickerViewController*picker=[[UIDocumentPickerViewController alloc]initForOpeningContentTypes:@[UTTypeFolder] asCopy:NO];picker.delegate=self;[self presentViewController:picker animated:YES completion:nil];}
- (void)recognizeLast {
    if(self.busy)return;NSURL*documents=[NSFileManager.defaultManager URLsForDirectory:NSDocumentDirectory inDomains:NSUserDomainMask].firstObject;NSURL*chosen=nil;NSDate*newest=nil;
    NSString*saved=[NSUserDefaults.standardUserDefaults stringForKey:@"ortts.lastTts"];if([@[@"speech-last.caf",@"ortts-output.caf"] containsObject:saved]){NSURL*file=[documents URLByAppendingPathComponent:saved];if([NSFileManager.defaultManager fileExistsAtPath:file.path]){[self importURL:file];return;}}
    for(NSString*name in @[@"speech-last.caf",@"ortts-output.caf"]){NSURL*file=[documents URLByAppendingPathComponent:name];NSDate*date=nil;[file getResourceValue:&date forKey:NSURLContentModificationDateKey error:nil];if(date&&(!newest||[date compare:newest]==NSOrderedDescending)){newest=date;chosen=file;}}
    if(chosen)[self importURL:chosen];else self.status.text=@"请先合成一条音频。";
}
- (void)documentPicker:(UIDocumentPickerViewController*)controller didPickDocumentsAtURLs:(NSArray<NSURL*>*)urls {
    if(self.importingModels){self.importingModels=NO;[self importModelsURL:urls.firstObject];}else[self importURL:urls.firstObject];
}
- (void)documentPickerWasCancelled:(UIDocumentPickerViewController*)controller{self.importingModels=NO;}
- (void)importModelsURL:(NSURL*)folder {
    if(!folder||self.busy)return;NSDictionary*model=self.selected;BOOL access=[folder startAccessingSecurityScopedResource];self.cancelled=NO;[self working:YES];
    dispatch_async(OrTTSDemoQueue(),^{NSError*error=nil;NSString*base=[model[@"model_path"] stringByDeletingLastPathComponent];
        for(NSDictionary*asset in model[@"assets"]){if(self.cancelled)break;NSURL*target=SpeechAsset(asset[@"path"]);if(SpeechValid(target,asset,^BOOL{return self.cancelled;}))continue;
            NSURL*source=[folder URLByAppendingPathComponent:asset[@"path"]];if(![NSFileManager.defaultManager fileExistsAtPath:source.path]){NSString*relative=asset[@"path"];if(base.length&&[relative hasPrefix:[base stringByAppendingString:@"/"]])relative=[relative substringFromIndex:base.length+1];source=[folder URLByAppendingPathComponent:relative];}
            if(!SpeechValid(source,asset,^BOOL{return self.cancelled;})){error=SpeechError(@"导入文件缺失、大小或SHA256不匹配；请保留模型目录结构。");break;}
            [NSFileManager.defaultManager createDirectoryAtURL:target.URLByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:&error];if(error)break;
            NSURL*partial=[target.URLByDeletingLastPathComponent URLByAppendingPathComponent:[NSUUID.UUID.UUIDString stringByAppendingString:@".part"]];
            if(![NSFileManager.defaultManager copyItemAtURL:source toURL:partial error:&error])break;
            if(!SpeechValid(partial,asset,^BOOL{return self.cancelled;})){[NSFileManager.defaultManager removeItemAtURL:partial error:nil];error=SpeechError(@"导入文件校验失败");break;}
            if([NSFileManager.defaultManager fileExistsAtPath:target.path])[NSFileManager.defaultManager replaceItemAtURL:target withItemAtURL:partial backupItemName:nil options:0 resultingItemURL:nil error:&error];else[NSFileManager.defaultManager moveItemAtURL:partial toURL:target error:&error];if(error){[NSFileManager.defaultManager removeItemAtURL:partial error:nil];break;}
        }if(access)[folder stopAccessingSecurityScopedResource];[self done:self.cancelled?@"导入已停止":error.localizedDescription ?: @"模型已就绪，导入文件SHA256通过"];
    });
}
- (void)importURL:(NSURL*)url {
    if(!url||self.busy)return;NSDictionary*model=self.selected;self.cancelled=NO;[self working:YES];BOOL scoped=[url startAccessingSecurityScopedResource];
    dispatch_async(OrTTSDemoQueue(),^{NSError*error=nil;if(![self openASR:model error:&error]){if(scoped)[url stopAccessingSecurityScopedResource];[self done:error.localizedDescription];return;}
        AVAudioFile*file=[[AVAudioFile alloc]initForReading:url commonFormat:AVAudioPCMFormatFloat32 interleaved:NO error:&error];if(file&&(file.processingFormat.sampleRate<8000||file.processingFormat.sampleRate>192000||file.length/file.processingFormat.sampleRate>60))error=SpeechError(@"请选择8–192kHz、最多60秒的音频");
        if(file&&!error){AVAudioFormat*target=[[AVAudioFormat alloc]initWithCommonFormat:AVAudioPCMFormatFloat32 sampleRate:16000 channels:1 interleaved:NO];self.converter=[[AVAudioConverter alloc]initFromFormat:file.processingFormat toFormat:target];if(!self.converter)error=SpeechError(@"音频格式无法转换");while(!error&&!self.cancelled&&_frames<960000&&file.framePosition<file.length){AVAudioPCMBuffer*buffer=[[AVAudioPCMBuffer alloc]initWithPCMFormat:file.processingFormat frameCapacity:4096];if(![file readIntoBuffer:buffer frameCount:(AVAudioFrameCount)MIN((AVAudioFramePosition)4096,file.length-file.framePosition) error:&error]||!buffer.frameLength)break;if(![self convert:buffer ending:NO error:&error])break;}}
        if(scoped)[url stopAccessingSecurityScopedResource];if(error){[self cleanup];[self done:error.localizedDescription];}else [self finishASR];
    });
}
- (void)replay {if(self.busy)return;[self.playback stop];NSError*error=nil;[AVAudioSession.sharedInstance setCategory:AVAudioSessionCategoryPlayback mode:AVAudioSessionModeDefault options:0 error:&error];[AVAudioSession.sharedInstance setActive:YES error:&error];NSURL*file=[[NSFileManager.defaultManager URLsForDirectory:NSDocumentDirectory inDomains:NSUserDomainMask].firstObject URLByAppendingPathComponent:@"speech-last.caf"];self.player=[[AVAudioPlayer alloc]initWithContentsOfURL:file error:&error];if(![self.player play])self.status.text=error.localizedDescription ?: @"暂无可播放音频";}
- (void)cancel {
    const OrTTSSpeechAPI *api = SpeechAPI();
    self.cancelled=YES;[self.downloadTask cancel];[self.player stop];[self.playback stop];[_nativeLock lock];
    if (_tts && api->tts_cancel) api->tts_cancel(_tts);
    if (_asr && api->asr_cancel) api->asr_cancel(_asr);
    if (_incremental && api->asr_stream_cancel) api->asr_stream_cancel(_incremental);
    [_nativeLock unlock];if(self.recording)[self stopCapture:YES];if(self.busy)[self message:@"正在停止…"];
}
- (void)viewWillDisappear:(BOOL)animated{[super viewWillDisappear:animated];[self cancel];dispatch_async(OrTTSDemoQueue(),^{[self cleanup];});}
- (void)interrupted:(NSNotification*)note{
#if ORTTS_INTERACTION_QA
    if(self.busy&&[note.name isEqual:UIApplicationWillResignActiveNotification]&&[NSProcessInfo.processInfo.arguments containsObject:@"--speech-lifecycle-qa"]){_interactionRetry=YES;[self interactionRecord:@"interrupted"];}
#endif
    [self cancel];dispatch_async(OrTTSDemoQueue(),^{[self cleanup];});
}
- (void)didReceiveMemoryWarning{[super didReceiveMemoryWarning];[self cancel];dispatch_async(OrTTSDemoQueue(),^{[self cleanup];});}
- (void)dealloc{[NSNotificationCenter.defaultCenter removeObserver:self];[_session invalidateAndCancel];}
@end
