#import "HueviaCameraDiscovery.h"
#include <arpa/inet.h>
#include <ifaddrs.h>
#include <net/if.h>

static BOOL localAddress(struct in_addr address) {
  uint32_t ip=ntohl(address.s_addr);
  return (ip>>24)==10 || (ip>>16)==0xc0a8 || (ip>>20)==0xac1 || (ip>>16)==0xa9fe;
}

@interface HueviaCameraDiscovery () <NSNetServiceBrowserDelegate,NSNetServiceDelegate>
@property(nonatomic,strong) FlutterMethodChannel *channel;
@property(nonatomic,strong) NSNetServiceBrowser *browser;
@property(nonatomic,strong) NSMutableDictionary<NSString *,NSNetService *> *services;
@property(nonatomic,strong) NSMutableDictionary<NSString *,NSDictionary *> *cameras;
@property(nonatomic,copy) NSString *request;
@property(nonatomic,copy) FlutterResult reply;
@end

@implementation HueviaCameraDiscovery
- (instancetype)initWithMessenger:(NSObject<FlutterBinaryMessenger> *)messenger {
  if(!(self=[super init]))return nil;
  _channel=[FlutterMethodChannel methodChannelWithName:@"cc.huevia/camera-discovery" binaryMessenger:messenger];
  __weak HueviaCameraDiscovery *weakSelf=self;
  [_channel setMethodCallHandler:^(FlutterMethodCall *call,FlutterResult reply){
    HueviaCameraDiscovery *owner=weakSelf;
    if(!owner){reply([FlutterError errorWithCode:@"CANCELLED" message:@"搜索已结束。" details:nil]);return;}
    NSDictionary *args=[call.arguments isKindOfClass:NSDictionary.class]?call.arguments:@{};
    NSString *request=[args[@"request"] isKindOfClass:NSString.class]?args[@"request"]:nil;
    if(!request.length||request.length>128){reply([FlutterError errorWithCode:@"INVALID_ARGUMENT" message:@"搜索标识无效。" details:nil]);return;}
    if([call.method isEqualToString:@"cancel"]){
      if([owner.request isEqualToString:request])[owner finish:nil];
      reply(nil);return;
    }
    if(![call.method isEqualToString:@"search"]){reply(FlutterMethodNotImplemented);return;}
    [owner finish:nil];
    owner.request=request;owner.reply=reply;
    owner.services=[NSMutableDictionary dictionary];owner.cameras=[NSMutableDictionary dictionary];
    owner.browser=[NSNetServiceBrowser new];owner.browser.delegate=owner;
    [owner.browser searchForServicesOfType:@"_ptp._tcp." inDomain:@"local."];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,8*NSEC_PER_SEC),dispatch_get_main_queue(),^{
      HueviaCameraDiscovery *current=weakSelf;
      if([current.request isEqualToString:request])[current finish:nil];
    });
  }];
  return self;
}
- (void)finish:(FlutterError *)failure {
  FlutterResult reply=self.reply;
  if(!reply)return;
  self.reply=nil;self.request=nil;
  NSArray *result=self.cameras.allValues?:@[];
  self.browser.delegate=nil;[self.browser stop];self.browser=nil;
  for(NSNetService *service in self.services.allValues){service.delegate=nil;[service stop];}
  self.services=nil;self.cameras=nil;
  reply(failure?:result);
}
- (void)netServiceBrowser:(NSNetServiceBrowser *)browser didFindService:(NSNetService *)service moreComing:(BOOL)more {
  if(browser!=self.browser||self.services.count>=32)return;
  self.services[service.name]=service;
  service.delegate=self;[service resolveWithTimeout:5];
}
- (void)netServiceBrowser:(NSNetServiceBrowser *)browser didRemoveService:(NSNetService *)service moreComing:(BOOL)more {
  if(browser!=self.browser)return;
  NSNetService *prior=self.services[service.name];prior.delegate=nil;[prior stop];
  [self.services removeObjectForKey:service.name];[self.cameras removeObjectForKey:service.name];
}
- (void)netServiceBrowser:(NSNetServiceBrowser *)browser didNotSearch:(NSDictionary<NSString *,NSNumber *> *)error {
  if(browser!=self.browser)return;
  [self finish:[FlutterError errorWithCode:@"DISCOVERY_FAILED" message:@"无法搜索本地相机，请允许 Huevia 访问本地网络后重试。" details:nil]];
}
- (void)netServiceDidResolveAddress:(NSNetService *)service {
  if(self.services[service.name]!=service||service.port<1||service.port>65535)return;
  for(NSData *address in service.addresses){
    if(address.length<sizeof(struct sockaddr_in))continue;
    const struct sockaddr_in *ip=address.bytes;
    if(ip->sin_family!=AF_INET||!localAddress(ip->sin_addr))continue;
    char buffer[INET_ADDRSTRLEN];
    if(!inet_ntop(AF_INET,&ip->sin_addr,buffer,sizeof(buffer)))continue;
    NSString *host=[NSString stringWithUTF8String:buffer];
    if(!HueviaHotspotSource(host))continue;
    self.cameras[service.name]=@{@"name":service.name,@"host":host,@"port":@(service.port),@"source":@"bonjour"};
    break;
  }
}
- (void)close { [self finish:nil];[self.channel setMethodCallHandler:nil]; }
@end
