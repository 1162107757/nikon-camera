package cc.huevia.shared;

import java.io.*;
import java.nio.charset.StandardCharsets;
import java.util.*;

/** Bounded DNS-SD records only. Discovery never sends a PTP command or scans TCP ports. */
public final class PtpMdnsRecords {
    private static final String TYPE="_ptp._tcp.local";
    private static final class Entry {
        String name,target,address;int port;long expires;
        Entry(String name,long expires){this.name=name;this.expires=expires;}
    }
    private final Map<String,Entry> instances=new LinkedHashMap<>(),services=new LinkedHashMap<>(),addresses=new LinkedHashMap<>();
    private static String key(String name){return name.toLowerCase(Locale.ROOT);}
    private static int word(byte[] data,int pos)throws IOException{
        if(pos<0||pos+2>data.length)throw new IOException("Truncated DNS record");
        return (data[pos]&255)<<8|(data[pos+1]&255);
    }
    private static String name(byte[] data,int[] cursor)throws IOException{
        StringBuilder text=new StringBuilder();int pos=cursor[0],resume=-1,steps=0;
        while(true){
            if(pos<0||pos>=data.length||++steps>128)throw new IOException("Invalid DNS name");
            int count=data[pos++]&255;
            if(count==0){cursor[0]=resume<0?pos:resume;return text.toString();}
            if((count&0xc0)==0xc0){
                if(pos>=data.length)throw new IOException("Truncated DNS pointer");
                int next=(count&63)<<8|(data[pos++]&255);
                if(resume<0)resume=pos;
                pos=next;continue;
            }
            if(count>63||pos+count>data.length||text.length()+count>255)throw new IOException("Invalid DNS label");
            if(text.length()>0)text.append('.');
            text.append(new String(data,pos,count,StandardCharsets.UTF_8));pos+=count;
        }
    }
    public void accept(byte[] packet,int length,long now){
        if(length<12||length>packet.length||length>9000)return;
        byte[] data=Arrays.copyOf(packet,length);
        try{
            int flags=word(data,2);
            if((flags&0x8000)==0||(flags&0x020f)!=0)return;
            int questions=word(data,4),records=word(data,6)+word(data,8)+word(data,10);
            if(questions>64||records>256)return;
            int[] position={12};
            for(int i=0;i<questions;i++){name(data,position);position[0]+=4;if(position[0]>length)return;}
            List<Entry> parsed=new ArrayList<>();List<Integer> types=new ArrayList<>();
            for(int i=0;i<records;i++){
                String owner=name(data,position);int start=position[0];
                int type=word(data,start),clazz=word(data,start+2)&0x7fff;
                long ttl=((long)word(data,start+4)<<16)|word(data,start+6);
                int size=word(data,start+8),value=start+10,end=value+size;
                if(end>length)return;position[0]=end;if(clazz!=1)continue;
                Entry entry=new Entry(owner,now+Math.min(ttl,3600)*1000);
                int[] field={value};
                if(type==12&&key(owner).equals(TYPE)){
                    entry.target=name(data,field);
                    if(field[0]>end||!key(entry.target).endsWith('.'+TYPE))return;
                }else if(type==33&&size>=7&&key(owner).endsWith('.'+TYPE)){
                    entry.port=word(data,value+4);field[0]=value+6;entry.target=name(data,field);
                    if(field[0]>end||entry.port<1||entry.target.isEmpty())return;
                }else if(type==1&&size==4){
                    int a=data[value]&255,b=data[value+1]&255;
                    if(!(a==10||a==192&&b==168||a==172&&b>=16&&b<=31||a==169&&b==254))continue;
                    entry.address=a+"."+b+"."+(data[value+2]&255)+"."+(data[value+3]&255);
                }else continue;
                parsed.add(entry);types.add(type);
            }
            for(int i=0;i<parsed.size();i++){
                Entry e=parsed.get(i);int type=types.get(i);
                Map<String,Entry> map=type==12?instances:type==33?services:addresses;
                String id=key(type==12?e.target:e.name);
                if(e.expires<=now)map.remove(id);else if(map.size()<256||map.containsKey(id))map.put(id,e);
            }
            prune(now);
        }catch(IOException|RuntimeException malformed){/* Ignore a malformed multicast response. */}
    }
    private void prune(long now){
        instances.values().removeIf(e->e.expires<=now);services.values().removeIf(e->e.expires<=now);addresses.values().removeIf(e->e.expires<=now);
    }
    public List<Map<String,Object>> cameras(long now){
        prune(now);List<Map<String,Object>> result=new ArrayList<>();
        for(Entry instance:instances.values()){
            Entry service=services.get(key(instance.target));if(service==null)continue;
            Entry host=addresses.get(key(service.target));if(host==null)continue;
            Map<String,Object> camera=new LinkedHashMap<>();
            camera.put("name",instance.target.substring(0,instance.target.length()-TYPE.length()-1));
            camera.put("host",host.address);camera.put("port",service.port);camera.put("source","bonjour");result.add(camera);
        }
        return result;
    }
    public List<byte[]> queries(long now){
        prune(now);List<byte[]> result=new ArrayList<>();result.add(query(TYPE,12));
        for(Entry instance:instances.values()){
            if(result.size()>=32)break;
            Entry service=services.get(key(instance.target));
            if(service==null)result.add(query(instance.target,33));
            else if(!addresses.containsKey(key(service.target)))result.add(query(service.target,1));
        }
        return result;
    }
    private static byte[] query(String name,int type){
        try{
            ByteArrayOutputStream bytes=new ByteArrayOutputStream();DataOutputStream out=new DataOutputStream(bytes);
            out.writeShort(0);out.writeShort(0);out.writeShort(1);out.writeShort(0);out.writeShort(0);out.writeShort(0);
            for(String label:name.split("\\.")){byte[] value=label.getBytes(StandardCharsets.UTF_8);if(value.length==0||value.length>63)return new byte[0];out.writeByte(value.length);out.write(value);}
            out.writeByte(0);out.writeShort(type);out.writeShort(1);return bytes.toByteArray();
        }catch(IOException impossible){throw new AssertionError(impossible);}
    }
}
