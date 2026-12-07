package cc.huevia.shared;

import java.io.*;
import java.nio.charset.StandardCharsets;
import java.util.*;

final class PtpMdnsRecordsTest {
    private static int checks;
    private static final String TYPE="_ptp._tcp.local",CAMERA="Z6_2."+TYPE,HOST="nikon-z6.local";
    private static void yes(boolean value){checks++;if(!value)throw new AssertionError("mDNS check "+checks);}
    private static byte[] name(String value)throws IOException{
        ByteArrayOutputStream bytes=new ByteArrayOutputStream();
        for(String label:value.split("\\.")){byte[] text=label.getBytes(StandardCharsets.UTF_8);bytes.write(text.length);bytes.write(text);}bytes.write(0);return bytes.toByteArray();
    }
    private static byte[] rr(String owner,int type,int ttl,byte[] data)throws IOException{
        ByteArrayOutputStream bytes=new ByteArrayOutputStream();DataOutputStream out=new DataOutputStream(bytes);
        out.write(name(owner));out.writeShort(type);out.writeShort(1);out.writeInt(ttl);out.writeShort(data.length);out.write(data);return bytes.toByteArray();
    }
    private static byte[] srv()throws IOException{
        ByteArrayOutputStream bytes=new ByteArrayOutputStream();DataOutputStream out=new DataOutputStream(bytes);
        out.writeShort(0);out.writeShort(0);out.writeShort(15740);out.write(name(HOST));return bytes.toByteArray();
    }
    private static byte[] packet(byte[]... rows)throws IOException{
        ByteArrayOutputStream bytes=new ByteArrayOutputStream();DataOutputStream out=new DataOutputStream(bytes);
        out.writeShort(0);out.writeShort(0x8400);out.writeShort(0);out.writeShort(rows.length);out.writeShort(0);out.writeShort(0);
        for(byte[] row:rows)out.write(row);return bytes.toByteArray();
    }
    private static void accept(PtpMdnsRecords records,long now,byte[] data){records.accept(data,data.length,now);}
    static int run()throws Exception{
        checks=0;PtpMdnsRecords records=new PtpMdnsRecords();
        yes(records.queries(0).size()==1);yes(records.cameras(0).isEmpty());
        accept(records,0,packet(rr(TYPE,12,10,name(CAMERA))));yes(records.cameras(0).isEmpty());yes(records.queries(0).size()==2);
        accept(records,0,packet(rr(CAMERA,33,10,srv())));yes(records.cameras(0).isEmpty());
        accept(records,0,packet(rr(HOST,1,10,new byte[]{(byte)172,20,10,3})));
        List<Map<String,Object>> cameras=records.cameras(0);yes(cameras.size()==1);
        yes(cameras.get(0).get("name").equals("Z6_2"));yes(cameras.get(0).get("host").equals("172.20.10.3"));yes(cameras.get(0).get("port").equals(15740));
        // Truncation, looping compression, query packets and unrelated/public
        // services must never create a camera candidate or mutate good records.
        byte[] valid=packet(rr(TYPE,12,10,name(CAMERA)),rr(CAMERA,33,10,srv()),rr(HOST,1,10,new byte[]{(byte)172,20,10,3}));
        for(int size=0;size<12;size++){records.accept(valid,size,1);yes(records.cameras(1).size()==1);}
        byte[] loop=packet(new byte[]{(byte)0xc0,12,0,12,0,1,0,0,0,1,0,2,(byte)0xc0,12});
        accept(records,1,loop);yes(records.cameras(1).size()==1);
        byte[] query=valid.clone();query[2]=0;query[3]=0;accept(records,1,query);yes(records.cameras(1).size()==1);
        accept(records,1,packet(rr(TYPE,12,10,name("printer._ipp._tcp.local"))));yes(records.cameras(1).size()==1);
        PtpMdnsRecords publicHost=new PtpMdnsRecords();
        accept(publicHost,0,packet(rr(TYPE,12,10,name(CAMERA)),rr(CAMERA,33,10,srv()),rr(HOST,1,10,new byte[]{8,8,8,8})));yes(publicHost.cameras(0).isEmpty());
        accept(records,1,packet(rr(TYPE,12,0,name(CAMERA))));yes(records.cameras(1).isEmpty());
        accept(records,10,valid);yes(records.cameras(10).size()==1);yes(records.cameras(10011).isEmpty());
        System.out.println("PASS "+checks+" mDNS discovery checks; split responses, local targets, expiry, goodbye, compression loops and truncation");
        return checks;
    }
}
