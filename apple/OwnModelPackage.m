#import "OwnModelPackage.h"
#import "OwnModelCatalog.h"
#import <CommonCrypto/CommonDigest.h>
#ifndef ORTTS_WITH_P3_FOUR_ROUND
#define ORTTS_WITH_P3_FOUR_ROUND 0
#endif

NSDictionary *OrTTSOwnPackageInfo(NSInteger kind) {
    NSString *revision, *prefix, *hash, *directory, *hfHash = nil;
    switch (kind) {
        case OrTTSOwnPackageQ8:
            revision=@"v0.3.1-preview"; prefix=@""; directory=@"models-liquid";
            hash=@"2b23c30f658e88ce8b3215e4ea24dacf8898ffca159a7908f61a8942e9e93720"; break;
        case OrTTSOwnPackageLegacy:
            revision=@"v0.2.0-preview"; prefix=@""; directory=@"models";
            hash=@"20e24b0bc7fd0e3b58e31dcb409c07102f9e0ddf33f8e70153f69073271b5f7f"; break;
        case OrTTSOwnPackagePTQ:
            revision=@"v0.3.1-ptq-q4"; prefix=@"variants/ptq-q4/"; directory=@"models-ptq-q4";
            hash=@"26cf9f79991fa38eb766541ee34a964c4521cb5130fd61034dad3302bebd0017"; break;
        case OrTTSOwnPackageS15:
            revision=@"v0.5.0"; prefix=@"variants/v0.5-s15/"; directory=@"models-v05-s15";
            hash=@"86291b6f370c60c4703280eed3f596d15bad8ee65dc18074093a87759a74124a";
            hfHash=@"1c3c4a9295b5786406204df68eb0c1f1f45e335a5dbd1295aaff9bcb32cfe8a1"; break;
        case OrTTSOwnPackageG4:
            revision=@"v0.5.0"; prefix=@"variants/v0.5-g4/"; directory=@"models-v05-g4";
            hash=@"46d8330a7586be9d9eb11639d51e902e4d222675bf524bf18f7b10f6540f0fd8";
            hfHash=@"461970526d7ec007a9340ffa315049d09be4dcc99e69eca6a8644ab3c083a40a"; break;
        case OrTTSOwnPackageP5:
            revision=@"v0.5.0"; prefix=@"variants/v0.5-p5/"; directory=@"models-v05-p5";
            hash=@"75f2b0fd661107836d1b2ef5e80006c4bb4ac8afa2a6c4a6f2964e9467fe8b76";
            hfHash=@"33b78ebc0b2175288bbad738e9b3e1564ad0a33964d77bb4c34931f5ec2c7072"; break;
        case OrTTSOwnPackageFourRound:
            return @{@"id":@"research-four-round-expanded-1235",@"name":@"OrTTS 0.6B · 扩池四轮 P3 · 20261109-local-not-release",@"revision":@"20261109-local-not-release",@"manifest_url":@"",@"manifest_sha256":@"ebd5deee7981d75a9b927fc2fd0b0df404287a3c737702a09580d40d9c9cdedd",@"sha256":@"ebd5deee7981d75a9b927fc2fd0b0df404287a3c737702a09580d40d9c9cdedd",@"directory":@"models-p3-four-round",@"p3_only":@YES,@"supported_variants":@[@"P3"],@"voices":@[@"female",@"male"],@"decoder":@"liquidcodec",@"source":@"local-import"};
        default: return nil;
    }
    NSString *base=[NSString stringWithFormat:@"https://modelscope.cn/models/OrientLuna/OrTTS-Qwen3-LFM-0.6B/resolve/%@/%@",revision,prefix];
    NSString *name=kind==OrTTSOwnPackageS15?@"OrTTS 0.6B · 均衡版 S15":kind==OrTTSOwnPackageG4?@"OrTTS 0.6B · 极速版 G4":kind==OrTTSOwnPackageP5?@"OrTTS 0.6B · 高保真版 P5":kind==OrTTSOwnPackagePTQ?@"OrTTS 0.6B · PTQ Q4":kind==OrTTSOwnPackageLegacy?@"OrTTS 0.6B · 旧LFM":@"OrTTS 0.6B · 标准Q8";
    BOOL p3Only=(kind==OrTTSOwnPackagePTQ||kind==OrTTSOwnPackageS15||kind==OrTTSOwnPackageG4);
    NSArray *variants=kind==OrTTSOwnPackageP5?@[@"P5"]:p3Only?@[@"P3"]:@[@"P3",@"P5"];
    NSString *schedule=(kind==OrTTSOwnPackageG4||kind==OrTTSOwnPackageFourRound)?@"four_round":@"serial";
    NSMutableDictionary *out=[@{@"id":@"OrientLuna/OrTTS-Qwen3-LFM-0.6B",@"name":[name stringByAppendingFormat:@" · %@",revision],@"revision":revision,@"manifest_url":[base stringByAppendingString:@"DOWNLOAD_MANIFEST.json"],@"manifest_sha256":hash,@"sha256":hash,@"directory":directory,@"p3_only":@(p3Only),@"supported_variants":variants,@"voices":kind==OrTTSOwnPackageLegacy?@[@"female",@"male"]:@[@"female",@"female_2",@"male",@"male_2"],@"decoder":kind==OrTTSOwnPackageLegacy?@"qwen_lfm":@"liquidcodec",@"schedule":schedule,@"source":@"builtin"} mutableCopy];
    if(kind==OrTTSOwnPackageS15)out[@"tier"]=@"s15";
    else if(kind==OrTTSOwnPackageG4)out[@"tier"]=@"g4";
    else if(kind==OrTTSOwnPackageP5)out[@"tier"]=@"p5";
    if(hfHash){
        NSString *hfURL=[@"https://huggingface.co/OrientLuna/OrTTS-Qwen3-LFM-0.6B/resolve/" stringByAppendingFormat:@"%@/%@DOWNLOAD_MANIFEST.json",revision,prefix];
        out[@"manifest_urls"]=@[out[@"manifest_url"],hfURL];
        out[@"manifest_sha256s"]=@[hash,hfHash];
    }
    return out;
}

static BOOL OrTTSIsSafeRelPath(NSString *path) {
    if (![path isKindOfClass:NSString.class] || !path.length) return NO;
    if ([path hasPrefix:@"/"] || [path containsString:@"\\"] || [path containsString:@"//"]) return NO;
    for (NSString *part in [path componentsSeparatedByString:@"/"]) {
        if (!part.length || [part isEqual:@"."] || [part isEqual:@".."]) return NO;
    }
    return YES;
}

static BOOL OrTTSIsHexSha256(NSString *sha) {
    if (![sha isKindOfClass:NSString.class] || sha.length != 64) return NO;
    return [sha rangeOfString:@"^[0-9a-f]{64}$" options:NSRegularExpressionSearch].location != NSNotFound;
}

static NSString *OrTTSNormalizeTier(id raw) {
    if (![raw isKindOfClass:NSString.class]) return @"";
    NSString *s = [[((NSString *)raw) stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet] lowercaseString];
    if ([s isEqual:@"balanced"] || [s isEqual:@"s15"]) return @"s15";
    if ([s isEqual:@"fast"] || [s isEqual:@"g4"]) return @"g4";
    if ([s isEqual:@"high_fidelity"] || [s isEqual:@"hi_fi"] || [s isEqual:@"p5"]) return @"p5";
    return s;
}

NSDictionary *OrTTSVerifiedOwnModelManifest(NSData *data, NSDictionary *info) {
    if (!OrTTSValidOwnCatalogEntry(info) || !data.length || data.length>2*1024*1024) return nil;
    id document=[NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
    if (![document isKindOfClass:NSDictionary.class] || ![document[@"revision"] isEqual:info[@"revision"]] || ![document[@"model_id"] isEqual:info[@"id"]] || ![document[@"schema"] isEqual:@"ortts-download-manifest-v1"]) return nil;
    NSString *expectedTier=OrTTSNormalizeTier(info[@"tier"]);
    NSString *actualTier=OrTTSNormalizeTier(document[@"tier"]);
    if (expectedTier.length && actualTier.length && ![expectedTier isEqual:actualTier]) return nil;
    NSArray *files=document[@"files"];
    if (![files isKindOfClass:NSArray.class] || !files.count || files.count>256) return nil;
    NSMutableSet<NSString *> *seen=[NSMutableSet set];
    for (id entry in files) {
        if (![entry isKindOfClass:NSDictionary.class]) return nil;
        NSString *path=entry[@"path"], *sha=entry[@"sha256"];
        id bytesVal=entry[@"bytes"];
        if (!OrTTSIsSafeRelPath(path) || [seen containsObject:path] || !OrTTSIsHexSha256(sha)) return nil;
        if (![bytesVal isKindOfClass:NSNumber.class] || [bytesVal longLongValue] < 0) return nil;
        [seen addObject:path];
    }
    return document;
}

BOOL OrTTSOwnPackageSupportsVariant(NSInteger kind, NSString *variant) {
    NSDictionary *info=OrTTSOwnPackageInfo(kind);
    return info && [info[@"supported_variants"] containsObject:variant];
}

NSDictionary *OrTTSVerifiedOwnManifest(NSData *data, NSInteger kind) { return OrTTSVerifiedOwnModelManifest(data,OrTTSOwnPackageInfo(kind)); }
NSArray *OrTTSBuiltInOwnModels(void) {
#if ORTTS_WITH_P3_FOUR_ROUND
    return @[OrTTSOwnPackageInfo(OrTTSOwnPackageS15),OrTTSOwnPackageInfo(OrTTSOwnPackageG4),OrTTSOwnPackageInfo(OrTTSOwnPackageP5),OrTTSOwnPackageInfo(OrTTSOwnPackageQ8),OrTTSOwnPackageInfo(OrTTSOwnPackageLegacy),OrTTSOwnPackageInfo(OrTTSOwnPackagePTQ),OrTTSOwnPackageInfo(OrTTSOwnPackageFourRound)];
#else
    return @[OrTTSOwnPackageInfo(OrTTSOwnPackageS15),OrTTSOwnPackageInfo(OrTTSOwnPackageG4),OrTTSOwnPackageInfo(OrTTSOwnPackageP5),OrTTSOwnPackageInfo(OrTTSOwnPackageQ8),OrTTSOwnPackageInfo(OrTTSOwnPackageLegacy),OrTTSOwnPackageInfo(OrTTSOwnPackagePTQ)];
#endif
}
NSString *OrTTSOwnModelDirectory(NSDictionary *entry) {
    if(!OrTTSValidOwnCatalogEntry(entry))return nil;
    for(NSDictionary *known in OrTTSBuiltInOwnModels())if([known[@"manifest_sha256"]isEqual:entry[@"manifest_sha256"]])return known[@"directory"];
    return [@"own-models/" stringByAppendingString:entry[@"manifest_sha256"]];
}
BOOL OrTTSOwnModelSupportsVariant(NSDictionary *entry, NSString *variant) { return OrTTSValidOwnCatalogEntry(entry)&&[entry[@"supported_variants"]containsObject:variant]; }
