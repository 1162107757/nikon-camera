package android.net;
public final class Uri {
 private final java.net.URI value;private Uri(String text){value=java.net.URI.create(text);}
 public static Uri parse(String text){return new Uri(text);}
 public String getScheme(){return value.getScheme();}public String getPath(){return value.getPath();}
 public String getLastPathSegment(){String path=getPath();return path==null?null:path.substring(path.lastIndexOf('/')+1);}
 public String toString(){return value.toString();}
 public int hashCode(){return value.hashCode();}public boolean equals(Object other){return other instanceof Uri&&value.equals(((Uri)other).value);}
}
