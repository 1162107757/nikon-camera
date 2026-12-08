package android.content;
import android.net.Uri;
import java.util.*;
public final class Intent {
 public static final String ACTION_VIEW="android.intent.action.VIEW",ACTION_SEND="android.intent.action.SEND",ACTION_SEND_MULTIPLE="android.intent.action.SEND_MULTIPLE",EXTRA_STREAM="android.intent.extra.STREAM";
 private final String action;private Uri data;private ClipData clip;private final Map<String,Object> extras=new HashMap<>();
 public Intent(String action){this.action=action;}
 public String getAction(){return action;}
 public Intent setData(Uri value){data=value;return this;}public Uri getData(){return data;}
 public Intent putExtra(String key,Object value){extras.put(key,value);return this;}
 @SuppressWarnings("unchecked") public <T>T getParcelableExtra(String key){return (T)extras.get(key);}
 @SuppressWarnings("unchecked") public <T>ArrayList<T> getParcelableArrayListExtra(String key){return (ArrayList<T>)extras.get(key);}
 public Intent setClipData(ClipData value){clip=value;return this;}public ClipData getClipData(){return clip;}
}
