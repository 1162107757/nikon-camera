package cc.huevia.shared;

import cc.huevia.ncp.Np3PreviewProfile;
import cc.huevia.ncp.PresetPreviewProfile;
import cc.huevia.ncp.PresetPreviewProfiles;
import java.io.IOException;
import java.util.Arrays;

/** Real imported V7/V8 Flexible Color records with a curve and remembered manual tone values. */
public final class FlexibleCurveStoredToneChecks {
    private FlexibleCurveStoredToneChecks() {}
    private static final byte[] V7 = hex("4e43500000000100000000043033313000000200000000145a525f414746415632303000000000000000000000000300000000020020000004000000000200000000050000000002ff0100000600000000028804000007000000000284040000080000000002ff040000090000000002ff0400000a0000000002ff0400000b0000000002ff0400000c0000000002ff0000000d0000000002ff0000000e0000000002ff0400000f0000000002ff010000100000000002ff010000110000000002ff010000120000000002ff010000130000000002ff01000014000000000280010000150000000002ff0a000016000000000284040000170000000002ff040000180000000002ff040000190000000002880100001a00000000026e0100001b0000000002880100001c0000000002820100001d00000000027c0100001e0000000002940100001f000000001c7e8f837b888478888185787e7c857e78927d808080808080010101000000200000000014802d88818000808080d7857f01010100ad0180010000000200000242493000ff06ff010005000537348080cdd6ffff000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000028202f0035e03cc043a04a80515058305f1065f06cd073a07a80816088408f2095f09cd0a3b0aa90b170b840bf20c600cce0d3c0da90e170e850ef30f610fcf103c10aa1118118611f4126112cf133d13ab1419148614f4156215d0163e16ab1719178717f5186318d0193e19ac1a1a1aa01b251bab1c311cb71d3d1dc21e481ece1f541fd9205f20e5216b21f1227622fc23822408248d25132599261f26a5272a27b0283628bc294129c72a4d2ad32b592bde2c642cea2d702df52e7b2f012f87300d30923118319e322432aa332f33b5343b34c1354635cc365236d8375e37e3386938ef397539fa3a803b063b8c3c123c973d1d3da33e293eae3f343fba404040cf415f41ee427e430d439d442c44bc454b45db466a46fa4789481948a9493849c84a574ae74b764c064c954d254db44e444ed34f634ff25082511151a1523052c0534f53df546e54fe558d561d56ac573c57cb585b58eb597a5a0a5a995b295bb85c485cd75d675df65e865f155fa5603460c4615361e3627263026391642164b0654065cf665f66ee677e680d689d692d69bc6a4c6adb6b6b6bd46c3d6ca76d106d796de36e4c6eb66f1f6f886ff2705b70c4712e71977200726a72d3733d73a6740f747974e2754b75b5761e768876f1775a77c4782d78967900796979d27a3c7aa57b0f7b787be17c4b7cb47d1d7d877df07e5a7ec37f2c7f967fff7fff00000000");
    private static final byte[] V8 = hex("4e43500000000100000000043033313000000200000000145a525f414746415632303000000000000000000000000300000000020020000004000000000200000000050000000002ff0100000600000000028804000007000000000284040000080000000002ff040000090000000002ff0400000a0000000002ff0400000b0000000002ff0400000c0000000002ff0000000d0000000002ff0000000e0000000002ff0400000f0000000002ff010000100000000002ff010000110000000002ff010000120000000002ff010000130000000002ff01000014000000000280010000150000000002ff0a000016000000000284040000170000000002ff040000180000000002ff040000190000000002880100001a00000000026e0100001b0000000002880100001c0000000002820100001d00000000027c0100001e0000000002940100001f000000001c7e8f837b888478888185787e7c857e78927d808080808080010101000000200000000014802d88818000808080d7857f01010100ad0180010000000200000242493000ff00ff010005000537348080cdd6ffff000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000028202ec035503be0427049004fa056305cc0636069f0709077207dc084608b0091a098509ef0a5a0ac40b2f0b9a0c050c710cdd0d480db40e210e8d0efa0f670fd4104210b0111e118c11fb126a12d9134913b91429149a150b157c15ee166016d3174617b9182d18a11916198b1a001a761aed1b641bdb1c531ccb1d441dbd1e371eb11f2c1fa72022209e211a2197221422922310238e240d248c250c258c260d268e270f2791281328962919299c2a202aa52b292bae2c342cba2d402dc72e4e2ed52f5d2fe5306e30f73180320a3294331f33aa343534c1354d35d9366636f33781380f389d392b39ba3a4a3ad93b693bfa3c8a3d1b3dad3e3f3ed13f633ff64089411d41b0424442d9436d44024497452c45c2465746ed4783481948af494649dc4a724b094b9f4c354ccc4d624df84e8f4f254fbb505150e6517c521252a7533c53d1546554fa558e562156b5574857db586d58ff59915a225ab35b435bd35c635cf25d805e0e5e9b5f285fb4604060cb615561df626862f0637763fe6484650a658e661266956717679868196898691769956a126a8e6b086b826bfb6c736cea6d606dd66e4a6ebd6f306fa27012708370f2716071ce723b72a87314737f73e9745374bc7525758d75f5765c76c27728778e77f3785878bc7921798479e77a4a7aad7b107b727bd47c357c977cf87d5a7dbb7e1b7e7c7edd7f3e7f9e7fff00000000");
    public static int run() throws Exception {
        int checks = 0;
        int[] pixels = new int[48 * 32];
        for (int y=0;y<32;y++) for (int x=0;x<48;x++) pixels[y*48+x]=0xff000000|(x*255/47)<<16|(y*255/31)<<8|((x+y)*255/78);
        for (byte[] fixture : new byte[][] { V7, V8 }) {
            byte[] original = fixture.clone();
            PresetPreviewProfile profile = PresetPreviewProfiles.fromPreset(fixture);
            require(profile instanceof Np3PreviewProfile, "Flexible Color dispatch"); checks++;
            require(((Np3PreviewProfile)profile).hasCustomCurve(), "Stored curve remains enabled"); checks++;
            byte[] disabled = fixture.clone();
            for (int tag=0x1900;tag<=0x1d00;tag+=0x100) disabled[at(disabled,tag)] = 1;
            PresetPreviewProfile reference = PresetPreviewProfiles.fromPreset(disabled);
            int[] expected = reference.render(pixels,48,32);
            require(Arrays.equals(profile.render(pixels,48,32),expected), "Disabled tone values must not be applied twice"); checks++;
            for (int tag=0x1900;tag<=0x1d00;tag+=0x100) {
                for (int value : new int[] {-100,-1,0,1,100}) {
                    byte[] remembered = fixture.clone();remembered[at(remembered,tag)] = (byte)(value+128);
                    PresetPreviewProfile parsed = PresetPreviewProfiles.fromPreset(remembered);
                    require(Arrays.equals(parsed.render(pixels,48,32),expected), "Remembered manual control must stay inactive under a curve"); checks++;
                }
                for (int invalid : new int[] {0,2,27,229,255}) {
                    byte[] malformed = fixture.clone();malformed[at(malformed,tag)] = (byte)invalid;
                    rejects(malformed); checks++;
                }
                byte[] wrongType = fixture.clone();wrongType[at(wrongType,tag)+1] = 4;
                rejects(wrongType); checks++;
            }
            byte[] noCurve = withoutCurve(fixture);
            for (int tag=0x1900;tag<=0x1d00;tag+=0x100) noCurve[at(noCurve,tag)] = (byte)128;
            PresetPreviewProfile neutral = PresetPreviewProfiles.fromPreset(noCurve);
            byte[] contrast = noCurve.clone();contrast[at(contrast,0x1900)] = (byte)(128+35);
            PresetPreviewProfile adjusted = PresetPreviewProfiles.fromPreset(contrast);
            require(!((Np3PreviewProfile)neutral).hasCustomCurve(), "Absent curve remains absent"); checks++;
            require(Math.abs(adjusted.mapTone(.35)-neutral.mapTone(.35))>.001, "Manual tone remains active without a curve"); checks++;
            byte[] invalidSample = fixture.clone();int sample = at(invalidSample,2)+64;
            invalidSample[sample]=(byte)0x80;invalidSample[sample+1]=0;
            rejects(invalidSample); checks++;
            byte[] unsupportedBase = fixture.clone();int base = at(unsupportedBase,0x300);
            unsupportedBase[base]=0x12;unsupportedBase[base+1]=0x34;
            rejects(unsupportedBase); checks++;
            rejects(Arrays.copyOf(fixture,fixture.length-1)); checks++;
            require(Arrays.equals(fixture,original), "Preview must preserve source preset bytes"); checks++;
            require(!profile.modelVersion().endsWith("-v5"), "Updated preview model must invalidate cached results"); checks++;
        }
        System.out.println("PASS "+checks+" Flexible Color stored-tone curve checks");
        return checks;
    }
    private static void rejects(byte[] data) throws Exception {
        try { PresetPreviewProfiles.fromPreset(data);throw new AssertionError("Malformed or unsupported preset accepted"); }
        catch (IOException expected) {}
    }
    private static int at(byte[] data,int target) {
        for(int offset=4;offset+8<=data.length;) {
            int tag=word(data,offset),length=word(data,offset+4);
            if(tag==target)return offset+8;
            if(tag==0||length<0||offset+8+length>data.length)break;
            offset+=8+length;
        }
        throw new AssertionError("Required fixture record missing");
    }
    private static byte[] withoutCurve(byte[] data) {
        int start=at(data,2)-8,length=word(data,start+4)+8;
        byte[] result=new byte[data.length-length];
        System.arraycopy(data,0,result,0,start);
        System.arraycopy(data,start+length,result,start,data.length-start-length);
        return result;
    }
    private static int word(byte[] data,int at) { return (data[at]&255)<<24|(data[at+1]&255)<<16|(data[at+2]&255)<<8|(data[at+3]&255); }
    private static byte[] hex(String value) { byte[] out=new byte[value.length()/2];for(int i=0;i<out.length;i++)out[i]=(byte)((Character.digit(value.charAt(i*2),16)<<4)|Character.digit(value.charAt(i*2+1),16));return out; }
    private static void require(boolean condition,String reason) { if(!condition)throw new AssertionError(reason); }
}
