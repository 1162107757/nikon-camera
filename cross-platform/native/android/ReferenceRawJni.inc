#include "HueviaReferenceRawFile.h"

namespace {
struct ReferenceBitmap {
    JNIEnv *env;jobject bitmap;AndroidBitmapInfo info{};void *pixels=nullptr;
    ReferenceBitmap(JNIEnv *env,jobject bitmap):env(env),bitmap(bitmap){
        if(AndroidBitmap_getInfo(env,bitmap,&info)!=ANDROID_BITMAP_RESULT_SUCCESS||info.format!=ANDROID_BITMAP_FORMAT_RGBA_8888||!info.width||!info.height||uint64_t(info.width)*info.height>60000000)throw std::runtime_error("RAW display pixels invalid");
        if(AndroidBitmap_lockPixels(env,bitmap,&pixels)!=ANDROID_BITMAP_RESULT_SUCCESS)throw std::runtime_error("Cannot lock RAW display pixels");
    }
    ~ReferenceBitmap(){if(pixels)AndroidBitmap_unlockPixels(env,bitmap);}
    uint32_t get(int x,int y)const {const auto *p=static_cast<const uint8_t *>(pixels)+size_t(y)*info.stride+x*4;return 0xff000000u|uint32_t(p[0])<<16|uint32_t(p[1])<<8|p[2];}
    void put(int x,int y,uint32_t value){auto *p=static_cast<uint8_t *>(pixels)+size_t(y)*info.stride+x*4;p[0]=uint8_t(value>>16);p[1]=uint8_t(value>>8);p[2]=uint8_t(value);p[3]=255;}
};
}
extern "C" JNIEXPORT void JNICALL Java_cc_huevia_sharedapp_NativeReferenceRaw_prepare(JNIEnv *env,jclass,jstring input,jstring output,jobject callbacks){
    try{
        Path source(env,input),target(env,output);if(!source.chars||!target.chars)return;Callback callback(env,callbacks);
        auto check=[&](double value){if(!callback.progress(value)){fail(env,"java/io/InterruptedIOException","RAW processing cancelled");throw std::runtime_error("RAW processing cancelled");}};
        HueviaReferenceRaw::decode(source.chars,target.chars,progress,&callback,check);
    }catch(const std::bad_alloc&){io(env,"Not enough memory for 16-bit RAW decoding");}catch(const std::exception &error){io(env,error.what());}catch(...){io(env,"RAW sensor workspace failed");}
}
extern "C" JNIEXPORT void JNICALL Java_cc_huevia_sharedapp_NativeReferenceRaw_apply(JNIEnv *env,jclass,jstring cache,jobject calibration,jobject output,jint width,jint height,jintArray values,jobject callbacks){
    try{
        if(!values||env->GetArrayLength(values)!=7)throw std::runtime_error("RAW controls missing");jint v[7];env->GetIntArrayRegion(values,0,7,v);if(env->ExceptionCheck())return;
        HueviaReferenceRaw::Controls controls{v[0]/10.,v[1]/100.,v[2]/100.,v[3]/100.,v[4]/100.,v[5]/100.,v[6]/100.};controls.validate();
        Path file(env,cache);if(!file.chars)return;HueviaReferenceRaw::Mapped map(file.chars);auto raw=map.plane();Callback callback(env,callbacks);
        auto check=[&](int y,double value){if((y&15)==0&&!callback.progress(value)){fail(env,"java/io/InterruptedIOException","RAW processing cancelled");throw std::runtime_error("RAW processing cancelled");}};
        ReferenceBitmap reference(env,calibration),image(env,output);
        auto response=HueviaReferenceRaw::learn(raw,width,height,reference.info.width,reference.info.height,[&](int x,int y){return reference.get(x,y);},check);
        HueviaReferenceRaw::render(raw,width,height,image.info.width,image.info.height,controls,response,[&](int x,int y){return image.get(x,y);},[&](int x,int y,uint32_t pixel){image.put(x,y,pixel);},check);
    }catch(const std::bad_alloc&){io(env,"Not enough memory for RAW display rendering");}catch(const std::exception &error){io(env,error.what());}catch(...){io(env,"RAW display rendering failed");}
}
