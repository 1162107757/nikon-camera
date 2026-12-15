#import "HueviaMedia.h"
#import "HueviaRaster.h"
#import "HueviaRaw.h"
#import "HueviaFrames.h"
#import "HueviaRetouch.h"
#import <ImageIO/ImageIO.h>
#import <CoreImage/CoreImage.h>
#import "cc/huevia/shared/SharedDetailTiles.h"
#import <CommonCrypto/CommonDigest.h>
#include <cstring>
#include <cstdlib>
#import "cc/huevia/shared/SharedRecipe.h"
#import "cc/huevia/shared/SharedCaptureInfo.h"
#import "cc/huevia/shared/SharedRawSettings.h"
#import "cc/huevia/shared/SharedRawAppearance.h"
#import "cc/huevia/shared/SharedReferenceRaw.h"
#import "cc/huevia/shared/SharedCleanup.h"
#import "cc/huevia/shared/SharedExportModel.h"
#import "cc/huevia/shared/SharedAtmosphere.h"
#import "cc/huevia/ncp/RawDevelopmentSettings.h"
#import "cc/huevia/ncp/PhotoGeometry.h"
#import "cc/huevia/ncp/PhotoBorder.h"
#import "cc/huevia/ncp/PresetPreviewProfile.h"
#import "cc/huevia/ncp/PresetPreviewProfiles.h"
#import "cc/huevia/ncp/RawJpegColorMatch.h"
#import "cc/huevia/shared/SharedRawReference.h"
#import "cc/huevia/album/PhotoExportSpec.h"
#import "cc/huevia/album/PhotoEditStore.h"
#import "java/io/File.h"
#import "java/io/IOException.h"
#import "java/io/InterruptedIOException.h"
#import "IOSPrimitiveArray.h"
#include <algorithm>
#include <cmath>

namespace {
void fail(NSString *message){@throw [[JavaIoIOException alloc] initWithNSString:message];}
void check(HueviaTask *task){if(task.cancelled)@throw [[JavaIoInterruptedIOException alloc] initWithNSString:@"照片处理已取消。"] ;}
NSString *json(id value){NSData *data=[NSJSONSerialization dataWithJSONObject:value options:0 error:nil];if(!data)fail(@"照片设置数据无效。");return [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];}
NSDictionary *properties(NSString *path){CGImageSourceRef source=CGImageSourceCreateWithURL((__bridge CFURLRef)[NSURL fileURLWithPath:path],(__bridge CFDictionaryRef)@{(__bridge id)kCGImageSourceShouldCache:@NO});if(!source)return @{};NSDictionary *value=CFBridgingRelease(CGImageSourceCopyPropertiesAtIndex(source,0,NULL));CFRelease(source);return value?:@{};}
BOOL isRaw(NSString *path){return [@[@"nef",@"nrw",@"dng",@"arw",@"cr2",@"cr3",@"raf",@"rw2",@"orf",@"pef",@"srw"] containsObject:path.pathExtension.lowercaseString];}
void validSize(int w,int h,uint64_t limit=60000000){if(w<1||h<1||w>65535||h>65535||uint64_t(w)*h>limit)fail(@"照片尺寸无效或超过处理上限。");}
// ImageIO's source-copy operation preserves JPEG compressed data and ICC while
// updating metadata: https://developer.apple.com/library/archive/qa/qa1895/
void losslessCameraCopy(NSString *source,NSString *target,NSDictionary *options,HueviaTask *task){
  check(task);CGImageSourceRef input=CGImageSourceCreateWithURL((__bridge CFURLRef)[NSURL fileURLWithPath:source],NULL);
  if(!input)fail(@"无法读取机内 JPEG。");
  CGImageDestinationRef output=CGImageDestinationCreateWithURL((__bridge CFURLRef)[NSURL fileURLWithPath:target],CGImageSourceGetType(input),1,NULL);
  if(!output){CFRelease(input);fail(@"无法保存机内 JPEG。");}
  CFErrorRef error=NULL;BOOL ok=CGImageDestinationCopyImageSource(output,input,(__bridge CFDictionaryRef)options,&error);
  if(error)CFRelease(error);CFRelease(output);CFRelease(input);if(!ok)fail(@"无法保留机内 JPEG 图像数据。");check(task);
}
void cameraExportCopy(NSString *source,NSString *target,NSDictionary *gps,HueviaTask *task){
  CGImageMetadataRef copied=NULL;CGMutableImageMetadataRef metadata=NULL;
  if(gps){
    CGImageSourceRef input=CGImageSourceCreateWithURL((__bridge CFURLRef)[NSURL fileURLWithPath:source],NULL);
    if(!input)fail(@"无法读取机内 JPEG 元数据。");copied=CGImageSourceCopyMetadataAtIndex(input,0,NULL);CFRelease(input);
    metadata=copied?CGImageMetadataCreateMutableCopy(copied):CGImageMetadataCreateMutable();
    for(NSString *key in gps)if(!CGImageMetadataSetValueMatchingImageProperty(metadata,kCGImagePropertyGPSDictionary,(__bridge CFStringRef)key,(__bridge CFTypeRef)gps[key])){if(copied)CFRelease(copied);CFRelease(metadata);fail(@"无法保留导出位置。");}
  }
  NSMutableDictionary *options=[@{(__bridge id)kCGImageDestinationMergeMetadata:@YES,(__bridge id)kCGImageMetadataShouldExcludeGPS:@(gps==nil)} mutableCopy];
  if(metadata)options[(__bridge id)kCGImageDestinationMetadata]=(__bridge id)metadata;
  @try{losslessCameraCopy(source,target,options,task);}@finally{if(copied)CFRelease(copied);if(metadata)CFRelease(metadata);}
}
HueviaRaster *decode(CGImageSourceRef source,NSString *root,int edge){
  if(!source)fail(@"无法打开照片。");NSDictionary *props=CFBridgingRelease(CGImageSourceCopyPropertiesAtIndex(source,0,NULL));int w=[props[(__bridge id)kCGImagePropertyPixelWidth] intValue],h=[props[(__bridge id)kCGImagePropertyPixelHeight] intValue];validSize(w,h);
  NSMutableDictionary *options=[@{(__bridge id)kCGImageSourceShouldCacheImmediately:@YES} mutableCopy];
  NSString *type=(__bridge NSString *)CGImageSourceGetType(source);
  if (@available(iOS 17.0, *)) {
    if ([type isEqualToString:@"public.heic"] || [type isEqualToString:@"public.heif"]) {
      // Tone-map HEIF at decode time, before drawing into the 8-bit sRGB raster.
      options[(__bridge id)kCGImageSourceDecodeRequest]=(__bridge id)kCGImageSourceDecodeToSDR;
    }
  }
  CGImageRef image;
  if(edge>0){
    options[(__bridge id)kCGImageSourceCreateThumbnailFromImageAlways]=@YES;
    options[(__bridge id)kCGImageSourceCreateThumbnailWithTransform]=@NO;
    options[(__bridge id)kCGImageSourceThumbnailMaxPixelSize]=@(edge);
    image=CGImageSourceCreateThumbnailAtIndex(source,0,(__bridge CFDictionaryRef)options);
  }else image=CGImageSourceCreateImageAtIndex(source,0,(__bridge CFDictionaryRef)options);
  if(!image)fail(@"无法解码照片。");
  HueviaRaster *raster;
  @try {raster=[[HueviaRaster alloc] initWithWidth:int(CGImageGetWidth(image)) height:int(CGImageGetHeight(image)) root:root];raster.orientation=std::clamp([props[(__bridge id)kCGImagePropertyOrientation] intValue],1,8);CGContextRef context=[raster newContext];CGContextDrawImage(context,CGRectMake(0,0,raster.pixelWidth,raster.pixelHeight),image);CGContextRelease(context);}
  @finally{CGImageRelease(image);}
  return raster;
}
NSCache<NSString *,HueviaRaster *> *smallPreviewCache(){
  static NSCache<NSString *,HueviaRaster *> *cache;static dispatch_once_t once;
  dispatch_once(&once,^{cache=[NSCache new];cache.countLimit=4;cache.totalCostLimit=2*1024*1024;});return cache;
}
NSString *smallPreviewKey(NSString *path,NSString *root,int edge){
  if(edge<1||edge>256)return nil;
  NSDictionary *a=[NSFileManager.defaultManager attributesOfItemAtPath:path error:nil];
  if(!a)return nil;
  return [NSString stringWithFormat:@"%@|%@|%@|%.9f|%d",root,path.stringByResolvingSymlinksInPath,a[NSFileSize],[(NSDate *)a[NSFileModificationDate] timeIntervalSince1970],edge];
}
HueviaRaster *copySmallPreview(HueviaRaster *input,NSString *root){
  HueviaRaster *output=[[HueviaRaster alloc] initWithWidth:input.pixelWidth height:input.pixelHeight root:root];
  std::memcpy(output.pixels,input.pixels,size_t(input.pixelWidth)*input.pixelHeight*sizeof(uint32_t));
  output.orientation=input.orientation;return output;
}
HueviaRaster *load(NSString *path,NSString *root,int edge){
  NSString *key=smallPreviewKey(path,root,edge);
  HueviaRaster *cached=key?[smallPreviewCache() objectForKey:key]:nil;
  if(cached)return copySmallPreview(cached,root);
  CGImageSourceRef source=CGImageSourceCreateWithURL((__bridge CFURLRef)[NSURL fileURLWithPath:path],(__bridge CFDictionaryRef)@{(__bridge id)kCGImageSourceShouldCache:@NO});
  @try{
    HueviaRaster *decoded=decode(source,root,edge);
    if(key&&decoded.pixelWidth<=257&&decoded.pixelHeight<=257&&[key isEqual:smallPreviewKey(path,root,edge)]){
      [smallPreviewCache() setObject:decoded forKey:key cost:size_t(decoded.pixelWidth)*decoded.pixelHeight*sizeof(uint32_t)];
      return copySmallPreview(decoded,root);
    }
    return decoded;
  }@finally{if(source)CFRelease(source);}
}
HueviaRaster *scaled(HueviaRaster *input,int width,int height,NSString *root){
  if(input.pixelWidth==width&&input.pixelHeight==height)return input;
  HueviaRaster *output=[[HueviaRaster alloc] initWithWidth:width height:height root:root];CGContextRef context=[output newContext];CGContextSetInterpolationQuality(context,kCGInterpolationHigh);CGImageRef image=[input newImage];CGContextDrawImage(context,CGRectMake(0,0,width,height),image);CGImageRelease(image);CGContextRelease(context);output.orientation=input.orientation;return output;
}
HueviaRaster *analysis(HueviaRaster *input,NSString *root){double scale=std::min(1.0,320.0/std::max(input.pixelWidth,input.pixelHeight));return scaled(input,std::max(1,int(std::lround(input.pixelWidth*scale))),std::max(1,int(std::lround(input.pixelHeight*scale))),root);}
IOSIntArray *pixels(HueviaRaster *input){IOSIntArray *array=[IOSIntArray arrayWithLength:input.pixelWidth*input.pixelHeight];[input readWithIntArray:array withInt:0 withInt:input.pixelHeight];return array;}
HueviaRaster *compose(HueviaRaster *input,CcHueviaNcpPhotoGeometry *geometry,NSString *root,HueviaTask *task){
  if([geometry isNeutral]&&input.orientation==1)return input;
  CcHueviaNcpPhotoGeometry_Plan *plan=[geometry planWithInt:input.pixelWidth withInt:input.pixelHeight withInt:input.orientation];
  HueviaRaster *output=[[HueviaRaster alloc] initWithWidth:plan->width_ height:plan->height_ root:root];
  double a=plan->a_,b=plan->b_,c=plan->c_,d=plan->d_,e=plan->e_,f=plan->f_,g=plan->g_,h=plan->h_;
  for(int y=0;y<output.pixelHeight;y++){if((y&15)==0)check(task);for(int x=0;x<output.pixelWidth;x++){
    double px=x+.5,py=y+.5,aa=a-px*g,bb=b-px*h,dd=d-py*g,ee=e-py*h,det=aa*ee-bb*dd;
    if(std::abs(det)<1e-12)continue;double sx=(ee*(px-c)-bb*(py-f))/det-.5,sy=(-dd*(px-c)+aa*(py-f))/det-.5;
    if(sx<-.5||sy<-.5||sx>input.pixelWidth-.5||sy>input.pixelHeight-.5)continue;
    sx=std::clamp(sx,0.0,double(input.pixelWidth-1));sy=std::clamp(sy,0.0,double(input.pixelHeight-1));int ix=int(sx),iy=int(sy),nx=std::min(ix+1,input.pixelWidth-1),ny=std::min(iy+1,input.pixelHeight-1);double u=sx-ix,v=sy-iy;
    uint32_t q[4]={input.pixels[size_t(iy)*input.pixelWidth+ix],input.pixels[size_t(iy)*input.pixelWidth+nx],input.pixels[size_t(ny)*input.pixelWidth+ix],input.pixels[size_t(ny)*input.pixelWidth+nx]},result=0;
    for(int shift=0;shift<32;shift+=8){double value=((q[0]>>shift)&255)*(1-u)*(1-v)+((q[1]>>shift)&255)*u*(1-v)+((q[2]>>shift)&255)*(1-u)*v+((q[3]>>shift)&255)*u*v;result|=uint32_t(std::lround(value))<<shift;}
    output.pixels[size_t(y)*output.pixelWidth+x]=result;
  }}return output;
}
NSDictionary *captureData(NSDictionary *props){
  NSDictionary *tiff=props[(__bridge id)kCGImagePropertyTIFFDictionary]?:@{},*exif=props[(__bridge id)kCGImagePropertyExifDictionary]?:@{};NSMutableDictionary *data=[NSMutableDictionary dictionary];
  for(NSString *key in @[@"Make",@"Model"]){id value=tiff[key];if(value)data[key]=[value description];}
  for(NSString *key in @[@"FocalLength",@"FNumber",@"ExposureTime",@"PhotographicSensitivity",@"ISOSpeedRatings",@"DateTimeOriginal",@"DateTimeDigitized",@"LensModel"]){id value=exif[key];if([value isKindOfClass:NSArray.class])value=[value firstObject];if(value)data[key]=[value description];}
  return data;
}
NSDictionary *safeMetadata(NSDictionary *source,int width,int height,double quality){
  NSDictionary *originalExif=source[(__bridge id)kCGImagePropertyExifDictionary]?:@{},*originalTiff=source[(__bridge id)kCGImagePropertyTIFFDictionary]?:@{};
  NSMutableDictionary *exif=[NSMutableDictionary dictionary],*tiff=[NSMutableDictionary dictionary];
  for(NSString *key in @[@"DateTimeOriginal",@"DateTimeDigitized",@"SubsecTime",@"SubsecTimeOriginal",@"SubsecTimeDigitized",@"OffsetTime",@"OffsetTimeOriginal",@"OffsetTimeDigitized",@"LensMake",@"LensModel",@"ExposureTime",@"FNumber",@"ISOSpeedRatings",@"PhotographicSensitivity",@"ExposureProgram",@"ExposureBiasValue",@"MeteringMode",@"Flash",@"FocalLength",@"FocalLenIn35mmFilm",@"WhiteBalance"]){if(originalExif[key])exif[key]=originalExif[key];}
  for(NSString *key in @[@"Make",@"Model",@"DateTime"]){if(originalTiff[key])tiff[key]=originalTiff[key];}
  exif[(__bridge id)kCGImagePropertyExifPixelXDimension]=@(width);exif[(__bridge id)kCGImagePropertyExifPixelYDimension]=@(height);tiff[(__bridge id)kCGImagePropertyTIFFOrientation]=@1;
  return @{(__bridge id)kCGImagePropertyExifDictionary:exif,(__bridge id)kCGImagePropertyTIFFDictionary:tiff,(__bridge id)kCGImagePropertyOrientation:@1,(__bridge id)kCGImageDestinationLossyCompressionQuality:@(quality),(__bridge id)kCGImageDestinationEmbedThumbnail:@NO};
}
NSDictionary *exportGPS(NSDictionary *metadata){
  NSDictionary *gps=metadata[(id)kCGImagePropertyGPSDictionary];
  if(![gps isKindOfClass:NSDictionary.class])return nil;
  id latitude=gps[(id)kCGImagePropertyGPSLatitude],longitude=gps[(id)kCGImagePropertyGPSLongitude];
  if(![latitude isKindOfClass:NSNumber.class]||![longitude isKindOfClass:NSNumber.class])return nil;
  return std::abs([latitude doubleValue])<=90&&std::abs([longitude doubleValue])<=180?gps:nil;
}
NSDictionary *photoDetails(NSString *path,NSDictionary *metadata,BOOL raw){
  NSMutableDictionary *details=[NSMutableDictionary dictionary];
  NSDictionary *attributes=[NSFileManager.defaultManager attributesOfItemAtPath:path error:nil];
  if(attributes[NSFileSize])details[@"bytes"]=attributes[NSFileSize];
  NSDictionary *tiff=metadata[(__bridge id)kCGImagePropertyTIFFDictionary];
  NSDictionary *exif=metadata[(__bridge id)kCGImagePropertyExifDictionary];
  NSDictionary *textKeys=@{@"Make":@"make",@"Model":@"model",@"Artist":@"artist",@"Copyright":@"copyright"};
  for(NSString *key in textKeys){
    id value=tiff[key];
    if([value isKindOfClass:NSString.class]&&[value length])details[textKeys[key]]=value;
  }
  NSDictionary *captureText=@{@"DateTimeOriginal":@"capturedAt",@"OffsetTimeOriginal":@"timeZone",@"LensModel":@"lens"};
  for(NSString *key in captureText){
    id value=exif[key];
    if([value isKindOfClass:NSString.class]&&[value length])details[captureText[key]]=value;
  }
  NSDictionary *numbers=@{@"FNumber":@"aperture",@"ExposureTime":@"exposureSeconds",@"FocalLength":@"focalLength",
      @"FocalLenIn35mmFilm":@"equivalentFocalLength",@"ExposureBiasValue":@"exposureBias",
      @"ExposureProgram":@"exposureProgram",@"ExposureMode":@"exposureMode",@"MeteringMode":@"meteringMode",
      @"WhiteBalance":@"whiteBalance",@"Flash":@"flash",@"ColorSpace":@"exifColorSpace"};
  for(NSString *key in numbers){
    id value=exif[key];
    if([value isKindOfClass:NSNumber.class]&&std::isfinite([value doubleValue]))details[numbers[key]]=value;
  }
  id iso=exif[@"PhotographicSensitivity"]?:exif[@"ISOSpeedRatings"];
  if([iso isKindOfClass:NSArray.class])iso=[iso firstObject];
  if([iso isKindOfClass:NSNumber.class]&&std::isfinite([iso doubleValue]))details[@"iso"]=iso;
  id orientation=metadata[(__bridge id)kCGImagePropertyOrientation]?:tiff[@"Orientation"];
  if([orientation isKindOfClass:NSNumber.class])details[@"orientation"]=orientation;

  NSDictionary *gps=exportGPS(metadata);
  if(metadata)details[@"hasLocation"]=@(gps!=nil);
  if(gps){
    double latitude=[gps[@"Latitude"] doubleValue],longitude=[gps[@"Longitude"] doubleValue];
    if([gps[@"LatitudeRef"] isEqual:@"S"])latitude=-std::abs(latitude);
    if([gps[@"LongitudeRef"] isEqual:@"W"])longitude=-std::abs(longitude);
    details[@"latitude"]=@(latitude);details[@"longitude"]=@(longitude);
    id altitude=gps[@"Altitude"];
    if([altitude isKindOfClass:NSNumber.class]&&std::isfinite([altitude doubleValue])){
      double meters=[altitude doubleValue];
      details[@"altitude"]=@([gps[@"AltitudeRef"] intValue]==1?-std::abs(meters):meters);
    }
  }

  if(raw){
    HueviaRawInfo info;char error[1024]={};
    if(!HueviaRawInspect(path.fileSystemRepresentation,&info,error,sizeof(error))){
      details[@"width"]=@(info.width);details[@"height"]=@(info.height);details[@"bitDepth"]=@(info.bits);
      if(!details[@"orientation"])details[@"orientation"]=@(info.exifOrientation);
      if(!details[@"make"]&&info.make[0])details[@"make"]=[NSString stringWithUTF8String:info.make];
      if(!details[@"model"]&&info.model[0])details[@"model"]=[NSString stringWithUTF8String:info.model];
    }
  }else{
    NSNumber *width=metadata[(__bridge id)kCGImagePropertyPixelWidth],*height=metadata[(__bridge id)kCGImagePropertyPixelHeight];
    if(width.intValue>0&&height.intValue>0){details[@"width"]=width;details[@"height"]=height;}
    NSNumber *depth=metadata[(__bridge id)kCGImagePropertyDepth];
    if(depth.intValue>0&&depth.intValue<=64)details[@"bitDepth"]=depth;
    id profile=metadata[(__bridge id)kCGImagePropertyProfileName];
    if([profile isKindOfClass:NSString.class]&&[profile length])details[@"colorSpace"]=profile;
  }
  return details;
}
void encode(HueviaRaster *raster,NSString *path,BOOL png,NSDictionary *metadata){
  CGImageDestinationRef destination=CGImageDestinationCreateWithURL((__bridge CFURLRef)[NSURL fileURLWithPath:path],png?CFSTR("public.png"):CFSTR("public.jpeg"),1,NULL);if(!destination)fail(@"无法创建照片输出文件。");
  @try {CGImageRef image=[raster newImage];CGImageDestinationAddImage(destination,image,(__bridge CFDictionaryRef)metadata);CGImageRelease(image);if(!CGImageDestinationFinalize(destination))fail(@"照片编码失败。");}@finally{CFRelease(destination);}
}
NSString *hashFile(NSString *path,HueviaTask *task){
  CC_SHA256_CTX digest;CC_SHA256_Init(&digest);NSInputStream *input=[NSInputStream inputStreamWithFileAtPath:path];[input open];uint8_t buffer[65536];
  @try {while(true){check(task);NSInteger count=[input read:buffer maxLength:sizeof(buffer)];if(count<0)fail(@"无法校验照片原文件。");if(count==0)break;CC_SHA256_Update(&digest,buffer,CC_LONG(count));}}@finally{[input close];}
  uint8_t bytes[CC_SHA256_DIGEST_LENGTH];CC_SHA256_Final(bytes,&digest);NSMutableString *value=[NSMutableString string];for(uint8_t b:bytes)[value appendFormat:@"%02x",b];return value;
}
NSString *hashText(NSString *value){NSData *data=[value dataUsingEncoding:NSUTF8StringEncoding];uint8_t bytes[CC_SHA256_DIGEST_LENGTH];CC_SHA256(data.bytes,CC_LONG(data.length),bytes);NSMutableString *result=[NSMutableString string];for(uint8_t b:bytes)[result appendFormat:@"%02x",b];return result;}
int rawProgress(void *context,double value){HueviaTask *task=(__bridge HueviaTask *)context;[task acceptWithDouble:value*.3];return task.cancelled?1:0;}

// The AI bridge exchanges private files. Keep image bytes out of method-channel JSON.
constexpr NSUInteger aiByteLimit = 16 * 1024 * 1024;
bool aiHex(NSString *value,NSUInteger length){
  if(![value isKindOfClass:NSString.class]||value.length!=length)return false;
  return [value rangeOfCharacterFromSet:[NSCharacterSet characterSetWithCharactersInString:@"0123456789abcdef"].invertedSet].location==NSNotFound;
}
NSString *aiDirectory(NSString *root,NSString *name){
  NSString *path=[root stringByAppendingPathComponent:name];
  NSFileManager *files=NSFileManager.defaultManager;
  if(![files createDirectoryAtPath:path withIntermediateDirectories:YES attributes:nil error:nil]||
     ![[files attributesOfItemAtPath:path error:nil][NSFileType] isEqual:NSFileTypeDirectory]||
     ![path.stringByResolvingSymlinksInPath isEqual:path])fail(@"照片暂存目录不可用。");
  return path;
}
NSData *aiBytes(NSString *path){
  unsigned long long size=[[NSFileManager.defaultManager attributesOfItemAtPath:path error:nil] fileSize];
  if(size<12||size>aiByteLimit)fail(@"AI 图像无效或超过 16 MB。");
  NSData *data=[NSData dataWithContentsOfFile:path];
  if(data.length!=size)fail(@"照片读取不完整，请重试。");
  return data;
}
void aiDimensions(long long width,long long height){
  if(width<1||height<1||width>8192||height>8192||width*height>16777216)
    fail(@"生成图片尺寸无效或过大，请降低模型输出分辨率。");
}

// ImageIO may add APP1 on some OS versions even when given only an sRGB raster.
// Match the Dart preflight and keep the original JPEG scan and ICC bytes intact.
NSData *aiJpeg(NSData *image,bool strip){
  const auto *bytes=static_cast<const uint8_t *>(image.bytes);
  size_t n=image.length;
  if(n<12||n>aiByteLimit||bytes[0]!=0xff||bytes[1]!=0xd8||bytes[n-2]!=0xff||bytes[n-1]!=0xd9)
    fail(@"AI 照片编码不完整或超过 16 MB。");
  NSMutableData *clean=nil;
  size_t start=0;
  for(size_t pos=2;pos+3<n;){
    if(bytes[pos]!=0xff)break;
    uint8_t marker=bytes[pos+1];
    size_t size=(size_t(bytes[pos+2])<<8)|bytes[pos+3];
    if(size<2||pos+2+size>n-2)break;
    if(marker==0xda){
      if(!clean)return image;
      [clean appendBytes:bytes+start length:n-start];
      return clean;
    }
    if(marker==0xe1||marker==0xed||marker==0xfe){
      if(!strip)fail(@"AI 照片包含额外元数据，未保存。");
      if(!clean)clean=[NSMutableData dataWithCapacity:n];
      [clean appendBytes:bytes+start length:pos-start];
      start=pos+2+size;
    }
    pos+=2+size;
  }
  fail(@"AI 照片编码无效。");
  return nil;
}

HueviaRaster *aiDecode(NSData *data,NSString *root,HueviaTask *task){
  check(task);
  CGImageSourceRef input=CGImageSourceCreateWithData((__bridge CFDataRef)data,(__bridge CFDictionaryRef)@{(__bridge id)kCGImageSourceShouldCache:@NO});
  if(!input)fail(@"生成结果无法解码。");
  @try{
    NSString *type=(__bridge NSString *)CGImageSourceGetType(input);
    const auto *bytes=static_cast<const uint8_t *>(data.bytes);
    size_t n=data.length;
    bool complete=false;
    if([type isEqual:@"public.jpeg"])complete=bytes[n-2]==0xff&&bytes[n-1]==0xd9;
    else if([type isEqual:@"public.png"])complete=std::memcmp(bytes+n-8,"IEND\xae\x42\x60\x82",8)==0;
    else if([type isEqual:@"org.webmproject.webp"]||[type isEqual:@"public.webp"]){
      uint32_t declared=uint32_t(bytes[4])|(uint32_t(bytes[5])<<8)|(uint32_t(bytes[6])<<16)|(uint32_t(bytes[7])<<24);
      complete=declared==n-8;
    }else fail(@"请使用 JPEG、PNG 或 WebP 格式的生成结果。");
    if(!complete||CGImageSourceGetCount(input)!=1||CGImageSourceGetStatus(input)!=kCGImageStatusComplete)
      fail(@"不支持动图或不完整的生成结果。");
    NSDictionary *props=CFBridgingRelease(CGImageSourceCopyPropertiesAtIndex(input,0,NULL));
    aiDimensions([props[(__bridge id)kCGImagePropertyPixelWidth] longLongValue],[props[(__bridge id)kCGImagePropertyPixelHeight] longLongValue]);
    check(task);
    HueviaRaster *pixels=decode(input,root,0);
    if(CGImageSourceGetStatusAtIndex(input,0)!=kCGImageStatusComplete)fail(@"生成结果不完整，请重试。");
    check(task);
    return compose(pixels,CcHueviaNcpPhotoGeometry_get_NONE(),root,task);
  }@finally{CFRelease(input);}
}

NSData *aiEncode(HueviaRaster *image,double quality,HueviaTask *task){
  check(task);
  aiDimensions(image.pixelWidth,image.pixelHeight);
  // Flatten translucent generated images onto white, including transparent crop corners.
  CGContextRef context=[image newContext];
  CGContextSetBlendMode(context,kCGBlendModeDestinationOver);
  CGContextSetRGBFillColor(context,1,1,1,1);
  CGContextFillRect(context,CGRectMake(0,0,image.pixelWidth,image.pixelHeight));
  CGContextRelease(context);
  NSMutableData *bytes=[NSMutableData data];
  CGImageDestinationRef dest=CGImageDestinationCreateWithData((__bridge CFMutableDataRef)bytes,CFSTR("public.jpeg"),1,NULL);
  if(!dest)fail(@"无法创建 AI 照片。");
  @try{
    CGImageRef raster=[image newImage];
    NSDictionary *options=@{(__bridge id)kCGImageDestinationLossyCompressionQuality:@(quality),
                            (__bridge id)kCGImageDestinationEmbedThumbnail:@NO};
    CGImageDestinationAddImage(dest,raster,(__bridge CFDictionaryRef)options);
    CGImageRelease(raster);
    if(!CGImageDestinationFinalize(dest))fail(@"AI 照片编码失败。");
  }@finally{CFRelease(dest);}
  check(task);
  return aiJpeg(bytes,true);
}
}

@implementation HueviaImageValidator
- (void)validateWithByteArray:(IOSByteArray *)bytes {
  if(!bytes||bytes->size_<4||bytes->size_>8*1024*1024)fail(@"样片文件大小无效。");
  NSData *data=[NSData dataWithBytes:bytes->buffer_ length:bytes->size_];CGImageSourceRef source=CGImageSourceCreateWithData((__bridge CFDataRef)data,NULL);
  if(!source)fail(@"样片不是可解码的照片。");
  @try {NSDictionary *p=CFBridgingRelease(CGImageSourceCopyPropertiesAtIndex(source,0,NULL));validSize([p[(__bridge id)kCGImagePropertyPixelWidth] intValue],[p[(__bridge id)kCGImagePropertyPixelHeight] intValue],64000000);CGImageRef decoded=CGImageSourceCreateThumbnailAtIndex(source,0,(__bridge CFDictionaryRef)@{(__bridge id)kCGImageSourceCreateThumbnailFromImageAlways:@YES,(__bridge id)kCGImageSourceThumbnailMaxPixelSize:@1024});if(!decoded)fail(@"样片无法安全解码。");CGImageRelease(decoded);}@finally{CFRelease(source);}
}
@end

@interface HueviaExportSession : NSObject
@property(nonatomic,copy) NSString *identifier;
@property(nonatomic,copy) NSString *owner;
@property(nonatomic,copy) NSString *source;
@property(nonatomic,copy) NSString *folder;
@property(nonatomic,copy) NSString *jpeg;
@property(nonatomic,copy) NSString *reference;
@property(nonatomic,copy) NSString *model;
@property(nonatomic,copy) NSString *spec;
@property(nonatomic,strong) CcHueviaAlbumPhotoEditStore_Draft *draft;
@property(nonatomic,strong) HueviaRaster *before;
@property(nonatomic,strong) HueviaRaster *after;
@property(nonatomic,strong) NSDictionary *sourceAttributes;
@property(nonatomic,copy) NSString *rawSource;
@property(nonatomic,strong) NSDictionary *rawAttributes;
@property(nonatomic) BOOL snapshot;
@end
@implementation HueviaExportSession
@end

@interface HueviaMedia ()
- (HueviaRaster *)raw:(NSString *)path owner:(NSString *)owner settings:(CcHueviaNcpRawDevelopmentSettings *)controls reference:(CcHueviaSharedSharedRawReference_Reference *)reference task:(HueviaTask *)task status:(NSString **)status;
- (NSString *)cameraOriginalPath:(NSString *)path task:(HueviaTask *)task;
- (BOOL)cameraOriginalRegistered:(NSString *)sha task:(HueviaTask *)task;
- (void)applyReferenceRaw:(NSString *)link reference:(NSString *)reference working:(HueviaRaster *)working draft:(CcHueviaAlbumPhotoEditStore_Draft *)draft task:(HueviaTask *)task;
@end

@implementation HueviaMedia {
  CcHueviaSharedSharedRuntime *_runtime;
  NSString *_root;
  HueviaExportSession *_exportSession;
  CcHueviaSharedSharedDetailTiles *_detailTiles;
  NSMutableDictionary<NSString *,NSString *> *_verifiedSensorCaches;
}
- (instancetype)initWithRuntime:(CcHueviaSharedSharedRuntime *)runtime root:(NSString *)root {self=[super init];if(self){_runtime=runtime;_root=root;
  _detailTiles=[[CcHueviaSharedSharedDetailTiles alloc] initWithJavaIoFile:[runtime root]];
  NSString *previews=[root stringByAppendingPathComponent:@"previews"];
  NSArray<NSString *> *abandoned=[[previews stringByResolvingSymlinksInPath] isEqual:previews]?[NSFileManager.defaultManager contentsOfDirectoryAtPath:previews error:nil]:nil;
  for(NSString *name in abandoned){
    if([name hasPrefix:@"export-"]&&[[NSUUID alloc] initWithUUIDString:[name substringFromIndex:7]]){
      NSString *path=[previews stringByAppendingPathComponent:name];NSDictionary *a=[NSFileManager.defaultManager attributesOfItemAtPath:path error:nil];
      if(![a[NSFileType] isEqual:NSFileTypeSymbolicLink])[NSFileManager.defaultManager removeItemAtPath:path error:nil];
    }
  }
}return self;}
- (void)closeExportPreview {
  HueviaExportSession *session=_exportSession;_exportSession=nil;
  if(session)[NSFileManager.defaultManager removeItemAtPath:session.folder error:nil];
}
- (void)validateExportPreview:(HueviaExportSession *)session task:(HueviaTask *)task {
  [_runtime guardOwnerWithNSString:session.owner];
  [_runtime privateFileWithNSString:session.source];
  NSDictionary *now=[NSFileManager.defaultManager attributesOfItemAtPath:session.source error:nil];
  if(!now||![now[NSFileSize] isEqual:session.sourceAttributes[NSFileSize]]||![now[NSFileModificationDate] isEqual:session.sourceAttributes[NSFileModificationDate]])fail(@"原图已变化，请重新打开成品预览。");
  if(session.rawSource){NSDictionary *raw=[NSFileManager.defaultManager attributesOfItemAtPath:session.rawSource error:nil];if(!raw||![raw[NSFileSize] isEqual:session.rawAttributes[NSFileSize]]||![raw[NSFileModificationDate] isEqual:session.rawAttributes[NSFileModificationDate]])fail(@"RAW 原图已变化，请重新打开成品预览。");}check(task);
}
- (void)applyReferenceRaw:(NSString *)link reference:(NSString *)reference working:(HueviaRaster *)working draft:(CcHueviaAlbumPhotoEditStore_Draft *)draft task:(HueviaTask *)task {
  @synchronized(self){
  if(![CcHueviaSharedSharedReferenceRaw activeWithCcHueviaAlbumPhotoEditStore_Draft:draft])return;
  NSDictionary *record=[NSJSONSerialization JSONObjectWithData:[link dataUsingEncoding:NSUTF8StringEncoding] options:0 error:nil];
  NSString *source=record[@"raw"],*sha=record[@"rawSha"];
  if(![source isKindOfClass:NSString.class]||![sha isKindOfClass:NSString.class]||sha.length!=64)fail(@"RAW 原图关联无效。");
  [_runtime privateFileWithNSString:source];if(![hashFile(source,task) isEqual:sha])fail(@"RAW 原图校验失败。");
  NSString *directory=[_root stringByAppendingPathComponent:@"reference-raw-workspaces"];
  if(![[directory stringByResolvingSymlinksInPath] isEqual:directory]||![NSFileManager.defaultManager createDirectoryAtPath:directory withIntermediateDirectories:YES attributes:nil error:nil])fail(@"RAW 工作目录不可用。");
  NSString *cache=[directory stringByAppendingPathComponent:[sha stringByAppendingString:@"-v1.h16"]],*receipt=[directory stringByAppendingPathComponent:[sha stringByAppendingString:@"-v1.json"]];
  for(NSString *p in @[cache,receipt])if(![[p stringByResolvingSymlinksInPath] isEqual:p])fail(@"RAW 工作图路径无效。");
  NSDictionary *cached=nil,*receiptAttributes=[NSFileManager.defaultManager attributesOfItemAtPath:receipt error:nil];
  if([receiptAttributes[NSFileSize] unsignedLongLongValue]<8192){NSData *data=[NSData dataWithContentsOfFile:receipt];if(data)cached=[NSJSONSerialization JSONObjectWithData:data options:0 error:nil];}
  NSDictionary *attrs=[NSFileManager.defaultManager attributesOfItemAtPath:cache error:nil];NSString *signature=[NSString stringWithFormat:@"%@:%@:%@",attrs[NSFileSize],attrs[NSFileModificationDate],cached[@"sha256"]];
  if(!_verifiedSensorCaches)_verifiedSensorCaches=[NSMutableDictionary dictionary];
  BOOL valid=[cached[@"rawSha"] isEqual:sha]&&[cached[@"model"] isEqual:@"raw-camera-reference-v1"]&&attrs&&[attrs[NSFileSize] unsignedLongLongValue]<=480000072
    &&([_verifiedSensorCaches[cache] isEqual:signature]||[cached[@"sha256"] isEqual:hashFile(cache,task)]);
  if(!valid){
    HueviaRawInfo info;char error[1024];if(HueviaRawInspect(source.fileSystemRepresentation,&info,error,sizeof(error)))fail([NSString stringWithUTF8String:error]);
    NSDictionary *space=[NSFileManager.defaultManager attributesOfFileSystemForPath:directory error:nil];uint64_t needed=uint64_t(info.width)*info.height*8+64*1024*1024;
    if(space&&[space[NSFileSystemFreeSize] unsignedLongLongValue]<needed)fail(@"存储空间不足，无法建立高精度 RAW 工作图。");
    NSString *temp=[directory stringByAppendingPathComponent:[NSUUID.UUID.UUIDString stringByAppendingString:@".part"]];
    @try{
      if(HueviaRawReferencePrepare(source.fileSystemRepresentation,temp.fileSystemRepresentation,rawProgress,(__bridge void *)task,error,sizeof(error)))fail([NSString stringWithUTF8String:error]);
      check(task);if(![hashFile(source,task) isEqual:sha])fail(@"RAW 原图发生变化。");NSString *sum=hashFile(temp,task);
      [NSFileManager.defaultManager removeItemAtPath:cache error:nil];if(![NSFileManager.defaultManager moveItemAtPath:temp toPath:cache error:nil])fail(@"无法保存 RAW 工作图。");
      NSData *data=[json(@{@"model":@"raw-camera-reference-v1",@"rawSha":sha,@"sha256":sum}) dataUsingEncoding:NSUTF8StringEncoding];
      if(![data writeToFile:receipt options:NSDataWritingAtomic error:nil])fail(@"无法保存 RAW 工作图校验。");
      attrs=[NSFileManager.defaultManager attributesOfItemAtPath:cache error:nil];signature=[NSString stringWithFormat:@"%@:%@:%@",attrs[NSFileSize],attrs[NSFileModificationDate],sum];
    }@finally{[NSFileManager.defaultManager removeItemAtPath:temp error:nil];}
  }
  _verifiedSensorCaches[cache]=signature;if(_verifiedSensorCaches.count>8)[_verifiedSensorCaches removeObjectForKey:_verifiedSensorCaches.allKeys.firstObject];
  NSDictionary *props=properties(reference);int referenceWidth=[props[(__bridge id)kCGImagePropertyPixelWidth] intValue],referenceHeight=[props[(__bridge id)kCGImagePropertyPixelHeight] intValue];
  int divisor=1;while(std::max(referenceWidth,referenceHeight)/divisor>768)divisor*=2;
  HueviaRaster *calibration=load(reference,_root,std::max(referenceWidth,referenceHeight)/divisor);
  IOSIntArray *controls=[CcHueviaSharedSharedReferenceRaw controlsWithCcHueviaAlbumPhotoEditStore_Draft:draft];int values[7];for(int i=0;i<7;i++)values[i]=IOSIntArray_Get(controls,i);
  char error[1024];if(HueviaRawReferenceRender(cache.fileSystemRepresentation,calibration.pixels,calibration.pixelWidth,calibration.pixelHeight,working.pixels,working.pixelWidth,working.pixelHeight,referenceWidth,referenceHeight,values,rawProgress,(__bridge void *)task,error,sizeof(error)))fail([NSString stringWithUTF8String:error]);
  check(task);[_runtime validateSourceWithNSString:source withNSString:sha];
  [NSFileManager.defaultManager setAttributes:@{NSFileModificationDate:NSDate.date} ofItemAtPath:receipt error:nil];
  NSMutableArray<NSString *> *workspaces=[NSMutableArray array];uint64_t total=0;
  for(NSString *name in [NSFileManager.defaultManager contentsOfDirectoryAtPath:directory error:nil]){
    NSString *p=[directory stringByAppendingPathComponent:name];NSDictionary *a=[NSFileManager.defaultManager attributesOfItemAtPath:p error:nil];
    if(name.length==71&&[name hasSuffix:@"-v1.h16"]&&[a[NSFileType] isEqual:NSFileTypeRegular]&&[[p stringByResolvingSymlinksInPath] isEqual:p]){[workspaces addObject:p];total+=[a[NSFileSize] unsignedLongLongValue];}
  }
  [workspaces sortUsingComparator:^NSComparisonResult(NSString *a,NSString *b){NSDictionary *aa=[NSFileManager.defaultManager attributesOfItemAtPath:[[a stringByDeletingPathExtension] stringByAppendingPathExtension:@"json"] error:nil],*bb=[NSFileManager.defaultManager attributesOfItemAtPath:[[b stringByDeletingPathExtension] stringByAppendingPathExtension:@"json"] error:nil];return [(aa[NSFileModificationDate]?:NSDate.distantPast) compare:(bb[NSFileModificationDate]?:NSDate.distantPast)];}];
  NSUInteger count=workspaces.count;
  for(NSString *p in workspaces){if(total<=1024ULL*1024*1024&&count<=4)break;if([p isEqual:cache])continue;NSDictionary *a=[NSFileManager.defaultManager attributesOfItemAtPath:p error:nil];if([NSFileManager.defaultManager removeItemAtPath:p error:nil]){total-=[a[NSFileSize] unsignedLongLongValue];count--;NSString *meta=[[p stringByDeletingPathExtension] stringByAppendingPathExtension:@"json"];if([[meta stringByResolvingSymlinksInPath] isEqual:meta])[NSFileManager.defaultManager removeItemAtPath:meta error:nil];}}
  }
}
- (NSString *)exportFrame:(HueviaRaster *)source width:(int)width height:(int)height scale:(double)scale cx:(double)cx cy:(double)cy folder:(NSString *)folder task:(HueviaTask *)task {
  HueviaRaster *output=[[HueviaRaster alloc] initWithWidth:width height:height root:_root];
  // Exact one-source-pixel sampling at 100%; both modes use identical mapping.
  for(int y=0;y<height;y++){
    if((y&15)==0)check(task);
    int sy=(int)std::floor(cy+(y+.5-height/2.0)/scale);
    for(int x=0;x<width;x++){
      int sx=(int)std::floor(cx+(x+.5-width/2.0)/scale);
      output.pixels[y*width+x]=(sx>=0&&sy>=0&&sx<source.pixelWidth&&sy<source.pixelHeight)?source.pixels[sy*source.pixelWidth+sx]:0xff0a0908;
    }
  }
  NSString *path=[folder stringByAppendingPathComponent:[NSUUID.UUID.UUIDString stringByAppendingString:@".png"]];
  @try{encode(output,path,YES,@{});check(task);return path;}@catch(id error){[NSFileManager.defaultManager removeItemAtPath:path error:nil];@throw error;}
}
- (NSDictionary *)exportPreviewRequest:(NSString *)operation payload:(NSDictionary *)p task:(HueviaTask *)task {
  NSString *identifier=p[@"id"];if(![identifier isKindOfClass:NSString.class]||identifier.length>64)fail(@"成品预览标识无效。");
  HueviaExportSession *session=_exportSession;
  if([operation isEqual:@"media.exportPreviewClose"]){if([session.identifier isEqual:identifier])[self closeExportPreview];return @{};}
  if(!session||![session.identifier isEqual:identifier])fail(@"成品预览已失效，请重新打开。");
  [self validateExportPreview:session task:task];check(task);
  if([operation isEqual:@"media.exportPreviewCommit"]){
    if(session.snapshot)fail(@"此窗口仅预览，请返回导出设置后保存。");
    [_runtime validateSourceWithNSString:session.source withNSString:session.draft->sourceSha_];
    [CcHueviaSharedSharedReferenceRaw lookupWithJavaIoFile:[_runtime root] withNSString:session.draft->sourceSha_ withJavaUtilFunctionBooleanSupplier:task];
    NSDictionary *attributes=[NSFileManager.defaultManager attributesOfItemAtPath:session.jpeg error:nil];
    NSDictionary *metadata=@{@"path":session.jpeg,@"width":@(session.before.pixelWidth),@"height":@(session.before.pixelHeight),@"bytes":attributes[NSFileSize]?:@0,@"preview":@NO,@"model":session.model,@"exportSpec":session.spec};
    NSString *directory=[_root stringByAppendingPathComponent:@"exports"];
    if(![[directory stringByResolvingSymlinksInPath] isEqual:directory]||![NSFileManager.defaultManager createDirectoryAtPath:directory withIntermediateDirectories:YES attributes:nil error:nil])fail(@"成品输出目录不可用。");
    NSString *staged=[directory stringByAppendingPathComponent:[NSUUID.UUID.UUIDString stringByAppendingString:@".jpg"]],*expected=hashFile(session.jpeg,task),*saved=nil;
    @try{
      if(![NSFileManager.defaultManager copyItemAtPath:session.jpeg toPath:staged error:nil])fail(@"无法暂存确认的成品。");
      saved=[_runtime commitVersionWithNSString:session.source withNSString:session.owner withCcHueviaAlbumPhotoEditStore_Draft:session.draft withNSString:staged withNSString:json(metadata) withJavaUtilFunctionBooleanSupplier:task];
    }@finally{[NSFileManager.defaultManager removeItemAtPath:staged error:nil];}
    NSDictionary *receipt=[NSJSONSerialization JSONObjectWithData:[saved dataUsingEncoding:NSUTF8StringEncoding] options:0 error:nil];
    if(![expected isEqual:receipt[@"sha256"]])fail(@"已有同设置成品与本次预览不同，请先在成品版本中核对旧结果。");
    [_runtime markEditExportedWithNSString:session.owner withCcHueviaAlbumPhotoEditStore_Draft:session.draft];
    [self closeExportPreview];return [NSJSONSerialization JSONObjectWithData:[saved dataUsingEncoding:NSUTF8StringEncoding] options:0 error:nil];
  }
  if(![operation isEqual:@"media.exportPreviewFrame"])fail(@"未知的成品预览操作。");
  for(NSString *key in @[@"width",@"height",@"scale",@"cx",@"cy"]){id value=p[key];if(value&&(![value isKindOfClass:NSNumber.class]||CFGetTypeID((__bridge CFTypeRef)value)==CFBooleanGetTypeID()||!std::isfinite([value doubleValue])))fail(@"预览视口数据无效。");}
  int width=[p[@"width"] intValue],height=[p[@"height"] intValue];
  if(width<1||height<1||width>4096||height>4096||uint64_t(width)*height>12000000||[p[@"width"] doubleValue]!=width||[p[@"height"] doubleValue]!=height)fail(@"预览视口尺寸过大。");
  double fit=std::min(width/double(session.before.pixelWidth),height/double(session.before.pixelHeight));
  double scale=p[@"scale"]?[p[@"scale"] doubleValue]:fit,cx=p[@"cx"]?[p[@"cx"] doubleValue]:.5,cy=p[@"cy"]?[p[@"cy"] doubleValue]:.5;
  if(scale<std::min(fit,.00001)||scale>32||cx<0||cx>1||cy<0||cy>1)fail(@"预览视口数据超出范围。");
  NSString *before=nil,*jpeg=nil;
  @try{
    before=[self exportFrame:session.before width:width height:height scale:scale cx:cx*session.before.pixelWidth cy:cy*session.before.pixelHeight folder:session.folder task:task];
    jpeg=[self exportFrame:session.after width:width height:height scale:scale cx:cx*session.after.pixelWidth cy:cy*session.after.pixelHeight folder:session.folder task:task];
    [self validateExportPreview:session task:task];return @{@"before":before,@"jpeg":jpeg,@"width":@(width),@"height":@(height)};
  }@catch(id error){if(before)[NSFileManager.defaultManager removeItemAtPath:before error:nil];if(jpeg)[NSFileManager.defaultManager removeItemAtPath:jpeg error:nil];@throw error;}
}
- (BOOL)cameraOriginalRegistered:(NSString *)sha task:(HueviaTask *)task {
  check(task);if(![sha isKindOfClass:NSString.class]||sha.length!=64)return NO;
  NSString *marker=[[_root stringByAppendingPathComponent:@"camera-jpeg-index"] stringByAppendingPathComponent:[sha stringByAppendingString:@".txt"]];
  if(![[marker stringByResolvingSymlinksInPath] isEqual:marker])fail(@"机内效果记录路径无效。");
  NSDictionary *attrs=[NSFileManager.defaultManager attributesOfItemAtPath:marker error:nil];
  return [attrs[NSFileSize] unsignedLongLongValue]<128&&[[NSString stringWithContentsOfFile:marker encoding:NSUTF8StringEncoding error:nil] isEqual:@"camera-original-jpeg-v1"];
}
- (NSString *)cameraOriginalPath:(NSString *)path task:(HueviaTask *)task {
  NSString *sourceSha=hashFile(path,task),*directory=[_root stringByAppendingPathComponent:@"camera-originals"],*index=[_root stringByAppendingPathComponent:@"camera-jpeg-index"];
  for(NSString *folder in @[directory,index])if(![[folder stringByResolvingSymlinksInPath] isEqual:folder]||![NSFileManager.defaultManager createDirectoryAtPath:folder withIntermediateDirectories:YES attributes:nil error:nil])fail(@"机内效果缓存目录不可用。");
  NSString *target=[directory stringByAppendingPathComponent:[sourceSha stringByAppendingString:@"-v1.jpg"]],*receipt=[directory stringByAppendingPathComponent:[sourceSha stringByAppendingString:@"-v1.json"]];
  for(NSString *file in @[target,receipt])if(![[file stringByResolvingSymlinksInPath] isEqual:file])fail(@"机内效果缓存路径无效。");
  NSDictionary *record=nil;NSDictionary *attrs=[NSFileManager.defaultManager attributesOfItemAtPath:receipt error:nil];
  if([attrs[NSFileSize] unsignedLongLongValue]<=4096){NSData *data=[NSData dataWithContentsOfFile:receipt];if(data)record=[NSJSONSerialization JSONObjectWithData:data options:0 error:nil];}
  BOOL cached=NO;
  if([record isKindOfClass:NSDictionary.class]&&[record[@"sourceSha"] isEqual:sourceSha]&&[record[@"model"] isEqual:@"camera-original-jpeg-v1"]&&[NSFileManager.defaultManager fileExistsAtPath:target])
    cached=[record[@"jpegSha"] isEqual:hashFile(target,task)];
  if(!cached){
    HueviaRawInfo info;char error[1024];if(HueviaRawInspect(path.fileSystemRepresentation,&info,error,sizeof(error)))fail([NSString stringWithUTF8String:error]);
    uint8_t *jpeg=NULL;int length=0;if(HueviaRawEmbeddedJpeg(path.fileSystemRepresentation,&jpeg,&length)||!jpeg||length<4){if(jpeg)free(jpeg);fail(@"此 RAW 没有可用的内嵌机内 JPEG。可选择 RAW 重新显影。");}
    NSData *data=[NSData dataWithBytesNoCopy:jpeg length:length freeWhenDone:YES];CGImageSourceRef input=CGImageSourceCreateWithData((__bridge CFDataRef)data,NULL);
    if(!input)fail(@"内嵌机内 JPEG 无法解码。");NSDictionary *props=CFBridgingRelease(CGImageSourceCopyPropertiesAtIndex(input,0,NULL));CFRelease(input);
    [CcHueviaSharedSharedRawAppearance completeWithInt:info.width withInt:info.height withInt:[props[(__bridge id)kCGImagePropertyPixelWidth] intValue] withInt:[props[(__bridge id)kCGImagePropertyPixelHeight] intValue]];
    NSString *temporary=[directory stringByAppendingPathComponent:[NSUUID.UUID.UUIDString stringByAppendingString:@".part"]];
    @try{
      if(![data writeToFile:temporary options:NSDataWritingAtomic error:nil])fail(@"无法保留机内 JPEG。");
      int orientation=[props[(__bridge id)kCGImagePropertyOrientation] intValue];
      if((orientation<1||orientation>8)&&info.exifOrientation>=2&&info.exifOrientation<=8){
        NSString *adjusted=[directory stringByAppendingPathComponent:[NSUUID.UUID.UUIDString stringByAppendingString:@".part"]];
        @try{losslessCameraCopy(temporary,adjusted,@{(__bridge id)kCGImageDestinationMergeMetadata:@YES,(__bridge id)kCGImageDestinationOrientation:@(info.exifOrientation)},task);[NSFileManager.defaultManager removeItemAtPath:temporary error:nil];if(![NSFileManager.defaultManager moveItemAtPath:adjusted toPath:temporary error:nil])fail(@"无法保留机内方向。");}@finally{[NSFileManager.defaultManager removeItemAtPath:adjusted error:nil];}
      }
      check(task);if(![sourceSha isEqual:hashFile(path,task)])fail(@"RAW 原文件已变化。");
      [NSFileManager.defaultManager removeItemAtPath:target error:nil];if(![NSFileManager.defaultManager moveItemAtPath:temporary toPath:target error:nil])fail(@"无法保存机内 JPEG。");
      record=@{@"model":@"camera-original-jpeg-v1",@"sourceSha":sourceSha,@"jpegSha":hashFile(target,task)};
      if(![[NSJSONSerialization dataWithJSONObject:record options:0 error:nil] writeToFile:receipt options:NSDataWritingAtomic error:nil])fail(@"无法保存机内效果记录。");
    }@finally{[NSFileManager.defaultManager removeItemAtPath:temporary error:nil];}
  }
  NSString *marker=[index stringByAppendingPathComponent:[record[@"jpegSha"] stringByAppendingString:@".txt"]];
  if(![[marker stringByResolvingSymlinksInPath] isEqual:marker]||![@"camera-original-jpeg-v1" writeToFile:marker atomically:YES encoding:NSUTF8StringEncoding error:nil])fail(@"无法登记机内效果底图。");
  check(task);if(![sourceSha isEqual:hashFile(path,task)])fail(@"RAW 原文件已变化。");return target;
}
- (HueviaRaster *)raw:(NSString *)path owner:(NSString *)owner settings:(CcHueviaNcpRawDevelopmentSettings *)controls task:(HueviaTask *)task status:(NSString **)status {
  return [self raw:path owner:owner settings:controls reference:nil task:task status:status];
}
- (HueviaRaster *)raw:(NSString *)path owner:(NSString *)owner settings:(CcHueviaNcpRawDevelopmentSettings *)controls reference:(CcHueviaSharedSharedRawReference_Reference *)reference task:(HueviaTask *)task status:(NSString **)status {
  if(!controls){*status=@"CAMERA_ORIGINAL";return compose(load([self cameraOriginalPath:path task:task],_root,0),CcHueviaNcpPhotoGeometry_get_NONE(),_root,task);}
  NSData *scope=[owner dataUsingEncoding:NSUTF8StringEncoding];unsigned char digest[CC_SHA256_DIGEST_LENGTH];CC_SHA256(scope.bytes,CC_LONG(scope.length),digest);NSMutableString *scopeHash=[NSMutableString string];for(unsigned char b:digest)[scopeHash appendFormat:@"%02x",b];
  NSString *sourceHash=hashFile(path,task),*directory=[[_root stringByAppendingPathComponent:@"raw-development"] stringByAppendingPathComponent:scopeHash];
  if(reference)[reference verifySourceWithNSString:sourceHash];
  if(![NSFileManager.defaultManager createDirectoryAtPath:directory withIntermediateDirectories:YES attributes:nil error:nil])fail(@"无法创建 RAW 显影目录。");
  NSString *identity=hashText([NSString stringWithFormat:@"%@-%@-%s-raw-safe-highlights-ev-v3-camera-jpeg-monotone-tone-white-v3-%@",sourceHash,[controls identity],HueviaRawVersion(),reference?reference->sha256_:@"embedded"]),*cached=[directory stringByAppendingPathComponent:[identity stringByAppendingString:@".png"]],*receipt=[directory stringByAppendingPathComponent:[identity stringByAppendingString:@".json"]];
  if([NSFileManager.defaultManager fileExistsAtPath:cached]){@try{
    NSDictionary *attrs=[NSFileManager.defaultManager attributesOfItemAtPath:receipt error:nil];if([attrs[NSFileSize] unsignedLongLongValue]>4096)fail(@"RAW 缓存记录无效。");
    NSData *data=[NSData dataWithContentsOfFile:receipt];NSDictionary *record=data?[NSJSONSerialization JSONObjectWithData:data options:0 error:nil]:nil;
    if(![record isKindOfClass:NSDictionary.class]||![record[@"identity"] isEqual:identity]||![record[@"sha256"] isEqual:hashFile(cached,task)]||![record[@"status"] isKindOfClass:NSString.class])fail(@"RAW 缓存校验失败。");
    HueviaRaster *r=load(cached,_root,0);if(![sourceHash isEqual:hashFile(path,task)])fail(@"RAW 原图发生变化。");if(reference)[reference verifyWithJavaUtilFunctionBooleanSupplier:task];*status=record[@"status"];return r;
  }@catch(JavaIoInterruptedIOException *cancelled){@throw cancelled;}@catch(id invalid){[NSFileManager.defaultManager removeItemAtPath:cached error:nil];[NSFileManager.defaultManager removeItemAtPath:receipt error:nil];}}
  HueviaRawInfo info;char error[1024];if(HueviaRawInspect(path.fileSystemRepresentation,&info,error,sizeof(error)))fail([NSString stringWithUTF8String:error]);
  HueviaRaster *raster=[[HueviaRaster alloc] initWithWidth:info.width height:info.height root:_root];HueviaRawSettings settings={[controls->whiteBalance_ ordinal],controls->temperatureKelvin_,controls->tint_,controls->exposureTenths_,controls->highlightMode_,controls->demosaicQuality_};
  if(HueviaRawDevelop(path.fileSystemRepresentation,&settings,raster.pixels,raster.pixelWidth,raster.pixelHeight,rawProgress,(__bridge void *)task,error,sizeof(error)))fail([NSString stringWithUTF8String:error]);
  check(task);*status=[controls->colorMode_ ordinal]==0?@"NO_REFERENCE":@"NEUTRAL";uint8_t *jpeg=NULL;int length=0;
  if([controls->colorMode_ ordinal]==0){
    CGImageSourceRef source=NULL;
    if(reference)source=CGImageSourceCreateWithURL((__bridge CFURLRef)[NSURL fileURLWithPath:[reference->file_ getPath]],NULL);
    else if(HueviaRawEmbeddedJpeg(path.fileSystemRepresentation,&jpeg,&length)==0){NSData *data=[NSData dataWithBytesNoCopy:jpeg length:length freeWhenDone:YES];source=CGImageSourceCreateWithData((__bridge CFDataRef)data,NULL);}
    if(source){@try{
      HueviaRaster *base=raster;
      if(settings.whiteBalance!=0||settings.kelvin!=5500||settings.tint!=0||settings.exposureTenths!=0||settings.highlights!=2||settings.quality!=3){
        base=[[HueviaRaster alloc] initWithWidth:info.width height:info.height root:_root];HueviaRawSettings neutralSettings={0,5500,0,0,2,3};
        if(HueviaRawDevelop(path.fileSystemRepresentation,&neutralSettings,base.pixels,base.pixelWidth,base.pixelHeight,rawProgress,(__bridge void *)task,error,sizeof(error)))fail([NSString stringWithUTF8String:error]);
      }
      HueviaRaster *jpegAnalysis=analysis(compose(decode(source,_root,640),CcHueviaNcpPhotoGeometry_get_NONE(),_root,task),_root),*neutral=analysis(base,_root);base=nil;
      CcHueviaNcpRawJpegColorMatch_Fit *fit=[CcHueviaNcpRawJpegColorMatch fitWithIntArray:pixels(neutral) withInt:neutral.pixelWidth withInt:neutral.pixelHeight withIntArray:pixels(jpegAnalysis) withInt:jpegAnalysis.pixelWidth withInt:jpegAnalysis.pixelHeight withJavaUtilFunctionBooleanSupplier:task];
      *status=reference?(fit->accepted_?@"EXTERNAL_MATCHED":[@"EXTERNAL_" stringByAppendingString:fit->reason_]):fit->reason_;
      if(fit->accepted_){for(int y=0;y<raster.pixelHeight;y++){if((y&31)==0)check(task);for(int x=0;x<raster.pixelWidth;x++){size_t i=size_t(y)*raster.pixelWidth+x;raster.pixels[i]=uint32_t([fit applyArgbWithInt:int32_t(raster.pixels[i])]);}}}
    }@catch(JavaIoInterruptedIOException *cancelled){@throw cancelled;}@catch(id unusable){*status=reference?@"EXTERNAL_UNRELIABLE_FIT":@"UNRELIABLE_FIT";}@finally{CFRelease(source);}}
    else if(reference)fail(@"JPEG 参考无法解码，请重新选择。");
  }
  check(task);if(![sourceHash isEqualToString:hashFile(path,task)])fail(@"RAW 原文件发生变化，未保存结果。");
  if(reference)[reference verifyWithJavaUtilFunctionBooleanSupplier:task];
  NSString *temporary=[directory stringByAppendingPathComponent:[NSUUID.UUID.UUIDString stringByAppendingString:@".part"]];
  @try{encode(raster,temporary,YES,@{});check(task);NSString *sha=hashFile(temporary,task);if(![NSFileManager.defaultManager moveItemAtPath:temporary toPath:cached error:nil])fail(@"无法保存 RAW 显影结果。");NSData *record=[NSJSONSerialization dataWithJSONObject:@{@"identity":identity,@"sha256":sha,@"status":*status} options:0 error:nil];if(![record writeToFile:receipt options:NSDataWritingAtomic error:nil])fail(@"无法保存 RAW 缓存校验记录。");}@finally{[NSFileManager.defaultManager removeItemAtPath:temporary error:nil];}
  return raster;
}
- (NSDictionary *)detailTile:(NSDictionary *)p task:(HueviaTask *)task {
  NSString *owner=p[@"owner"]?:@"";
  for(NSString *key in @[@"path",@"detailToken",@"expectedSourceSha"])if(![p[key] isKindOfClass:NSString.class])fail(@"完整细节图身份无效。");
  if(![owner isKindOfClass:NSString.class]||owner.length>64)fail(@"编辑账号数据无效。");[_runtime guardOwnerWithNSString:owner];
  CcHueviaSharedSharedDetailTiles_Entry *entry=[_detailTiles checkedWithNSString:p[@"detailToken"] withNSString:owner withNSString:p[@"path"] withNSString:p[@"expectedSourceSha"] withJavaUtilFunctionBooleanSupplier:task];
  NSDictionary *region=p[@"region"];
  if(![region isKindOfClass:NSDictionary.class])fail(@"细节可见区域无效。");
  for(NSString *key in @[@"left",@"top",@"right",@"bottom"])if(![region[key] isKindOfClass:NSNumber.class])fail(@"细节可见区域无效。");
  if(p[@"maxEdge"]&&![p[@"maxEdge"] isKindOfClass:NSNumber.class])fail(@"细节读取尺寸无效。");
  NSDictionary *info=properties(entry->path_);int rawWidth=[info[(__bridge id)kCGImagePropertyPixelWidth] intValue],rawHeight=[info[(__bridge id)kCGImagePropertyPixelHeight] intValue],orientation=[CcHueviaSharedSharedDetailTiles normalizedOrientationWithInt:[info[(__bridge id)kCGImagePropertyOrientation] intValue]];
  CcHueviaSharedSharedDetailTiles_Plan *plan=[[CcHueviaSharedSharedDetailTiles_Plan alloc] initWithInt:rawWidth withInt:rawHeight withInt:orientation withDouble:[region[@"left"] doubleValue] withDouble:[region[@"top"] doubleValue] withDouble:[region[@"right"] doubleValue] withDouble:[region[@"bottom"] doubleValue] withInt:p[@"maxEdge"]?[p[@"maxEdge"] intValue]:1536];
  if(plan->sourceWidth_!=entry->width_||plan->sourceHeight_!=entry->height_)fail(@"完整细节图尺寸已变化。");
  NSString *directory=[_root stringByAppendingPathComponent:@"previews"],*name=NSUUID.UUID.UUIDString,*temporary=[directory stringByAppendingPathComponent:[name stringByAppendingString:@".part"]],*target=[directory stringByAppendingPathComponent:[name stringByAppendingString:@".jpg"]];
  CIContext *context=nil;CGImageRef output=NULL;CGImageDestinationRef destination=NULL;CGColorSpaceRef space=CGColorSpaceCreateWithName(kCGColorSpaceSRGB);BOOL complete=NO;
  @try {
    check(task);
    // URL-backed CIImage stays lazy: crop precedes rasterization. Flutter only
    // receives this bounded tile, never a decoded full-resolution editing plane.
    CIImage *image=[CIImage imageWithContentsOfURL:[NSURL fileURLWithPath:entry->path_] options:@{kCIImageApplyOrientationProperty:@NO}];
    if(!image)fail(@"无法读取照片可见细节。");image=[image imageByApplyingOrientation:orientation];
    image=[image imageByApplyingTransform:CGAffineTransformMakeTranslation(-image.extent.origin.x,-image.extent.origin.y)];
    CGRect crop=CGRectMake(plan->left_,plan->sourceHeight_-plan->bottom_,plan->right_-plan->left_,plan->bottom_-plan->top_);
    image=[[image imageByCroppingToRect:crop] imageByApplyingTransform:CGAffineTransformMakeTranslation(-crop.origin.x,-crop.origin.y)];
    image=[image imageByApplyingTransform:CGAffineTransformMakeScale(double(plan->width_)/crop.size.width,double(plan->height_)/crop.size.height)];
    context=[CIContext contextWithOptions:@{kCIContextCacheIntermediates:@NO,kCIContextWorkingColorSpace:(__bridge id)space,kCIContextOutputColorSpace:(__bridge id)space}];
    output=[context createCGImage:image fromRect:CGRectMake(0,0,plan->width_,plan->height_) format:kCIFormatRGBA8 colorSpace:space];
    if(!output)fail(@"无法读取照片可见细节。");check(task);
    destination=CGImageDestinationCreateWithURL((__bridge CFURLRef)[NSURL fileURLWithPath:temporary],CFSTR("public.jpeg"),1,NULL);
    if(!destination)fail(@"无法保存可见细节。");
    CGImageDestinationAddImage(destination,output,(__bridge CFDictionaryRef)@{(__bridge id)kCGImageDestinationLossyCompressionQuality:@.98,(__bridge id)kCGImagePropertyOrientation:@1});
    if(!CGImageDestinationFinalize(destination))fail(@"无法保存可见细节。");
    [_detailTiles verifyWithCcHueviaSharedSharedDetailTiles_Entry:entry withJavaUtilFunctionBooleanSupplier:task];[_runtime guardOwnerWithNSString:owner];check(task);
    if(![NSFileManager.defaultManager moveItemAtPath:temporary toPath:target error:nil])fail(@"无法保存可见细节。");
    [task acceptWithDouble:1];[_runtime guardOwnerWithNSString:owner];check(task);
    NSDictionary *actual=[NSJSONSerialization JSONObjectWithData:[[plan regionJson] dataUsingEncoding:NSUTF8StringEncoding] options:0 error:nil];
    NSDictionary *result=@{@"path":target,@"width":@(plan->width_),@"height":@(plan->height_),@"sourceWidth":@(plan->sourceWidth_),@"sourceHeight":@(plan->sourceHeight_),@"region":actual,@"sourceSha":entry->sourceSha_,@"detailToken":entry->token_,@"temporary":@YES,@"decodedWidth":@(CGImageGetWidth(output)),@"decodedHeight":@(CGImageGetHeight(output)),@"decodedBytes":@(CGImageGetBytesPerRow(output)*CGImageGetHeight(output))};complete=YES;return result;
  }@finally{
    if(destination)CFRelease(destination);if(output)CGImageRelease(output);CGColorSpaceRelease(space);[context clearCaches];
    [NSFileManager.defaultManager removeItemAtPath:temporary error:nil];if(!complete)[NSFileManager.defaultManager removeItemAtPath:target error:nil];
  }
}

// Use the same read-only snapshot, geometry, border and reference RAW pipeline as the editor.
- (NSDictionary *)aiRequest:(NSString *)operation payload:(NSDictionary *)p path:(NSString *)path task:(HueviaTask *)task {
  NSString *owner=p[@"owner"],*expected=p[@"expectedSourceSha"],*token=p[@"token"];
  if(![owner isKindOfClass:NSString.class]||owner.length>64||!aiHex(expected,64)||!aiHex(token,32))
    fail(@"照片校验信息缺失，请重新打开照片。");
  check(task);
  [_runtime guardOwnerWithNSString:owner];
  [_runtime validateSourceWithNSString:path withNSString:expected];
  NSString *base=[aiDirectory(_root,@"previews") stringByAppendingPathComponent:[@"ai-" stringByAppendingString:token]];
  NSString *target=[base stringByAppendingPathExtension:@"jpg"];
  BOOL render=[operation isEqual:@"media.aiRender"];
  BOOL save=[operation isEqual:@"media.aiSave"];
  CcHueviaAlbumPhotoEditStore_Draft *frozen=nil;
  if(render||save){
    if(![p[@"recipe"] isKindOfClass:NSDictionary.class])fail(@"编辑设置无效。");
    frozen=[_runtime reviewViewWithNSString:path withNSString:owner withNSString:json(p[@"recipe"])];
    if(![frozen->sourceSha_ isEqual:expected])fail(@"原图已变化，请重新打开。");
  }
  if(save){
    NSString *digest=p[@"generatedSha"];
    if(!aiHex(digest,64))fail(@"生成结果校验信息缺失。");
    NSString *preview=[[_runtime privateFileWithNSString:target] getPath];
    NSData *data=aiJpeg(aiBytes(preview),false);
    check(task);
    NSString *name=[NSUUID.UUID.UUIDString stringByAppendingPathExtension:@"jpg"];
    NSString *exportPath=[aiDirectory(_root,@"exports") stringByAppendingPathComponent:name];
    if(![data writeToFile:exportPath options:NSDataWritingWithoutOverwriting error:nil])fail(@"无法暂存 AI 成品。");
    @try{
      if(![hashFile(exportPath,task) isEqual:digest])fail(@"生成结果已变化，请重新生成。");
      NSDictionary *props=properties(exportPath);
      long long width=[props[(__bridge id)kCGImagePropertyPixelWidth] longLongValue];
      long long height=[props[(__bridge id)kCGImagePropertyPixelHeight] longLongValue];
      aiDimensions(width,height);
      NSDictionary *details=@{@"width":@(width),@"height":@(height),@"sha256":digest,
                              @"model":[@"ai-image-v1:" stringByAppendingString:digest],
                              @"exportSpec":[NSString stringWithFormat:@"ai-jpeg-v1:%lldx%lld:q95:no-exif",width,height]};
      check(task);
      // commitVersion rechecks owner and source SHA. The original draft remains untouched.
      NSString *saved=[_runtime commitVersionWithNSString:path withNSString:owner withCcHueviaAlbumPhotoEditStore_Draft:frozen
          withNSString:exportPath withNSString:json(details) withJavaUtilFunctionBooleanSupplier:task];
      return [NSJSONSerialization JSONObjectWithData:[saved dataUsingEncoding:NSUTF8StringEncoding] options:0 error:nil];
    }@finally{[NSFileManager.defaultManager removeItemAtPath:exportPath error:nil];}
  }

  HueviaRaster *working=nil;
  if(render){
    NSNumber *value=p[@"maxEdge"];
    if(![value isKindOfClass:NSNumber.class]||(![value isEqual:@1280]&&![value isEqual:@2048]))fail(@"不支持的 AI 预览尺寸。");
    int edge=value.intValue;
    NSString *source=isRaw(path)?[self cameraOriginalPath:path task:task]:path;
    working=load(source,_root,edge);
    check(task);
    id<CcHueviaNcpPresetPreviewProfile> profile=[frozen profile];
    NSString *link=[CcHueviaSharedSharedReferenceRaw lookupWithJavaIoFile:[_runtime root] withNSString:expected withJavaUtilFunctionBooleanSupplier:task];
    if(link.length){
      [self applyReferenceRaw:link reference:path working:working draft:frozen task:task];
      profile=[[CcHueviaSharedSharedReferenceRaw remainingWithCcHueviaAlbumPhotoEditStore_Draft:frozen] profile];
    }
    [profile renderPixelsWithCcHueviaNcpSpatialPreviewFilter_Pixels:working withJavaUtilFunctionBooleanSupplier:task withJavaUtilFunctionDoubleConsumer:task];
    check(task);
    working=compose(working,frozen->geometry_,_root,task);
    working=[HueviaFrames apply:working border:frozen->border_ capture:[[CcHueviaSharedSharedCaptureInfo alloc] initWithNSString:json(captureData(properties(source)))] root:_root task:task];
    double ratio=std::min(1.0,double(edge)/std::max(working.pixelWidth,working.pixelHeight));
    working=scaled(working,std::max(1,int(std::lround(working.pixelWidth*ratio))),std::max(1,int(std::lround(working.pixelHeight*ratio))),_root);
  }else{
    NSString *input=[[_runtime privateFileWithNSString:[base stringByAppendingPathExtension:@"input"]] getPath];
    working=aiDecode(aiBytes(input),_root,task);
  }
  NSData *bytes=aiEncode(working,render?0.90:0.95,task);
  // Keep the same pixel dimensions. Only oversized upload references get
  // the lower quality setting, never the returned image or photo exports.
  if(render && [p[@"maxEdge"] intValue]==2048 && bytes.length>1536*1024){
    check(task);
    bytes=aiEncode(working,0.86,task);
  }
  if(![bytes writeToFile:target options:NSDataWritingWithoutOverwriting error:nil])fail(@"无法创建 AI 预览，请重试。");
  BOOL complete=NO;
  @try{
    NSString *digest=hashFile(target,task);
    [_runtime guardOwnerWithNSString:owner];
    [_runtime validateSourceWithNSString:path withNSString:expected];
    check(task);
    NSDictionary *result=@{@"path":target,@"width":@(working.pixelWidth),@"height":@(working.pixelHeight),
                           @"bytes":@(bytes.length),@"sourceSha":expected,@"sha256":digest};
    complete=YES;
    return result;
  }@finally{if(!complete)[NSFileManager.defaultManager removeItemAtPath:target error:nil];}
}

- (NSDictionary *)request:(NSString *)operation payload:(NSString *)payload task:(HueviaTask *)task {
  NSDictionary *p=[NSJSONSerialization JSONObjectWithData:[payload dataUsingEncoding:NSUTF8StringEncoding] options:0 error:nil];if(![p isKindOfClass:NSDictionary.class])fail(@"照片请求数据无效。");
  if([operation isEqualToString:@"media.detailTile"])return [self detailTile:p task:task];
  if([operation hasPrefix:@"media.exportPreview"]&&![operation isEqual:@"media.exportPreview"])return [self exportPreviewRequest:operation payload:p task:task];
  NSString *templateDirectory=[_root stringByAppendingPathComponent:@"preview-template"],*customTemplate=[templateDirectory stringByAppendingPathComponent:@"custom.jpg"];
  if([operation hasPrefix:@"media.template"]||[operation isEqualToString:@"media.showcase"]){
    // A fresh install has no template directory. Resolving its absent leaf can
    // preserve /var while resolving the existing parent returns /private/var.
    // Inspect the two fixed children instead of comparing those path aliases.
    NSFileManager *files=NSFileManager.defaultManager;
    for(NSString *candidate in @[templateDirectory,customTemplate]){
      NSDictionary *attributes=[files attributesOfItemAtPath:candidate error:nil];
      NSString *type=attributes[NSFileType];
      if(type&&![type isEqual:(candidate==templateDirectory?NSFileTypeDirectory:NSFileTypeRegular)])fail(@"模板目录不可用。");
    }
  }
  if([operation hasPrefix:@"media.template"]){
    if([operation isEqualToString:@"media.templateSet"]){
      NSString *source=[[_runtime privateFileWithNSString:p[@"path"]] getPath];unsigned long long size=[[NSFileManager.defaultManager attributesOfItemAtPath:source error:nil] fileSize];
      if(size<4||size>20*1024*1024||isRaw(source))fail(@"请选择 20MB 以内的普通照片作为模板。");
      if(![NSFileManager.defaultManager createDirectoryAtPath:templateDirectory withIntermediateDirectories:YES attributes:nil error:nil])fail(@"无法创建模板目录。");
      NSString *temporary=[templateDirectory stringByAppendingPathComponent:[NSUUID.UUID.UUIDString stringByAppendingString:@".part"]];
      @try{HueviaRaster *image=compose(load(source,_root,960),CcHueviaNcpPhotoGeometry_get_NONE(),_root,task);
        // The original Android template normalizes EXIF and composites alpha
        // onto white before encoding the private JPEG.
        for(size_t i=0,n=size_t(image.pixelWidth)*image.pixelHeight;i<n;i++){uint32_t v=image.pixels[i],white=255-(v>>24);image.pixels[i]=0xff000000U|std::min(255U,((v>>16)&255)+white)<<16|std::min(255U,((v>>8)&255)+white)<<8|std::min(255U,(v&255)+white);}
        check(task);encode(image,temporary,NO,@{(__bridge id)kCGImageDestinationLossyCompressionQuality:@.95});check(task);
        NSData *bytes=[NSData dataWithContentsOfFile:temporary options:NSDataReadingMappedIfSafe error:nil];if(!bytes||bytes.length>8*1024*1024||![bytes writeToFile:customTemplate options:NSDataWritingAtomic error:nil])fail(@"模板未能保存，原模板仍可使用。");
      }@finally{[NSFileManager.defaultManager removeItemAtPath:temporary error:nil];}
    }else if([operation isEqualToString:@"media.templateReset"]){
      if([NSFileManager.defaultManager fileExistsAtPath:customTemplate]&&![NSFileManager.defaultManager removeItemAtPath:customTemplate error:nil])fail(@"无法恢复内置样片，原模板仍可使用。");
    }else if([operation isEqualToString:@"media.templateSource"]){
      int index=p[@"index"]?[p[@"index"] intValue]:0;BOOL custom=[NSFileManager.defaultManager fileExistsAtPath:customTemplate];
      NSArray *names=@[@"portrait-smile",@"portrait-man",@"alpine-lake",@"sunlit-forest",@"city-skyline",@"neon-street",@"coastal-water",@"pink-tulips",@"breakfast",@"rainy-tokyo"];
      NSArray *labels=@[@"微笑人像",@"男士人像",@"高山湖泊",@"阳光森林",@"城市天际线",@"霓虹街道",@"海岸浪花",@"粉色郁金香",@"早餐静物",@"雨夜街头"];
      if(index<0||index>=(custom?1:10))fail(@"模板样片索引无效。");
      if(custom)return @{@"path":customTemplate,@"label":@"自选模板",@"credit":@""};
      NSURL *url=[NSBundle.mainBundle URLForResource:@"HueviaNativeAssets" withExtension:@"bundle"]?:[[NSBundle bundleForClass:HueviaMedia.class] URLForResource:@"HueviaNativeAssets" withExtension:@"bundle"];NSURL *image=[[NSBundle bundleWithURL:url] URLForResource:names[index] withExtension:@"jpg"];if(!image)fail(@"摄影样片尚未安装。");
      return @{@"path":image.path,@"label":labels[index],@"credit":@"Pexels · 内置摄影样片"};
    }else if(![operation isEqualToString:@"media.templateInfo"])fail(@"未知的模板操作。");
    BOOL custom=[NSFileManager.defaultManager fileExistsAtPath:customTemplate];return @{@"custom":@(custom),@"count":custom?@1:@10,@"version":custom?hashFile(customTemplate,task):@"photography-v1"};
  }
  if([operation isEqualToString:@"media.showcase"]){
    NSString *owner=p[@"owner"]?:@"",*presetID=p[@"id"],*category=p[@"category"]?:@"";
    if(![owner isKindOfClass:NSString.class]||![presetID isKindOfClass:NSString.class]||![category isKindOfClass:NSString.class])fail(@"预设预览数据无效。");
    [_runtime guardOwnerWithNSString:owner];IOSByteArray *bytes=[_runtime showcasePresetWithNSString:presetID withNSString:p[@"preset"]?json(p[@"preset"]):@""];
    if(presetID.length!=64||bytes.length==0)fail(@"请选择预设。");
    NSArray<NSString *> *names=@[@"portrait-smile",@"portrait-man",@"alpine-lake",@"sunlit-forest",@"city-skyline",@"neon-street",@"coastal-water",@"pink-tulips",@"breakfast",@"rainy-tokyo"];
    NSArray<NSNumber *> *pool=@[@0,@1,@2,@3,@4,@5,@6,@7,@8,@9];NSString *tag=[[category stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet] lowercaseString];
    if([@[@"人像",@"portrait"] containsObject:tag])pool=@[@0,@1];else if([@[@"风景",@"landscape"] containsObject:tag])pool=@[@2,@3,@6];else if([@[@"夜景",@"night"] containsObject:tag])pool=@[@5,@9];else if([@[@"日常",@"daily"] containsObject:tag])pool=@[@0,@4,@6,@7,@8];
    unsigned long long seed=0;[[NSScanner scannerWithString:[presetID substringToIndex:8]] scanHexLongLong:&seed];NSString *scene=names[pool[seed%pool.count].unsignedIntegerValue];
    NSURL *bundleURL=[NSBundle.mainBundle URLForResource:@"HueviaNativeAssets" withExtension:@"bundle"]?:[[NSBundle bundleForClass:HueviaMedia.class] URLForResource:@"HueviaNativeAssets" withExtension:@"bundle"];
    NSBundle *bundle=bundleURL?[NSBundle bundleWithURL:bundleURL]:nil;NSURL *imageURL=[bundle URLForResource:scene withExtension:@"jpg"];
    BOOL custom=[NSFileManager.defaultManager fileExistsAtPath:customTemplate];if(custom){imageURL=[NSURL fileURLWithPath:customTemplate];scene=[@"custom-" stringByAppendingString:hashFile(customTemplate,task)];}
    if(!imageURL)fail(@"摄影样片尚未安装。");
    id<CcHueviaNcpPresetPreviewProfile> profile=[CcHueviaNcpPresetPreviewProfiles fromPresetWithByteArray:bytes];
    NSString *directory=[_root stringByAppendingPathComponent:@"preset-previews"];if(![NSFileManager.defaultManager createDirectoryAtPath:directory withIntermediateDirectories:YES attributes:nil error:nil])fail(@"无法创建预设预览目录。");
    NSString *model=[[profile modelVersion] stringByReplacingOccurrencesOfString:@"[^a-zA-Z0-9_-]" withString:@"_" options:NSRegularExpressionSearch range:NSMakeRange(0,[[profile modelVersion] length])];
    BOOL original=[p[@"original"] boolValue];int edge=p[@"edge"]?[p[@"edge"] intValue]:480;if(edge!=480&&edge!=960)fail(@"预览尺寸无效。");
    NSString *cacheKey=hashText([NSString stringWithFormat:@"showcase-v2:%@:%@:%@:%d:%d",presetID,scene,model,edge,original]);
    NSString *target=[directory stringByAppendingPathComponent:[cacheKey stringByAppendingString:@".jpg"]];
    if(![NSFileManager.defaultManager fileExistsAtPath:target]){
      HueviaRaster *raster=load(imageURL.path,_root,edge);if(!original)[profile renderPixelsWithCcHueviaNcpSpatialPreviewFilter_Pixels:raster withJavaUtilFunctionBooleanSupplier:task withJavaUtilFunctionDoubleConsumer:task];
      NSString *temporary=[directory stringByAppendingPathComponent:[NSUUID.UUID.UUIDString stringByAppendingString:@".part"]];
      @try{check(task);encode(raster,temporary,NO,@{(__bridge id)kCGImageDestinationLossyCompressionQuality:@.9});[_runtime guardOwnerWithNSString:owner];if(![NSFileManager.defaultManager moveItemAtPath:temporary toPath:target error:nil])fail(@"无法保存预设预览。");}@finally{[NSFileManager.defaultManager removeItemAtPath:temporary error:nil];}
    }
    return @{@"path":target,@"scene":scene};
  }
  if(![p[@"path"] isKindOfClass:NSString.class])fail(@"照片路径无效。");
  NSString *path=[[_runtime privateFileWithNSString:p[@"path"]] getPath];
  if([operation isEqual:@"media.aiRender"]||[operation isEqual:@"media.aiPrepare"]||[operation isEqual:@"media.aiSave"])
    return [self aiRequest:operation payload:p path:path task:task];
  BOOL raw=isRaw(path);NSDictionary *metadata=properties(path);check(task);
  if([operation isEqualToString:@"media.atmosphere"]){
    [_runtime guardOwnerWithNSString:p[@"owner"]?:@""];
    if(![path hasPrefix:[[_root stringByAppendingPathComponent:@"previews"] stringByAppendingString:@"/"]]||std::max([metadata[(__bridge id)kCGImagePropertyPixelWidth] intValue],[metadata[(__bridge id)kCGImagePropertyPixelHeight] intValue])>1280)fail(@"编辑背景只能读取有界预览。");
    HueviaRaster *small=load(path,_root,64);IOSIntArray *blurred=[CcHueviaSharedSharedAtmosphere blurWithIntArray:pixels(small) withInt:small.pixelWidth withInt:small.pixelHeight];
    for(int i=0;i<blurred.length;i++)small.pixels[i]=uint32_t(IOSIntArray_Get(blurred,i));
    NSString *target=[[_root stringByAppendingPathComponent:@"previews"] stringByAppendingPathComponent:[NSString stringWithFormat:@"atmosphere-%@.png",NSUUID.UUID.UUIDString]];
    @try{check(task);encode(small,target,YES,@{});return @{@"path":target};}@catch(id error){[NSFileManager.defaultManager removeItemAtPath:target error:nil];@throw error;}
  }
  if([operation isEqualToString:@"media.rawThumbnail"]){
    check(task);if(!raw)fail(@"请选择 RAW 原文件。");NSString *sha=[_runtime sourceIdentityWithNSString:path withBoolean:YES];
    NSString *directory=[_root stringByAppendingPathComponent:@"raw-thumbnails"];
    NSFileManager *files=NSFileManager.defaultManager;NSDictionary *attributes=[files attributesOfItemAtPath:directory error:nil];
    if(attributes&&![attributes[NSFileType] isEqual:NSFileTypeDirectory])fail(@"RAW 预览目录不可用。");
    if(![files createDirectoryAtPath:directory withIntermediateDirectories:YES attributes:nil error:nil])fail(@"无法创建 RAW 预览目录。");
    NSString *key=hashText([NSString stringWithFormat:@"raw-thumb-v3-embedded-exif\n%@\n%s",sha,HueviaRawVersion()]);
    NSString *target=[directory stringByAppendingPathComponent:[key stringByAppendingString:@".jpg"]];attributes=[files attributesOfItemAtPath:target error:nil];
    if(attributes&&![attributes[NSFileType] isEqual:NSFileTypeRegular])fail(@"RAW 预览路径无效。");
    BOOL validCache=NO;
    if([attributes fileSize]>=4&&[attributes fileSize]<4*1024*1024){
      NSData *bytes=[NSData dataWithContentsOfFile:target options:NSDataReadingMappedIfSafe error:nil];const uint8_t *data=(const uint8_t *)bytes.bytes;
      if(bytes.length>=4&&data[0]==0xff&&data[1]==0xd8&&data[bytes.length-2]==0xff&&data[bytes.length-1]==0xd9){
        CGImageSourceRef cached=CGImageSourceCreateWithData((__bridge CFDataRef)bytes,NULL);
        if(cached){CGImageRef image=CGImageSourceCreateImageAtIndex(cached,0,NULL);validCache=image&&CGImageGetWidth(image)>0&&CGImageGetHeight(image)>0&&std::max(CGImageGetWidth(image),CGImageGetHeight(image))<=512;if(image)CGImageRelease(image);CFRelease(cached);}
      }
    }
    if(validCache){check(task);[_runtime validateSourceWithNSString:path withNSString:sha];[files setAttributes:@{NSFileModificationDate:NSDate.date} ofItemAtPath:target error:nil];return @{@"path":target,@"sourceSha":sha};}
    HueviaRawInfo info;char error[1024]={};if(HueviaRawInspect(path.fileSystemRepresentation,&info,error,sizeof(error)))fail([NSString stringWithUTF8String:error]);validSize(info.width,info.height,60000000);
    HueviaRaster *small=nil;uint8_t *jpeg=nullptr;int length=0,outputOrientation=info.exifOrientation;
    if(HueviaRawEmbeddedJpeg(path.fileSystemRepresentation,&jpeg,&length)==0){
      NSData *data=[NSData dataWithBytesNoCopy:jpeg length:length freeWhenDone:YES];
      CGImageSourceRef source=CGImageSourceCreateWithData((__bridge CFDataRef)data,NULL);
      if(source){@try{NSDictionary *embedded=CFBridgingRelease(CGImageSourceCopyPropertiesAtIndex(source,0,NULL));int orientation=[embedded[(__bridge id)kCGImagePropertyOrientation] intValue];small=decode(source,_root,512);
        // decode leaves pixels untransformed. Preserve a valid embedded EXIF
        // orientation instead of the enclosing RAW tag; the image consumer
        // applies it once. Without embedded EXIF, retain the RAW fallback.
        if(orientation>=1&&orientation<=8)outputOrientation=orientation;
      }@catch(id unavailable){check(task);}@finally{CFRelease(source);}}
    }
    BOOL usedEmbedded=small!=nil;
    if(!small){uint32_t *pixels=nullptr;int width=0,height=0;
      if(HueviaRawThumbnail(path.fileSystemRepresentation,512,&pixels,&width,&height,rawProgress,(__bridge void *)task,error,sizeof(error)))fail([NSString stringWithUTF8String:error]);
      @try{small=[[HueviaRaster alloc] initWithWidth:width height:height root:_root];std::memcpy(small.pixels,pixels,size_t(width)*height*4);}@finally{std::free(pixels);}
    }
    NSString *temporary=[directory stringByAppendingPathComponent:[NSUUID.UUID.UUIDString stringByAppendingString:@".part"]];
    @try{
      check(task);encode(small,temporary,NO,@{(__bridge id)kCGImageDestinationLossyCompressionQuality:@.88,(__bridge id)kCGImagePropertyOrientation:@(outputOrientation)});
      [_runtime validateSourceWithNSString:path withNSString:sha];check(task);
      if([files fileExistsAtPath:target]){if(![files removeItemAtPath:target error:nil])fail(@"无法更新 RAW 预览。");}
      if(![files moveItemAtPath:temporary toPath:target error:nil])fail(@"无法保存 RAW 预览。");
      NSArray<NSURL *> *cached=[files contentsOfDirectoryAtURL:[NSURL fileURLWithPath:directory] includingPropertiesForKeys:@[NSURLContentModificationDateKey,NSURLIsRegularFileKey] options:0 error:nil];
      NSMutableArray<NSURL *> *managed=[NSMutableArray array];NSRegularExpression *pattern=[NSRegularExpression regularExpressionWithPattern:@"^[a-f0-9]{64}\\.jpg$" options:0 error:nil];
      for(NSURL *url in cached)if([pattern numberOfMatchesInString:url.lastPathComponent options:0 range:NSMakeRange(0,url.lastPathComponent.length)]&&[[files attributesOfItemAtPath:url.path error:nil][NSFileType] isEqual:NSFileTypeRegular])[managed addObject:url];
      [managed sortUsingComparator:^NSComparisonResult(NSURL *a,NSURL *b){NSDate *x,*y;[a getResourceValue:&x forKey:NSURLContentModificationDateKey error:nil];[b getResourceValue:&y forKey:NSURLContentModificationDateKey error:nil];return [x?:NSDate.distantPast compare:y?:NSDate.distantPast];}];
      for(NSUInteger i=0;i+64<managed.count;i++)if(![managed[i].path isEqual:target])[files removeItemAtURL:managed[i] error:nil];
      return @{@"path":target,@"sourceSha":sha,@"width":@(outputOrientation>=5?small.pixelHeight:small.pixelWidth),@"height":@(outputOrientation>=5?small.pixelWidth:small.pixelHeight),@"embeddedPreview":@(usedEmbedded)};
    }@finally{[files removeItemAtPath:temporary error:nil];}
  }
  if([operation isEqualToString:@"media.photoDetails"]){
    NSString *owner=p[@"owner"]?:@"";
    if(![owner isKindOfClass:NSString.class]||owner.length>64)fail(@"照片信息账号数据无效。");
    [_runtime guardOwnerWithNSString:owner];
    NSDictionary *details=photoDetails(path,metadata,raw);
    check(task);[_runtime guardOwnerWithNSString:owner];
    return details;
  }
  if([operation isEqualToString:@"media.info"]){
    id hasLocation=metadata?@(exportGPS(metadata)!=nil):NSNull.null;
    if(raw){HueviaRawInfo info;char error[1024];if(HueviaRawInspect(path.fileSystemRepresentation,&info,error,sizeof(error)))fail([NSString stringWithUTF8String:error]);return @{@"width":@(info.width),@"height":@(info.height),@"raw":@YES,@"make":[NSString stringWithUTF8String:info.make]?:@"",@"model":[NSString stringWithUTF8String:info.model]?:@"",@"hasLocation":hasLocation};}
    int width=[metadata[(__bridge id)kCGImagePropertyPixelWidth] intValue],height=[metadata[(__bridge id)kCGImagePropertyPixelHeight] intValue],orientation=[metadata[(__bridge id)kCGImagePropertyOrientation] intValue];if(orientation<1||orientation>8)orientation=1;validSize(width,height);return @{@"width":@(width),@"height":@(height),@"raw":@NO,@"orientation":@(orientation),@"hasLocation":hasLocation};
  }
  if([operation isEqualToString:@"media.borderInfo"]){
    NSString *owner=p[@"owner"]?:@"";if(![owner isKindOfClass:NSString.class]||owner.length>64)fail(@"编辑账号数据无效。");[_runtime guardOwnerWithNSString:owner];
    CcHueviaSharedSharedCaptureInfo *capture=[[CcHueviaSharedSharedCaptureInfo alloc] initWithNSString:json(captureData(metadata))];NSMutableArray *fields=[NSMutableArray array];
    for(int i=0;i<5;i++)[fields addObject:[capture fieldWithCcHueviaNcpPhotoBorder:CcHueviaNcpPhotoBorder_get_NONE() withInt:i]];
    check(task);[_runtime guardOwnerWithNSString:owner];return @{@"brand":capture->brand_,@"model":capture->model_,@"fields":fields,@"lens":capture->lens_};
  }
  if([operation isEqualToString:@"media.rawReferenceInfo"]){
    if(!raw)fail(@"请选择 RAW 原文件。");NSString *owner=p[@"owner"]?:@"";if(![owner isKindOfClass:NSString.class]||owner.length>64)fail(@"编辑账号数据无效。");[_runtime guardOwnerWithNSString:owner];
    if(![p[@"referencePath"] isKindOfClass:NSString.class]||[p[@"referencePath"] length]>32768)fail(@"请选择 JPEG 参考照片。");
    NSString *description=[CcHueviaSharedSharedRawReference describeJsonWithJavaIoFile:[_runtime root] withJavaIoFile:[_runtime privateFileWithNSString:path] withNSString:p[@"referencePath"] withJavaUtilFunctionBooleanSupplier:task];
    NSDictionary *reference=[NSJSONSerialization JSONObjectWithData:[description dataUsingEncoding:NSUTF8StringEncoding] options:0 error:nil];
    NSDictionary *info=properties(reference[@"path"]);int width=[info[(__bridge id)kCGImagePropertyPixelWidth] intValue],height=[info[(__bridge id)kCGImagePropertyPixelHeight] intValue];
    if(width<48||height<48||width>65535||height>65535||uint64_t(width)*height>120000000)fail(@"JPEG 参考尺寸无效，请选择同一张照片的完整 JPEG。");
    return reference;
  }
  if([operation isEqualToString:@"media.rawPreview"]||[operation isEqualToString:@"media.rawDevelop"]||[operation isEqualToString:@"media.rawDetail"]){
    if(!raw||![p[@"settings"] isKindOfClass:NSDictionary.class])fail(@"RAW 显影请求无效。");
    NSString *owner=p[@"owner"]?:@"";if(![owner isKindOfClass:NSString.class]||owner.length>64)fail(@"编辑账号数据无效。");[_runtime guardOwnerWithNSString:owner];
    BOOL referenceRaw=[CcHueviaSharedSharedReferenceRaw selectedWithNSString:json(p[@"settings"])];
    BOOL cameraOriginal=referenceRaw||[CcHueviaSharedSharedRawAppearance originalWithNSString:json(p[@"settings"])];
    CcHueviaNcpRawDevelopmentSettings *controls=cameraOriginal?nil:[CcHueviaSharedSharedRawSettings parseWithNSString:json(p[@"settings"])];NSString *status=referenceRaw?@"RAW_CAMERA_REFERENCE":(cameraOriginal?@"CAMERA_ORIGINAL":@""),*sourceSha=hashFile(path,task);
    BOOL rawDetail=[operation isEqualToString:@"media.rawDetail"];
    if(rawDetail){if(![p[@"expectedSourceSha"] isKindOfClass:NSString.class]||![sourceSha isEqual:p[@"expectedSourceSha"]])fail(@"RAW 原图已变化，请重新打开照片。");[_runtime validateSourceWithNSString:path withNSString:sourceSha];}
    CcHueviaAlbumPhotoEditStore_Draft *rawRecipe=nil;
    if(rawDetail){
      id mode=p[@"viewMode"]?:@"";
      if(![mode isKindOfClass:NSString.class]||[mode length]>16||([mode length]&&![mode isEqual:@"review"]&&![mode isEqual:@"local"]))fail(@"未知的 RAW 细节构图模式。");
      if(p[@"recipe"]){
        if(![p[@"recipe"] isKindOfClass:NSDictionary.class])fail(@"RAW 编辑设置无效。");
        rawRecipe=[mode isEqual:@"local"]?[_runtime localViewWithNSString:path withNSString:owner withNSString:json(p[@"recipe"])]:[_runtime reviewViewWithNSString:path withNSString:owner withNSString:json(p[@"recipe"])];
        if(![rawRecipe->sourceSha_ isEqual:sourceSha])fail(@"RAW 原图已变化。");
      }
    }
    NSString *cameraPath=cameraOriginal?[self cameraOriginalPath:path task:task]:nil;BOOL preview=[operation isEqualToString:@"media.rawPreview"];
    NSDictionary *cameraProperties=cameraOriginal?properties(cameraPath):nil;
    int cameraOrientation=[cameraProperties[(__bridge id)kCGImagePropertyOrientation] intValue];
    int cameraWidth=[cameraProperties[(__bridge id)kCGImagePropertyPixelWidth] intValue],cameraHeight=[cameraProperties[(__bridge id)kCGImagePropertyPixelHeight] intValue];
    int displayWidth=cameraOrientation>=5?cameraHeight:cameraWidth,displayHeight=cameraOrientation>=5?cameraWidth:cameraHeight;
    if(cameraOriginal&&!preview&&!rawRecipe){
      NSString *directory=[_root stringByAppendingPathComponent:rawDetail?@"previews":@"raw-editor"];
      if(![NSFileManager.defaultManager createDirectoryAtPath:directory withIntermediateDirectories:YES attributes:nil error:nil])fail(@"无法创建机内效果编辑目录。");
      NSString *target=[directory stringByAppendingPathComponent:[NSUUID.UUID.UUIDString stringByAppendingString:@".jpg"]];BOOL complete=NO;
      @try{
        check(task);
        if(referenceRaw)[CcHueviaSharedSharedReferenceRaw createWithJavaIoFile:[_runtime root] withJavaIoFile:[[JavaIoFile alloc] initWithNSString:path] withJavaIoFile:[[JavaIoFile alloc] initWithNSString:cameraPath] withJavaIoFile:[[JavaIoFile alloc] initWithNSString:target] withJavaUtilFunctionBooleanSupplier:task];
        else if(![NSFileManager.defaultManager copyItemAtPath:cameraPath toPath:target error:nil])fail(@"无法复制机内 JPEG。");
        [_runtime guardOwnerWithNSString:owner];[_runtime validateSourceWithNSString:path withNSString:sourceSha];check(task);
        NSMutableDictionary *result=[@{@"path":target,@"width":@(displayWidth),@"height":@(displayHeight),@"sourceWidth":@(displayWidth),@"sourceHeight":@(displayHeight),@"sourceSha":sourceSha,@"settings":@{@"appearance":@"CAMERA_ORIGINAL",@"appearanceVersion":@1},@"rawColorStatus":@"CAMERA_ORIGINAL",@"editingBase":@"CAMERA_JPEG",@"cameraJpegSha":hashFile(cameraPath,task)} mutableCopy];
        if(referenceRaw){result[@"settings"]=@{@"appearance":@"RAW_CAMERA_REFERENCE",@"appearanceVersion":@1};result[@"rawColorStatus"]=@"RAW_CAMERA_REFERENCE";result[@"editingBase"]=@"RAW_LINEAR_16";}
        if(rawDetail){result[@"detailToken"]=[_detailTiles rememberWithNSString:path withNSString:owner withNSString:sourceSha withNSString:target withInt:displayWidth withInt:displayHeight withJavaUtilFunctionBooleanSupplier:task];result[@"temporary"]=@YES;result[@"fullResolution"]=@YES;}
        [task acceptWithDouble:1];check(task);complete=YES;return result;
      }@finally{if(!complete)[NSFileManager.defaultManager removeItemAtPath:target error:nil];}
    }
    CcHueviaSharedSharedRawReference_Reference *reference=!cameraOriginal&&[controls->colorMode_ ordinal]==0&&p[@"reference"]?[CcHueviaSharedSharedRawReference resolveWithJavaIoFile:[_runtime root] withNSString:json(p[@"reference"]) withJavaUtilFunctionBooleanSupplier:task]:nil;
    HueviaRaster *working=cameraOriginal?load(cameraPath,_root,preview?1280:0):[self raw:path owner:owner settings:controls reference:reference task:task status:&status];
    if(cameraOriginal&&!referenceRaw)working=compose(working,CcHueviaNcpPhotoGeometry_get_NONE(),_root,task);
    if(referenceRaw&&rawRecipe)[self applyReferenceRaw:json(@{@"raw":path,@"rawSha":sourceSha}) reference:cameraPath working:working draft:rawRecipe task:task];
    if(referenceRaw&&!rawRecipe)working=compose(working,CcHueviaNcpPhotoGeometry_get_NONE(),_root,task);
    if(preview){double scale=std::min(1.0,1280.0/std::max(working.pixelWidth,working.pixelHeight));working=scaled(working,std::max(1,int(std::lround(working.pixelWidth*scale))),std::max(1,int(std::lround(working.pixelHeight*scale))),_root);}
    if(rawRecipe){
      id<CcHueviaNcpPresetPreviewProfile> profile=referenceRaw?[[CcHueviaSharedSharedReferenceRaw remainingWithCcHueviaAlbumPhotoEditStore_Draft:rawRecipe] profile]:[rawRecipe profile];
      [profile renderPixelsWithCcHueviaNcpSpatialPreviewFilter_Pixels:working withJavaUtilFunctionBooleanSupplier:task withJavaUtilFunctionDoubleConsumer:task];check(task);
      working=compose(working,rawRecipe->geometry_,_root,task);
      working=[HueviaFrames apply:working border:rawRecipe->border_ capture:[[CcHueviaSharedSharedCaptureInfo alloc] initWithNSString:json(captureData(metadata))] root:_root task:task];
      CcHueviaAlbumPhotoExportSpec_Resolved *full=[[CcHueviaAlbumPhotoExportSpec full] resolveWithInt:working.pixelWidth withInt:working.pixelHeight];
      working=scaled(working,full->width_,full->height_,_root);check(task);
    }else if(rawDetail)working=compose(working,CcHueviaNcpPhotoGeometry_get_NONE(),_root,task);
    NSString *directory=[_root stringByAppendingPathComponent:preview||rawDetail?@"previews":@"raw-editor"];if(![NSFileManager.defaultManager createDirectoryAtPath:directory withIntermediateDirectories:YES attributes:nil error:nil])fail(@"无法创建 RAW 编辑目录。");
    NSString *name=NSUUID.UUID.UUIDString,*temporary=[directory stringByAppendingPathComponent:[name stringByAppendingString:@".part"]],*target=[directory stringByAppendingPathComponent:[name stringByAppendingString:cameraOriginal&&preview?@".png":@".jpg"]];
    BOOL complete=NO;
    @try{encode(working,temporary,cameraOriginal&&preview,safeMetadata(metadata,working.pixelWidth,working.pixelHeight,rawRecipe?.95:(preview?.98:1.0)));check(task);[_runtime guardOwnerWithNSString:owner];[_runtime validateSourceWithNSString:path withNSString:sourceSha];if(![NSFileManager.defaultManager moveItemAtPath:temporary toPath:target error:nil])fail(@"无法保存 RAW 编辑副本。");
      NSDictionary *settings=cameraOriginal?@{@"appearance":@"CAMERA_ORIGINAL",@"appearanceVersion":@1}:[NSJSONSerialization JSONObjectWithData:[[CcHueviaSharedSharedRawAppearance rawSettingsWithNSString:[CcHueviaSharedSharedRawSettings jsonWithCcHueviaNcpRawDevelopmentSettings:controls]] dataUsingEncoding:NSUTF8StringEncoding] options:0 error:nil];NSMutableDictionary *value=[@{@"path":target,@"width":@(working.pixelWidth),@"height":@(working.pixelHeight),@"sourceSha":sourceSha,@"settings":settings,@"rawColorStatus":status} mutableCopy];
      if(cameraOriginal){value[@"sourceWidth"]=@(displayWidth);value[@"sourceHeight"]=@(displayHeight);value[@"editingBase"]=@"CAMERA_JPEG";value[@"cameraJpegSha"]=hashFile(cameraPath,task);}
      if(referenceRaw){value[@"settings"]=@{@"appearance":@"RAW_CAMERA_REFERENCE",@"appearanceVersion":@1};value[@"rawColorStatus"]=@"RAW_CAMERA_REFERENCE";value[@"editingBase"]=@"RAW_LINEAR_16";}
      if(rawDetail){value[@"detailToken"]=[_detailTiles rememberWithNSString:path withNSString:owner withNSString:sourceSha withNSString:target withInt:working.pixelWidth withInt:working.pixelHeight withJavaUtilFunctionBooleanSupplier:task];value[@"temporary"]=@YES;value[@"fullResolution"]=@YES;}
      [task acceptWithDouble:1];[_runtime guardOwnerWithNSString:owner];check(task);complete=YES;return value;
    }@finally{[NSFileManager.defaultManager removeItemAtPath:temporary error:nil];if(rawDetail&&!complete)[NSFileManager.defaultManager removeItemAtPath:target error:nil];}
  }
  if([operation hasPrefix:@"media.retouch"]){
    BOOL zones=[operation isEqual:@"media.retouchChange"] && [p[@"action"] isEqual:@"zones"];
    BOOL patch=zones && [p[@"value"] isKindOfClass:NSDictionary.class] && p[@"value"][@"patch"]!=nil;
    BOOL tentative=zones && !patch;
    NSString *owner=p[@"owner"]?:@"";if(![owner isKindOfClass:NSString.class]||owner.length>64)fail(@"编辑账号数据无效。");[_runtime guardOwnerWithNSString:owner];NSString *sourceSha=[_runtime sourceIdentityWithNSString:path withBoolean:!tentative];
    BOOL needsImage=[operation isEqual:@"media.retouchAnalyze"]||[operation isEqual:@"media.retouchPatch"]||[operation isEqual:@"media.retouchHeal"]||([operation isEqual:@"media.retouchChange"]&&[p[@"action"] isEqual:@"manualFace"]);if(raw&&needsImage)fail(@"请先显影 RAW，再使用人像和修补工具。");
    HueviaRaster *image=needsImage?compose(load(path,_root,[operation isEqual:@"media.retouchPatch"]?384:1280),CcHueviaNcpPhotoGeometry_get_NONE(),_root,task):nil;
    NSDictionary *payload=p;
    if(patch){
      NSMutableDictionary *bound=[p mutableCopy];
      bound[@"_zoneSourceSha"]=sourceSha;
      payload=bound;
    }
    NSDictionary *value=[HueviaRetouch request:operation payload:payload image:image task:task];check(task);[_runtime guardOwnerWithNSString:owner];
    if(!tentative)[_runtime validateSourceWithNSString:path withNSString:sourceSha];
    else if(![sourceSha isEqual:[_runtime sourceIdentityWithNSString:path withBoolean:NO]])fail(@"照片已变化，请重新选择精修区域。");
    return value;
  }
  if([operation isEqualToString:@"media.cleanupAnalyze"]){
    NSString *owner=p[@"owner"]?:@"";if(![owner isKindOfClass:NSString.class])fail(@"编辑账号数据无效。");[_runtime guardOwnerWithNSString:owner];
    NSString *sha=[_runtime sourceIdentityWithNSString:path withBoolean:true],*status=@"";
    NSString *regionId=p[@"regionId"]?:@"";if(![regionId isKindOfClass:NSString.class]||regionId.length>64)fail(@"局部区域标识无效。");
    CcHueviaNcpAdjustmentRegion *region=nil;
    if(regionId.length){if(![p[@"recipe"] isKindOfClass:NSDictionary.class])fail(@"编辑设置无效。");region=[_runtime cleanupRegionWithNSString:path withNSString:owner withNSString:json(p[@"recipe"]) withNSString:regionId];}
    HueviaRaster *source=raw?[self raw:path owner:owner settings:nil task:task status:&status]:load(path,_root,0);
    int sample=1;while((std::max(source.pixelWidth,source.pixelHeight)+sample-1)/sample>512)sample*=2;
    HueviaRaster *small=scaled(source,(source.pixelWidth+sample-1)/sample,(source.pixelHeight+sample-1)/sample,_root);
    HueviaRaster *overview=compose(small,CcHueviaNcpPhotoGeometry_get_NONE(),_root,task);
    NSString *value=[CcHueviaSharedSharedCleanup analyzeWithCcHueviaNcpSpatialPreviewFilter_Pixels:source withCcHueviaNcpSpatialPreviewFilter_Pixels:overview withCcHueviaNcpAdjustmentRegion:region withJavaUtilFunctionBooleanSupplier:task];
    check(task);[_runtime guardOwnerWithNSString:owner];[_runtime validateSourceWithNSString:path withNSString:sha];
    return [NSJSONSerialization JSONObjectWithData:[value dataUsingEncoding:NSUTF8StringEncoding] options:0 error:nil];
  }
  BOOL paired=[operation isEqual:@"media.exportPreview"];if(paired)[self closeExportPreview];
  BOOL originalView=[operation isEqualToString:@"media.originalPreview"],localView=[operation isEqualToString:@"media.localPreview"],reviewView=[operation isEqualToString:@"media.reviewPreview"],detail=[operation isEqualToString:@"media.detailRender"],preview=originalView||localView||reviewView||[operation isEqualToString:@"media.preview"];if(!preview&&!detail&&![operation isEqualToString:@"media.export"]&&!paired)fail(@"未知的照片操作。");
  id requestedEdge=p[@"maxEdge"];if(requestedEdge&&![requestedEdge isKindOfClass:NSNumber.class])fail(@"预览边长无效。");
  double edge=requestedEdge?[requestedEdge doubleValue]:1280;if(!std::isfinite(edge)||edge!=std::floor(edge)||edge<128||edge>1280)fail(@"预览边长必须在 128 到 1280 之间。");int previewEdge=(int)edge;
  if(!originalView&&![p[@"recipe"] isKindOfClass:NSDictionary.class])fail(@"编辑设置无效。");
  NSString *owner=p[@"owner"]?:@"";if(![owner isKindOfClass:NSString.class]||owner.length>64)fail(@"编辑账号数据无效。");
  id detailMode=detail?(p[@"viewMode"]?:@""):@"";
  if(detail&&(![detailMode isKindOfClass:NSString.class]||[detailMode length]>16||([detailMode length]&&![detailMode isEqual:@"local"])))fail(@"未知的细节构图模式。");
  BOOL detailLocal=detail&&[detailMode isEqual:@"local"];
  if(detail){
    [_runtime guardOwnerWithNSString:owner];check(task);id expected=p[@"expectedSourceSha"];
    if(![expected isKindOfClass:NSString.class]||[expected length]!=64)fail(@"细节查看需要已校验的原图身份。");
    [_runtime validateSourceWithNSString:path withNSString:expected];
    if(raw)fail(@"请先显影 RAW，再查看完整尺寸效果。");
  }
  id snapshotValue=p[@"snapshot"];if(snapshotValue&&CFGetTypeID((__bridge CFTypeRef)snapshotValue)!=CFBooleanGetTypeID())fail(@"导出快照标识无效。");BOOL snapshot=[snapshotValue boolValue];
  CcHueviaAlbumPhotoEditStore_Draft *frozen=originalView?[_runtime originalViewWithNSString:path withNSString:owner]:(localView||detailLocal)?[_runtime localViewWithNSString:path withNSString:owner withNSString:json(p[@"recipe"])]:(reviewView||snapshot||detail)?[_runtime reviewViewWithNSString:path withNSString:owner withNSString:json(p[@"recipe"])]:[_runtime freezeEditWithNSString:path withNSString:owner withNSString:json(p[@"recipe"])];
  if((snapshot||detail)&&![frozen->sourceSha_ isEqual:p[@"expectedSourceSha"]])fail(@"原图与打开导出设置时不同，请重新打开照片。");
  if(!preview)[_runtime validateSourceWithNSString:path withNSString:frozen->sourceSha_];
  NSString *colorStatus=@"";HueviaRaster *working=raw?[self raw:path owner:owner settings:nil task:task status:&colorStatus]:load(path,_root,preview?previewEdge:0);
  if(raw){NSMutableDictionary *actual=[metadata mutableCopy];actual[(__bridge id)kCGImagePropertyPixelWidth]=@(working.pixelWidth);actual[(__bridge id)kCGImagePropertyPixelHeight]=@(working.pixelHeight);actual[(__bridge id)kCGImagePropertyOrientation]=@1;metadata=actual;}
  if(raw&&preview){double scale=std::min(1.0,previewEdge/(double)std::max(working.pixelWidth,working.pixelHeight));working=scaled(working,std::max(1,int(std::lround(working.pixelWidth*scale))),std::max(1,int(std::lround(working.pixelHeight*scale))),_root);}
  id<CcHueviaNcpPresetPreviewProfile> profile=[frozen profile];
  NSString *referenceRawLink=[CcHueviaSharedSharedReferenceRaw lookupWithJavaIoFile:[_runtime root] withNSString:frozen->sourceSha_ withJavaUtilFunctionBooleanSupplier:task];
  id<CcHueviaNcpPresetPreviewProfile> renderProfile=profile;
  if(referenceRawLink.length){[self applyReferenceRaw:referenceRawLink reference:path working:working draft:frozen task:task];renderProfile=[[CcHueviaSharedSharedReferenceRaw remainingWithCcHueviaAlbumPhotoEditStore_Draft:frozen] profile];}
  int fullWidth=[metadata[(__bridge id)kCGImagePropertyPixelWidth] intValue],fullHeight=[metadata[(__bridge id)kCGImagePropertyPixelHeight] intValue];
  int exif=[metadata[(__bridge id)kCGImagePropertyOrientation] intValue];if(exif<1||exif>8)exif=1;
  CcHueviaNcpPhotoGeometry_Plan *fullPlan=[frozen->geometry_ planWithInt:(fullWidth>0?fullWidth:working.pixelWidth) withInt:(fullHeight>0?fullHeight:working.pixelHeight) withInt:exif];
  CcHueviaNcpPhotoGeometry_Plan *uncomposed=[CcHueviaNcpPhotoGeometry_get_NONE() planWithInt:(fullWidth>0?fullWidth:working.pixelWidth) withInt:(fullHeight>0?fullHeight:working.pixelHeight) withInt:exif];
  [renderProfile renderPixelsWithCcHueviaNcpSpatialPreviewFilter_Pixels:working withJavaUtilFunctionBooleanSupplier:task withJavaUtilFunctionDoubleConsumer:task];
  check(task);working=compose(working,frozen->geometry_,_root,task);
  working=[HueviaFrames apply:working border:frozen->border_ capture:[[CcHueviaSharedSharedCaptureInfo alloc] initWithNSString:json(captureData(metadata))] root:_root task:task];
  CcHueviaAlbumPhotoExportSpec *spec=detail?[CcHueviaAlbumPhotoExportSpec full]:(preview||[p[@"size"] isEqual:@"share"]?[CcHueviaAlbumPhotoExportSpec share]:[CcHueviaAlbumPhotoExportSpec full]);
  if(!preview&&!detail&&[p[@"size"] isEqual:@"custom"]){if(![p[@"longEdge"] isKindOfClass:NSNumber.class]||![p[@"quality"] isKindOfClass:NSNumber.class])fail(@"自定义导出设置无效。");spec=[CcHueviaAlbumPhotoExportSpec customWithInt:[p[@"longEdge"] intValue] withInt:[p[@"quality"] intValue]];}
  CcHueviaAlbumPhotoExportSpec_Resolved *resolved=[spec resolveWithInt:working.pixelWidth withInt:working.pixelHeight];working=scaled(working,resolved->width_,resolved->height_,_root);check(task);
  NSMutableDictionary *exportMetadata=preview&&previewEdge<=256
    ?[@{(__bridge id)kCGImageDestinationLossyCompressionQuality:@(resolved->quality_/100.0),(__bridge id)kCGImagePropertyOrientation:@1,(__bridge id)kCGImageDestinationEmbedThumbnail:@NO} mutableCopy]
    :[safeMetadata(metadata,working.pixelWidth,working.pixelHeight,resolved->quality_/100.0) mutableCopy];
  NSString *locationSHA=@"";NSDictionary *cameraGPS=nil;
  if(!preview&&!detail&&![p[@"preserveLocation"] isEqual:@NO]){
    NSDictionary *gps=exportGPS(metadata);
    if(gps)locationSHA=frozen->sourceSha_;
    else if([p[@"locationSource"] isKindOfClass:NSDictionary.class]){
      NSDictionary *linked=p[@"locationSource"];
      if(![linked[@"path"] isKindOfClass:NSString.class]||![linked[@"sha256"] isKindOfClass:NSString.class])fail(@"位置来源文件校验无效。");
      NSString *original=[[_runtime exportLocationSourceWithNSString:linked[@"path"] withNSString:linked[@"sha256"]] getPath];
      if(original)gps=exportGPS(properties(original));
      if(gps)locationSHA=linked[@"sha256"];
    }
    if(gps){exportMetadata[(id)kCGImagePropertyGPSDictionary]=gps;cameraGPS=gps;}
  }
  NSString *cameraCopySource=path;
  BOOL cameraFull=!p[@"size"]||[p[@"size"] isEqual:@"full"]||[p[@"size"] isEqual:@""];
  BOOL cameraPass=!raw&&!preview&&!detail&&cameraFull&&[CcHueviaSharedSharedRawAppearance unchangedWithCcHueviaAlbumPhotoEditStore_Draft:frozen]
    &&[self cameraOriginalRegistered:frozen->sourceSha_ task:task];
  NSString *exportSpec=cameraPass?[CcHueviaSharedSharedRawAppearance exportSpecWithInt:working.pixelWidth withInt:working.pixelHeight withNSString:locationSHA]:[CcHueviaSharedSharedExportModel specificationWithNSString:[resolved identity] withNSString:locationSHA];
  NSString *exportModel=cameraPass?[CcHueviaSharedSharedRawAppearance exportModelWithCcHueviaNcpPresetPreviewProfile:profile withNSString:exportSpec]:[CcHueviaSharedSharedExportModel ofWithCcHueviaNcpPresetPreviewProfile:profile withCcHueviaAlbumPhotoExportSpec_Resolved:resolved withNSString:exportSpec];
  NSString *directory=[_root stringByAppendingPathComponent:preview||detail?@"previews":@"exports"];if(![NSFileManager.defaultManager createDirectoryAtPath:directory withIntermediateDirectories:YES attributes:nil error:nil])fail(@"无法创建照片导出目录。");
  NSString *name=NSUUID.UUID.UUIDString,*temporary=[directory stringByAppendingPathComponent:[name stringByAppendingString:@".part"]],*target=[directory stringByAppendingPathComponent:[name stringByAppendingString:@".jpg"]];
  if(detail){
    BOOL complete=NO,moved=NO;
    @try {
      // Full pixels from the existing renderer, without an export transaction.
      encode(working,temporary,NO,safeMetadata(metadata,working.pixelWidth,working.pixelHeight,resolved->quality_/100.0));check(task);
      NSDictionary *written=properties(temporary);
      if([written[(__bridge id)kCGImagePropertyPixelWidth] intValue]!=working.pixelWidth||[written[(__bridge id)kCGImagePropertyPixelHeight] intValue]!=working.pixelHeight)fail(@"完整细节图尺寸校验失败。");
      [_runtime guardOwnerWithNSString:owner];[_runtime validateSourceWithNSString:path withNSString:frozen->sourceSha_];check(task);
      if(![NSFileManager.defaultManager moveItemAtPath:temporary toPath:target error:nil])fail(@"无法保存细节查看图。");
      moved=YES;
      [task acceptWithDouble:1];[_runtime guardOwnerWithNSString:owner];[_runtime validateSourceWithNSString:path withNSString:frozen->sourceSha_];check(task);
      NSDictionary *attributes=[NSFileManager.defaultManager attributesOfItemAtPath:target error:nil];
      NSString *token=[_detailTiles rememberWithNSString:path withNSString:owner withNSString:frozen->sourceSha_ withNSString:target withInt:working.pixelWidth withInt:working.pixelHeight withJavaUtilFunctionBooleanSupplier:task];
      [_runtime guardOwnerWithNSString:owner];check(task);
      NSDictionary *value=@{@"path":target,@"width":@(working.pixelWidth),@"height":@(working.pixelHeight),@"sourceSha":frozen->sourceSha_,@"detailToken":token,@"temporary":@YES,@"fullResolution":@YES,@"bytes":attributes[NSFileSize]?:@0};
      complete=YES;return value;
    }@finally{
      [NSFileManager.defaultManager removeItemAtPath:temporary error:nil];
      if(moved&&!complete)[NSFileManager.defaultManager removeItemAtPath:target error:nil];
    }
  }
  if(paired){
    [self closeExportPreview];HueviaExportSession *session=[HueviaExportSession new];session.identifier=NSUUID.UUID.UUIDString;session.owner=owner;session.source=path;session.draft=frozen;
    if(referenceRawLink.length){NSDictionary *link=[NSJSONSerialization JSONObjectWithData:[referenceRawLink dataUsingEncoding:NSUTF8StringEncoding] options:0 error:nil];session.rawSource=link[@"raw"];session.rawAttributes=[NSFileManager.defaultManager attributesOfItemAtPath:session.rawSource error:nil];}
    session.snapshot=snapshot;session.folder=[[_root stringByAppendingPathComponent:@"previews"] stringByAppendingPathComponent:[@"export-" stringByAppendingString:session.identifier]];
    if(![[session.folder stringByResolvingSymlinksInPath] isEqual:session.folder])fail(@"成品预览目录不可用。");
    if(![NSFileManager.defaultManager createDirectoryAtPath:session.folder withIntermediateDirectories:YES attributes:nil error:nil])fail(@"无法创建成品预览目录。");
    session.jpeg=[session.folder stringByAppendingPathComponent:@"encoded.jpg"];session.reference=[session.folder stringByAppendingPathComponent:@"reference.png"];
    @try{
      encode(working,session.reference,YES,@{});check(task);
      if(cameraPass)cameraExportCopy(cameraCopySource,session.jpeg,cameraGPS,task);else encode(working,session.jpeg,NO,exportMetadata);check(task);
      if(locationSHA.length&&!exportGPS(properties(session.jpeg)))fail(@"导出文件的位置未能通过校验。");
      [_runtime guardOwnerWithNSString:owner];[_runtime validateSourceWithNSString:path withNSString:frozen->sourceSha_];
      session.before=working;session.after=load(session.jpeg,_root,0);session.sourceAttributes=[NSFileManager.defaultManager attributesOfItemAtPath:path error:nil];
      if(session.before.pixelWidth!=session.after.pixelWidth||session.before.pixelHeight!=session.after.pixelHeight)fail(@"成品与编码前尺寸不符。");
      session.model=exportModel;session.spec=exportSpec;
      double overviewScale=std::min(1.0,256.0/std::max(working.pixelWidth,working.pixelHeight));
      int ow=std::max(1,(int)std::round(working.pixelWidth*overviewScale)),oh=std::max(1,(int)std::round(working.pixelHeight*overviewScale));
      NSString *overview=[self exportFrame:session.after width:ow height:oh scale:std::min(ow/(double)working.pixelWidth,oh/(double)working.pixelHeight) cx:working.pixelWidth/2.0 cy:working.pixelHeight/2.0 folder:session.folder task:task];
      _exportSession=session;return @{@"id":session.identifier,@"width":@(working.pixelWidth),@"height":@(working.pixelHeight),@"overview":overview,@"bytes":[NSFileManager.defaultManager attributesOfItemAtPath:session.jpeg error:nil][NSFileSize]?:@0,@"quality":@(resolved->quality_),@"sha256":hashFile(session.jpeg,task),@"exportSpec":session.spec};
    }@catch(id error){if(_exportSession==session)_exportSession=nil;[NSFileManager.defaultManager removeItemAtPath:session.folder error:nil];@throw error;}
  }
  @try{if(cameraPass)cameraExportCopy(cameraCopySource,temporary,cameraGPS,task);else encode(working,temporary,NO,exportMetadata);check(task);if(locationSHA.length&&!exportGPS(properties(temporary)))fail(@"导出文件的位置未能通过校验。");[_runtime guardOwnerWithNSString:owner];if(!preview)[_runtime validateSourceWithNSString:path withNSString:frozen->sourceSha_];if(![NSFileManager.defaultManager moveItemAtPath:temporary toPath:target error:nil])fail(@"无法保存效果图。");}@finally{[NSFileManager.defaultManager removeItemAtPath:temporary error:nil];}
  [task acceptWithDouble:1];NSDictionary *attributes=[NSFileManager.defaultManager attributesOfItemAtPath:target error:nil];NSDictionary *result=@{@"path":target,@"width":@(working.pixelWidth),@"height":@(working.pixelHeight),@"geometryWidth":@(fullPlan->width_),@"geometryHeight":@(fullPlan->height_),@"bytes":attributes[NSFileSize]?:@0,@"preview":@(preview),@"model":preview?[profile modelVersion]:exportModel,@"exportSpec":preview?@"":exportSpec,@"rawColorStatus":colorStatus};
  if(!preview){@try{NSString *saved=[_runtime commitVersionWithNSString:path withNSString:owner withCcHueviaAlbumPhotoEditStore_Draft:frozen withNSString:target withNSString:json(result) withJavaUtilFunctionBooleanSupplier:task];if(!snapshot)[_runtime markEditExportedWithNSString:owner withCcHueviaAlbumPhotoEditStore_Draft:frozen];return [NSJSONSerialization JSONObjectWithData:[saved dataUsingEncoding:NSUTF8StringEncoding] options:0 error:nil];}@finally{[NSFileManager.defaultManager removeItemAtPath:target error:nil];}}
  NSMutableDictionary *withSource=[result mutableCopy];withSource[@"sourceWidth"]=@(uncomposed->width_);withSource[@"sourceHeight"]=@(uncomposed->height_);return withSource;
}
@end
