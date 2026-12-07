#import <Photos/Photos.h>
#import "HueviaTask.h"

NSDictionary *HueviaPreviewGalleryAsset(PHAsset *asset, NSArray<NSString *> *identifiers,
                                        BOOL (^ownerCurrent)(void), HueviaTask *task);
