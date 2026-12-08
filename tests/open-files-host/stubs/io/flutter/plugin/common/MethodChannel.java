package io.flutter.plugin.common;
public final class MethodChannel {
 public static volatile MethodChannel last;
 public boolean failNextReply;
 public final java.util.concurrent.Semaphore available=new java.util.concurrent.Semaphore(0);
 public interface Result {void success(Object value);void notImplemented();}
 public static final class Call {public final String method;public Call(String method){this.method=method;}}
 public interface Handler {void handle(Call call,Result result);}
 private Handler handler;
 public MethodChannel(BinaryMessenger messenger,String name){last=this;}
 public void setMethodCallHandler(Handler value){handler=value;}
 public void invokeMethod(String name,Object value){if(name.equals("available"))available.release();}
 public Object take(){Object[] result={null};handler.handle(new Call("take"),new Result(){public void success(Object value){if(failNextReply){failNextReply=false;throw new IllegalStateException("test reply transport failure");}java.nio.ByteBuffer envelope=StandardMethodCodec.INSTANCE.encodeSuccessEnvelope(value);envelope.flip();result[0]=StandardMethodCodec.INSTANCE.decodeEnvelope(envelope);}public void notImplemented(){throw new AssertionError();}});return result[0];}
}
