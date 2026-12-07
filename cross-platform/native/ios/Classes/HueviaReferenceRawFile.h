#pragma once
#include "HueviaReferenceRaw.h"
#include <cstdio>
#include <memory>
#include <sys/mman.h>
#include <sys/stat.h>
#include <fcntl.h>
#include <unistd.h>

namespace HueviaReferenceRaw {
struct Mapped {
    void *address=MAP_FAILED;size_t length=0;
    explicit Mapped(const char *path){
        int fd=open(path,O_RDONLY|O_CLOEXEC|O_NOFOLLOW);if(fd<0)throw std::runtime_error("Cannot open RAW workspace");
        struct stat info{};if(fstat(fd,&info)||!S_ISREG(info.st_mode)||info.st_size<int64_t(sizeof(Header))||info.st_size>480000072){close(fd);throw std::runtime_error("Invalid RAW workspace length");}
        length=size_t(info.st_size);address=mmap(nullptr,length,PROT_READ,MAP_PRIVATE,fd,0);close(fd);
        if(address==MAP_FAILED)throw std::runtime_error("Cannot map RAW workspace");
        try{validate(*static_cast<const Header *>(address),length);}catch(...){munmap(address,length);address=MAP_FAILED;throw;}
    }
    Mapped(const Mapped&)=delete;Mapped& operator=(const Mapped&)=delete;
    ~Mapped(){if(address!=MAP_FAILED)munmap(address,length);}
    Plane plane()const{return {*static_cast<const Header *>(address),reinterpret_cast<const uint16_t *>(static_cast<const uint8_t *>(address)+sizeof(Header))};}
};
template<class Check>
void decode(const char *path,const char *target,int (*progress)(void *,LibRaw_progress,int,int),void *opaque,Check check){
    auto storage=std::make_unique<HueviaRawProcessor>(LIBRAW_OPTIONS_NO_DATAERR_CALLBACK);auto &raw=*storage;
    raw.imgdata.rawparams.max_raw_memory_mb=512;raw.set_progress_handler(progress,opaque);auto &p=raw.imgdata.params;
    p.half_size=0;p.output_bps=16;p.output_color=0;p.user_flip=0;p.user_qual=3;p.highlight=1;p.use_camera_matrix=3;
    p.gamm[0]=p.gamm[1]=1;p.no_auto_bright=1;p.adjust_maximum_thr=0;p.exp_correc=0;p.bright=1;p.use_camera_wb=1;p.use_auto_wb=0;
    p.no_interpolation=0;p.no_auto_scale=0;p.use_fuji_rotate=1;
    auto checked=[](int code){if(code!=LIBRAW_SUCCESS)throw std::runtime_error(std::string("RAW sensor decoding failed: ")+LibRaw::strerror(code));};
    check(0);checked(raw.open_file(path));
    if(raw.imgdata.sizes.width<1||raw.imgdata.sizes.height<1||uint64_t(raw.imgdata.sizes.width)*raw.imgdata.sizes.height>60000000)throw std::runtime_error("RAW exceeds processing limit");
    checked(raw.unpack());if(raw.error_count())throw std::runtime_error("RAW sensor data is damaged");checked(raw.dcraw_process());check(.8);
    Header h{};std::memcpy(h.magic,"HVRF1601",8);h.width=raw.imgdata.sizes.width;h.height=raw.imgdata.sizes.height;h.colors=raw.imgdata.idata.colors;
    std::memcpy(h.matrix,raw.imgdata.color.rgb_cam,sizeof(h.matrix));
    if(h.colors==1){h.matrix[0]=h.matrix[4]=h.matrix[8]=1;}
    validate(h,sizeof(Header)+uint64_t(h.width)*h.height*8);if(!raw.imgdata.image)throw std::runtime_error("RAW sensor workspace missing");
    std::unique_ptr<FILE,int(*)(FILE*)> output(std::fopen(target,"wb"),std::fclose);if(!output)throw std::runtime_error("Cannot create RAW workspace");
    if(std::fwrite(&h,1,sizeof(h),output.get())!=sizeof(h))throw std::runtime_error("Cannot write RAW workspace header");
    for(unsigned y=0;y<h.height;y+=32){
        check(.8+.19*y/h.height);size_t count=size_t(std::min(32u,h.height-y))*h.width*8;
        if(std::fwrite(raw.imgdata.image+size_t(y)*h.width,1,count,output.get())!=count)throw std::runtime_error("Not enough storage for RAW workspace");
    }
    if(std::fflush(output.get())||fsync(fileno(output.get())))throw std::runtime_error("Cannot save RAW workspace");check(1);
}
}
