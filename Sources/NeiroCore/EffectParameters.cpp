// SPDX-License-Identifier: MIT
#include "Synth.hpp"

namespace neiro {
namespace {
float panValue(int n) { return std::clamp((n - 64) / 63.f, -1.f, 1.f); }

float centerTime(unsigned n) {
    // GS delay-time field is a piecewise linear index in milliseconds.
    struct Range { unsigned end; float step; };
    constexpr Range ranges[] = {{20, .1f}, {35, .2f}, {45, .5f}, {55, 1}, {70, 2},
                                {80, 5}, {90, 10}, {105, 20}, {115, 50}};
    unsigned start = 0;
    float ms = 0;
    for (auto range : ranges) {
        ms += (std::min(n, range.end) - start) * range.step;
        if (n <= range.end) break;
        start = range.end;
    }
    return ms / 1000;
}
} // namespace

void Effects::gsParameter(unsigned address, unsigned value) {
    auto &s = settings;
    float unit = value / 127.f;
    switch (address) {
        case 0x30: case 0x31: {
            constexpr float rooms[] = {.62f, .70f, .78f, .90f, 1, .93f, .80f, .82f};
            if (value < std::size(rooms)) s.feedback = rooms[value];
            break;
        }
        case 0x33: s.roomLevel = value / 64.f; break;
        case 0x34: s.feedback = 0.75f + 0.5f * unit; break;
        case 0x38:
            if (value <= 7) {
                s.chorusDelay = value == 5 ? 0.004f : 0.016f;
                s.chorusRate = 0.35f + value * 0.15f;
                s.chorusFeedback = value >= 5 ? 0.45f : 0.05f;
            }
            break;
        case 0x3a: s.chorusLevel = value / 64.f; break;
        case 0x3b: s.chorusFeedback = unit * 0.9f; break;
        case 0x3c: s.chorusDelay = 0.0002f * value; break;
        case 0x3d: s.chorusRate = value * 0.2f; break;
        case 0x3e: s.chorusDepth = unit * 0.02f; break;
        case 0x3f: s.chorusToRoom = unit; break;
        case 0x40: s.chorusToDelay = unit; break;
        case 0x50:
            if (value <= 9) {
                constexpr float seconds[] = {.34f, .22f, .44f, .64f, .28f, .36f, .48f, .6f, .3f, .4f};
                bool stereo = (value >= 4 && value <= 7) || value == 9;
                s.delayTime = seconds[value];
                s.leftRatio = 0.5f; s.rightRatio = 1;
                s.leftLevel = s.rightLevel = stereo ? 1 : 0;
                s.centerLevel = stereo ? 0 : 1;
                s.delayFeedback = value == 9 ? 0.65f : 0.25f;
                s.delayToRoom = value == 8 ? 1 : 0;
            }
            break;
        case 0x52: if (value && value <= 115) s.delayTime = centerTime(value); break;
        case 0x53: if (value && value <= 120) s.leftRatio = value / 24.f; break;
        case 0x54: if (value && value <= 120) s.rightRatio = value / 24.f; break;
        case 0x55: s.centerLevel = unit; break;
        case 0x56: s.leftLevel = unit; break;
        case 0x57: s.rightLevel = unit; break;
        case 0x58: s.delayLevel = value / 64.f; break;
        case 0x59: s.delayFeedback = (int(value) - 64) / 68.f; break;
        case 0x5a: s.delayToRoom = unit; break;
        default: break;
    }
}

void Effects::xgParameter(unsigned address, unsigned value) {
    auto &s = settings;
    switch (address) {
        case 0x00: s.reverbType = value >> 7; break;
        case 0x02: s.feedback = 0.75f + 0.5f * value / 127.f; break;
        case 0x0c: s.roomLevel = value / 64.f; break;
        case 0x0d: s.returnPan = panValue(value); break;
        case 0x20: s.chorusType = value >> 7; break;
        case 0x22: s.chorusRate = value * 0.06f; break;
        case 0x23: s.chorusDepth = value * 0.0001f; break;
        case 0x24: s.chorusFeedback = panValue(value) * 0.9f; break;
        case 0x2c: s.chorusLevel = value / 64.f; break;
        case 0x2d: s.chorusPan = panValue(value); break;
        case 0x2e: s.chorusToRoom = value / 64.f; break;
        default: variation.set(address, value); break;
    }
}

} // namespace neiro
