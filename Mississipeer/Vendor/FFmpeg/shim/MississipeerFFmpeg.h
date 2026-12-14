// Mississipeer's narrow C interface to FFmpeg (DEC-0036). Only these symbols
// are exported from MississipeerFFmpeg.framework; FFmpeg's own symbols stay
// private to it.
#ifndef MISSISSIPEER_FFMPEG_H
#define MISSISSIPEER_FFMPEG_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

enum {
    MPF_OK = 0,
    MPF_ERROR_OPEN = 1,         // not readable, or not a container FFmpeg recognises
    MPF_ERROR_NO_STREAMS = 2,   // nothing Apple's player can decode once repackaged
    MPF_ERROR_WRITE = 3,        // the output could not be written
    MPF_ERROR_CANCELLED = 4
};

#define MPF_TEXT_CAPACITY 512

typedef struct MPFProbe {
    double duration;                  // seconds; 0 when unknown
    int32_t has_video;                // a video stream other than cover art
    int32_t has_audio;
    int32_t video_copyable;           // the main video stream is H.264 or HEVC
    int32_t copyable_audio_count;     // AAC, AC-3, E-AC-3, MP3, ALAC or FLAC streams
    char title[MPF_TEXT_CAPACITY];
    char artist[MPF_TEXT_CAPACITY];
    char album[MPF_TEXT_CAPACITY];
} MPFProbe;

/// Return nonzero to cancel. `fraction` runs from 0 to 1.
typedef int32_t (*MPFProgress)(void *context, double fraction);

/// Reads a file's container and streams without decoding the whole file.
int32_t mpf_probe(const char *path, MPFProbe *result);

/// Copies the main H.264/HEVC video stream (if any) and every compatible audio
/// stream, without re-encoding, into an MP4 at `output`. A file with video that
/// cannot be copied fails with MPF_ERROR_NO_STREAMS rather than losing its picture.
int32_t mpf_repackage_mp4(const char *input, const char *output, MPFProgress progress, void *context);

/// The linked FFmpeg version, for diagnostics.
const char *mpf_ffmpeg_version(void);

#ifdef __cplusplus
}
#endif

#endif
