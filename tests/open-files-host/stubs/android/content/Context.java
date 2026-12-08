package android.content;
public abstract class Context {
 public Context getApplicationContext(){return this;}
 public abstract java.io.File getFilesDir();
 public abstract ContentResolver getContentResolver();
}
