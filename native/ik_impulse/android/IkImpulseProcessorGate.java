package com.ryanheise.just_audio;
import android.os.Looper;
import android.os.Debug;
import androidx.media3.common.C;
import androidx.media3.common.audio.AudioProcessor.AudioFormat;
import io.flutter.plugin.common.*;
import java.nio.*;
import java.nio.file.*;
import java.io.*;
import java.util.*;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.TimeUnit;

public final class IkImpulseProcessorGate {
  static final Messenger messenger = new Messenger();
  static long request;
  static final class Messenger implements BinaryMessenger {
    BinaryMessageHandler handler;
    public void send(String channel, ByteBuffer message) {}
    public void send(String channel, ByteBuffer message, BinaryReply reply) {}
    public void setMessageHandler(String channel, BinaryMessageHandler handler) { this.handler = handler; }
    Object call(String method, Object args) {
      ByteBuffer encoded = StandardMethodCodec.INSTANCE.encodeMethodCall(new MethodCall(method, args));
      encoded.flip();
      final Object[] reply = {null};
      final FlutterException[] failure = {null};
      final CountDownLatch completed = new CountDownLatch(1);
      handler.onMessage(encoded, data -> {
        data.flip();
        try { reply[0] = StandardMethodCodec.INSTANCE.decodeEnvelope(data); }
        catch(FlutterException error) { failure[0] = error; }
        finally { completed.countDown(); }
      });
      try { check(completed.await(30,TimeUnit.SECONDS),"method reply "+method); }
      catch(InterruptedException error) { throw new AssertionError(error); }
      if(failure[0]!=null)throw failure[0];
      return reply[0];
    }
  }
  static void check(boolean condition, String label) {
    if (!condition) { System.out.println("ANDROID_PROCESSOR_FAIL " + label); throw new AssertionError(label); }
  }
  static void apply(boolean enabled) {
    HashMap<String,Object> values = new HashMap<>(); values.put("enabled",enabled); values.put("requestId",++request);
    messenger.call("apply",values);
  }
  static void apply(boolean enabled,int presetId) {
    HashMap<String,Object> values = new HashMap<>(); values.put("enabled",enabled); values.put("requestId",++request); values.put("presetId",presetId);
    messenger.call("apply",values);
  }
  static void rejected(boolean enabled,int presetId,String code) {
    Map<String,Object> before=read();
    try { apply(enabled,presetId); throw new AssertionError("accepted "+code); }
    catch(FlutterException error) { check(code.equals(error.code),"rejection "+error.code); }
    Map<String,Object> after=read();
    check(number(before,"requestId")==number(after,"requestId"),"rejected request preserved");
    check(number(before,"presetId")==number(after,"presetId"),"rejected preset preserved");
  }
  @SuppressWarnings("unchecked") static Map<String,Object> read() { return (Map<String,Object>)messenger.call("read",null); }
  static long number(Map<String,Object> value,String key) { return ((Number)value.get(key)).longValue(); }
  static ByteBuffer pcm(int frames,int channels,boolean impulse) {
    ByteBuffer bytes=ByteBuffer.allocateDirect(frames*channels*2).order(ByteOrder.nativeOrder());
    for(int frame=0;frame<frames;frame++) for(int channel=0;channel<channels;channel++)
      bytes.putShort((short)(impulse ? (frame==0 ? (channel==0 ? 16384 : 8192) : 0) : (frame%71-35)*200));
    return (ByteBuffer)bytes.flip();
  }
  static byte[] bytes(ByteBuffer buffer) { byte[] result=new byte[buffer.remaining()];buffer.get(result);return result; }
  static void golden(String dir,int presetId,int rate,int channels,long expectedDelay) throws Exception {
    apply(true,presetId);
    IkImpulseProcessor p=new IkImpulseProcessor();
    p.configure(new AudioFormat(rate,channels,C.ENCODING_PCM_16BIT));p.flush();
    ByteArrayOutputStream result=new ByteArrayOutputStream();
    p.queueInput(pcm(1,channels,true));result.write(bytes(p.getOutput()));
    Map<String,Object> state=read();
    check(Boolean.TRUE.equals(state.get("enabled")),"active enabled");
    check(number(state,"presetId")==presetId,"active preset");
    check(number(state,"processedFrames")==1,"actual processing frame");
    check(number(state,"delayMicroseconds")==expectedDelay,"actual delay");
    p.queueEndOfStream();
    int calls=0;
    while(!p.isEnded() && calls++<1000)result.write(bytes(p.getOutput()));
    check(p.isEnded(),"EOF completion");
    byte[] reference=Files.readAllBytes(Paths.get(dir,"expected-"+presetId+"-"+rate+"-"+channels+".pcm"));
    byte[] actual=result.toByteArray();
    check(actual.length==reference.length,"full tail length "+actual.length+"/"+reference.length);
    ByteBuffer a=ByteBuffer.wrap(actual).order(ByteOrder.LITTLE_ENDIAN),b=ByteBuffer.wrap(reference).order(ByteOrder.LITTLE_ENDIAN);
    int error=0;while(a.hasRemaining())error=Math.max(error,Math.abs((int)a.getShort()-(int)b.getShort()));
    check(error<=1,"direct IR quantization "+error);
    int peak=peakFrame(actual),referencePeak=peakFrame(reference);
    check(peak==referencePeak,"actual impulse peak "+peak+"/"+referencePeak);
    p.flush();p.queueInput(pcm(1000,channels,true));p.getOutput();
    p.flush();ByteBuffer zero=ByteBuffer.allocateDirect(20000*channels*2).order(ByteOrder.nativeOrder());
    p.queueInput(zero);for(byte sample:bytes(p.getOutput()))check(sample==0,"seek history cleared");
    apply(false,presetId);p.queueInput(pcm(20000,channels,false));p.getOutput();
    check(!Boolean.TRUE.equals(read().get("enabled")),"disabled after samples");
    p.reset();p.dispose();
    System.out.println("ANDROID_PROCESSOR_GOLDEN preset="+presetId+" rate="+rate+" channels="+channels+" quantization_error="+error+" full_tail_bytes="+actual.length+" peak_frame="+peak+" delay_us="+expectedDelay);
  }
  static int peakFrame(byte[] bytes) {
    ByteBuffer pcm=ByteBuffer.wrap(bytes).order(ByteOrder.LITTLE_ENDIAN);
    long maximum=-1;int peak=0,frame=0;
    while(pcm.hasRemaining()) {
      long left=pcm.getShort(),right=pcm.getShort(),energy=left*left+right*right;
      if(energy>maximum){maximum=energy;peak=frame;}
      frame++;
    }
    return peak;
  }
  static int preparedCount(IkImpulseProcessor p) throws Exception {
    java.lang.reflect.Field field=IkImpulseProcessor.class.getDeclaredField("prepared");field.setAccessible(true);
    return ((Map<?,?>)field.get(p)).size();
  }
  static void transitions() throws Exception {
    apply(false);IkImpulseProcessor p=new IkImpulseProcessor();
    check(preparedCount(p)==0,"disabled default allocates no kernel");
    p.configure(new AudioFormat(48000,2,C.ENCODING_PCM_16BIT));p.flush();
    ByteBuffer dry=pcm(20000,2,false);byte[] expected=bytes(dry.duplicate());p.queueInput(dry);
    check(Arrays.equals(expected,bytes(p.getOutput())),"off bit exact");
    apply(true);dry=pcm(5995,2,false);expected=bytes(dry.duplicate());p.queueInput(dry);
    check(Arrays.equals(expected,bytes(p.getOutput())),"warmup bit exact");
    check(Boolean.TRUE.equals(read().get("transitioning")),"warmup transitioning");
    check(!Boolean.TRUE.equals(read().get("enabled")),"warmup old effective");
    p.queueInput(pcm(7200,2,false));p.getOutput();check(Boolean.TRUE.equals(read().get("enabled")),"crossfade complete");
    apply(false);p.queueInput(pcm(7200,2,false));p.getOutput();check(!Boolean.TRUE.equals(read().get("enabled")),"off complete");
    dry=pcm(20000,2,false);expected=bytes(dry.duplicate());p.queueInput(dry);
    check(Arrays.equals(expected,bytes(p.getOutput())),"off exact after limiter");
    check(number(read(),"delayMicroseconds")==0,"off delay zero");
    apply(true);p.queueInput(pcm(37,2,false));p.getOutput();
    IkImpulseProcessor replacement=new IkImpulseProcessor();replacement.configure(new AudioFormat(44100,2,C.ENCODING_PCM_16BIT));replacement.flush();
    replacement.queueInput(pcm(100,2,true));replacement.getOutput();p.reset();p.dispose();
    check(Boolean.TRUE.equals(read().get("enabled")),"old reset preserves new owner");
    apply(false);replacement.queueInput(pcm(20000,2,false));replacement.getOutput();replacement.reset();replacement.dispose();
    IkImpulseProcessor off=new IkImpulseProcessor();check(preparedCount(off)==0,"closed rebuild remains off");off.dispose();
    System.out.println("ANDROID_PROCESSOR_TRANSITIONS PASS bypass/warmup/150ms/disable/rebuild/owner");
  }
  static void presetTransitions() throws Exception {
    apply(false,0);IkImpulseProcessor p=new IkImpulseProcessor();
    p.configure(new AudioFormat(48000,2,C.ENCODING_PCM_16BIT));p.flush();
    check(preparedCount(p)==0,"initial closed preset cache empty");
    rejected(true,-1,"invalid_preset");
    apply(true,35);p.queueInput(pcm(48000,2,false));p.getOutput();
    check(Boolean.TRUE.equals(read().get("enabled")) && number(read(),"presetId")==35,"first selected preset active");
    check(preparedCount(p)==1,"only selected preset prepared");
    rejected(true,109,"preset_switch_pending");
    apply(false,35);rejected(true,109,"preset_switch_pending");
    p.queueInput(pcm(37,2,false));p.getOutput();
    check(Boolean.TRUE.equals(read().get("transitioning")),"disable still transitioning");
    rejected(false,109,"preset_switch_pending");
    p.queueInput(pcm(8000,2,false));p.getOutput();
    check(!Boolean.TRUE.equals(read().get("enabled")) && !Boolean.TRUE.equals(read().get("transitioning")),"old preset completely off");
    apply(true,109);p.queueInput(pcm(1,2,false));p.getOutput();
    check(number(read(),"presetId")==109,"new selected preset reported");
    check(Boolean.TRUE.equals(read().get("transitioning")),"new preset starts warmup");
    check(!Boolean.TRUE.equals(read().get("enabled")),"new preset awaits transition");
    p.queueInput(pcm(48000,2,false));p.getOutput();
    check(Boolean.TRUE.equals(read().get("enabled")),"second selected preset active");
    check(preparedCount(p)==2,"two prepared presets retained");
    for(int turn=0;turn<24;turn++) {
      apply(turn%2==0,109);p.queueInput(pcm(37,2,false));p.getOutput();
    }
    apply(false,109);p.queueInput(pcm(20000,2,false));p.getOutput();
    apply(true,35);p.queueInput(pcm(1,2,false));p.getOutput();
    check(Boolean.TRUE.equals(read().get("transitioning")),"cached preset starts fresh warmup");
    check(preparedCount(p)==2,"cached preset reused");
    p.queueInput(pcm(48000,2,false));p.getOutput();
    check(Boolean.TRUE.equals(read().get("enabled")) && number(read(),"presetId")==35,"cached preset becomes active");
    p.flush();ByteBuffer zero=ByteBuffer.allocateDirect(48000*4).order(ByteOrder.nativeOrder());
    p.queueInput(zero);for(byte sample:bytes(p.getOutput()))check(sample==0,"preset seek clears history");
    apply(false,35);p.queueInput(pcm(20000,2,false));p.getOutput();
    ByteBuffer dry=pcm(12345,2,false);byte[] expected=bytes(dry.duplicate());p.queueInput(dry);
    check(Arrays.equals(expected,bytes(p.getOutput())),"preset off bit exact");
    p.reset();p.dispose();check(preparedCount(p)==0,"dispose clears all prepared presets");
    apply(false,0);
    System.out.println("ANDROID_PROCESSOR_PRESET_TRANSITIONS PASS unknown/reject_active/reject_pending/pause_wait/warmup/cache/repeated_toggle/seek/dispose");
  }
  static void allPresetCache() throws Exception {
    apply(false,0);IkImpulseProcessor p=new IkImpulseProcessor();
    p.configure(new AudioFormat(48000,2,C.ENCODING_PCM_16BIT));p.flush();
    int count=0;
    for(int presetId:new int[]{0,35,109,211,255,4371,5895,6347,5741}) {
      apply(true,presetId);p.queueInput(pcm(48000,2,false));p.getOutput();
      check(Boolean.TRUE.equals(read().get("enabled")) && number(read(),"presetId")==presetId,"all cache selected preset");
      check(preparedCount(p)==++count,"all cache retained count");
      apply(false,presetId);p.queueInput(pcm(10000,2,false));p.getOutput();
      check(!Boolean.TRUE.equals(read().get("enabled")) && !Boolean.TRUE.equals(read().get("transitioning")),"all cache closes before next preset");
    }
    p.reset();p.dispose();check(preparedCount(p)==0,"all cache disposed");apply(false,0);
    System.out.println("ANDROID_PROCESSOR_PRESET_CACHE PASS all_9/two_rates/retained_until_dispose");
  }
  static void unsupported() throws Exception {
    for(AudioFormat format:new AudioFormat[]{new AudioFormat(96000,2,C.ENCODING_PCM_16BIT),new AudioFormat(48000,6,C.ENCODING_PCM_16BIT),new AudioFormat(48000,2,C.ENCODING_PCM_FLOAT)}) {
      IkImpulseProcessor p=new IkImpulseProcessor();p.configure(format);p.flush();check(!p.isActive(),"unsupported bypass");
      apply(true);Map<String,Object> state=read();check(number(state,"requestId")==request,"unsupported new request");check("format_unsupported".equals(state.get("error")),"unsupported error");
      apply(false);state=read();check(number(state,"requestId")==request && state.get("error")==null,"disabled unsupported confirms bypass");p.reset();p.dispose();
    }
    System.out.println("ANDROID_PROCESSOR_UNSUPPORTED PASS rate/channels/encoding/request/bypass");
  }
  static void pendingFormat() throws Exception {
    apply(true);IkImpulseProcessor p=new IkImpulseProcessor();
    p.configure(new AudioFormat(44100,2,C.ENCODING_PCM_16BIT));p.flush();
    p.queueInput(pcm(1,2,true));p.getOutput();
    p.configure(new AudioFormat(48000,2,C.ENCODING_PCM_16BIT));
    check(number(read(),"sampleRate")==44100,"pending format preserves active report");
    p.queueEndOfStream();int bytes=0,calls=0;
    while(!p.isEnded() && calls++<100)bytes+=p.getOutput().remaining();
    check(bytes==14295*4,"pending format preserves old tail");
    p.flush();p.queueInput(pcm(1,2,true));p.getOutput();
    check(number(read(),"sampleRate")==48000,"flush activates new format");
    p.queueEndOfStream();bytes=0;calls=0;
    while(!p.isEnded() && calls++<100)bytes+=p.getOutput().remaining();
    check(bytes==15495*4,"new format full tail");
    p.reset();p.dispose();apply(false);
    System.out.println("ANDROID_PROCESSOR_FORMAT PASS pending/old_tail/flush/new_tail");
  }
  static void performance() throws Exception {
    for(int rate:new int[]{44100,48000})for(int presetId:new int[]{0,5895}) {
      apply(true,presetId);IkImpulseProcessor p=new IkImpulseProcessor();
      p.configure(new AudioFormat(rate,2,C.ENCODING_PCM_16BIT));p.flush();
      ByteBuffer block=pcm(256,2,false);
      for(int warm=0;warm<rate/256;warm++){block.rewind();p.queueInput(block);p.getOutput();}
      long cpu=Debug.threadCpuTimeNanos(),wall=System.nanoTime();
      int remaining=rate*10;
      while(remaining>0) {
        int count=Math.min(remaining,256);block.limit(count*4);block.rewind();
        p.queueInput(block);p.getOutput();remaining-=count;
      }
      double cpuSeconds=(Debug.threadCpuTimeNanos()-cpu)/1e9,wallSeconds=(System.nanoTime()-wall)/1e9;
      check(Boolean.TRUE.equals(read().get("enabled")) && number(read(),"presetId")==presetId,"performance actual processing");
      apply(false,presetId);p.queueInput(pcm(20000,2,false));p.getOutput();p.reset();p.dispose();
      System.out.println("ANDROID_PROCESSOR_PERFORMANCE preset="+presetId+" rate="+rate+" audio_seconds=10 cpu_seconds="+cpuSeconds+" wall_seconds="+wallSeconds);
    }
    apply(false,0);
  }
  static void startup() throws Exception {
    apply(false,0);
    for(int presetId:new int[]{0,35,109,211,255,4371,5895,6347,5741}) {
      apply(true,presetId);
      for(int attempt=0;attempt<3;attempt++) {
        long before=System.nanoTime();
        IkImpulseProcessor processor=new IkImpulseProcessor();
        long preparedAt=System.nanoTime();
        processor.configure(new AudioFormat(48000,2,C.ENCODING_PCM_16BIT));processor.flush();
        processor.queueInput(pcm(256,2,false));processor.getOutput();
        check(Boolean.TRUE.equals(read().get("enabled")),"startup enabled");
        check(number(read(),"presetId")==presetId,"startup selected preset");
        processor.reset();processor.dispose();
        System.out.println("ANDROID_PROCESSOR_STARTUP preset="+presetId+" attempt="+attempt
          +" constructor_ms="+(preparedAt-before)/1e6+" complete_ms="+(System.nanoTime()-before)/1e6);
      }
      apply(false,presetId);
    }
    apply(false,0);
  }
  static Object importCall(String method,int presetId,String path) {
    HashMap<String,Object> values=new HashMap<>();values.put("presetId",presetId);
    if(path!=null)values.put("path",path);
    return messenger.call(method,values);
  }
  static void imported(String dir) throws Exception {
    check(Boolean.TRUE.equals(messenger.call("supportsImports",null)),"import capability");
    String path=Paths.get(dir,"导入音效🎵.irs").toString();
    Files.copy(Paths.get(dir,"import-source.irs"),Paths.get(path));
    check(((Number)importCall("importFile",0,path)).intValue()==7,"nonnegative import rejected");
    check(((Number)importCall("importFile",-1,path+".missing")).intValue()==1,"import missing file");
    check(((Number)importCall("importFile",-1,path)).intValue()==0,"UTF8 import");
    check(((Number)importCall("importFile",-1,path)).intValue()==0,"idempotent import");
    apply(false,0);
    for(int rate:new int[]{44100,48000}) {
      apply(true,-1);IkImpulseProcessor p=new IkImpulseProcessor();
      p.configure(new AudioFormat(rate,2,C.ENCODING_PCM_16BIT));p.flush();
      ByteArrayOutputStream output=new ByteArrayOutputStream();
      p.queueInput(pcm(1,2,true));output.write(bytes(p.getOutput()));p.queueEndOfStream();
      int calls=0;while(!p.isEnded() && calls++<1000)output.write(bytes(p.getOutput()));
      check(p.isEnded(),"import complete tail");
      byte[] reference=Files.readAllBytes(Paths.get(dir,"expected-35-"+rate+"-2.pcm"));
      byte[] actual=output.toByteArray();check(actual.length==reference.length,"import tail length");
      ByteBuffer a=ByteBuffer.wrap(actual).order(ByteOrder.LITTLE_ENDIAN),b=ByteBuffer.wrap(reference).order(ByteOrder.LITTLE_ENDIAN);
      int error=0;while(a.hasRemaining())error=Math.max(error,Math.abs((int)a.getShort()-(int)b.getShort()));
      check(error<=1,"import independent PCM "+error);
      check(number(read(),"presetId")==-1 && Boolean.TRUE.equals(read().get("enabled")),"import applied report");
      if(rate==48000) {
        importCall("removeImported",-1,null);
        p.flush();p.queueInput(pcm(512,2,true));p.getOutput();
        check(Boolean.TRUE.equals(read().get("enabled")),"removed registry keeps live handle");
        check(((Number)importCall("importFile",-1,path)).intValue()==0,"restore registry");
      }
      apply(false,-1);p.queueInput(pcm(20000,2,false));p.getOutput();
      check(!Boolean.TRUE.equals(read().get("enabled")),"import smooth close");
      p.reset();p.dispose();
      System.out.println("ANDROID_IMPORT_GOLDEN rate="+rate+" error="+error+" bytes="+actual.length);
    }
    apply(false,0);importCall("removeImported",-1,null);
    rejected(true,-1,"invalid_preset");
    Files.delete(Paths.get(path));
    System.out.println("ANDROID_IMPORT_GATE PASS async_channel/UTF8_emoji/dual_rate_signal/idempotence/remove_live_handle/close/reject_removed");
  }
  public static void main(String[] args)throws Exception {
    Looper.prepareMainLooper();IkImpulseProcessor.attach(messenger);check(Boolean.TRUE.equals(messenger.call("supports",null)),"native load");
    check(Boolean.TRUE.equals(messenger.call("supportsPresets",null)),"multiple presets capability");
    if(args.length>1 && args[1].equals("startup")) {
      startup();IkImpulseProcessor.detach();System.out.println("ANDROID_PROCESSOR_GATE PASS startup_only");return;
    }
    if(args.length>1 && args[1].equals("performance")) {
      performance();IkImpulseProcessor.detach();System.out.println("ANDROID_PROCESSOR_GATE PASS performance_only");return;
    }
    if(args.length>1 && args[1].equals("transitions")) {
      transitions();presetTransitions();allPresetCache();unsupported();pendingFormat();IkImpulseProcessor.detach();
      System.out.println("ANDROID_PROCESSOR_GATE PASS transitions_only");return;
    }
    for(String row:Files.readAllLines(Paths.get(args[0],"presets.tsv"))) {
      String[] values=row.split("\t");int id=Integer.parseInt(values[0]),rate=Integer.parseInt(values[1]);long delay=Long.parseLong(values[3]);
      golden(args[0],id,rate,2,delay);
      if(id==0)golden(args[0],id,rate,1,delay);
    }
    transitions();presetTransitions();allPresetCache();unsupported();pendingFormat();imported(args[0]);IkImpulseProcessor.detach();System.out.println("ANDROID_PROCESSOR_GATE PASS actual_Media3_1.4.1/JNI/core/method_channel");
  }
}
