// SPDX-License-Identifier: MIT
#ifndef NEIRO_AUDIO_H
#define NEIRO_AUDIO_H

#ifdef __OBJC__
#import <AVFAudio/AVFAudio.h>
#import <CoreMIDI/CoreMIDI.h>

#ifdef __cplusplus
extern "C" {
#endif

struct NeiroLive;

NS_ASSUME_NONNULL_BEGIN
AVAudioSourceNode *neiro_audio_source(struct NeiroLive *live, double rate, BOOL limit) NS_RETURNS_RETAINED;
OSStatus neiro_midi_input(struct NeiroLive *live, unsigned port, int group, MIDIClientRef client,
                          CFStringRef name, MIDIPortRef *result);
/* Counts accepted channel messages, Active Sensing and SysEx7 fragments.
 * Transport traffic can renew a monitored input without adding to this count. */
#if __has_attribute(nonblocking)
__attribute__((nonblocking))
#endif
unsigned neiro_midi_receive(struct NeiroLive *live, unsigned port, int group,
                            const MIDIEventList *events);
/* Also translate MIDI 2.0 channel voice packets, counting each input once. */
#if __has_attribute(nonblocking)
__attribute__((nonblocking))
#endif
unsigned neiro_midi_receive_translating(struct NeiroLive *live, unsigned port, int group,
                                        const MIDIEventList *events);
NS_ASSUME_NONNULL_END

#ifdef __cplusplus
}
#endif
#endif
#endif
