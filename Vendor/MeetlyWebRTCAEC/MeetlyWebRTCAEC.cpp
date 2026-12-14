#include "MeetlyWebRTCAEC.h"

#include <algorithm>
#include <array>
#include <memory>

#include "api/audio/audio_processing.h"

namespace {

constexpr int kMaxChannels = 2;
constexpr int kMaxFrameSize = 480;

class Frame {
public:
    explicit Frame(const webrtc::StreamConfig &config)
        : channels(config.num_channels()), size(config.num_frames()) {}

    void Read(float *const *source, int stride, int offset, int length) {
        for (int channel = 0; channel < channels; ++channel) {
            for (int sample = 0; sample < length; ++sample) {
                data[channel][position + sample] = source[channel][(offset + sample) * stride];
            }
        }
    }

    void Write(float *const *destination, int stride, int offset, int length) const {
        for (int channel = 0; channel < channels; ++channel) {
            for (int sample = 0; sample < length; ++sample) {
                destination[channel][(offset + sample) * stride] = data[channel][position + sample];
            }
        }
    }

    int channels;
    int size;
    int position = 0;
    std::array<std::array<float, kMaxFrameSize>, kMaxChannels> data{};
};

} // namespace

struct MeetlyAEC {
    MeetlyAEC(int mic_rate, int mic_channels, int render_rate, int render_channels)
        : mic_config(mic_rate, mic_channels), render_config(render_rate, render_channels),
          mic(mic_config), cleaned(mic_config), render(render_config) {}

    webrtc::StreamConfig mic_config;
    webrtc::StreamConfig render_config;
    Frame mic;
    Frame cleaned;
    Frame render;
    webrtc::scoped_refptr<webrtc::AudioProcessing> processor;
};

bool meetly_aec_supports_format(int rate, int channels) {
    return rate >= 8000 && rate <= 48000 && rate % 100 == 0 &&
           channels >= 1 && channels <= kMaxChannels;
}

MeetlyAEC *meetly_aec_create(int mic_rate, int mic_channels, int render_rate, int render_channels) {
    if (!meetly_aec_supports_format(mic_rate, mic_channels) ||
        !meetly_aec_supports_format(render_rate, render_channels)) {
        return nullptr;
    }
    auto aec = std::make_unique<MeetlyAEC>(mic_rate, mic_channels, render_rate, render_channels);
    webrtc::AudioProcessing::Config config;
    config.echo_canceller.enabled = true;
    config.pipeline.multi_channel_render = true;
    config.pipeline.multi_channel_capture = true;
    aec->processor = webrtc::AudioProcessingBuilder().SetConfig(config).Create();
    webrtc::ProcessingConfig streams;
    streams.input_stream() = streams.output_stream() = aec->mic_config;
    streams.reverse_input_stream() = streams.reverse_output_stream() = aec->render_config;
    if (!aec->processor || aec->processor->Initialize(streams) != webrtc::AudioProcessing::kNoError) {
        return nullptr;
    }
    return aec.release();
}

void meetly_aec_destroy(MeetlyAEC *aec) {
    delete aec;
}

bool meetly_aec_feed_render(MeetlyAEC *aec, float *const *samples, int stride, int count) {
    auto &frame = aec->render;
    for (int offset = 0; offset < count;) {
        int length = std::min(frame.size - frame.position, count - offset);
        frame.Read(samples, stride, offset, length);
        offset += length;
        frame.position += length;
        if (frame.position == frame.size) {
            frame.position = 0;
            const float *planes[] = {frame.data[0].data(), frame.data[1].data()};
            if (aec->processor->AnalyzeReverseStream(planes, aec->render_config) != webrtc::AudioProcessing::kNoError) {
                return false;
            }
        }
    }
    return true;
}

bool meetly_aec_process_mic(MeetlyAEC *aec, float *const *input, float *const *output, int stride, int count) {
    auto &frame = aec->mic;
    auto &cleaned = aec->cleaned;
    // Output the previous frame while collecting the current one. This keeps each
    // callback's sample count exact at the cost of one 10 ms frame of latency.
    for (int offset = 0; offset < count;) {
        int length = std::min(frame.size - frame.position, count - offset);
        frame.Read(input, stride, offset, length);
        cleaned.position = frame.position;
        cleaned.Write(output, stride, offset, length);
        offset += length;
        frame.position += length;
        if (frame.position == frame.size) {
            frame.position = 0;
            const float *source[] = {frame.data[0].data(), frame.data[1].data()};
            float *destination[] = {cleaned.data[0].data(), cleaned.data[1].data()};
            if (aec->processor->ProcessStream(source, aec->mic_config, aec->mic_config, destination) !=
                webrtc::AudioProcessing::kNoError) {
                return false;
            }
        }
    }
    return true;
}
