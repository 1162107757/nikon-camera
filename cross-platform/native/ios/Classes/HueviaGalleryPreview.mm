#import "HueviaGalleryPreview.h"
#import <AVKit/AVKit.h>
#import <PhotosUI/PhotosUI.h>
#import "java/io/IOException.h"
#import "java/io/InterruptedIOException.h"

@interface HueviaGalleryVideoController : AVPlayerViewController
@end
@implementation HueviaGalleryVideoController
- (void)viewDidDisappear:(BOOL)animated {[super viewDidDisappear:animated];[self.player pause];}
@end

@interface HueviaGalleryLiveController : UIViewController
@property(nonatomic,strong) PHLivePhoto *photo;
@property(nonatomic,copy) NSArray<NSString *> *identifiers;
@property(nonatomic) NSInteger index;
@property(nonatomic,copy) BOOL (^ownerCurrent)(void);
@property(nonatomic,strong) PHLivePhotoView *live;
@property(nonatomic,strong) UIImageView *still;
@property(nonatomic,strong) UIActivityIndicatorView *spinner;
@property(nonatomic,strong) UILabel *message;
@property(nonatomic) PHImageRequestID request;
@property(nonatomic) NSUInteger revision;
@end
@implementation HueviaGalleryLiveController
- (void)viewDidLoad {
  [super viewDidLoad];self.view.backgroundColor=UIColor.blackColor;
  self.request=PHInvalidImageRequestID;
  self.live=[PHLivePhotoView new];
  self.still=[UIImageView new];
  self.spinner=[[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleLarge];
  self.spinner.color=UIColor.whiteColor;
  self.message=[UILabel new];self.message.textColor=UIColor.whiteColor;
  self.message.textAlignment=NSTextAlignmentCenter;self.message.numberOfLines=0;
  for(UIView *layer in @[self.still,self.live,self.spinner,self.message]){
    layer.translatesAutoresizingMaskIntoConstraints=NO;layer.contentMode=UIViewContentModeScaleAspectFit;
    [self.view addSubview:layer];
    UILayoutGuide *area=self.view.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[[layer.leadingAnchor constraintEqualToAnchor:area.leadingAnchor],
      [layer.trailingAnchor constraintEqualToAnchor:area.trailingAnchor],[layer.topAnchor constraintEqualToAnchor:area.topAnchor],
      [layer.bottomAnchor constraintEqualToAnchor:area.bottomAnchor]]];
  }
  self.spinner.userInteractionEnabled=NO;self.message.userInteractionEnabled=NO;
  self.live.livePhoto=self.photo;self.photo=nil;
  self.navigationItem.rightBarButtonItem=[[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemDone target:self action:@selector(close)];
  for(NSNumber *value in @[@(UISwipeGestureRecognizerDirectionLeft),@(UISwipeGestureRecognizerDirectionRight)]){
    UISwipeGestureRecognizer *swipe=[[UISwipeGestureRecognizer alloc] initWithTarget:self action:@selector(swiped:)];
    swipe.direction=(UISwipeGestureRecognizerDirection)value.unsignedIntegerValue;
    [self.view addGestureRecognizer:swipe];
  }
  [self showTitle:@"实况照片"];
  [self.live startPlaybackWithStyle:PHLivePhotoViewPlaybackStyleHint];
  [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(revalidate:) name:UIApplicationDidBecomeActiveNotification object:nil];
}
- (void)showTitle:(NSString *)kind {
  self.title=self.identifiers.count>1?[NSString stringWithFormat:@"%@ · %ld/%lu",kind,(long)self.index+1,(unsigned long)self.identifiers.count]:kind;
}
- (void)swiped:(UISwipeGestureRecognizer *)swipe {
  NSInteger next=self.index+(swipe.direction==UISwipeGestureRecognizerDirectionLeft?1:-1);
  if(next<0||next>=(NSInteger)self.identifiers.count)return;
  self.index=next;
  [self loadCurrent];
}
- (void)revalidate:(NSNotification *)note {
  if(self.view.window)[self loadCurrent];
}
- (PHAsset *)currentAsset:(NSString *)identifier {
  if(!self.ownerCurrent())return nil;
  PHAuthorizationStatus permission=[PHPhotoLibrary authorizationStatusForAccessLevel:PHAccessLevelReadWrite];
  if(permission!=PHAuthorizationStatusAuthorized&&permission!=PHAuthorizationStatusLimited)return nil;
  PHAsset *asset=[PHAsset fetchAssetsWithLocalIdentifiers:@[identifier] options:nil].firstObject;
  return asset&&!asset.hidden&&asset.mediaType==PHAssetMediaTypeImage?asset:nil;
}
- (void)loadCurrent {
  NSUInteger revision=++self.revision;
  if(self.request!=PHInvalidImageRequestID)[PHImageManager.defaultManager cancelImageRequest:self.request];
  self.request=PHInvalidImageRequestID;
  [self.live stopPlayback];self.live.livePhoto=nil;self.still.image=nil;
  NSString *identifier=self.identifiers[self.index];
  self.message.text=nil;[self.spinner startAnimating];[self showTitle:@"照片"];
  __weak HueviaGalleryLiveController *weakSelf=self;
  // PhotoKit queries and account checks may need disk access.
  dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0),^{
    PHAsset *asset=[weakSelf currentAsset:identifier];
    dispatch_async(dispatch_get_main_queue(),^{
      HueviaGalleryLiveController *viewer=weakSelf;
      if(!viewer||viewer.revision!=revision)return;
      if(!asset){[viewer.spinner stopAnimating];viewer.message.text=@"这张照片已不可访问";return;}
      BOOL isLive=(asset.mediaSubtypes&PHAssetMediaSubtypePhotoLive)!=0;
      [viewer showTitle:isLive?@"实况照片":@"照片"];
      void (^received)(id,NSDictionary *)=^(id media,NSDictionary *info){
        if([info[PHImageResultIsDegradedKey] boolValue]&&![info[PHImageCancelledKey] boolValue]&&!info[PHImageErrorKey])return;
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0),^{
          BOOL allowed=[weakSelf currentAsset:identifier]!=nil;
          dispatch_async(dispatch_get_main_queue(),^{
            HueviaGalleryLiveController *current=weakSelf;
            if(!current||current.revision!=revision)return;
            [current.spinner stopAnimating];current.request=PHInvalidImageRequestID;
            if(!media||!allowed){current.message.text=@"此照片暂不可预览";return;}
            current.live.hidden=!isLive;
            if(isLive){current.live.livePhoto=media;[current.live startPlaybackWithStyle:PHLivePhotoViewPlaybackStyleHint];}
            else current.still.image=media;
          });
        });
      };
      if(isLive){
        PHLivePhotoRequestOptions *options=[PHLivePhotoRequestOptions new];
        options.networkAccessAllowed=YES;options.deliveryMode=PHImageRequestOptionsDeliveryModeHighQualityFormat;
        viewer.request=[PHImageManager.defaultManager requestLivePhotoForAsset:asset targetSize:CGSizeMake(1600,1600) contentMode:PHImageContentModeAspectFit options:options resultHandler:^(PHLivePhoto *photo,NSDictionary *info){received(photo,info);}];
      }else{
        PHImageRequestOptions *options=[PHImageRequestOptions new];
        options.networkAccessAllowed=YES;options.deliveryMode=PHImageRequestOptionsDeliveryModeHighQualityFormat;
        viewer.request=[PHImageManager.defaultManager requestImageForAsset:asset targetSize:CGSizeMake(1600,1600) contentMode:PHImageContentModeAspectFit options:options resultHandler:^(UIImage *image,NSDictionary *info){received(image,info);}];
      }
    });
  });
}
- (void)viewDidDisappear:(BOOL)animated {
  [super viewDidDisappear:animated];
  ++self.revision;
  if(self.request!=PHInvalidImageRequestID)[PHImageManager.defaultManager cancelImageRequest:self.request];
  self.request=PHInvalidImageRequestID;
  [self.live stopPlayback];
}
- (void)close {[self.navigationController dismissViewControllerAnimated:YES completion:nil];}
@end

namespace {
void failPreview(NSString *message){@throw [[JavaIoIOException alloc] initWithNSString:message];}
BOOL readable(PHAsset *asset){PHAuthorizationStatus s=[PHPhotoLibrary authorizationStatusForAccessLevel:PHAccessLevelReadWrite];return (s==PHAuthorizationStatusAuthorized||s==PHAuthorizationStatusLimited)&&[PHAsset fetchAssetsWithLocalIdentifiers:@[asset.localIdentifier] options:nil].count>0;}
BOOL waitPreview(dispatch_semaphore_t done,HueviaTask *task){
  NSTimeInterval limit=NSProcessInfo.processInfo.systemUptime+45;
  while(dispatch_semaphore_wait(done,dispatch_time(DISPATCH_TIME_NOW,100*NSEC_PER_MSEC))!=0){if(task.cancelled||NSProcessInfo.processInfo.systemUptime>=limit)return NO;}
  return !task.cancelled;
}
UIViewController *presenter(){
  for(UIScene *scene in UIApplication.sharedApplication.connectedScenes){
    if(![scene isKindOfClass:UIWindowScene.class]||scene.activationState!=UISceneActivationStateForegroundActive)continue;
    for(UIWindow *window in ((UIWindowScene *)scene).windows)if(window.isKeyWindow){UIViewController *top=window.rootViewController;while(top.presentedViewController)top=top.presentedViewController;return top;}
  }
  return nil;
}
}

NSDictionary *HueviaPreviewGalleryAsset(PHAsset *asset,NSArray<NSString *> *identifiers,BOOL (^ownerCurrent)(void),HueviaTask *task){
  BOOL video=asset.mediaType==PHAssetMediaTypeVideo,live=(asset.mediaSubtypes&PHAssetMediaSubtypePhotoLive)!=0;
  if(!video&&!live)failPreview(@"请选择实况照片或视频。");
  dispatch_semaphore_t done=dispatch_semaphore_create(0);NSLock *lock=[NSLock new];
  __block id media=nil;__block BOOL accepting=YES;
  PHImageRequestID request;
  if(video){
    PHVideoRequestOptions *options=[PHVideoRequestOptions new];options.networkAccessAllowed=YES;
    request=[PHImageManager.defaultManager requestPlayerItemForVideo:asset options:options resultHandler:^(AVPlayerItem *item,NSDictionary *info){[lock lock];if(accepting)media=item;[lock unlock];dispatch_semaphore_signal(done);}];
  }else{
    PHLivePhotoRequestOptions *options=[PHLivePhotoRequestOptions new];options.networkAccessAllowed=YES;options.deliveryMode=PHImageRequestOptionsDeliveryModeHighQualityFormat;
    request=[PHImageManager.defaultManager requestLivePhotoForAsset:asset targetSize:CGSizeMake(1600,1600) contentMode:PHImageContentModeAspectFit options:options resultHandler:^(PHLivePhoto *photo,NSDictionary *info){if([info[PHImageResultIsDegradedKey] boolValue])return;[lock lock];if(accepting)media=photo;[lock unlock];dispatch_semaphore_signal(done);}];
  }
  BOOL finished=waitPreview(done,task);[lock lock];accepting=NO;id received=media;[lock unlock];
  if(!finished){[PHImageManager.defaultManager cancelImageRequest:request];if(task.cancelled)@throw [[JavaIoInterruptedIOException alloc] initWithNSString:@"预览已取消。"];failPreview(@"预览加载超时，请检查网络后重试。");}
  if(!received||!readable(asset)||!ownerCurrent())failPreview(@"此项目暂不可预览，请检查账号、相册权限或网络后重试。");
  __block BOOL opened=NO;
  dispatch_sync(dispatch_get_main_queue(),^{
    UIViewController *host=presenter();if(!host||host.isBeingDismissed||task.cancelled)return;
    if(video){HueviaGalleryVideoController *controller=[HueviaGalleryVideoController new];controller.player=[AVPlayer playerWithPlayerItem:received];[host presentViewController:controller animated:YES completion:^{[controller.player play];}];}
    else{
      HueviaGalleryLiveController *controller=[HueviaGalleryLiveController new];
      controller.photo=received;controller.identifiers=identifiers;controller.index=[identifiers indexOfObject:asset.localIdentifier];
      controller.ownerCurrent=ownerCurrent;
      [host presentViewController:[[UINavigationController alloc] initWithRootViewController:controller] animated:YES completion:nil];
    }
    opened=YES;
  });
  if(!opened)failPreview(@"请返回相册后重新打开预览。");
  return @{@"opened":@YES};
}
