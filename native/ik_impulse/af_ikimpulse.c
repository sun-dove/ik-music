/* Windows libavfilter 适配。观测口独立于 mpv 锁及既有 HRTF ABI。 */
#include "libavutil/channel_layout.h"
#include "libavutil/opt.h"
#include "libavutil/samplefmt.h"
#include "avfilter.h"
#include "audio.h"
#include "formats.h"
#include "internal.h"
#include "ik_impulse.h"
#include <stdatomic.h>
#include <stdlib.h>
#include <string.h>

static atomic_flag report_lock = ATOMIC_FLAG_INIT;
static atomic_uint_fast64_t report_version;
static atomic_uintptr_t report_owner;
static atomic_int_fast64_t report_request = -1;
static atomic_int_fast64_t report_frames;
static atomic_int_fast64_t report_delay;
static atomic_int report_enabled;
static atomic_int report_transitioning;
static atomic_int report_rate;
static atomic_int report_error;
static atomic_int report_preset;
/* mpv 0.36 的 af-command 不更新保存的 af 参数。仅恢复同一来源请求的图。 */
static int64_t accepted_source_request = -1;
static int64_t accepted_runtime_request;
static int accepted_runtime_enabled;
static int accepted_runtime_preset;

/* 每项查询都要求相同快照、相同请求，旧图销毁不会清除新图的状态。 */
#define REPORT_QUERY(name, field) \
    __declspec(dllexport) int64_t name(int64_t request); \
    int64_t name(int64_t request) { \
        uint64_t before = atomic_load(&report_version); \
        int64_t generation = atomic_load(&report_request); \
        int64_t value = atomic_load(&field); \
        return !(before & 1) && generation == request && \
            atomic_load(&report_version) == before ? value : 0; \
    }
REPORT_QUERY(ik_impulse_report_frames, report_frames)
REPORT_QUERY(ik_impulse_report_enabled, report_enabled)
REPORT_QUERY(ik_impulse_report_transitioning, report_transitioning)
REPORT_QUERY(ik_impulse_report_sample_rate, report_rate)
REPORT_QUERY(ik_impulse_report_delay_microseconds, report_delay)
REPORT_QUERY(ik_impulse_report_error, report_error)
REPORT_QUERY(ik_impulse_report_preset, report_preset)

typedef struct IkImpulseContext {
    const AVClass *class;
    int enabled;
    int preset;
    int64_t request;
    int64_t source_request;
    IkImpulse *dsp;
    int sample_rate;
    int error;
    int64_t processed_frames;
    int64_t next_pts;
    int64_t tail_remaining;
} IkImpulseContext;

#define OFFSET(x) offsetof(IkImpulseContext, x)
#define FLAGS AV_OPT_FLAG_AUDIO_PARAM|AV_OPT_FLAG_FILTERING_PARAM|AV_OPT_FLAG_RUNTIME_PARAM
static const AVOption ikimpulse_options[] = {
    {"enabled", "Enable impulse processing", OFFSET(enabled), AV_OPT_TYPE_BOOL, {.i64=0}, 0, 1, FLAGS},
    {"preset", "Impulse preset identifier", OFFSET(preset), AV_OPT_TYPE_INT, {.i64=0}, INT_MIN, INT_MAX, FLAGS},
    {"request", "Application request generation", OFFSET(request), AV_OPT_TYPE_INT64, {.i64=0}, 0, INT64_MAX, FLAGS},
    {NULL}
};
AVFILTER_DEFINE_CLASS(ikimpulse);

static void publish(IkImpulseContext *s, int clear) {
    while (atomic_flag_test_and_set(&report_lock)) {}
    if (!clear || atomic_load(&report_owner) == (uintptr_t)s) {
        atomic_fetch_add(&report_version, 1);
        atomic_store(&report_owner, clear ? 0 : (uintptr_t)s);
        atomic_store(&report_request, clear ? -1 : s->request);
        atomic_store(&report_frames, clear ? 0 : s->processed_frames);
        atomic_store(&report_enabled, !clear && ik_impulse_enabled(s->dsp));
        atomic_store(&report_transitioning, !clear && ik_impulse_transitioning(s->dsp));
        atomic_store(&report_rate, clear ? 0 : s->sample_rate);
        atomic_store(&report_delay, clear ? 0 : ik_impulse_delay_microseconds(s->dsp));
        atomic_store(&report_error, clear ? 0 : s->error);
        atomic_store(&report_preset, clear ? 0 : s->preset);
        atomic_fetch_add(&report_version, 1);
    }
    atomic_flag_clear(&report_lock);
}

static int query_formats(AVFilterContext *ctx) {
    AVFilterFormats *formats = NULL, *rates = NULL;
    AVFilterChannelLayouts *layouts = NULL;
    int result;
    if ((result = ff_add_format(&formats, AV_SAMPLE_FMT_FLT)) < 0 ||
        (result = ff_set_common_formats(ctx, formats)) < 0 ||
        (result = ff_add_channel_layout(&layouts, &(AVChannelLayout)AV_CHANNEL_LAYOUT_STEREO)) < 0 ||
        (result = ff_set_common_channel_layouts(ctx, layouts)) < 0 ||
        (result = ff_add_format(&rates, 44100)) < 0 ||
        (result = ff_add_format(&rates, 48000)) < 0) return result;
    return ff_set_common_samplerates(ctx, rates);
}

static void configure(IkImpulseContext *s) {
    s->error = 0;
    if (s->dsp && ik_impulse_preset(s->dsp) != s->preset) {
        /* 调用方已确认旧核关闭且无过渡，释放后仍保持关闭时惰性初始化。 */
        ik_impulse_destroy(s->dsp);
        s->dsp = NULL;
        s->processed_frames = 0;
    }
    if (s->enabled && !s->dsp) {
        s->dsp = ik_impulse_create_preset(s->sample_rate, s->preset);
        if (!s->dsp) s->error = 1;
    }
    if (s->dsp && ik_impulse_configure(s->dsp, s->enabled, 1) < 0) {
        s->error = 2;
        ik_impulse_destroy(s->dsp);
        s->dsp = NULL;
    }
    publish(s, 0);
}

static int config_input(AVFilterLink *inlink) {
    IkImpulseContext *s = inlink->dst->priv;
    s->source_request = s->request;
    while (atomic_flag_test_and_set(&report_lock)) {}
    if (s->source_request > 0 && s->source_request == accepted_source_request) {
        s->request = accepted_runtime_request;
        s->enabled = accepted_runtime_enabled;
        s->preset = accepted_runtime_preset;
    }
    atomic_flag_clear(&report_lock);
    ik_impulse_destroy(s->dsp);
    s->dsp = NULL;
    s->sample_rate = inlink->sample_rate;
    s->processed_frames = 0;
    s->next_pts = AV_NOPTS_VALUE;
    s->tail_remaining = -1;
    if (!ik_impulse_has_preset(s->preset)) {
        s->error = 4;
        publish(s, 0);
        return AVERROR(EINVAL);
    }
    configure(s);
    return 0;
}

static int process_samples(AVFilterContext *ctx, AVFrame *in) {
    IkImpulseContext *s = ctx->priv;
    AVFrame *out = in;
    if (s->dsp && !av_frame_is_writable(in)) {
        out = ff_get_audio_buffer(ctx->outputs[0], in->nb_samples);
        if (!out) {
            av_frame_free(&in);
            return AVERROR(ENOMEM);
        }
        av_frame_copy_props(out, in);
    }
    if (s->dsp && ik_impulse_process(s->dsp, (const float *)in->data[0],
                                    (float *)out->data[0], in->nb_samples) < 0) {
        s->error = 2;
        ik_impulse_destroy(s->dsp);
        s->dsp = NULL;
        if (out != in) memcpy(out->data[0], in->data[0], in->nb_samples * 2 * sizeof(float));
    }
    s->processed_frames += in->nb_samples;
    publish(s, 0);
    if (out != in) av_frame_free(&in);
    return ff_filter_frame(ctx->outputs[0], out);
}

static int filter_frame(AVFilterLink *inlink, AVFrame *in) {
    IkImpulseContext *s = inlink->dst->priv;
    if (in->pts != AV_NOPTS_VALUE && s->next_pts != AV_NOPTS_VALUE &&
        llabs(in->pts - s->next_pts) > av_rescale_q(1, (AVRational){1, 1000}, inlink->time_base)) {
        ik_impulse_reset(s->dsp);
        s->processed_frames = 0;
    }
    s->next_pts = in->pts == AV_NOPTS_VALUE ? AV_NOPTS_VALUE : in->pts +
        av_rescale_q(in->nb_samples, (AVRational){1, inlink->sample_rate}, inlink->time_base);
    s->tail_remaining = -1;
    return process_samples(inlink->dst, in);
}

static int request_frame(AVFilterLink *outlink) {
    AVFilterContext *ctx = outlink->src;
    IkImpulseContext *s = ctx->priv;
    AVFrame *tail;
    int count;
    int result = ff_request_frame(ctx->inputs[0]);
    if (result != AVERROR_EOF) return result;
    if (s->tail_remaining < 0) s->tail_remaining = ik_impulse_tail_frames(s->dsp);
    count = FFMIN(s->tail_remaining, 1024);
    if (!count) return AVERROR_EOF;
    tail = ff_get_audio_buffer(outlink, count);
    if (!tail) return AVERROR(ENOMEM);
    av_samples_set_silence(tail->extended_data, 0, count, 2, tail->format);
    tail->pts = s->next_pts;
    if (s->next_pts != AV_NOPTS_VALUE)
        s->next_pts += av_rescale_q(count, (AVRational){1, outlink->sample_rate}, outlink->time_base);
    s->tail_remaining -= count;
    return process_samples(ctx, tail);
}

static int process_command(AVFilterContext *ctx, const char *command,
                           const char *args, char *response, int length, int flags) {
    IkImpulseContext *s = ctx->priv;
    int64_t previous_request = s->request;
    int previous_preset = s->preset;
    int result = ff_filter_process_command(ctx, command, args, response, length, flags);
    if (result < 0) return result;
    if (!ik_impulse_has_preset(s->preset)) {
        s->preset = previous_preset;
        s->error = 4;
        publish(s, 0);
        return AVERROR(EINVAL);
    }
    if (s->preset != previous_preset &&
        (s->enabled || ik_impulse_enabled(s->dsp) || ik_impulse_transitioning(s->dsp))) {
        s->preset = previous_preset;
        s->error = 3;
        publish(s, 0);
        return AVERROR(EBUSY);
    }
    if (s->request != previous_request) s->processed_frames = 0;
    while (atomic_flag_test_and_set(&report_lock)) {}
    accepted_source_request = s->source_request;
    accepted_runtime_request = s->request;
    accepted_runtime_enabled = s->enabled;
    accepted_runtime_preset = s->preset;
    atomic_flag_clear(&report_lock);
    if (!strcmp(command, "enabled") || !strcmp(command, "preset")) configure(s);
    else publish(s, 0);
    return 0;
}

static void uninit(AVFilterContext *ctx) {
    IkImpulseContext *s = ctx->priv;
    publish(s, 1);
    ik_impulse_destroy(s->dsp);
    s->dsp = NULL;
}

static const AVFilterPad inputs[] = {{
    .name = "default", .type = AVMEDIA_TYPE_AUDIO,
    .filter_frame = filter_frame, .config_props = config_input,
}};
static const AVFilterPad outputs[] = {{
    .name = "default", .type = AVMEDIA_TYPE_AUDIO, .request_frame = request_frame,
}};
const AVFilter ff_af_ikimpulse = {
    .name = "ikimpulse", .description = NULL_IF_CONFIG_SMALL("IK Clear public impulse convolution"),
    .priv_size = sizeof(IkImpulseContext), .priv_class = &ikimpulse_class,
    .uninit = uninit, FILTER_INPUTS(inputs), FILTER_OUTPUTS(outputs),
    FILTER_QUERY_FUNC(query_formats), .process_command = process_command,
};
