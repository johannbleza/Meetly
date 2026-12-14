#ifndef MEETLY_WEBRTC_AEC_H
#define MEETLY_WEBRTC_AEC_H

#include <stdbool.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct MeetlyAEC MeetlyAEC;

bool meetly_aec_supports_format(int rate, int channels);
MeetlyAEC * _Nullable meetly_aec_create(int mic_rate, int mic_channels, int render_rate, int render_channels);
void meetly_aec_destroy(MeetlyAEC * _Nonnull aec);
bool meetly_aec_feed_render(MeetlyAEC * _Nonnull aec, float * _Nonnull const * _Nonnull samples, int stride, int count);
bool meetly_aec_process_mic(MeetlyAEC * _Nonnull aec, float * _Nonnull const * _Nonnull input, float * _Nonnull const * _Nonnull output, int stride, int count);

#ifdef __cplusplus
}
#endif

#endif
