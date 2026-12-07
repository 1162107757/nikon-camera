#include "../ios/Classes/HueviaReferenceRaw.h"
#include <iostream>
#include <set>
#include <limits>

using namespace HueviaReferenceRaw;
void require(bool ok,const char *message){if(!ok)throw std::runtime_error(message);}
template<class F>void rejects(F f){bool rejected=false;try{f();}catch(const std::exception&){rejected=true;}require(rejected,"invalid input was accepted");}
int main(){
  try{
    constexpr int w=4096,h=8;Header header{};std::memcpy(header.magic,"HVRF1601",8);header.width=w;header.height=h;header.colors=3;
    header.matrix[0]=header.matrix[5]=header.matrix[10]=1;
    std::vector<uint16_t> sensor(w*h*4);std::vector<uint32_t> reference(w*h),out(w*h);
    for(int y=0;y<h;y++)for(int x=0;x<w;x++){
      double v=(x+.5)/w;for(int c=0;c<3;c++)sensor[(y*w+x)*4+c]=uint16_t(std::lround(v*65535));
      unsigned display=unsigned(std::lround(std::clamp(encoded(std::max(0.,v-.025)*4),0.,1.)*255));reference[y*w+x]=0xff000000u|display<<16|display<<8|display;
    }
    Plane raw{header,sensor.data()};auto saved=sensor;auto check=[](int,double){};auto read=[&](int x,int y){return reference[y*w+x];};auto write=[&](int x,int y,uint32_t p){out[y*w+x]=p;};
    auto response=learn(raw,w,h,w,h,read,check);Controls controls;
    render(raw,w,h,w,h,controls,response,read,write,check);require(out==reference,"neutral display is not exact");
    controls.exposure=-2;render(raw,w,h,w,h,controls,response,read,write,check);
    std::set<unsigned> recoveredWhite;
    for(int x=0;x<w;x++)if((reference[x]&255)==255)recoveredWhite.insert(out[x]&255);
    require(recoveredWhite.size()>40,"RAW detail in clipped JPEG whites did not recover");
    controls={};controls.highlights=-1;render(raw,w,h,w,h,controls,response,read,write,check);
    std::set<unsigned> highlightControl;for(int x=0;x<w;x++)if((reference[x]&255)==255)highlightControl.insert(out[x]&255);
    require(highlightControl.size()>40,"highlight slider lost RAW latitude");
    controls={};controls.exposure=3;render(raw,w,h,w,h,controls,response,read,write,check);
    std::set<unsigned> recoveredBlack;for(int x=0;x<w;x++)if((reference[x]&255)==0)recoveredBlack.insert(out[x]&255);
    require(recoveredBlack.size()>20,"RAW detail in JPEG blacks did not recover");
    controls={};controls.temperature=1;render(raw,w,h,w,h,controls,response,read,write,check);require(out!=reference,"RAW WB has no effect");
    require(sensor==saved,"editing mutated the sensor workspace");
    controls={};render(raw,w,h,w,h,controls,response,read,write,check);require(out==reference,"returning to zero lost exact reference");
    controls.exposure=4;rejects([&]{render(raw,w,h,w,h,controls,response,read,write,check);});
    controls.exposure=std::numeric_limits<double>::quiet_NaN();rejects([&]{controls.validate();});
    rejects([&]{raw.crop(w/2,h);});rejects([&]{validate(header,sizeof(Header)+sensor.size()*2-1);});
    Header wrong=header;wrong.matrix[0]=std::numeric_limits<float>::infinity();rejects([&]{validate(wrong,sizeof(Header)+sensor.size()*2);});
    rejects([&]{learn(raw,w,h,w,h,read,[](int,double){throw std::runtime_error("cancelled");});});
    std::cout<<"{\"referenceExact\":true,\"recoveredHighlightLevels\":"<<recoveredWhite.size()<<",\"highlightSliderLevels\":"<<highlightControl.size()<<",\"recoveredBlackLevels\":"<<recoveredBlack.size()<<",\"whiteBalanceUsesRaw\":true,\"sensorUnchanged\":true,\"invalidWorkspaceRejected\":true,\"cancelled\":true}"<<std::endl;
    return 0;
  }catch(const std::exception &e){std::cerr<<e.what()<<std::endl;return 1;}
}
