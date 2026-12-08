package io.flutter.plugin.common;
public final class MethodChannel {
 public static volatile MethodChannel last;
 public final java.util.concurrent.Semaphore available=new java.util.concurrent.Semaphore(0);
 public interface Result {void success(Object value);void notImplemented();}
 public static final class Call {public final String method;public Call(String method){this.method=method;}}
 public interface Handler {void handle(Call call,Result result);}
 private Handler handler;
 public MethodChannel(BinaryMessenger messenger,String name){last=this;}
 public void setMethodCallHandler(Handler value){handler=value;}
 public void invokeMethod(String name,Object value){if(name.equals("available"))available.release();}
 public Object take(){Object[] result={null};handler.handle(new Call("take"),new Result(){public void success(Object value){result[0]=value;}public void notImplemented(){throw new AssertionError();}});return result[0];}
}
