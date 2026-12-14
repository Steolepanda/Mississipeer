// See MississipeerFFmpeg.h and DEC-0036.
#include "MississipeerFFmpeg.h"

#include <string.h>
#include <libavcodec/avcodec.h>
#include <libavformat/avformat.h>
#include <libavutil/avutil.h>
#include <libavutil/mathematics.h>

static int is_copyable_video(enum AVCodecID codec) {
    return codec == AV_CODEC_ID_H264 || codec == AV_CODEC_ID_HEVC;
}

static int is_copyable_audio(enum AVCodecID codec) {
    switch (codec) {
    case AV_CODEC_ID_AAC:
    case AV_CODEC_ID_AC3:
    case AV_CODEC_ID_EAC3:
    case AV_CODEC_ID_MP3:
    case AV_CODEC_ID_ALAC:
    case AV_CODEC_ID_FLAC:
        return 1;
    default:
        return 0;
    }
}

static int is_cover_art(const AVStream *stream) {
    return (stream->disposition & AV_DISPOSITION_ATTACHED_PIC) != 0;
}

static void copy_tag(AVDictionary *metadata, const char *key, char *destination) {
    const AVDictionaryEntry *entry = av_dict_get(metadata, key, NULL, 0);
    destination[0] = '\0';
    if (entry && entry->value) {
        strncpy(destination, entry->value, MPF_TEXT_CAPACITY - 1);
        destination[MPF_TEXT_CAPACITY - 1] = '\0';
    }
}

static int open_input(const char *path, AVFormatContext **context) {
    av_log_set_level(AV_LOG_QUIET);
    if (avformat_open_input(context, path, NULL, NULL) < 0) return MPF_ERROR_OPEN;
    if (avformat_find_stream_info(*context, NULL) < 0) {
        avformat_close_input(context);
        return MPF_ERROR_OPEN;
    }
    return MPF_OK;
}

/// The main video stream, ignoring cover art; -1 when there is none.
static int main_video_stream(AVFormatContext *input) {
    int best = av_find_best_stream(input, AVMEDIA_TYPE_VIDEO, -1, -1, NULL, 0);
    if (best >= 0 && !is_cover_art(input->streams[best])) return best;
    for (unsigned i = 0; i < input->nb_streams; i++) {
        AVStream *stream = input->streams[i];
        if (stream->codecpar->codec_type == AVMEDIA_TYPE_VIDEO && !is_cover_art(stream)) return (int)i;
    }
    return -1;
}

int32_t mpf_probe(const char *path, MPFProbe *result) {
    if (!path || !result) return MPF_ERROR_OPEN;
    memset(result, 0, sizeof(*result));
    AVFormatContext *input = NULL;
    int status = open_input(path, &input);
    if (status != MPF_OK) return status;

    if (input->duration != AV_NOPTS_VALUE && input->duration > 0) {
        result->duration = (double)input->duration / AV_TIME_BASE;
    }
    int video = main_video_stream(input);
    if (video >= 0) {
        result->has_video = 1;
        result->video_copyable = is_copyable_video(input->streams[video]->codecpar->codec_id);
    }
    for (unsigned i = 0; i < input->nb_streams; i++) {
        AVCodecParameters *parameters = input->streams[i]->codecpar;
        if (parameters->codec_type != AVMEDIA_TYPE_AUDIO) continue;
        result->has_audio = 1;
        if (is_copyable_audio(parameters->codec_id)) result->copyable_audio_count++;
    }
    copy_tag(input->metadata, "title", result->title);
    copy_tag(input->metadata, "artist", result->artist);
    copy_tag(input->metadata, "album", result->album);
    avformat_close_input(&input);
    return MPF_OK;
}

int32_t mpf_repackage_mp4(const char *input_path, const char *output_path, MPFProgress progress, void *context) {
    if (!input_path || !output_path) return MPF_ERROR_OPEN;
    AVFormatContext *input = NULL;
    AVFormatContext *output = NULL;
    AVPacket *packet = NULL;
    int *stream_map = NULL;
    int64_t *last_dts = NULL;
    int status = open_input(input_path, &input);
    if (status != MPF_OK) return status;

    int video = main_video_stream(input);
    if (video >= 0 && !is_copyable_video(input->streams[video]->codecpar->codec_id)) {
        status = MPF_ERROR_NO_STREAMS;
        goto done;
    }
    if (avformat_alloc_output_context2(&output, NULL, "mp4", output_path) < 0 || !output) {
        status = MPF_ERROR_WRITE;
        goto done;
    }
    output->strict_std_compliance = FF_COMPLIANCE_EXPERIMENTAL;

    stream_map = av_calloc(input->nb_streams, sizeof(int));
    if (!stream_map) { status = MPF_ERROR_WRITE; goto done; }
    int mapped = 0;
    int audio_mapped = 0;
    for (unsigned i = 0; i < input->nb_streams; i++) {
        stream_map[i] = -1;
        AVStream *source = input->streams[i];
        AVCodecParameters *parameters = source->codecpar;
        int take = ((int)i == video)
            || (parameters->codec_type == AVMEDIA_TYPE_AUDIO && is_copyable_audio(parameters->codec_id));
        if (!take) continue;
        AVStream *destination = avformat_new_stream(output, NULL);
        if (!destination || avcodec_parameters_copy(destination->codecpar, parameters) < 0) {
            status = MPF_ERROR_WRITE;
            goto done;
        }
        destination->codecpar->codec_tag = 0;
        if (parameters->codec_id == AV_CODEC_ID_HEVC) {
            // AVFoundation plays HEVC in MP4 only under the hvc1 sample entry.
            destination->codecpar->codec_tag = MKTAG('h', 'v', 'c', '1');
        }
        destination->time_base = source->time_base;
        const AVDictionaryEntry *language = av_dict_get(source->metadata, "language", NULL, 0);
        if (language) av_dict_set(&destination->metadata, "language", language->value, 0);
        if (parameters->codec_type == AVMEDIA_TYPE_AUDIO) {
            destination->disposition = audio_mapped == 0 ? AV_DISPOSITION_DEFAULT : 0;
            audio_mapped++;
        } else {
            destination->disposition = AV_DISPOSITION_DEFAULT;
        }
        stream_map[i] = mapped++;
    }
    if (mapped == 0 || (video < 0 && audio_mapped == 0)) {
        status = MPF_ERROR_NO_STREAMS;
        goto done;
    }
    const char *tags[] = { "title", "artist", "album" };
    for (unsigned i = 0; i < sizeof(tags) / sizeof(tags[0]); i++) {
        const AVDictionaryEntry *entry = av_dict_get(input->metadata, tags[i], NULL, 0);
        if (entry) av_dict_set(&output->metadata, tags[i], entry->value, 0);
    }

    if (avio_open(&output->pb, output_path, AVIO_FLAG_WRITE) < 0) {
        status = MPF_ERROR_WRITE;
        goto done;
    }
    if (avformat_write_header(output, NULL) < 0) {
        status = MPF_ERROR_WRITE;
        goto done;
    }

    last_dts = av_malloc_array(mapped, sizeof(int64_t));
    packet = av_packet_alloc();
    if (!last_dts || !packet) { status = MPF_ERROR_WRITE; goto done; }
    for (int i = 0; i < mapped; i++) last_dts[i] = AV_NOPTS_VALUE;

    int64_t total = input->pb ? avio_size(input->pb) : -1;
    double reported = 0;
    while (av_read_frame(input, packet) >= 0) {
        int index = packet->stream_index;
        if (index < 0 || (unsigned)index >= input->nb_streams || stream_map[index] < 0) {
            av_packet_unref(packet);
            continue;
        }
        int target = stream_map[index];
        AVStream *destination = output->streams[target];
        av_packet_rescale_ts(packet, input->streams[index]->time_base, destination->time_base);
        packet->stream_index = target;
        packet->pos = -1;
        // Some containers (Matroska with B-frames, AVI) leave decode times out
        // or repeat them; MP4 needs them strictly increasing per track.
        if (packet->dts == AV_NOPTS_VALUE) packet->dts = packet->pts;
        if (packet->dts == AV_NOPTS_VALUE) {
            packet->dts = last_dts[target] == AV_NOPTS_VALUE ? 0 : last_dts[target] + 1;
        }
        if (last_dts[target] != AV_NOPTS_VALUE && packet->dts <= last_dts[target]) {
            packet->dts = last_dts[target] + 1;
        }
        if (packet->pts == AV_NOPTS_VALUE || packet->pts < packet->dts) packet->pts = packet->dts;
        last_dts[target] = packet->dts;
        if (av_interleaved_write_frame(output, packet) < 0) {
            status = MPF_ERROR_WRITE;
            goto done;
        }
        if (progress && total > 0) {
            double fraction = (double)avio_tell(input->pb) / (double)total;
            if (fraction > 1) fraction = 1;
            if (fraction - reported >= 0.01) {
                reported = fraction;
                if (progress(context, fraction)) { status = MPF_ERROR_CANCELLED; goto done; }
            }
        }
    }
    if (av_write_trailer(output) < 0) { status = MPF_ERROR_WRITE; goto done; }
    if (progress) progress(context, 1);
    status = MPF_OK;

done:
    av_packet_free(&packet);
    av_free(last_dts);
    av_free(stream_map);
    if (output) {
        if (output->pb) avio_closep(&output->pb);
        avformat_free_context(output);
    }
    avformat_close_input(&input);
    return status;
}

const char *mpf_ffmpeg_version(void) {
    return av_version_info();
}
