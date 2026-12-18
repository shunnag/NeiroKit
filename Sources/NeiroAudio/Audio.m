// SPDX-License-Identifier: MIT
#import "Render.h"
#include <math.h>

// Each OS block keeps the instrument alive independently of the Swift host.
// Only read the raw pointer in a callback. ARC and manual reference counting
// both retain the owner when the system copies the block at installation.
__attribute__((visibility("hidden")))
@interface NeiroKitLiveOwner : NSObject {
@public
    NeiroLive *value;
}
@end

@implementation NeiroKitLiveOwner
- (void)dealloc {
    neiro_live_free(value);
#if !__has_feature(objc_arc)
    [super dealloc];
#endif
}
@end

AVAudioSourceNode *neiro_audio_source(NeiroLive *live, double rate, BOOL limit) {
    NeiroKitLiveOwner *owner = [NeiroKitLiveOwner new];
    owner->value = neiro_live_retain(live);
    __block NKLimiter limiter = {1, 1 - exp(-1 / (0.080 * rate))};
    AVAudioFormat *format = [[AVAudioFormat alloc] initStandardFormatWithSampleRate:rate channels:2];
    AVAudioSourceNode *node = NKSourceNode(format,
        ^OSStatus(BOOL *silent, const AudioTimeStamp *stamp, UInt32 frames, AudioBufferList *out) NEIRO_REALTIME {
            return NKRender(owner->value, limit ? &limiter : NULL, silent, stamp, frames, out);
        });
#if !__has_feature(objc_arc)
    [owner release];
    [format release];
#endif
    return node;
}

unsigned neiro_midi_receive(NeiroLive *live, unsigned port, int group, const MIDIEventList *events)
    NEIRO_REALTIME {
    if (events->protocol != kMIDIProtocol_1_0 || port > 1 || group < -1 || group > 15) return 0;
    unsigned accepted = 0;
    const MIDIEventPacket *packet = events->packet;
    for (UInt32 i = 0; i < events->numPackets; ++i, packet = MIDIEventPacketNext(packet))
        accepted += nk_midi_words(live, port, group, packet->words, packet->wordCount, packet->timeStamp);
    return accepted;
}

OSStatus neiro_midi_input(NeiroLive *live, unsigned port, int group, MIDIClientRef client,
                          CFStringRef name, MIDIPortRef *result) {
    NeiroKitLiveOwner *owner = [NeiroKitLiveOwner new];
    owner->value = neiro_live_retain(live);
    OSStatus status = MIDIInputPortCreateWithProtocol(client, name, kMIDIProtocol_1_0, result,
        ^(const MIDIEventList *events, void *context) NEIRO_REALTIME {
            (void)context;
            neiro_midi_receive(owner->value, port, group, events);
        });
#if !__has_feature(objc_arc)
    [owner release];
#endif
    return status;
}
