package com.ryanheise.just_audio;

import androidx.media3.common.C;
import androidx.media3.common.audio.BaseAudioProcessor;
import java.nio.ByteBuffer;
import java.nio.ByteOrder;
import java.nio.charset.StandardCharsets;
import java.util.Collections;
import java.util.HashMap;
import java.util.Map;
import java.util.concurrent.CopyOnWriteArrayList;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import io.flutter.plugin.common.BinaryMessenger;
import io.flutter.plugin.common.MethodChannel;

/** 脉冲试听的独立处理器。卷积核在控制侧准备，音频线程只处理已发布状态。 */
public final class IkImpulseProcessor extends BaseAudioProcessor {
    private static final boolean loaded;
    static {
        boolean success;
        try { System.loadLibrary("ik_impulse"); success = true; }
        catch (UnsatisfiedLinkError error) { success = false; }
        loaded = success;
    }
    private static final CopyOnWriteArrayList<IkImpulseProcessor> instances = new CopyOnWriteArrayList<>();
    private static volatile Settings desired = new Settings(false, 0, 0);
    private static volatile IkImpulseProcessor current;
    private static MethodChannel channel;
    private static ExecutorService importExecutor;

    private static final class Settings {
        final boolean enabled;
        final long request;
        final int presetId;
        Settings(boolean enabled, long request, int presetId) {
            this.enabled = enabled;
            this.request = request;
            this.presetId = presetId;
        }
    }

    private static final class Prepared {
        final long rate44100, rate48000;
        Prepared(long a, long b) { rate44100 = a; rate48000 = b; }
        long at(int rate) { return rate == 44100 ? rate44100 : rate == 48000 ? rate48000 : 0; }
    }

    private volatile Map<Integer, Prepared> prepared = Collections.emptyMap();
    private volatile long nativeHandle;
    private volatile int configuredRate;
    private volatile boolean supported;
    private int pendingRate;
    private boolean pendingSupported;
    private boolean disposed;
    private int tailRemaining;
    private boolean tailStarted;
    private final ByteBuffer silence = ByteBuffer.allocateDirect(1024 * 4).order(ByteOrder.nativeOrder());
    private volatile long appliedRequest = -1;
    private volatile int appliedPresetId;
    private volatile long frames;
    private volatile boolean effectiveEnabled;
    private volatile boolean transitioning;
    private volatile long delayMicroseconds;
    private volatile String failure;

    public IkImpulseProcessor() {
        instances.add(this);
        Settings settings = desired;
        appliedPresetId = settings.presetId;
        if (settings.enabled) prepare(settings.presetId);
    }

    // 调用方必须位于控制线程，播放器 release 完成后才能 dispose。
    private boolean prepare(int presetId) {
        if (!loaded || disposed) return false;
        if (prepared.containsKey(presetId)) return true;
        long a = createPreset(44100, presetId), b = createPreset(48000, presetId);
        if (a == 0 || b == 0) {
            destroy(a);
            destroy(b);
            failure = "native_initialization_failed";
            return false;
        }
        Map<Integer, Prepared> next = new HashMap<>(prepared);
        next.put(presetId, new Prepared(a, b));
        prepared = Collections.unmodifiableMap(next);
        return true;
    }

    public void dispose() {
        if (disposed) return;
        disposed = true;
        instances.remove(this);
        Map<Integer, Prepared> ready = prepared;
        prepared = Collections.emptyMap();
        nativeHandle = 0;
        for (Prepared item : ready.values()) {
            destroy(item.rate44100);
            destroy(item.rate48000);
        }
        if (current == this) current = null;
    }

    public static void attach(BinaryMessenger messenger) {
        importExecutor = Executors.newSingleThreadExecutor();
        channel = new MethodChannel(messenger, "ik.music/impulse");
        channel.setMethodCallHandler((call, result) -> {
            if (call.method.equals("supports")) { result.success(loaded); return; }
            if (call.method.equals("supportsPresets")) { result.success(loaded && presetCount() > 1); return; }
            if (call.method.equals("supportsImports")) { result.success(loaded && importVersion() >= 1); return; }
            if (call.method.equals("importFile") || call.method.equals("removeImported")) {
                if (!(call.arguments instanceof Map)) { result.success(7); return; }
                Map<?, ?> args = (Map<?, ?>)call.arguments;
                Object value = args.get("presetId");
                if (!(value instanceof Number) || ((Number)value).doubleValue() != ((Number)value).intValue()
                    || ((Number)value).intValue() >= 0 || ((Number)value).intValue() == Integer.MIN_VALUE) {
                    result.success(7); return;
                }
                if (!loaded) { result.success(3); return; }
                int presetId = ((Number)value).intValue();
                if (call.method.equals("removeImported")) {
                    removeImportedNative(presetId);
                    result.success(null); return;
                }
                Object path = args.get("path");
                if (!(path instanceof String) || ((String)path).indexOf('\0') >= 0) {
                    result.success(1); return;
                }
                byte[] utf8Path = ((String)path).getBytes(StandardCharsets.UTF_8);
                importExecutor.execute(() -> result.success(importFileNative(presetId, utf8Path)));
                return;
            }
            if (call.method.equals("apply")) {
                if (!(call.arguments instanceof Map)) {
                    result.error("invalid_settings", "缺少音效设置", null); return;
                }
                Map<?, ?> args = (Map<?, ?>)call.arguments;
                if (!(args.get("requestId") instanceof Number) || !(args.get("enabled") instanceof Boolean)) {
                    result.error("invalid_settings", "音效设置格式错误", null); return;
                }
                Object presetValue = args.get("presetId");
                if (presetValue != null && (!(presetValue instanceof Number)
                    || ((Number)presetValue).doubleValue() != ((Number)presetValue).intValue())) {
                    result.error("invalid_settings", "音效预设格式错误", null); return;
                }
                int presetId = presetValue == null ? 0 : ((Number)presetValue).intValue();
                if (presetId != 0 && (!loaded || !hasPreset(presetId))) {
                    result.error("invalid_preset", "音效预设不存在", null); return;
                }
                boolean enabled = Boolean.TRUE.equals(args.get("enabled"));
                if (presetId != desired.presetId) {
                    boolean busy = desired.enabled;
                    for (IkImpulseProcessor processor : instances) {
                        long handle = processor.nativeHandle;
                        busy |= handle != 0 && (enabled(handle) || transitioning(handle)
                            || (processor == current && processor.supported
                                && processor.appliedRequest != desired.request));
                    }
                    if (busy) {
                        result.error("preset_switch_pending", "请等待当前音效关闭后切换", null); return;
                    }
                }
                if (enabled) {
                    for (IkImpulseProcessor processor : instances) {
                        if (!processor.prepare(presetId)) {
                            result.error("native_initialization_failed", "音效准备失败", null); return;
                        }
                    }
                }
                desired = new Settings(enabled, ((Number)args.get("requestId")).longValue(), presetId);
                result.success(null); return;
            }
            if (call.method.equals("read")) {
                IkImpulseProcessor processor = current;
                Map<String, Object> report = new HashMap<>();
                boolean unsupported = processor != null && processor.configuredRate != 0 && !processor.supported;
                report.put("requestId", processor == null ? (!desired.enabled ? desired.request : -1L)
                    : unsupported ? desired.request : processor.appliedRequest);
                report.put("presetId", processor == null || unsupported ? desired.presetId : processor.appliedPresetId);
                report.put("processedFrames", processor == null ? 0L : processor.frames);
                report.put("enabled", processor != null && processor.effectiveEnabled);
                report.put("sampleRate", processor == null ? 0 : processor.configuredRate);
                report.put("delayMicroseconds", processor == null ? 0L : processor.delayMicroseconds);
                report.put("transitioning", processor != null && processor.transitioning);
                report.put("error", processor == null ? null : unsupported
                    ? (desired.enabled ? "format_unsupported" : null) : processor.failure);
                result.success(report); return;
            }
            result.notImplemented();
        });
    }

    public static void detach() {
        if (channel != null) channel.setMethodCallHandler(null);
        channel = null;
        if (importExecutor != null) importExecutor.shutdown();
        importExecutor = null;
        desired = new Settings(false, 0, 0);
        current = null;
    }

    @Override
    protected AudioFormat onConfigure(AudioFormat input) {
        pendingRate = input.sampleRate;
        pendingSupported = (input.sampleRate == 44100 || input.sampleRate == 48000)
            && (input.channelCount == 1 || input.channelCount == 2)
            && input.encoding == C.ENCODING_PCM_16BIT;
        return pendingSupported ? new AudioFormat(input.sampleRate, 2, C.ENCODING_PCM_16BIT) : AudioFormat.NOT_SET;
    }

    private void applySettings(boolean smooth) {
        Settings settings = desired;
        Prepared ready = prepared.get(settings.presetId);
        long handle = ready == null ? 0 : ready.at(configuredRate);
        if (nativeHandle == handle && appliedRequest == settings.request && appliedPresetId == settings.presetId) return;
        if (smooth && nativeHandle != 0 && appliedPresetId != settings.presetId
            && (enabled(nativeHandle) || transitioning(nativeHandle))) {
            failure = "preset_switch_pending";
            return;
        }
        if (nativeHandle != handle && handle != 0) {
            configure(handle, false, false);
            resetNative(handle);
        }
        nativeHandle = handle;
        frames = 0;
        if (nativeHandle != 0 && configure(nativeHandle, settings.enabled, smooth) != 0) {
            failure = "native_configuration_failed";
        } else {
            failure = settings.enabled && nativeHandle == 0 ? "native_initialization_failed" : null;
        }
        readState();
        appliedPresetId = nativeHandle == 0 ? settings.presetId : preset(nativeHandle);
        appliedRequest = settings.request;
    }

    private void readState() {
        effectiveEnabled = nativeHandle != 0 && enabled(nativeHandle);
        transitioning = nativeHandle != 0 && transitioning(nativeHandle);
        delayMicroseconds = nativeHandle == 0 ? 0 : delay(nativeHandle);
    }

    @Override
    public void queueInput(ByteBuffer input) {
        applySettings(true);
        int channels = inputAudioFormat.channelCount;
        int count = input.remaining() / (channels * 2);
        ByteBuffer output = replaceOutputBuffer(count * 4).order(ByteOrder.nativeOrder());
        int result = nativeHandle == 0 ? -1 : process(nativeHandle, input, input.position(), output, count, channels);
        if (result != 0) {
            if (nativeHandle != 0) failure = "native_processing_failed";
            for (int frame = 0; frame < count; ++frame) {
                short left = input.getShort(input.position() + frame * channels * 2);
                short right = input.getShort(input.position() + (frame * channels + channels - 1) * 2);
                output.putShort(left).putShort(right);
            }
            effectiveEnabled = transitioning = false;
            delayMicroseconds = 0;
        } else {
            output.position(count * 4);
            failure = null;
            readState();
        }
        input.position(input.position() + count * channels * 2);
        output.flip();
        frames += count;
        current = this;
    }

    @Override
    protected void onQueueEndOfStream() {
        if (!tailStarted && nativeHandle != 0 && frames > 0) tailRemaining = tailFrames(nativeHandle);
        tailStarted = true;
    }

    @Override
    public ByteBuffer getOutput() {
        ByteBuffer available = super.getOutput();
        if (available.hasRemaining() || tailRemaining == 0) return available;
        applySettings(true);
        int count = Math.min(tailRemaining, 1024);
        ByteBuffer output = replaceOutputBuffer(count * 4).order(ByteOrder.nativeOrder());
        if (process(nativeHandle, silence, 0, output, count, 2) != 0) {
            failure = "native_processing_failed";
            tailRemaining = 0;
            output.limit(0);
            return super.getOutput();
        }
        output.position(count * 4).flip();
        tailRemaining -= count;
        frames += count;
        readState();
        return super.getOutput();
    }

    @Override
    public boolean isEnded() { return tailRemaining == 0 && super.isEnded(); }

    @Override
    protected void onFlush() {
        boolean firstFormat = configuredRate == 0;
        configuredRate = pendingRate;
        supported = pendingSupported;
        if (firstFormat && configuredRate != 0) current = this;
        tailRemaining = 0;
        tailStarted = false;
        appliedRequest = -1;
        if (!supported) {
            if (nativeHandle != 0) resetNative(nativeHandle);
            nativeHandle = 0;
            frames = 0;
            effectiveEnabled = transitioning = false;
            delayMicroseconds = 0;
            failure = "format_unsupported";
            return;
        }
        applySettings(false);
        if (nativeHandle != 0) resetNative(nativeHandle);
        frames = 0;
        readState();
    }

    @Override
    protected void onReset() {
        if (nativeHandle != 0) resetNative(nativeHandle);
        nativeHandle = 0;
        configuredRate = pendingRate = 0;
        supported = pendingSupported = false;
        frames = 0;
        appliedRequest = -1;
        effectiveEnabled = transitioning = false;
        delayMicroseconds = 0;
        if (current == this) current = null;
    }

    private static native long create(int sampleRate);
    private static native long createPreset(int sampleRate, int presetId);
    private static native int preset(long handle);
    private static native int presetCount();
    private static native int importVersion();
    private static native int importFileNative(int presetId, byte[] utf8Path);
    private static native void removeImportedNative(int presetId);
    private static native boolean hasPreset(int presetId);
    private static native void destroy(long handle);
    private static native void resetNative(long handle);
    private static native int configure(long handle, boolean enabled, boolean smooth);
    private static native int process(long handle, ByteBuffer input, int offset, ByteBuffer output, int frames, int channels);
    private static native boolean enabled(long handle);
    private static native boolean transitioning(long handle);
    private static native long delay(long handle);
    private static native int tailFrames(long handle);
}
