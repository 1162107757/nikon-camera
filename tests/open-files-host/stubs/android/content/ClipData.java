package android.content;
public final class ClipData {
 private final android.net.Uri[] values;
 public ClipData(android.net.Uri...values){this.values=values;}
 public int getItemCount(){return values.length;}
 public Item getItemAt(int i){return new Item(values[i]);}
 public static final class Item {private final android.net.Uri uri;Item(android.net.Uri uri){this.uri=uri;}public android.net.Uri getUri(){return uri;}}
}
