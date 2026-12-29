#ifndef AUDIO_AMP_CORE_H
#define AUDIO_AMP_CORE_H

#include <CoreAudio/CoreAudio.h>

#define AMP_MAX_SLOTS 32

typedef struct AmpEngine AmpEngine;

typedef struct {
    float inputPeak;
    float outputPeak;
    float limiterGain;
    uint64_t callbacks;
    uint64_t audibleCallbacks;
} AmpMeters;

AmpEngine *_Nullable amp_engine_create(double sampleRate, uint32_t slots, uint32_t firstTapBuffer,
                                       uint32_t left, uint32_t right);
void amp_engine_destroy(AmpEngine *_Nullable engine);
void amp_engine_set_gain(const AmpEngine *_Nonnull engine, uint32_t slot, float gain);
void amp_engine_set_master(const AmpEngine *_Nonnull engine, float gain);
void amp_engine_set_maximum(const AmpEngine *_Nonnull engine, float gain);
void amp_engine_snap_gains(AmpEngine *_Nonnull engine);
AmpMeters amp_engine_take_meters(const AmpEngine *_Nonnull engine);

OSStatus amp_io_proc(AudioObjectID device, const AudioTimeStamp *_Nonnull now,
                     const AudioBufferList *_Nonnull input, const AudioTimeStamp *_Nonnull inputTime,
                     AudioBufferList *_Nonnull output, const AudioTimeStamp *_Nonnull outputTime,
                     void *_Nullable client);

#endif
