#import <Foundation/Foundation.h>

typedef NS_ENUM(NSInteger, OrTTSOwnPackageKind) {
    OrTTSOwnPackageQ8 = 0,
    OrTTSOwnPackageLegacy = 1,
    OrTTSOwnPackagePTQ = 2,
    OrTTSOwnPackageFourRound = 3,
    OrTTSOwnPackageS15 = 4,
    OrTTSOwnPackageG4 = 5,
    OrTTSOwnPackageP5 = 6,
};

NSDictionary *OrTTSOwnPackageInfo(NSInteger kind);
NSDictionary *OrTTSVerifiedOwnManifest(NSData *data, NSInteger kind);
BOOL OrTTSOwnPackageSupportsVariant(NSInteger kind, NSString *variant);

NSArray<NSDictionary *> *OrTTSBuiltInOwnModels(void);
NSDictionary *OrTTSVerifiedOwnModelManifest(NSData *data, NSDictionary *entry);
NSString *OrTTSOwnModelDirectory(NSDictionary *entry);
BOOL OrTTSOwnModelSupportsVariant(NSDictionary *entry, NSString *variant);
