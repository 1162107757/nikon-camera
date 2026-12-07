#import <Flutter/Flutter.h>
#import <Foundation/Foundation.h>

/** Numeric local endpoint, matched to a real non-cellular interface. */
FOUNDATION_EXPORT NSString *HueviaHotspotSource(NSString *host);

@interface HueviaCameraDiscovery : NSObject
- (instancetype)initWithMessenger:(NSObject<FlutterBinaryMessenger> *)messenger;
- (void)close;
@end
