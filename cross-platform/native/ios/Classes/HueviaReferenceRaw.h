#pragma once
#include <algorithm>
#include <array>
#include <cmath>
#include <cstdint>
#include <cstring>
#include <stdexcept>
#include <vector>

// A scene-linear, demosaiced camera-space workspace. Samples remain 16-bit;
// conversion to RGB, WB, exposure and tone-range edits use floating point.
// No JPEG samples enter this workspace. The reference supplies the display
// response and an exact zero-edit residual, never the recoverable scene data.
namespace HueviaReferenceRaw {
struct Header {
    char magic[8];uint32_t width,height,colors,reserved;float matrix[12];
};
static_assert(sizeof(Header)==72,"RAW workspace header layout changed");
inline void validate(const Header &h,uint64_t length){
    if(std::memcmp(h.magic,"HVRF1601",8)||h.width<1||h.height<1||h.width>65535||h.height>65535||uint64_t(h.width)*h.height>60000000
       ||(h.colors!=1&&h.colors!=3&&h.colors!=4)||h.reserved||length!=sizeof(Header)+uint64_t(h.width)*h.height*8)
        throw std::runtime_error("RAW 16-bit workspace is invalid");
    for(float m:h.matrix)if(!std::isfinite(m)||std::abs(m)>10000)throw std::runtime_error("RAW colour matrix is invalid");
}
inline double linear(double s){return s<=.04045?s/12.92:std::pow((s+.055)/1.055,2.4);}
inline double encoded(double v){return v<=.0031308?12.92*v:1.055*std::pow(std::max(0.,v),1/2.4)-.055;}
inline double smooth(double a,double b,double x){double t=std::clamp((x-a)/(b-a),0.,1.);return t*t*(3-2*t);}
struct Controls {
    double exposure=0,highlights=0,shadows=0,whites=0,blacks=0,temperature=0,tint=0;
    bool neutral()const{return exposure==0&&highlights==0&&shadows==0&&whites==0&&blacks==0&&temperature==0&&tint==0;}
    void validate()const{
        if(!std::isfinite(exposure)||std::abs(exposure)>3)throw std::runtime_error("RAW exposure is out of range");
        for(double v:{highlights,shadows,whites,blacks,temperature,tint})if(!std::isfinite(v)||std::abs(v)>1)throw std::runtime_error("RAW control is out of range");
    }
};
struct Plane {
    const Header &header;const uint16_t *samples;
    // Same active image, centered optical border removal, then resampling.
    // Reject incompatible framing instead of hiding it with a colour fit.
    std::array<double,4> crop(int referenceWidth,int referenceHeight)const{
        const double w=header.width,h=header.height,r=double(referenceWidth)/referenceHeight;
        if(referenceWidth<1||referenceHeight<1||std::abs(std::log((w/h)/r))>.08||double(referenceWidth)*referenceHeight<w*h*.85)
            throw std::runtime_error("RAW and camera preview framing do not match");
        if(referenceWidth<=w&&referenceHeight<=h&&w-referenceWidth<=64&&h-referenceHeight<=64)
            return {(w-referenceWidth)/2,(h-referenceHeight)/2,double(referenceWidth),double(referenceHeight)};
        double cw=w,ch=h;if(w/h>r)cw=h*r;else ch=w/r;
        return {(w-cw)/2,(h-ch)/2,cw,ch};
    }
    std::array<double,4> camera(double x,double y)const{
        x=std::clamp(x,0.,double(header.width-1));y=std::clamp(y,0.,double(header.height-1));
        int x0=int(x),y0=int(y),x1=std::min(x0+1,int(header.width)-1),y1=std::min(y0+1,int(header.height)-1);double tx=x-x0,ty=y-y0;
        std::array<double,4> result{};
        for(int c=0;c<4;c++){
            double a=samples[(size_t(y0)*header.width+x0)*4+c]*(1-tx)+samples[(size_t(y0)*header.width+x1)*4+c]*tx;
            double b=samples[(size_t(y1)*header.width+x0)*4+c]*(1-tx)+samples[(size_t(y1)*header.width+x1)*4+c]*tx;
            result[c]=(a*(1-ty)+b*ty)/65535.;
        }
        return result;
    }
    std::array<double,3> rgb(const std::array<double,4> &cam,double temperature=0,double tint=0)const{
        // Relative WB before the camera-to-RGB matrix, without 8-bit clipping.
        double gains[4]={std::exp2(temperature*.65+tint*.15),std::exp2(-tint*.35),std::exp2(-temperature*.65+tint*.15),std::exp2(-tint*.35)};
        std::array<double,3> out{};
        if(header.colors==1){out.fill(cam[0]);return out;}
        for(int c=0;c<3;c++)for(int j=0;j<int(header.colors);j++)out[c]+=header.matrix[c*4+j]*cam[j]*gains[j];
        return out;
    }
};
struct Response {
    static constexpr int N=256;
    std::array<double,N> values{},counts{};
    static double position(double x){return std::clamp((std::log2(std::max(std::exp2(-18.),x))+18)/22*(N-1),0.,double(N-1));}
    void add(double raw,double reference){if(raw>0&&std::isfinite(raw)){int i=int(std::lround(position(raw)));values[i]+=reference;counts[i]++;}}
    void finish(){
        // Weighted isotonic regression: a monotone camera response, not a LUT
        // applied to an already clipped/quantized JPEG development.
        std::vector<double> mean,weight;std::vector<int> first,last;
        for(int i=0;i<N;i++)if(counts[i]>0){
            mean.push_back(values[i]/counts[i]);weight.push_back(counts[i]);first.push_back(i);last.push_back(i);
            while(mean.size()>1&&mean[mean.size()-2]>mean.back()){
                size_t n=mean.size()-2;double w=weight[n]+weight[n+1];mean[n]=(mean[n]*weight[n]+mean[n+1]*weight[n+1])/w;weight[n]=w;last[n]=last[n+1];
                mean.pop_back();weight.pop_back();first.pop_back();last.pop_back();
            }
        }
        if(mean.empty())throw std::runtime_error("No valid RAW display reference samples");
        values.fill(-1);
        for(size_t k=0;k<mean.size();k++)for(int i=first[k];i<=last[k];i++)values[i]=mean[k];
        int previous=-1;
        for(int i=0;i<N;i++)if(values[i]>=0){
            if(previous<0){for(int j=0;j<i;j++)values[j]=values[i]*std::exp2((j-i)*22./(N-1));}
            else for(int j=previous+1;j<i;j++)values[j]=values[previous]+(values[i]-values[previous])*(j-previous)/double(i-previous);
            previous=i;
        }
        for(int j=previous+1;j<N;j++)values[j]=std::min(1.,values[previous]+(1-values[previous])*(1-std::exp2(-(j-previous)*22./(N-1))));
    }
    double at(double raw)const{
        if(raw<=0)return 0;double p=position(raw);int i=std::min(N-2,int(p));return values[i]+(values[i+1]-values[i])*(p-i);
    }
};
// Reference pixels are sRGB, non-premultiplied ARGB. A host adapter handles
// RGBA/BGRA byte layout, codecs, cancellation, private caches and checksums.
template<class Read,class Check>
std::array<Response,3> learn(const Plane &raw,int referenceWidth,int referenceHeight,int width,int height,Read read,Check check){
    auto crop=raw.crop(referenceWidth,referenceHeight);
    std::array<Response,3> response;int step=std::max(1,int(std::sqrt(double(width)*height/65536)));
    for(int y=0;y<height;y+=step){check(y,.1*y/height);for(int x=0;x<width;x+=step){
        auto rgb=raw.rgb(raw.camera(crop[0]+(x+.5)*crop[2]/width-.5,crop[1]+(y+.5)*crop[3]/height-.5));uint32_t pixel=read(x,y);
        double scene=.2126*rgb[0]+.7152*rgb[1]+.0722*rgb[2];
        double display=(.2126*((pixel>>16)&255)+.7152*((pixel>>8)&255)+.0722*(pixel&255))/255.;
        response[0].add(scene,display);
    }}
    response[0].finish();response[1]=response[2]=response[0];return response;
}
template<class Read,class Write,class Check>
void render(const Plane &raw,int referenceWidth,int referenceHeight,int width,int height,const Controls &controls,const std::array<Response,3> &response,Read read,Write write,Check check){
    controls.validate();auto crop=raw.crop(referenceWidth,referenceHeight);
    if(width<1||height<1||width>referenceWidth||height>referenceHeight)throw std::runtime_error("Invalid RAW output size");
    if(controls.neutral()){for(int y=0;y<height;y++){check(y,double(y)/height);for(int x=0;x<width;x++)write(x,y,read(x,y));}return;}
    auto sample=[&](int x,int y){return raw.camera(crop[0]+(x+.5)*crop[2]/width-.5,crop[1]+(y+.5)*crop[3]/height-.5);};
    for(int y=0;y<height;y++){
        check(y,.1+.9*y/height);
        for(int x=0;x<width;x++){
            uint32_t reference=read(x,y);double sr[3]={double((reference>>16)&255)/255.,double((reference>>8)&255)/255.,double(reference&255)/255.};
            double l=.2126*sr[0]+.7152*sr[1]+.0722*sr[2];
            double ev=controls.exposure+2*controls.highlights*smooth(.45,.95,l)+2*controls.shadows*(1-smooth(.05,.6,l))
                +1.5*controls.whites*smooth(.7,1,l)+1.5*controls.blacks*(1-smooth(0,.3,l));
            double gain=std::exp2(ev);auto cam=sample(x,y);auto base=raw.rgb(cam),edited=raw.rgb(cam,controls.temperature,controls.tint);uint32_t result=0xff000000;
            double baseY=std::max(1.e-8,.2126*base[0]+.7152*base[1]+.0722*base[2]);
            double editedY=std::max(1.e-8,.2126*edited[0]+.7152*edited[1]+.0722*edited[2]);
            double before=linear(response[0].at(baseY)),after=linear(response[0].at(editedY*gain));
            double displayGain=(after+1.e-8)/(before+1.e-8);
            for(int c=0;c<3;c++){
                // A scene-driven luminance ratio preserves the camera's colour
                // and local detail; adding three unrelated gamma-space deltas
                // would create coloured halos and posterized dark edges.
                double chroma=1;
                if(controls.temperature!=0||controls.tint!=0)chroma=std::clamp((std::max(0.,edited[c])+1.e-6)/(std::max(0.,base[c])+1.e-6)*baseY/editedY,.1,10.);
                double sceneChroma=std::clamp(std::max(0.,edited[c])/editedY,0.,3.);
                double recoveredBlack=std::max(0.,after-before)*(1-smooth(0,.025,sr[c]))*sceneChroma;
                double v=encoded(linear(sr[c])*displayGain*chroma+recoveredBlack);
                unsigned byte=unsigned(std::lround(std::clamp(v,0.,1.)*255));result|=byte<<(16-c*8);
            }
            write(x,y,result);
        }
    }
}
}
