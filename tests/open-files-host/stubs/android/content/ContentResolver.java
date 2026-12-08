package android.content;
public abstract class ContentResolver {
 public abstract android.database.Cursor query(android.net.Uri uri,String[] columns,String selection,String[] args,String order);
 public abstract java.io.InputStream openInputStream(android.net.Uri uri)throws java.io.IOException;
}
