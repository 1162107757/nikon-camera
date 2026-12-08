package android.database;
public interface Cursor extends AutoCloseable {
 boolean moveToFirst();int getColumnIndex(String column);String getString(int index);boolean isNull(int index);long getLong(int index);void close();
}
