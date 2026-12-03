#import "DownloadChannels.h"
#import "AppLang.h"
#import "ModelDownloadUI.h"
#import "OwnModelPackage.h"
#import "OwnModelCatalog.h"
#import "SharedModelFiles.h"
#import "Demo.h"
#import "StreamPlayback.h"
#import "WorkQueue.h"
#import <sys/sysctl.h>
#import <sys/resource.h>
#ifndef ORTTS_APP_CPU_PROFILE
#define ORTTS_APP_CPU_PROFILE "arm64-baseline"
#endif
#import <AVFoundation/AVFoundation.h>
#import <CommonCrypto/CommonDigest.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#import <dlfcn.h>
#import "ortts_engine.h"

static uint32_t OrTTSDemoEngineFeatureVersion(void) {
    uint32_t (*fn)(void) = dlsym(RTLD_DEFAULT, "ortts_engine_feature_version");
    return fn ? fn() : 0u;
}
static BOOL OrTTSAudioReachedEOS(const ortts_audio *audio) {
    if (!audio) return YES;
    int32_t (*fn)(const ortts_audio *) = dlsym(RTLD_DEFAULT, "ortts_audio_reached_eos");
    return fn ? (fn(audio) != 0) : YES;
}
static NSString *OrTTSDemoSchedule(NSDictionary *ownModel, NSDictionary *manifest) {
    NSDictionary *runtime = [manifest[@"runtime"] isKindOfClass:NSDictionary.class] ? manifest[@"runtime"] : nil;
    NSDictionary *pred = [runtime[@"predictor"] isKindOfClass:NSDictionary.class] ? runtime[@"predictor"] : nil;
    NSString *raw = pred[@"schedule"] ?: runtime[@"p3_schedule"] ?: runtime[@"predictor_schedule"] ?: ownModel[@"schedule"];
    if (![raw isKindOfClass:NSString.class]) return @"serial";
    NSString *norm = [[raw.lowercaseString stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet] stringByReplacingOccurrencesOfString:@"_" withString:@"-"];
    if ([@[@"four-round", @"4round", @"grouped4", @"p3-four-round"] containsObject:norm]) return @"four_round";
    return @"serial";
}

static NSString *const BridgeSHA = @"a4202fc2d5ba0352cd847b02e83fd7382b0a2ba54e3e3aefdc4c82c7aa068228";
static NSArray<NSString *> *OrTTSSplitKeepingDelim(NSString *text, NSCharacterSet *delims, NSCharacterSet *closers) {
    NSMutableArray<NSString *> *parts = [NSMutableArray new];
    NSUInteger start = 0, n = text.length, i = 0;
    while (i < n) {
        if ([delims characterIsMember:[text characterAtIndex:i]]) {
            NSUInteger end = i + 1;
            while (end < n && ([delims characterIsMember:[text characterAtIndex:end]] || [closers characterIsMember:[text characterAtIndex:end]])) end++;
            NSString *piece = [[text substringWithRange:NSMakeRange(start, end - start)] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
            if (piece.length) [parts addObject:piece];
            start = end; i = end;
        } else {
            i++;
        }
    }
    NSString *tail = [[text substringFromIndex:start] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (tail.length) [parts addObject:tail];
    return parts;
}
static NSArray<NSString *> *OrTTSHardSplit(NSString *text, NSUInteger maxChars) {
    NSMutableArray<NSString *> *parts = [NSMutableArray new];
    NSString *remaining = [text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    while (remaining.length > maxChars) {
        NSUInteger cut = maxChars;
        NSRange space = [remaining rangeOfString:@" " options:NSBackwardsSearch range:NSMakeRange(maxChars / 2, maxChars - maxChars / 2 + 1)];
        if (space.location != NSNotFound && space.location > 0) cut = space.location;
        NSString *piece = [[remaining substringToIndex:cut] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        if (piece.length) [parts addObject:piece];
        remaining = [[remaining substringFromIndex:cut] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    }
    if (remaining.length) [parts addObject:remaining];
    return parts;
}
static NSArray<NSString *> *OrTTSSplitTextChunks(NSString *text, NSUInteger maxChars) {
    NSString *stripped = [text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (!stripped.length) return @[];
    if (maxChars == 0) return @[stripped];
    NSString *normalized = [[stripped stringByReplacingOccurrencesOfString:@"\r\n" withString:@"\n"] stringByReplacingOccurrencesOfString:@"\r" withString:@"\n"];
    NSMutableArray<NSString *> *paragraphs = [NSMutableArray new];
    for (NSString *raw in [normalized componentsSeparatedByString:@"\n"]) {
        NSString *t = [raw stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        if (t.length) [paragraphs addObject:t];
    }
    if (paragraphs.count == 1 && paragraphs.firstObject.length <= maxChars) return paragraphs;
    NSCharacterSet *closers = [NSCharacterSet characterSetWithCharactersInString:@"”’\"')）】）》」』"];
    NSCharacterSet *sentDelims = [NSCharacterSet characterSetWithCharactersInString:@"。！？!?；;…"];
    NSCharacterSet *clauseDelims = [NSCharacterSet characterSetWithCharactersInString:@"，,、：:"];
    NSMutableCharacterSet *punctOnly = [NSMutableCharacterSet whitespaceAndNewlineCharacterSet];
    [punctOnly formUnionWithCharacterSet:NSCharacterSet.punctuationCharacterSet];
    [punctOnly formUnionWithCharacterSet:NSCharacterSet.symbolCharacterSet];
    [punctOnly addCharactersInString:@"_"];
    NSMutableArray<NSString *> *out = [NSMutableArray new];
    for (NSString *para in paragraphs) {
        if (para.length <= maxChars) { [out addObject:para]; continue; }
        NSMutableArray<NSString *> *pieces = [NSMutableArray new];
        for (NSString *sent in OrTTSSplitKeepingDelim(para, sentDelims, closers)) {
            if (sent.length <= maxChars) [pieces addObject:sent];
            else for (NSString *clause in OrTTSSplitKeepingDelim(sent, clauseDelims, closers)) {
                if (clause.length <= maxChars) [pieces addObject:clause];
                else [pieces addObjectsFromArray:OrTTSHardSplit(clause, maxChars)];
            }
        }
        NSString *current = @"";
        for (NSString *piece in pieces) {
            if (!piece.length) continue;
            if (![piece stringByTrimmingCharactersInSet:punctOnly].length) {
                if (current.length) current = [current stringByAppendingString:piece];
                else if (out.count) out[out.count - 1] = [out.lastObject stringByAppendingString:piece];
                continue;
            }
            if (!current.length) {
                current = piece;
            } else {
                unichar prev = [current characterAtIndex:current.length - 1], next = [piece characterAtIndex:0];
                BOOL asciiWord = prev < 128 && isalnum(prev) && next < 128 && isalnum(next);
                NSString *sep = asciiWord ? @" " : @"";
                if (current.length + sep.length + piece.length <= maxChars) current = [[current stringByAppendingString:sep] stringByAppendingString:piece];
                else { [out addObject:current]; current = piece; }
            }
        }
        if (current.length) [out addObject:current];
    }
    return out.count ? out : @[stripped];
}
static NSURL *Documents(void) { return [NSFileManager.defaultManager URLsForDirectory:NSDocumentDirectory inDomains:NSUserDomainMask].firstObject; }
static BOOL Valid(NSURL *url, NSDictionary *entry) {
    return OrTTSValidSharedAsset(url,entry);
}
static NSData *ManifestData(NSURL *root) {
    for (NSString *name in @[@"model.json", @"download-manifest.json", @"DOWNLOAD_MANIFEST.json"]) {
        NSData *data = [NSData dataWithContentsOfURL:[root URLByAppendingPathComponent:name]];
        if (data) return data;
    }
    return nil;
}
typedef NS_ENUM(NSInteger, OrTTSDemoPickerMode) {
    OrTTSDemoPickerImportFolder = 0,
    OrTTSDemoPickerCloneAudio = 1,
    OrTTSDemoPickerExportF32 = 2,
};

@interface OrTTSCloneConsentModal : UIViewController
@property(nonatomic, copy) NSString *titleText, *bodyText, *checkboxText, *agreeText, *cancelText;
@property(nonatomic, copy) void (^completion)(BOOL agreed, BOOL skipFuture);
@property(nonatomic, assign) BOOL checked;
@property(nonatomic, strong) UIButton *checkboxButton;
@end

@implementation OrTTSCloneConsentModal
- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = [UIColor colorWithWhite:0 alpha:0.45];
    UIView *card = [UIView new];
    card.translatesAutoresizingMaskIntoConstraints = NO;
    card.backgroundColor = UIColor.secondarySystemGroupedBackgroundColor;
    card.layer.cornerRadius = 16;
    [self.view addSubview:card];

    UILabel *titleLbl = [UILabel new];
    titleLbl.text = self.titleText;
    titleLbl.font = [UIFont systemFontOfSize:18 weight:UIFontWeightSemibold];
    titleLbl.numberOfLines = 0;

    UILabel *bodyLbl = [UILabel new];
    bodyLbl.text = self.bodyText;
    bodyLbl.font = [UIFont preferredFontForTextStyle:UIFontTextStyleFootnote];
    bodyLbl.textColor = UIColor.secondaryLabelColor;
    bodyLbl.numberOfLines = 0;

    UIButton *cb = [UIButton buttonWithType:UIButtonTypeSystem];
    cb.contentHorizontalAlignment = UIControlContentHorizontalAlignmentLeading;
    cb.titleLabel.numberOfLines = 0;
    cb.titleLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleFootnote];
    [cb addTarget:self action:@selector(toggleCheck) forControlEvents:UIControlEventTouchUpInside];
    self.checkboxButton = cb;
    [self refreshCheckbox];

    UIButton *cancelBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    cancelBtn.configuration = UIButtonConfiguration.tintedButtonConfiguration;
    [cancelBtn setTitle:self.cancelText forState:UIControlStateNormal];
    [cancelBtn addTarget:self action:@selector(onCancel) forControlEvents:UIControlEventTouchUpInside];

    UIButton *agreeBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    agreeBtn.configuration = UIButtonConfiguration.filledButtonConfiguration;
    [agreeBtn setTitle:self.agreeText forState:UIControlStateNormal];
    [agreeBtn addTarget:self action:@selector(onAgree) forControlEvents:UIControlEventTouchUpInside];

    UIStackView *btnRow = [[UIStackView alloc] initWithArrangedSubviews:@[cancelBtn, agreeBtn]];
    btnRow.spacing = 10;
    btnRow.distribution = UIStackViewDistributionFillEqually;

    UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:@[titleLbl, bodyLbl, cb, btnRow]];
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    stack.axis = UILayoutConstraintAxisVertical;
    stack.spacing = 12;
    [card addSubview:stack];

    [NSLayoutConstraint activateConstraints:@[
        [card.centerYAnchor constraintEqualToAnchor:self.view.centerYAnchor],
        [card.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor constant:24],
        [card.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor constant:-24],
        [stack.topAnchor constraintEqualToAnchor:card.topAnchor constant:18],
        [stack.bottomAnchor constraintEqualToAnchor:card.bottomAnchor constant:-18],
        [stack.leadingAnchor constraintEqualToAnchor:card.leadingAnchor constant:18],
        [stack.trailingAnchor constraintEqualToAnchor:card.trailingAnchor constant:-18],
    ]];
}
- (void)refreshCheckbox {
    NSString *prefix = self.checked ? @"☑ " : @"☐ ";
    [self.checkboxButton setTitle:[prefix stringByAppendingString:self.checkboxText] forState:UIControlStateNormal];
}
- (void)toggleCheck {
    self.checked = !self.checked;
    [self refreshCheckbox];
}
- (void)onCancel {
    void (^cb)(BOOL, BOOL) = self.completion;
    [self dismissViewControllerAnimated:YES completion:^{ if (cb) cb(NO, NO); }];
}
- (void)onAgree {
    BOOL skip = self.checked;
    void (^cb)(BOOL, BOOL) = self.completion;
    [self dismissViewControllerAnimated:YES completion:^{ if (cb) cb(YES, skip); }];
}
@end

@interface Demo () <UIDocumentPickerDelegate, AVAudioPlayerDelegate, AVAudioRecorderDelegate, UIGestureRecognizerDelegate> {
    NSLock *_lock;
    ortts_engine *_engine;
}
@property UISegmentedControl *variant, *voice;
@property UIButton *packageButton,*refreshCatalogButton;
@property NSArray<NSDictionary*> *ownCatalog,*pendingCatalog;
@property NSDictionary *ownModel;
@property BOOL catalogRefreshing;
@property UITextView *text;
@property UILabel *status;
@property UIProgressView *progress;
@property UIButton *channelButton;
@property UIButton *download, *synthesize, *stop, *importButton, *replay;
@property UIButton *cloneImportButton, *cloneRecordButton, *exportVoiceButton;
@property OrTTSDemoPickerMode pickerMode;
@property AVAudioPlayer *player;
@property AVAudioRecorder *cloneRecorder;
@property NSURL *cloneRecordURL;
@property NSTimer *cloneRecordTimer;
@property NSInteger cloneRecordSecondsLeft;
@property StreamPlayback *stream;
- (int)receivePCM:(const float *)pcm count:(size_t)count rate:(int32_t)rate;
@property NSURLSessionDownloadTask *task;
@property BOOL busy, cancelled, legacyPack, ptqPack;
@property BOOL smokeCancelScheduled;
@property NSUInteger smokeSamples;
@end
static int BenchmarkPCM(void *user,const float *pcm,size_t count,int32_t rate){return user&&[(__bridge Demo*)user cancelled]?1:0;}
static int StreamPCM(void *user, const float *pcm, size_t count, int32_t rate) {
    @autoreleasepool { return [(__bridge Demo *)user receivePCM:pcm count:count rate:rate]; }
}
@implementation Demo
- (void)viewWillAppear:(BOOL)animated{[super viewWillAppear:animated];OrTTSRefreshDownloadChannelButton(self.channelButton);}
- (int)receivePCM:(const float *)pcm count:(size_t)count rate:(int32_t)rate {
    if (self.cancelled || rate!=24000 || count>UINT32_MAX) return 1;
    AVAudioFormat *format=[[AVAudioFormat alloc] initWithCommonFormat:AVAudioPCMFormatFloat32 sampleRate:rate channels:1 interleaved:NO];
    AVAudioPCMBuffer *buffer=[[AVAudioPCMBuffer alloc] initWithPCMFormat:format frameCapacity:(AVAudioFrameCount)count];
    if (!buffer) return 1;
    buffer.frameLength=(AVAudioFrameCount)count; memcpy(buffer.floatChannelData[0],pcm,count*sizeof(float));
    dispatch_async(dispatch_get_main_queue(), ^{ if (!self.cancelled) {
        [self.stream enqueue:buffer]; self.smokeSamples+=buffer.frameLength;
        if ([NSProcessInfo.processInfo.arguments containsObject:@"--cancel-stream-smoke"] && !self.smokeCancelScheduled && self.smokeSamples>=11520) {
            self.smokeCancelScheduled=YES;
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW,100*NSEC_PER_MSEC),dispatch_get_main_queue(), ^{ [self cancel]; });
        }
    } });
    return self.cancelled ? 1:0;
}
- (void)message:(NSString *)message { dispatch_async(dispatch_get_main_queue(), ^{ self.status.text = message; }); }
- (void)setWorking:(BOOL)working {
    self.busy=working;
    for (UIControl *c in @[self.packageButton,self.refreshCatalogButton,self.variant,self.voice,self.download,self.channelButton,self.synthesize,self.importButton,self.replay,self.cloneImportButton,self.cloneRecordButton]) c.enabled=!working;
    self.exportVoiceButton.enabled = !working && [self hasClonedVoice];
    if (!working && [self.ownModel[@"source"] isEqual:@"local-import"]) {
        self.download.enabled=NO;
        self.channelButton.enabled=NO;
    }
    self.stop.enabled=working || self.player.isPlaying || self.stream.active || self.cloneRecorder.isRecording;
    if(!working&&self.pendingCatalog){NSArray*pending=self.pendingCatalog;self.pendingCatalog=nil;[self applyOwnCatalog:pending];}
}
static UIView *OrTTSDemoCard(NSArray<UIView *> *views) {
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
static void OrTTSStyleSecondaryButton(UIButton *b, UIColor *tint) {
    UIButtonConfiguration *cfg=UIButtonConfiguration.tintedButtonConfiguration;
    cfg.cornerStyle=UIButtonConfigurationCornerStyleMedium;
    cfg.baseForegroundColor=tint ?: UIColor.systemBlueColor;
    cfg.baseBackgroundColor=tint ?: UIColor.systemBlueColor;
    b.configuration=cfg;
}
- (UIButton *)button:(NSString *)title action:(SEL)action {
    UIButton *b=[UIButton buttonWithType:UIButtonTypeSystem]; [b setTitle:title forState:UIControlStateNormal];
    OrTTSStyleSecondaryButton(b, nil);
    [b addTarget:self action:action forControlEvents:UIControlEventTouchUpInside]; [b.heightAnchor constraintGreaterThanOrEqualToConstant:44].active=YES; return b;
}
- (void)viewDidLoad {
    [super viewDidLoad]; _lock=[NSLock new]; self.view.backgroundColor=UIColor.systemGroupedBackgroundColor;
    UIScrollView *scroll=[UIScrollView new]; scroll.translatesAutoresizingMaskIntoConstraints=NO; scroll.keyboardDismissMode=UIScrollViewKeyboardDismissModeInteractive; [self.view addSubview:scroll];
    UITapGestureRecognizer *dismiss=[[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(dismissKeyboard)]; dismiss.cancelsTouchesInView=NO; dismiss.delegate=self; [self.view addGestureRecognizer:dismiss];
    UIStackView *stack=[UIStackView new]; stack.axis=UILayoutConstraintAxisVertical; stack.spacing=14; stack.translatesAutoresizingMaskIntoConstraints=NO; [scroll addSubview:stack];
    [NSLayoutConstraint activateConstraints:@[[scroll.topAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.topAnchor], [scroll.bottomAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.bottomAnchor], [scroll.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor], [scroll.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor], [stack.topAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.topAnchor constant:18], [stack.bottomAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.bottomAnchor constant:-24], [stack.leadingAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.leadingAnchor constant:16], [stack.trailingAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.trailingAnchor constant:-16], [stack.widthAnchor constraintEqualToAnchor:scroll.frameLayoutGuide.widthAnchor constant:-32]]];
    NSString *ver=[NSBundle.mainBundle objectForInfoDictionaryKey:@"CFBundleShortVersionString"];
    UILabel *title=[UILabel new]; title.text=ver.length?[NSString stringWithFormat:@"OrTTS %@",ver]:@"OrTTS"; title.font=[UIFont systemFontOfSize:30 weight:UIFontWeightBold];
    UILabel *subtitle=[UILabel new]; subtitle.text=OrTTSText(@"选择模型和声音，即可离线朗读",@"Select a model and voice for offline TTS"); subtitle.textColor=UIColor.secondaryLabelColor; subtitle.font=[UIFont preferredFontForTextStyle:UIFontTextStyleSubheadline];
    UIStackView *titleStack=[[UIStackView alloc] initWithArrangedSubviews:@[title,subtitle]]; titleStack.axis=UILayoutConstraintAxisVertical; titleStack.spacing=4;
    UIButton *langButton=[self button:OrTTSText(@"EN",@"中文") action:@selector(toggleLanguage)];
    [langButton setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    [langButton setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    UIStackView *header=[[UIStackView alloc] initWithArrangedSubviews:@[titleStack,langButton]]; header.axis=UILayoutConstraintAxisHorizontal; header.alignment=UIStackViewAlignmentCenter; header.spacing=10; [stack addArrangedSubview:header];
    self.ownCatalog=OrTTSMergeOwnCatalogs(@[OrTTSBuiltInOwnModels(),OrTTSLoadOwnCatalog([self catalogURL])]);self.ownModel=OrTTSOwnPackageInfo(OrTTSOwnPackageS15);
    self.packageButton=[UIButton buttonWithType:UIButtonTypeSystem];self.packageButton.showsMenuAsPrimaryAction=YES;OrTTSStyleSecondaryButton(self.packageButton,nil);[self.packageButton.heightAnchor constraintGreaterThanOrEqualToConstant:44].active=YES;
    self.refreshCatalogButton=[self button:OrTTSText(@"更新可下载模型",@"Refresh Catalog") action:@selector(refreshOwnCatalog)];
    UIButton *detailsButton=[self button:OrTTSText(@"查看版本详情",@"Version Info") action:@selector(showModelDetails)];
    UIStackView *catalogRow=[[UIStackView alloc] initWithArrangedSubviews:@[self.refreshCatalogButton,detailsButton]]; catalogRow.spacing=8; catalogRow.distribution=UIStackViewDistributionFillEqually;
    self.variant=[[UISegmentedControl alloc] initWithItems:@[OrTTSText(@"轻量版",@"Light P3"),OrTTSText(@"标准版",@"Std P5")]]; self.variant.selectedSegmentIndex=0;
    UILabel*modeHint=[UILabel new];modeHint.text=OrTTSText(@"轻量版 P3：加装小预测器；标准版 P5：原生预测器。主模型共用。",@"Light P3 uses a compact predictor; Std P5 uses the native predictor.");modeHint.numberOfLines=0;modeHint.textColor=UIColor.secondaryLabelColor;modeHint.font=[UIFont preferredFontForTextStyle:UIFontTextStyleFootnote];
    self.voice=[[UISegmentedControl alloc] initWithItems:@[OrTTSText(@"女声",@"Female"),OrTTSText(@"男声",@"Male")]]; self.voice.selectedSegmentIndex=0;
    self.cloneImportButton=[self button:OrTTSText(@"导入音频克隆",@"Import Audio") action:@selector(startCloneImport)];
    self.cloneRecordButton=[self button:OrTTSText(@"录音6秒克隆",@"Record 6s") action:@selector(startCloneRecord)];
    self.exportVoiceButton=[self button:OrTTSText(@"导出 .f32",@"Export .f32") action:@selector(exportClonedVoice)];
    UIStackView *cloneRow=[[UIStackView alloc] initWithArrangedSubviews:@[self.cloneImportButton,self.cloneRecordButton,self.exportVoiceButton]]; cloneRow.spacing=6; cloneRow.distribution=UIStackViewDistributionFillEqually;
    self.channelButton=OrTTSDownloadChannelButton(self);OrTTSStyleSecondaryButton(self.channelButton,nil);[self.channelButton.heightAnchor constraintGreaterThanOrEqualToConstant:44].active=YES;
    self.download=[self button:OrTTSText(@"下载 / 检查所选模型",@"Download / Verify") action:@selector(downloadModel)];
    self.importButton=[self button:OrTTSText(@"导入本地模型文件夹",@"Import Local Folder") action:@selector(importModel)];
    UIStackView *transferRow=[[UIStackView alloc] initWithArrangedSubviews:@[self.download,self.importButton]]; transferRow.spacing=8; transferRow.distribution=UIStackViewDistributionFillEqually;
    self.progress=[UIProgressView new];
    [stack addArrangedSubview:OrTTSDemoCard(@[self.packageButton,catalogRow,self.variant,modeHint,self.voice,cloneRow,self.channelButton,transferRow,self.progress])];
    self.text=[UITextView new]; self.text.text=OrTTSText(@"你好，欢迎使用 OrTTS。本地语音合成，让交流更加自然。",@"Hello, welcome to OrTTS. Natural neural speech synthesis on device."); self.text.font=[UIFont preferredFontForTextStyle:UIFontTextStyleBody]; self.text.backgroundColor=UIColor.tertiarySystemGroupedBackgroundColor; self.text.layer.cornerRadius=12; self.text.textContainerInset=UIEdgeInsetsMake(12,12,12,12);
    UIToolbar *keyboardBar=[UIToolbar new]; [keyboardBar sizeToFit];
    keyboardBar.items=@[[[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemFlexibleSpace target:nil action:nil], [[UIBarButtonItem alloc] initWithTitle:OrTTSText(@"完成",@"Done") style:UIBarButtonItemStyleDone target:self action:@selector(dismissKeyboard)]];
    self.text.inputAccessoryView=keyboardBar;
    [self.text.heightAnchor constraintEqualToConstant:150].active=YES;
    UILabel *editorLabel=[UILabel new]; editorLabel.text=OrTTSText(@"合成文本",@"Input Text"); editorLabel.font=[UIFont preferredFontForTextStyle:UIFontTextStyleHeadline];
    [stack addArrangedSubview:OrTTSDemoCard(@[editorLabel,self.text])];
    self.synthesize=[self button:OrTTSText(@"合成并播放",@"Synthesize & Play") action:@selector(run)];
    UIButtonConfiguration *primaryCfg=UIButtonConfiguration.filledButtonConfiguration; primaryCfg.cornerStyle=UIButtonConfigurationCornerStyleLarge;
    self.synthesize.configuration=primaryCfg; [self.synthesize setTitle:OrTTSText(@"合成并播放",@"Synthesize & Play") forState:UIControlStateNormal]; [self.synthesize.heightAnchor constraintGreaterThanOrEqualToConstant:48].active=YES; [stack addArrangedSubview:self.synthesize];
    self.stop=[self button:OrTTSText(@"停止",@"Stop") action:@selector(cancel)]; OrTTSStyleSecondaryButton(self.stop,UIColor.systemRedColor);
    self.replay=[self button:OrTTSText(@"重播上次音频",@"Replay Last") action:@selector(play)];
    UIStackView *playbackRow=[[UIStackView alloc] initWithArrangedSubviews:@[self.stop,self.replay]]; playbackRow.spacing=8; playbackRow.distribution=UIStackViewDistributionFillEqually;
    [stack addArrangedSubview:playbackRow];
    self.status=[UILabel new]; self.status.numberOfLines=0; self.status.textColor=UIColor.secondaryLabelColor; self.status.font=[UIFont preferredFontForTextStyle:UIFontTextStyleFootnote]; self.status.text=OrTTSText(@"首次使用请下载模型（默认推荐 v0.5-s15 均衡版，约 1.2 GB），保持应用在前台。下载完成后可离线合成。",@"Download a model first (recommended: v0.5-s15, ~1.2 GB) and keep the app in foreground."); [stack addArrangedSubview:self.status]; [self setWorking:NO];
    NSArray *arguments=NSProcessInfo.processInfo.arguments;
    if([arguments containsObject:@"--benchmark-s15"])self.ownModel=OrTTSOwnPackageInfo(OrTTSOwnPackageS15);if([arguments containsObject:@"--benchmark-g4"])self.ownModel=OrTTSOwnPackageInfo(OrTTSOwnPackageG4);if([arguments containsObject:@"--benchmark-p5"])self.ownModel=OrTTSOwnPackageInfo(OrTTSOwnPackageP5);if([arguments containsObject:@"--benchmark-q8"])self.ownModel=OrTTSOwnPackageInfo(0);if([arguments containsObject:@"--benchmark-legacy"])self.ownModel=OrTTSOwnPackageInfo(1);if([arguments containsObject:@"--benchmark-ptq"])self.ownModel=OrTTSOwnPackageInfo(2);if([arguments containsObject:@"--benchmark-four-round"])self.ownModel=OrTTSOwnPackageInfo(OrTTSOwnPackageFourRound);[self updatePackageMenu];[self packageChanged];
    NSUInteger textIndex=[arguments indexOfObject:@"--benchmark-text"];
    if (textIndex!=NSNotFound && textIndex+1<arguments.count) self.text.text=arguments[textIndex+1];
    if ([arguments containsObject:@"--benchmark-p5"]) self.variant.selectedSegmentIndex=1;
    if ([arguments containsObject:@"--benchmark-male"]){NSUInteger index=[self.ownModel[@"voices"]indexOfObject:@"male"];if(index!=NSNotFound)self.voice.selectedSegmentIndex=index;}
    // Explicit simulator integration-test launch argument; normal launches are idle.
    if ([NSProcessInfo.processInfo.arguments containsObject:@"--download-smoke"]) dispatch_async(dispatch_get_main_queue(), ^{ [self downloadModel]; });
    if([arguments containsObject:@"--benchmark-repeat"]){self.cancelled=NO;[self setWorking:YES];UIApplication.sharedApplication.idleTimerDisabled=YES;NSUInteger delayAt=[arguments indexOfObject:@"--benchmark-cooldown"];NSInteger delay=delayAt!=NSNotFound&&delayAt+1<arguments.count?MIN(180,MAX(0,[arguments[delayAt+1] integerValue])):0;self.status.text=delay?@"等待设备冷却，然后开始对照测试…":self.status.text;dispatch_after(dispatch_time(DISPATCH_TIME_NOW,delay*NSEC_PER_SEC),dispatch_get_main_queue(),^{[self benchmarkOwn];});}
    else if ([NSProcessInfo.processInfo.arguments containsObject:@"--synthesis-smoke"] || [NSProcessInfo.processInfo.arguments containsObject:@"--cancel-stream-smoke"]) dispatch_async(dispatch_get_main_queue(), ^{ [self run]; });
    else if(![arguments containsObject:@"--download-smoke"]){NSDate*modified=nil;[[self catalogURL]getResourceValue:&modified forKey:NSURLContentModificationDateKey error:nil];if(!modified||-[modified timeIntervalSinceNow]>6*3600)dispatch_async(dispatch_get_main_queue(),^{[self refreshOwnCatalog];});}
}
- (void)dismissKeyboard { [self.view endEditing:YES]; }
- (void)viewWillDisappear:(BOOL)animated { [super viewWillDisappear:animated]; [self cancel]; }
- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gesture shouldReceiveTouch:(UITouch *)touch {
    // Preserve editing, text selection and scrolling inside the text view.
    for (UIView *view=touch.view; view; view=view.superview) {
        if (view==self.text) return NO;
    }
    return YES;
}
- (void)toggleLanguage {
    if (self.busy) { self.status.text = OrTTSText(@"请等待当前任务完成", @"Please wait for current task to finish"); return; }
    OrTTSToggleLanguage();
}
- (void)showModelDetails {UIAlertController*a=[UIAlertController alertControllerWithTitle:OrTTSOwnModelTitleLocalized(self.ownModel,OrTTSIsEnglish()) message:[NSString stringWithFormat:OrTTSText(@"模型：%@\n版本：%@\n解码器：%@\n调度：%@",@"Model: %@\nRevision: %@\nDecoder: %@\nSchedule: %@"),self.ownModel[@"id"],self.ownModel[@"revision"],self.ownModel[@"decoder"],OrTTSDemoSchedule(self.ownModel,nil)] preferredStyle:UIAlertControllerStyleAlert];[a addAction:[UIAlertAction actionWithTitle:OrTTSText(@"关闭",@"Close") style:UIAlertActionStyleCancel handler:nil]];[self presentViewController:a animated:YES completion:nil];}
- (NSURL*)catalogURL {return [Documents() URLByAppendingPathComponent:@"own-model-catalog.json"];}
- (void)updatePackageMenu {BOOL en=OrTTSIsEnglish();NSMutableArray*actions=[NSMutableArray new];for(NSDictionary*m in self.ownCatalog){UIAction*a=[UIAction actionWithTitle:OrTTSOwnModelTitleLocalized(m,en) image:nil identifier:nil handler:^(UIAction*action){if(self.busy)return;self.ownModel=m;[self packageChanged];}];[actions addObject:a];}self.packageButton.menu=[UIMenu menuWithChildren:actions];[self.packageButton setTitle:[OrTTSOwnModelTitleLocalized(self.ownModel,en) stringByAppendingString:@" ▾"] forState:UIControlStateNormal];}
- (void)applyOwnCatalog:(NSArray*)models {if(self.busy){self.pendingCatalog=models;return;}self.ownCatalog=OrTTSMergeOwnCatalogs(@[self.ownCatalog,models]);[self updatePackageMenu];}
- (void)refreshOwnCatalog {if(self.catalogRefreshing)return;self.catalogRefreshing=YES;[self message:OrTTSText(@"正在发现ModelScope自研模型，仅获取目录…",@"Fetching ModelScope model catalog…")];NSArray*previous=self.ownCatalog;dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY,0),^{@autoreleasepool{NSError*error=nil;NSArray*models=OrTTSRefreshOwnCatalog(previous,&error);if(models&&!OrTTSSaveOwnCatalog([self catalogURL],models,&error))models=nil;dispatch_async(dispatch_get_main_queue(),^{self.catalogRefreshing=NO;if(models){[self applyOwnCatalog:models];if(!self.busy)self.status.text=[NSString stringWithFormat:OrTTSText(@"自研目录已更新 · %lu项；选择模型后再下载权重",@"Catalog updated · %lu models; select to download or run"),(unsigned long)models.count];}else if(!self.busy)self.status.text=[OrTTSText(@"目录暂不可用，保留离线列表：",@"Catalog unavailable, using offline list: ") stringByAppendingString:error.localizedDescription?:OrTTSText(@"未发现兼容模型",@"No compatible models found")];});}});}
- (NSURL*)modelRoot {return [Documents() URLByAppendingPathComponent:OrTTSOwnModelDirectory(self.ownModel)];}
- (NSURL*)clonedVoiceURL {return [[Documents() URLByAppendingPathComponent:@"custom-voices"] URLByAppendingPathComponent:@"cloned.f32"];}
- (BOOL)hasClonedVoice {
    NSDictionary *attrs = [NSFileManager.defaultManager attributesOfItemAtPath:self.clonedVoiceURL.path error:nil];
    unsigned long long sz = [attrs fileSize];
    return sz == 1024 * 4 || sz == 2048 * 4;
}
- (NSString*)selectedVoice {
    NSArray*voices=self.ownModel[@"voices"];
    if (self.hasClonedVoice && self.voice.selectedSegmentIndex == (NSInteger)voices.count) return @"__cloned__";
    NSInteger index=MAX(0,MIN(self.voice.selectedSegmentIndex,(NSInteger)voices.count-1));
    return voices.count?voices[index]:@"female";
}
- (void)refreshVoiceSegmentsSelectCloned:(BOOL)selectCloned {
    BOOL en=OrTTSIsEnglish();
    NSArray*voices=self.ownModel[@"voices"];
    NSDictionary*voiceMap=en?@{@"female":@"Female 1",@"female_2":@"Female 2",@"male":@"Male 1",@"male_2":@"Male 2"}:@{@"female":@"女声1",@"female_2":@"女声2",@"male":@"男声1",@"male_2":@"男声2"};
    NSInteger prevIdx = self.voice.selectedSegmentIndex;
    [self.voice removeAllSegments];
    for(NSUInteger i=0;i<voices.count;i++)[self.voice insertSegmentWithTitle:voiceMap[voices[i]]?:voices[i] atIndex:i animated:NO];
    if (self.hasClonedVoice) {
        [self.voice insertSegmentWithTitle:OrTTSText(@"克隆",@"Cloned") atIndex:voices.count animated:NO];
    }
    if (selectCloned && self.hasClonedVoice) self.voice.selectedSegmentIndex = voices.count;
    else if (prevIdx >= 0 && prevIdx < (NSInteger)self.voice.numberOfSegments) self.voice.selectedSegmentIndex = prevIdx;
    else self.voice.selectedSegmentIndex = 0;
    self.exportVoiceButton.enabled = !self.busy && self.hasClonedVoice;
}
- (void)packageChanged {BOOL en=OrTTSIsEnglish();self.legacyPack=[self.ownModel[@"decoder"]isEqual:@"qwen_lfm"];self.ptqPack=[self.ownModel[@"p3_only"]boolValue];[self.variant setEnabled:OrTTSOwnModelSupportsVariant(self.ownModel,@"P3") forSegmentAtIndex:0];[self.variant setEnabled:OrTTSOwnModelSupportsVariant(self.ownModel,@"P5") forSegmentAtIndex:1];if(!OrTTSOwnModelSupportsVariant(self.ownModel,[self selectedVariant]))self.variant.selectedSegmentIndex=[self.ownModel[@"supported_variants"]containsObject:@"P3"]?0:1;[self.stream stop];[self.player stop];[self refreshVoiceSegmentsSelectCloned:NO];[self updatePackageMenu];BOOL localOnly=[self.ownModel[@"source"]isEqual:@"local-import"];self.download.enabled=!self.busy && !localOnly;self.channelButton.enabled=!self.busy && !localOnly;BOOL needUpgrade=[[self selectedVariant]isEqual:@"P3"]&&[OrTTSDemoSchedule(self.ownModel,nil)isEqual:@"four_round"]&&OrTTSDemoEngineFeatureVersion()<2;self.status.text=needUpgrade?OrTTSText(@"极速版 v0.5-g4（schedule=four_round）需要 ortts-engine >= v0.5.0，请升级 v0.5.0 引擎",@"Fast G4 (schedule=four_round) requires ortts-engine >= v0.5.0; please upgrade"):[NSString stringWithFormat:@"%@ · %@",OrTTSOwnModelTitleLocalized(self.ownModel,en),localOnly?OrTTSText(@"扩池四轮 P3 冻结预览 · 请点“导入本地模型文件夹”",@"Local 4-round P3 preview · tap Import Local Folder"):self.ptqPack?OrTTSText(@"下载更小，仅提供轻量版",@"Smaller pack, Light P3 only"):OrTTSText(@"按需下载，已有相同文件会自动复用",@"Downloads on demand; matching files are reused")];}
- (NSString*)bridgeIdentity:(NSDictionary*)manifest {id runtime=manifest[@"runtime"];NSString*path=[runtime isKindOfClass:NSDictionary.class]?runtime[@"decoder"][@"dequant_manifest"]:nil;if(!path)return BridgeSHA;for(NSDictionary*entry in manifest[@"files"])if([entry[@"path"] isEqual:path])return entry[@"sha256"];return nil;}
- (NSString *)selectedVariant { return self.variant.selectedSegmentIndex==0 ? @"P3":@"P5"; }
- (NSArray *)entries:(NSDictionary *)manifest variant:(NSString *)variant {
    NSMutableArray *result=[NSMutableArray new];
    if (![manifest[@"schema"] isEqual:@"ortts-download-manifest-v1"] || ![manifest[@"files"] isKindOfClass:NSArray.class]) return nil;
    if(![manifest[@"revision"] isEqual:self.ownModel[@"revision"]]||!OrTTSOwnModelSupportsVariant(self.ownModel,variant))return nil;
    for (NSDictionary *e in manifest[@"files"]) {
        NSString *path=e[@"path"];
        if (![path isKindOfClass:NSString.class] || [path hasPrefix:@"/"] || [path.pathComponents containsObject:@".."] || ![e[@"sha256"] isKindOfClass:NSString.class] || ![e[@"bytes"] isKindOfClass:NSNumber.class]) return nil;
        if ([path hasPrefix:@"native/"] || [path hasPrefix:@"voices/"] || ([variant isEqual:@"P3"] && [path hasPrefix:@"P3/predictor/"]) || [path hasPrefix:@"licenses/"] || [@[@"LICENSE",@"NOTICE.md",@"VOICE_PRESETS.json"] containsObject:path]) [result addObject:e];
    }
    return result.count ? result:nil;
}
- (void)finish:(NSString *)message { dispatch_async(dispatch_get_main_queue(), ^{ [self setWorking:NO]; self.status.text=message; NSLog(@"OrTTS status: %@",message); }); }
- (void)downloadModel {if(self.busy)return;if([self.ownModel[@"source"]isEqual:@"local-import"]){self.status.text=@"该冻结预览包仅支持点“导入本地模型文件夹”导入";return;}OrTTSConfirmModelDownload(self,^(BOOL allow){if(!self.busy)[self downloadModelAllowMetered:allow];});}
- (void)downloadModelAllowMetered:(BOOL)allowMetered {
    NSString *variant=[self selectedVariant]; self.cancelled=NO; [self setWorking:YES]; [self message:@"正在获取模型清单…"];
    dispatch_async(OrTTSDemoQueue(), ^{
        NSError *error=nil;NSData *data=nil;NSArray<NSURL*>*manifestURLs=OrTTSDownloadCandidates(self.ownModel[@"manifest_url"],self.ownModel[@"manifest_urls"],&error);
        for(NSURL*url in manifestURLs){if(self.cancelled)break;NSData*candidate=[NSData dataWithContentsOfURL:url options:0 error:&error];if(OrTTSVerifiedOwnModelManifest(candidate,self.ownModel)){data=candidate;error=nil;break;}error=[NSError errorWithDomain:@"OrTTSDownload" code:4 userInfo:@{NSLocalizedDescriptionKey:@"无法获取可信模型清单"}];}
        NSDictionary *manifest=data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:&error]:nil;
        NSArray *entries=[self entries:manifest variant:variant];
        if (!entries) { [self finish:error.localizedDescription ?: @"模型清单无效"]; return; }
        NSURL *root=[self modelRoot];
        NSMutableArray*roots=[NSMutableArray new];for(NSDictionary*m in self.ownCatalog)[roots addObject:[Documents() URLByAppendingPathComponent:OrTTSOwnModelDirectory(m)]];
        NSArray*extra=[NSFileManager.defaultManager contentsOfDirectoryAtURL:[Documents() URLByAppendingPathComponent:@"own-models"] includingPropertiesForKeys:nil options:NSDirectoryEnumerationSkipsHiddenFiles error:nil];if(extra)[roots addObjectsFromArray:extra];
        NSDictionary*shared=OrTTSSharedAssetIndex(roots);unsigned long long reused=0;
        NSUInteger index=0;
        for (NSDictionary *entry in entries) {
            if (self.cancelled) break;
            NSURL *target=[root URLByAppendingPathComponent:entry[@"path"]];
            [self message:[NSString stringWithFormat:@"%lu/%lu 检查 / 下载 %@",(unsigned long)index+1,(unsigned long)entries.count,entry[@"path"]]];
            error=nil;if(Valid(target,entry))reused+=[entry[@"bytes"]unsignedLongLongValue];
            else if(OrTTSReuseSharedAsset(shared,entry,target,&error))reused+=[entry[@"bytes"]unsignedLongLongValue];
            else if(error){[self finish:error.localizedDescription];return;}
            else {
                [NSFileManager.defaultManager createDirectoryAtURL:target.URLByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:&error];
                NSMutableArray*altURLs=[NSMutableArray new];
                if([entry[@"download_urls"] isKindOfClass:NSArray.class])[altURLs addObjectsFromArray:entry[@"download_urls"]];
                if([self.ownModel[@"manifest_urls"] isKindOfClass:NSArray.class]&&[entry[@"path"] isKindOfClass:NSString.class]){
                    for(id m in self.ownModel[@"manifest_urls"])if([m isKindOfClass:NSString.class]&&[m hasSuffix:@"/DOWNLOAD_MANIFEST.json"]){
                        NSString*mBase=[m substringToIndex:((NSString*)m).length-@"DOWNLOAD_MANIFEST.json".length];
                        [altURLs addObject:[mBase stringByAppendingString:entry[@"path"]]];
                    }
                }
                NSString*primary=entry[@"url"]?:[manifest[@"base_url"] stringByAppendingString:entry[@"path"]];NSError*routeError=nil;NSArray<NSURL*>*candidates=OrTTSDownloadCandidates(primary,altURLs,&routeError);BOOL installed=NO;
                for(NSURL*url in candidates){if(self.cancelled)break;dispatch_semaphore_t done=dispatch_semaphore_create(0);__block NSString*failure=nil;
                    NSURLSessionConfiguration*config=OrTTSModelDownloadConfiguration(allowMetered);NSURLSession*session=[NSURLSession sessionWithConfiguration:config];
                    self.task=[session downloadTaskWithURL:url completionHandler:^(NSURL*temp,NSURLResponse*response,NSError*e){
                        if(e||((NSHTTPURLResponse*)response).statusCode!=200||![response.URL.scheme isEqual:@"https"])failure=e.localizedDescription?:@"下载失败";
                        else if(!Valid(temp,entry))failure=@"模型大小或SHA256校验失败";
                        else if(self.cancelled)failure=@"已停止";
                        else{NSError*move=nil;if([NSFileManager.defaultManager fileExistsAtPath:target.path])[NSFileManager.defaultManager replaceItemAtURL:target withItemAtURL:temp backupItemName:nil options:0 resultingItemURL:nil error:&move];else[NSFileManager.defaultManager moveItemAtURL:temp toURL:target error:&move];failure=move.localizedDescription;}
                        dispatch_semaphore_signal(done);
                    }];NSURLSessionDownloadTask*observed=self.task;dispatch_source_t meter=OrTTSObserveModelDownload(observed,[entry[@"bytes"]longLongValue],^(NSString*text,double fraction){dispatch_async(dispatch_get_main_queue(),^{if(self.task==observed&&!self.cancelled){self.status.text=[NSString stringWithFormat:@"%@ · %@\n%@",OrTTSDownloadChannelName(url),target.lastPathComponent,text];self.progress.progress=((double)index+fraction)/entries.count;}});});[self.task resume];if(self.cancelled)[self.task cancel];dispatch_semaphore_wait(done,DISPATCH_TIME_FOREVER);dispatch_source_cancel(meter);self.task=nil;[session finishTasksAndInvalidate];
                    if(!failure&&!self.cancelled){OrTTSDownloadSucceeded(url);installed=YES;break;}routeError=[NSError errorWithDomain:@"OrTTSDownload" code:3 userInfo:@{NSLocalizedDescriptionKey:failure?:@"已停止"}];
                }
                if(!installed){[self finish:self.cancelled?@"下载已停止，可重新检查下载":routeError.localizedDescription?:@"所有可用下载通道均失败"];return;}
            }
            index++; float fraction=(float)index/entries.count; dispatch_async(dispatch_get_main_queue(), ^{ self.progress.progress=fraction; });
        }
        if (!self.cancelled) {
            [data writeToURL:[root URLByAppendingPathComponent:@"download-manifest.json"] atomically:YES];
            NSURL *modelJsonURL = [root URLByAppendingPathComponent:@"model.json"];
            if (![NSFileManager.defaultManager fileExistsAtPath:modelJsonURL.path])
                [data writeToURL:modelJsonURL atomically:YES];
        }
        [self finish:self.cancelled ? @"已停止":[NSString stringWithFormat:@"模型已就绪，已复用 %.2f GB 本地文件",reused/1e9]];
    });
}
- (void)importModel {
    self.pickerMode = OrTTSDemoPickerImportFolder;
    UIDocumentPickerViewController *picker=[[UIDocumentPickerViewController alloc] initForOpeningContentTypes:@[UTTypeFolder] asCopy:NO]; picker.delegate=self; [self presentViewController:picker animated:YES completion:nil];
}
- (void)confirmCloneConsent:(void (^)(void))onConfirmed {
    if ([NSUserDefaults.standardUserDefaults boolForKey:@"ortts.clone.consent_skip"]) {
        onConfirmed();
        return;
    }
    OrTTSCloneConsentModal *modal = [OrTTSCloneConsentModal new];
    modal.modalPresentationStyle = UIModalPresentationOverFullScreen;
    modal.modalTransitionStyle = UIModalTransitionStyleCrossDissolve;
    modal.titleText = OrTTSText(@"音色克隆合规与授权声明", @"Voice Cloning Compliance Notice");
    modal.bodyText = OrTTSText(
        @"使用音色克隆功能前请仔细阅读：\n1. 严禁用于电信诈骗、冒充他人、虚假信息传播等任何违法违规用途；\n2. 仅可使用本人声音，或在事先征得声音权利人明确同意后克隆他人音色；\n3. 合成音频请依法做好标识并由使用者承担相应责任。",
        @"Before using Voice Cloning:\n1. Do NOT use cloned voices for fraud, impersonation, misinformation, or any unlawful purpose;\n2. Only clone your own voice or voice audio with explicit prior consent from the speaker;\n3. Label synthetic audio responsibly per applicable laws."
    );
    modal.checkboxText = OrTTSText(@"我承诺合法合规使用并已获授权，下次不再提醒", @"I promise lawful & authorized use; don't show again");
    modal.agreeText = OrTTSText(@"我承诺并继续", @"Agree & Continue");
    modal.cancelText = OrTTSText(@"取消", @"Cancel");
    modal.completion = ^(BOOL agreed, BOOL skipFuture) {
        if (!agreed) return;
        if (skipFuture) {
            [NSUserDefaults.standardUserDefaults setBool:YES forKey:@"ortts.clone.consent_skip"];
        }
        onConfirmed();
    };
    [self presentViewController:modal animated:YES completion:nil];
}
- (void)startCloneImport {
    if (self.busy) return;
    __weak Demo *weakSelf = self;
    [self confirmCloneConsent:^{
        Demo *s = weakSelf;
        if (!s || s.busy) return;
        s.pickerMode = OrTTSDemoPickerCloneAudio;
        UIDocumentPickerViewController *picker = [[UIDocumentPickerViewController alloc] initForOpeningContentTypes:@[UTTypeAudio] asCopy:YES];
        picker.delegate = s;
        [s presentViewController:picker animated:YES completion:nil];
    }];
}
- (void)startCloneRecord {
    if (self.busy) return;
    __weak Demo *weakSelf = self;
    [self confirmCloneConsent:^{
        Demo *s = weakSelf;
        if (!s || s.busy) return;
        [AVAudioSession.sharedInstance requestRecordPermission:^(BOOL granted) {
            dispatch_async(dispatch_get_main_queue(), ^{
                if (!granted) {
                    s.status.text = OrTTSText(@"需要麦克风权限以录制参考声音。", @"Microphone permission is required to record reference audio.");
                    return;
                }
                [s beginRecordingCloneReference];
            });
        }];
    }];
}
static int OrTTSCmpFloatAsc(const void *a, const void *b) {
    float fa = *(const float *)a;
    float fb = *(const float *)b;
    return (fa > fb) - (fa < fb);
}
static void OrTTSPreprocessRecordedClonePcm(float *pcm, size_t *ioFrames, int32_t sampleRate) {
    if (!pcm || !ioFrames || *ioFrames == 0 || sampleRate <= 0) return;
    size_t n = *ioFrames;
    double sum = 0.0;
    for (size_t i = 0; i < n; i++) {
        float v = isfinite(pcm[i]) ? pcm[i] : 0.0f;
        pcm[i] = v;
        sum += v;
    }
    float mean = (float)(sum / (double)n);
    for (size_t i = 0; i < n; i++) pcm[i] -= mean;

    size_t frameLen = (size_t)MAX(1, (sampleRate * 20) / 1000);
    size_t hopLen = (size_t)MAX(1, (sampleRate * 10) / 1000);
    size_t startSample = 0;
    size_t endSample = n;
    if (n > frameLen) {
        size_t numFrames = 1 + (n - frameLen) / hopLen;
        float *rmsFrames = (float *)malloc(numFrames * sizeof(float));
        float *sorted = (float *)malloc(numFrames * sizeof(float));
        if (rmsFrames && sorted) {
            for (size_t f = 0; f < numFrames; f++) {
                size_t s = f * hopLen;
                double e = 0.0;
                for (size_t k = 0; k < frameLen; k++) {
                    float v = pcm[s + k];
                    e += (double)v * (double)v;
                }
                rmsFrames[f] = sqrtf((float)(e / (double)frameLen));
            }
            memcpy(sorted, rmsFrames, numFrames * sizeof(float));
            qsort(sorted, numFrames, sizeof(float), OrTTSCmpFloatAsc);
            float p10 = sorted[MIN(numFrames - 1, (size_t)(0.10f * (float)(numFrames - 1)))];
            float p95 = sorted[MIN(numFrames - 1, (size_t)(0.95f * (float)(numFrames - 1)))];
            if (p95 > 1e-4f) {
                float rawThr = fmaxf(0.15f * p95, 2.5f * p10);
                float thr = fmaxf(0.0005f, fminf(0.45f * p95, rawThr));
                ssize_t first = -1, last = -1;
                for (size_t f = 0; f < numFrames; f++) {
                    if (rmsFrames[f] >= thr) {
                        if (first < 0) first = (ssize_t)f;
                        last = (ssize_t)f;
                    }
                }
                if (first >= 0 && last >= first) {
                    size_t margin = (size_t)(sampleRate * 150) / 1000;
                    size_t candStart = ((size_t)first * hopLen > margin) ? ((size_t)first * hopLen - margin) : 0;
                    size_t candEnd = MIN(n, (size_t)last * hopLen + frameLen + margin);
                    if (candEnd > candStart && (candEnd - candStart) >= (size_t)sampleRate) {
                        startSample = candStart;
                        endSample = candEnd;
                    }
                }
            }
        }
        free(rmsFrames);
        free(sorted);
    }

    size_t maxSamples = (size_t)sampleRate * 8;
    if (maxSamples > 0 && endSample - startSample > maxSamples) {
        double winEnergy = 0.0;
        for (size_t i = startSample; i < startSample + maxSamples; i++) {
            double v = pcm[i];
            winEnergy += v * v;
        }
        double bestEnergy = winEnergy;
        size_t bestStart = startSample;
        for (size_t i = startSample + maxSamples; i < endSample; i++) {
            double add = pcm[i];
            double rem = pcm[i - maxSamples];
            winEnergy += add * add - rem * rem;
            if (winEnergy > bestEnergy) {
                bestEnergy = winEnergy;
                bestStart = i - maxSamples + 1;
            }
        }
        startSample = bestStart;
        endSample = bestStart + maxSamples;
    }

    size_t outLen = endSample - startSample;
    if (startSample > 0 && outLen > 0) {
        memmove(pcm, pcm + startSample, outLen * sizeof(float));
    }
    *ioFrames = outLen;
    if (outLen == 0) return;

    double sq = 0.0;
    float peak = 0.0f;
    for (size_t i = 0; i < outLen; i++) {
        float v = pcm[i];
        sq += (double)v * (double)v;
        float av = fabsf(v);
        if (av > peak) peak = av;
    }
    float rms = sqrtf((float)(sq / (double)outLen));
    if (rms > 1e-5f && peak > 1e-5f) {
        float maxSafeGain = fminf(10.0f, 0.89f / peak);
        float gain = fmaxf(0.25f, fminf(0.08f / rms, maxSafeGain));
        for (size_t i = 0; i < outLen; i++) {
            float v = pcm[i] * gain;
            if (v > 0.98f) v = 0.98f;
            else if (v < -0.98f) v = -0.98f;
            pcm[i] = v;
        }
    }
}
- (void)beginRecordingCloneReference {
    NSError *err = nil;
    [self.player stop];
    [self.stream stop];
    AVAudioSession *session = AVAudioSession.sharedInstance;
    if (![session setCategory:AVAudioSessionCategoryPlayAndRecord
                         mode:AVAudioSessionModeMeasurement
                      options:AVAudioSessionCategoryOptionDefaultToSpeaker
                        error:&err]) {
        err = nil;
        [session setCategory:AVAudioSessionCategoryPlayAndRecord
                        mode:AVAudioSessionModeDefault
                     options:AVAudioSessionCategoryOptionDefaultToSpeaker
                       error:&err];
    }
    [session setPreferredSampleRate:48000.0 error:nil];
    [session setActive:YES error:&err];
    NSURL *tmpWav = [NSURL fileURLWithPath:[NSTemporaryDirectory() stringByAppendingPathComponent:@"ortts-clone-rec.wav"]];
    [NSFileManager.defaultManager removeItemAtURL:tmpWav error:nil];
    NSDictionary *settings = @{
        AVFormatIDKey: @(kAudioFormatLinearPCM),
        AVSampleRateKey: @(48000),
        AVNumberOfChannelsKey: @(1),
        AVLinearPCMBitDepthKey: @(16),
        AVLinearPCMIsFloatKey: @NO,
        AVLinearPCMIsBigEndianKey: @NO,
        AVEncoderAudioQualityKey: @(AVAudioQualityMax),
    };
    AVAudioRecorder *rec = [[AVAudioRecorder alloc] initWithURL:tmpWav settings:settings error:&err];
    if (!rec || ![rec prepareToRecord]) {
        [session setMode:AVAudioSessionModeDefault error:nil];
        self.status.text = err.localizedDescription ?: OrTTSText(@"无法初始化录音器", @"Failed to initialize recorder");
        return;
    }
    self.cancelled = NO;
    self.cloneRecordURL = tmpWav;
    self.cloneRecorder = rec;
    self.cloneRecordSecondsLeft = 6;
    [self setWorking:YES];
    self.status.text = OrTTSText(@"正在录音 6 秒，请自然朗读…", @"Recording 6s, please speak naturally…");
    [rec recordForDuration:6.0];
    rec.delegate = self;
    __weak Demo *weakSelf = self;
    self.cloneRecordTimer = [NSTimer scheduledTimerWithTimeInterval:1.0 repeats:YES block:^(NSTimer *timer) {
        Demo *s = weakSelf;
        if (!s || !s.cloneRecorder.isRecording) { [timer invalidate]; return; }
        s.cloneRecordSecondsLeft = MAX(0, s.cloneRecordSecondsLeft - 1);
        s.status.text = [NSString stringWithFormat:OrTTSText(@"正在录音…剩余 %ld 秒", @"Recording… %lds left"), (long)s.cloneRecordSecondsLeft];
    }];
}
- (void)audioRecorderDidFinishRecording:(AVAudioRecorder *)recorder successfully:(BOOL)flag {
    [self.cloneRecordTimer invalidate];
    self.cloneRecordTimer = nil;
    [AVAudioSession.sharedInstance setMode:AVAudioSessionModeDefault error:nil];
    NSURL *wavURL = self.cloneRecordURL;
    self.cloneRecorder = nil;
    self.cloneRecordURL = nil;
    if (self.cancelled || !flag || !wavURL) {
        if (wavURL) [NSFileManager.defaultManager removeItemAtURL:wavURL error:nil];
        [self finish:OrTTSText(@"录音已取消或失败", @"Recording cancelled or failed")];
        return;
    }
    [self message:OrTTSText(@"录音完成，正在提取参考音色特征…", @"Recording done, extracting voice embedding…")];
    [self runVoiceCloneFromAudioURL:wavURL removeSourceAfter:YES preprocessMic:YES];
}
- (void)exportClonedVoice {
    if (self.busy || !self.hasClonedVoice) return;
    self.pickerMode = OrTTSDemoPickerExportF32;
    UIDocumentPickerViewController *picker = [[UIDocumentPickerViewController alloc] initForExportingURLs:@[self.clonedVoiceURL] asCopy:YES];
    picker.delegate = self;
    [self presentViewController:picker animated:YES completion:nil];
}
- (void)runVoiceCloneFromAudioURL:(NSURL *)audioURL removeSourceAfter:(BOOL)removeSource preprocessMic:(BOOL)preprocessMic {
    NSString *variant = [self selectedVariant];
    NSArray *voices = self.ownModel[@"voices"];
    NSString *baseVoice = voices.count ? voices.firstObject : @"female";
    dispatch_async(OrTTSDemoQueue(), ^{OrTTSPerformWithStack(^{
        NSError *err = nil;
        NSURL *root = [self modelRoot];
        NSData *data = ManifestData(root);
        NSDictionary *manifest = OrTTSVerifiedOwnModelManifest(data, self.ownModel);
        NSArray *entries = [self entries:manifest variant:variant];
        if (!entries) {
            if (removeSource) [NSFileManager.defaultManager removeItemAtURL:audioURL error:nil];
            [self finish:OrTTSText(@"请先下载 / 检查所选模型", @"Download or verify the selected model first")];
            return;
        }
        AVAudioFile *file = [[AVAudioFile alloc] initForReading:audioURL error:&err];
        if (!file) {
            if (removeSource) [NSFileManager.defaultManager removeItemAtURL:audioURL error:nil];
            [self finish:err.localizedDescription ?: OrTTSText(@"无法读取参考音频", @"Cannot read reference audio")];
            return;
        }
        AVAudioFormat *srcFmt = file.processingFormat;
        AVAudioChannelCount srcCh = MAX(1, srcFmt.channelCount);
        AVAudioChannelCount outCh = MIN(2, srcCh);
        AVAudioFrameCount capFrames = (AVAudioFrameCount)MIN((AVAudioFramePosition)(srcFmt.sampleRate * 60.0), file.length);
        AVAudioPCMBuffer *pcmBuf = [[AVAudioPCMBuffer alloc] initWithPCMFormat:srcFmt frameCapacity:capFrames];
        if (!pcmBuf || ![file readIntoBuffer:pcmBuf frameCount:capFrames error:&err] || pcmBuf.frameLength == 0 || !pcmBuf.floatChannelData) {
            if (removeSource) [NSFileManager.defaultManager removeItemAtURL:audioURL error:nil];
            [self finish:err.localizedDescription ?: OrTTSText(@"参考音频解码失败", @"Reference audio decode failed")];
            return;
        }
        size_t frames = pcmBuf.frameLength;
        NSMutableData *interleaved = [NSMutableData dataWithLength:frames * outCh * sizeof(float)];
        float *dst = (float *)interleaved.mutableBytes;
        if (srcFmt.isInterleaved) {
            const float *src = pcmBuf.floatChannelData[0];
            for (size_t i = 0; i < frames; i++) {
                for (AVAudioChannelCount c = 0; c < outCh; c++) dst[i * outCh + c] = src[i * srcCh + c];
            }
        } else {
            float *const *planes = pcmBuf.floatChannelData;
            for (size_t i = 0; i < frames; i++) {
                for (AVAudioChannelCount c = 0; c < outCh; c++) dst[i * outCh + c] = planes[c][i];
            }
        }
        int32_t sampleRate = (int32_t)llround(srcFmt.sampleRate);
        int32_t channels = (int32_t)outCh;
        if (preprocessMic && channels == 1) {
            OrTTSPreprocessRecordedClonePcm(dst, &frames, sampleRate);
        }
        const float *pcmData = dst;
        NSURL *customDir = [Documents() URLByAppendingPathComponent:@"custom-voices"];
        [NSFileManager.defaultManager createDirectoryAtURL:customDir withIntermediateDirectories:YES attributes:nil error:&err];
        NSURL *outURL = [self clonedVoiceURL];
        NSString *baseSpeaker = [[root URLByAppendingPathComponent:[NSString stringWithFormat:@"voices/%@.f32", baseVoice]] path];
        ortts_config c = {sizeof(c), root.path.UTF8String, variant.UTF8String, baseSpeaker.UTF8String, [self bridgeIdentity:manifest].UTF8String, 4, 1};
        ortts_engine *engine = NULL;
        int status = ortts_engine_create(&c, &engine);
        if (!status) {
            status = ortts_engine_clone_speaker(engine, pcmData, frames, sampleRate, channels, outURL.path.UTF8String, 1);
        }
        NSString *msg = status ? [NSString stringWithUTF8String:ortts_last_error()] : OrTTSText(@"音色克隆完成，已保存 .f32 并切换至「克隆」", @"Voice cloned & saved (.f32); switched to Cloned");
        ortts_engine_free(engine);
        if (removeSource) [NSFileManager.defaultManager removeItemAtURL:audioURL error:nil];
        dispatch_async(dispatch_get_main_queue(), ^{
            [self refreshVoiceSegmentsSelectCloned:(status == ORTTS_OK)];
            [self setWorking:NO];
            self.status.text = msg;
        });
    });});
}
- (void)documentPicker:(UIDocumentPickerViewController *)controller didPickDocumentsAtURLs:(NSArray<NSURL *> *)urls {
    if (self.pickerMode == OrTTSDemoPickerExportF32) {
        self.status.text = OrTTSText(@"已导出自定义音色 .f32", @"Exported custom voice .f32");
        return;
    }
    NSURL *source=urls.firstObject; if (!source) return;
    if (self.pickerMode == OrTTSDemoPickerCloneAudio) {
        [self setWorking:YES];
        self.cancelled = NO;
        [self message:OrTTSText(@"正在解析参考音频并提取音色…", @"Decoding reference audio & cloning voice…")];
        [self runVoiceCloneFromAudioURL:source removeSourceAfter:YES preprocessMic:NO];
        return;
    }
    BOOL access=[source startAccessingSecurityScopedResource]; [self setWorking:YES]; self.cancelled=NO;NSString*variant=[self selectedVariant];
    [self message:@"正在导入文件夹，随后请点“检查所选模型”完成校验。"];
    dispatch_async(OrTTSDemoQueue(), ^{
        NSURL *root=[self modelRoot]; NSError *error=nil;
        [NSFileManager.defaultManager createDirectoryAtURL:root withIntermediateDirectories:YES attributes:nil error:&error];
        NSData*manifestData=ManifestData(source);
        NSDictionary*manifest=OrTTSVerifiedOwnModelManifest(manifestData,self.ownModel);NSArray*entries=[self entries:manifest variant:variant];
        if(!entries)error=[NSError errorWithDomain:@"OrTTS" code:1 userInfo:@{NSLocalizedDescriptionKey:@"清单未通过固定版本校验，或与所选模型包不匹配（PTQ仅支持P3）。"}];
        for(NSDictionary*entry in entries){if(error||self.cancelled)break;NSURL*from=[source URLByAppendingPathComponent:entry[@"path"]],*to=[root URLByAppendingPathComponent:entry[@"path"]];if(!Valid(from,entry)){error=[NSError errorWithDomain:@"OrTTS" code:1 userInfo:@{NSLocalizedDescriptionKey:@"导入文件 SHA 校验失败"}];break;}if(Valid(to,entry))continue;if([NSFileManager.defaultManager fileExistsAtPath:to.path]){error=[NSError errorWithDomain:@"OrTTS" code:1 userInfo:@{NSLocalizedDescriptionKey:@"目标文件冲突，请先移走所选模型目录。"}];break;}[NSFileManager.defaultManager createDirectoryAtURL:to.URLByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:&error];if(!error)[NSFileManager.defaultManager copyItemAtURL:from toURL:to error:&error];}
        if(!error&&!self.cancelled){
            [manifestData writeToURL:[root URLByAppendingPathComponent:@"download-manifest.json"] atomically:YES];
            NSURL *modelJsonURL = [root URLByAppendingPathComponent:@"model.json"];
            if (![NSFileManager.defaultManager fileExistsAtPath:modelJsonURL.path])
                [manifestData writeToURL:modelJsonURL atomically:YES];
        }
        if (access) [source stopAccessingSecurityScopedResource]; [self finish:self.cancelled?@"导入已停止":error.localizedDescription ?: @"导入完成，清单和文件校验通过"];
    });
}
- (void)cancel {
    self.cancelled=YES; [self.task cancel]; [self.player stop]; [self.stream stop];
    if (self.cloneRecorder.isRecording) { [self.cloneRecordTimer invalidate]; self.cloneRecordTimer=nil; [self.cloneRecorder stop]; }
    [_lock lock]; if (_engine) ortts_engine_cancel(_engine); [_lock unlock];
    self.status.text=self.busy ? @"正在停止生成…":@"播放已停止";
}
- (void)play {
    [self.stream stop];
    NSError *error=nil; [AVAudioSession.sharedInstance setCategory:AVAudioSessionCategoryPlayback mode:AVAudioSessionModeDefault options:0 error:&error]; [AVAudioSession.sharedInstance setActive:YES error:&error];
    self.player=[[AVAudioPlayer alloc] initWithContentsOfURL:[Documents() URLByAppendingPathComponent:@"ortts-output.caf"] error:&error]; self.player.delegate=self;
    if (!self.player || ![self.player play]) self.status.text=error.localizedDescription ?: @"暂无可播放音频";
    self.stop.enabled=self.player.isPlaying;
}
- (void)audioPlayerDidFinishPlaying:(AVAudioPlayer *)player successfully:(BOOL)flag { self.stop.enabled=NO; }
static BOOL OrTTSIsNonEOSError(NSString *msg) {
    if (![msg isKindOfClass:NSString.class]) return NO;
    return [msg containsString:@"LC requires real EOS"]
        || [msg containsString:@"LC refuses synthetic EOF"]
        || [msg containsString:@"LoopStop/max_tokens"]
        || [msg containsString:@"max_tokens/LoopStop"];
}
static int OrTTSSynthesizeChunkWithRecovery(Demo *self, ortts_engine *engine, NSString *piece, BOOL allowSplit, NSMutableData *combinedPCM, double *totalApiMs, int32_t *sampleRate, BOOL *allReachedEOSPtr, NSError *__autoreleasing *playbackErrorPtr, NSString *__autoreleasing *errMsgPtr) {
    static const NSUInteger kPauseSamples = 2880;
    static const uint64_t kSeeds[3] = {20261029, 20262038, 20263058};
    NSUInteger seedCount = allowSplit ? 3 : 2;
    int status = ORTTS_OK;
    NSString *lastErr = nil;
    for (NSUInteger s = 0; s < seedCount; s++) {
        if (self.cancelled) return ORTTS_CANCELLED;
        if (*playbackErrorPtr) return ORTTS_RUNTIME_ERROR;
        ortts_audio *chunkAudio = NULL;
        ortts_request r = {sizeof(r), piece.UTF8String, kSeeds[s], 513};
        status = ortts_engine_synthesize(engine, &r, StreamPCM, (__bridge void *)self, &chunkAudio);
        if (!status && !self.cancelled && !*playbackErrorPtr) {
            if (!OrTTSAudioReachedEOS(chunkAudio) && allReachedEOSPtr) {
                *allReachedEOSPtr = NO;
            }
            ortts_metrics metrics; ortts_audio_metrics(chunkAudio, &metrics);
            *totalApiMs += metrics.api_ms;
            *sampleRate = ortts_audio_sample_rate(chunkAudio);
            size_t chunkCount = ortts_audio_sample_count(chunkAudio);
            const float *samples = ortts_audio_samples(chunkAudio);
            if (samples && chunkCount) [combinedPCM appendBytes:samples length:chunkCount * sizeof(float)];
            ortts_audio_free(chunkAudio);
            return ORTTS_OK;
        }
        ortts_audio_free(chunkAudio);
        if (self.cancelled) return ORTTS_CANCELLED;
        if (*playbackErrorPtr) return ORTTS_RUNTIME_ERROR;
        const char *rawErr = ortts_last_error();
        lastErr = rawErr ? [NSString stringWithUTF8String:rawErr] : @"语音合成失败";
        if (!OrTTSIsNonEOSError(lastErr)) {
            if (errMsgPtr) *errMsgPtr = lastErr;
            return status;
        }
    }
    if (allowSplit && piece.length > 30) {
        NSArray<NSString *> *subChunks = OrTTSSplitTextChunks(piece, MAX((NSUInteger)20, piece.length / 2));
        if (subChunks.count >= 2) {
            for (NSUInteger j = 0; j < subChunks.count; j++) {
                if (j > 0) {
                    NSMutableData *silence = [NSMutableData dataWithLength:kPauseSamples * sizeof(float)];
                    [combinedPCM appendData:silence];
                    StreamPCM((__bridge void *)self, silence.bytes, kPauseSamples, *sampleRate);
                }
                int subStatus = OrTTSSynthesizeChunkWithRecovery(self, engine, subChunks[j], NO, combinedPCM, totalApiMs, sampleRate, allReachedEOSPtr, playbackErrorPtr, errMsgPtr);
                if (subStatus) return subStatus;
            }
            return ORTTS_OK;
        }
    }
    if (errMsgPtr) {
        *errMsgPtr = OrTTSIsNonEOSError(lastErr)
            ? OrTTSText(@"该句语音生成未正常结束（可能因句子过长或模型偶发重复），建议微调标点或拆短后重试。", @"Speech generation did not reach EOS cleanly. Try adjusting punctuation or shortening this sentence.")
            : lastErr;
    }
    return status ?: ORTTS_RUNTIME_ERROR;
}
- (void)run {
    if (strcmp(ORTTS_APP_CPU_PROFILE,"arm64-i8mm")==0) {
        int supported=0; size_t size=sizeof(supported);
        if (sysctlbyname("hw.optional.arm.FEAT_I8MM",&supported,&size,NULL,0)!=0 || !supported) {
            self.status.text=@"此优化版本需要 I8MM，请使用 baseline 版本。"; NSLog(@"OrTTS I8MM capability unavailable"); return;
        }
    }
    NSString *text=[self.text.text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet]; if (!text.length) { self.status.text=@"请输入文字"; return; }
    [self.view endEditing:YES]; [self.player stop]; [self.stream stop]; self.cancelled=NO; [self setWorking:YES];
    NSString *variant=[self selectedVariant], *voice=[self selectedVoice];
    [self message:@"正在校验模型、加载并合成…"];
    dispatch_async(OrTTSDemoQueue(), ^{OrTTSPerformWithStack(^{
        NSURL *root=[self modelRoot];
        NSData *data=ManifestData(root);
        NSDictionary *manifest=OrTTSVerifiedOwnModelManifest(data,self.ownModel);
        NSArray *entries=[self entries:manifest variant:variant];
        if (!entries) { [self finish:@"请先下载 / 检查所选模型"]; return; }
        if ([variant isEqual:@"P3"] && [OrTTSDemoSchedule(self.ownModel, manifest) isEqual:@"four_round"] && OrTTSDemoEngineFeatureVersion() < 2) {
            [self finish:@"极速版 v0.5-g4（schedule=four_round）需要 ortts-engine >= v0.5.0，请升级 v0.5.0 引擎"];
            return;
        }
        for (NSDictionary *entry in entries) { if (self.cancelled || !Valid([root URLByAppendingPathComponent:entry[@"path"]],entry)) { [self finish:self.cancelled ? @"已停止":@"模型校验失败，请重新检查下载"]; return; } }
        NSString *speaker=[voice isEqual:@"__cloned__"] ? [self clonedVoiceURL].path : [[root URLByAppendingPathComponent:[NSString stringWithFormat:@"voices/%@.f32",voice]] path];
        ortts_config c={sizeof(c),root.path.UTF8String,variant.UTF8String,speaker.UTF8String,[self bridgeIdentity:manifest].UTF8String,4,1};
        ortts_engine *engine=NULL; ortts_audio *audio=NULL; int status=ortts_engine_create(&c,&engine);
        if (status) { [self finish:[NSString stringWithUTF8String:ortts_last_error()]]; return; }
        [self->_lock lock]; self->_engine=engine; [self->_lock unlock];
        __block NSError *playbackError=nil;
        dispatch_sync(dispatch_get_main_queue(), ^{
            if(!self.stream)self.stream=[StreamPlayback new];
            if (![self.stream prepare:&playbackError]) return;
            __weak Demo *weakSelf=self;
            self.stream.completion=^{ Demo *s=weakSelf; if (!s.busy) s.stop.enabled=NO; NSLog(@"OrTTS stream drained"); };
            self.status.text=@"正在流式合成播放…";
        });
        NSArray<NSString *> *chunks=OrTTSSplitTextChunks(text,90);
        NSMutableData *combinedPCM=[NSMutableData new];
        double totalApiMs=0; int32_t sampleRate=24000;
        BOOL allReachedEOS=YES;
        static const NSUInteger kPauseSamples=2880;
        NSString *errMsg=nil;
        for (NSUInteger idx=0; idx<chunks.count; idx++) {
            if (self.cancelled) { status=ORTTS_CANCELLED; break; }
            if (idx>0) {
                NSMutableData *silence=[NSMutableData dataWithLength:kPauseSamples*sizeof(float)];
                [combinedPCM appendData:silence];
                StreamPCM((__bridge void *)self,silence.bytes,kPauseSamples,sampleRate);
            }
            status=OrTTSSynthesizeChunkWithRecovery(self, engine, chunks[idx], YES, combinedPCM, &totalApiMs, &sampleRate, &allReachedEOS, &playbackError, &errMsg);
            if (status || self.cancelled || playbackError) break;
        }
        NSString *message=playbackError ? playbackError.localizedDescription : status ? (status==ORTTS_CANCELLED ? @"合成已停止":(errMsg ?: [NSString stringWithUTF8String:ortts_last_error()])):nil;
        if (!status && !self.cancelled) {
            AVAudioFormat *format=[[AVAudioFormat alloc] initWithCommonFormat:AVAudioPCMFormatFloat32 sampleRate:sampleRate channels:1 interleaved:NO];
            AVAudioFrameCount totalFrames=(AVAudioFrameCount)(combinedPCM.length/sizeof(float));
            AVAudioPCMBuffer *buffer=[[AVAudioPCMBuffer alloc] initWithPCMFormat:format frameCapacity:totalFrames]; buffer.frameLength=totalFrames;
            if (totalFrames) memcpy(buffer.floatChannelData[0],combinedPCM.bytes,combinedPCM.length);
            NSError *error=nil; AVAudioFile *file=[[AVAudioFile alloc] initForWriting:[Documents() URLByAppendingPathComponent:@"ortts-output.caf"] settings:format.settings error:&error];
            if (!file || ![file writeFromBuffer:buffer error:&error]) message=error.localizedDescription ?: @"保存音频失败";
            else { [NSUserDefaults.standardUserDefaults setObject:@"ortts-output.caf" forKey:@"ortts.lastTts"]; double seconds=buffer.frameLength/format.sampleRate; NSString *lenientTag=allReachedEOS ? @"" : OrTTSText(@"（部分语句已自动平滑收尾）", @" (tail smoothed)"); message=[NSString stringWithFormat:OrTTSText(@"完成 · 音频 %.2fs%@ · 合成 %.2fs · RTF %.2f",@"Done · Audio %.2fs%@ · Synth %.2fs · RTF %.2f"),seconds,lenientTag,totalApiMs/1000,seconds>0?totalApiMs/1000/seconds:0]; }
        }
        BOOL play=!status && !self.cancelled && ([message hasPrefix:@"完成"] || [message hasPrefix:@"Done"]);
        if (self.cancelled) message=@"合成已停止";
        [_lock lock]; self->_engine=NULL; ortts_engine_free(engine); [_lock unlock]; ortts_audio_free(audio);
        dispatch_async(dispatch_get_main_queue(), ^{ [self setWorking:NO]; self.status.text=message; NSLog(@"OrTTS result: %@",message); if (play && !self.cancelled) [self.stream finish]; else [self.stream stop]; });
    });});
}
- (void)benchmarkOwn {
    NSArray*args=NSProcessInfo.processInfo.arguments;NSUInteger at=[args indexOfObject:@"--benchmark-repeat"];NSUInteger count=at!=NSNotFound&&at+1<args.count?MIN((NSUInteger)4,MAX((NSUInteger)1,[args[at+1] integerValue])):4;NSUInteger idAt=[args indexOfObject:@"--benchmark-run-id"];NSString*runID=idAt!=NSNotFound&&idAt+1<args.count?args[idAt+1]:@"own-benchmark";
    NSString*text=[self.text.text copy],*variant=[self selectedVariant],*voiceID=[self selectedVoice];[self setWorking:YES];
    dispatch_async(OrTTSDemoQueue(),^{OrTTSPerformWithStack(^{
        NSURL*root=[self modelRoot];NSData*data=ManifestData(root);NSDictionary*manifest=OrTTSVerifiedOwnModelManifest(data,self.ownModel);NSArray*entries=[self entries:manifest variant:variant];int status=entries?ORTTS_OK:ORTTS_INVALID;NSString*failure=entries?nil:@"Model manifest missing or untrusted";
        if(!status && [variant isEqual:@"P3"] && [OrTTSDemoSchedule(self.ownModel, manifest) isEqual:@"four_round"] && OrTTSDemoEngineFeatureVersion() < 2){status=ORTTS_INVALID;failure=@"极速版 v0.5-g4（schedule=four_round）需要 ortts-engine >= v0.5.0，请升级 v0.5.0 引擎";}
        for(NSDictionary*entry in entries)if(self.cancelled)break;else if(!Valid([root URLByAppendingPathComponent:entry[@"path"]],entry)){status=ORTTS_INVALID;failure=@"Model asset SHA validation failed";break;}
        NSString*speaker=[voiceID isEqual:@"__cloned__"] ? [self clonedVoiceURL].path : [[root URLByAppendingPathComponent:[NSString stringWithFormat:@"voices/%@.f32",voiceID]] path];ortts_config c={sizeof(c),root.path.UTF8String,variant.UTF8String,speaker.UTF8String,[self bridgeIdentity:manifest].UTF8String,4,1};ortts_engine*engine=NULL;NSMutableArray*runs=[NSMutableArray new];
        if(self.cancelled){status=ORTTS_CANCELLED;failure=@"Cancelled";}if(!status){status=ortts_engine_create(&c,&engine);if(status)failure=[NSString stringWithUTF8String:ortts_last_error()];}
        [self->_lock lock];self->_engine=engine;[self->_lock unlock];
        for(NSUInteger i=0;!status&&i<count;i++){@autoreleasepool{
            struct rusage cpuBefore={0},cpuAfter={0};getrusage(RUSAGE_SELF,&cpuBefore);fprintf(stderr,"ORTTS_BENCHMARK_BEGIN %lu\n",(unsigned long)i);ortts_request request={sizeof(request),text.UTF8String,20261029,513};ortts_audio*audio=NULL;status=ortts_engine_synthesize(engine,&request,BenchmarkPCM,(__bridge void*)self,&audio);
            if(status){failure=[NSString stringWithUTF8String:ortts_last_error()];ortts_audio_free(audio);break;}
            ortts_metrics metrics={0};ortts_audio_metrics(audio,&metrics);getrusage(RUSAGE_SELF,&cpuAfter);double cpuMs=(cpuAfter.ru_utime.tv_sec-cpuBefore.ru_utime.tv_sec+cpuAfter.ru_stime.tv_sec-cpuBefore.ru_stime.tv_sec)*1000.0+(cpuAfter.ru_utime.tv_usec-cpuBefore.ru_utime.tv_usec+cpuAfter.ru_stime.tv_usec-cpuBefore.ru_stime.tv_usec)/1000.0;fprintf(stderr,"ORTTS_BENCHMARK_END %lu api_ms=%.6f\n",(unsigned long)i,metrics.api_ms);double seconds=(double)ortts_audio_sample_count(audio)/ortts_audio_sample_rate(audio);
            [runs addObject:@{@"engine_reused":@(i>0),@"ok":@YES,@"api_ms":@(metrics.api_ms),@"audio_s":@(seconds),@"sample_rate":@(ortts_audio_sample_rate(audio)),@"reached_eos":@(OrTTSAudioReachedEOS(audio)),@"thermal_state":@(NSProcessInfo.processInfo.thermalState),@"low_power_mode":@(NSProcessInfo.processInfo.lowPowerModeEnabled),@"process_cpu_ms":@(cpuMs)}];
            if(i+1==count){AVAudioFormat*format=[[AVAudioFormat alloc]initWithCommonFormat:AVAudioPCMFormatFloat32 sampleRate:ortts_audio_sample_rate(audio) channels:1 interleaved:NO];AVAudioPCMBuffer*buffer=[[AVAudioPCMBuffer alloc]initWithPCMFormat:format frameCapacity:(AVAudioFrameCount)ortts_audio_sample_count(audio)];buffer.frameLength=buffer.frameCapacity;memcpy(buffer.floatChannelData[0],ortts_audio_samples(audio),buffer.frameLength*sizeof(float));NSError*error=nil;AVAudioFile*file=[[AVAudioFile alloc]initForWriting:[Documents() URLByAppendingPathComponent:@"own-benchmark.caf"] settings:format.settings error:&error];if(!file||![file writeFromBuffer:buffer error:&error]){status=ORTTS_RUNTIME_ERROR;failure=error.localizedDescription;}}
            ortts_audio_free(audio);
        }}
        if(self.cancelled){status=ORTTS_CANCELLED;failure=@"Cancelled";}[self->_lock lock];self->_engine=NULL;ortts_engine_free(engine);[self->_lock unlock];NSDictionary*report=@{@"run_id":runID,@"ok":@(!status),@"error":failure ?: @"",@"variant":variant,@"voice":voiceID,@"runs":runs,@"playback":@NO,@"text":text,@"pack":manifest[@"revision"] ?: @"unknown",@"decoder":self.legacyPack?@"qwen_lfm":@"liquidcodec"};NSData*result=[NSJSONSerialization dataWithJSONObject:report options:NSJSONWritingPrettyPrinted error:nil];[result writeToURL:[Documents() URLByAppendingPathComponent:@"own-benchmark-result.json"] atomically:YES];dispatch_async(dispatch_get_main_queue(),^{UIApplication.sharedApplication.idleTimerDisabled=NO;[self setWorking:NO];self.status.text=status?failure:@"热启动测试完成";});
    });});
}
@end
