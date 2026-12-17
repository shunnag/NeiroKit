// SPDX-License-Identifier: MIT
#include "Bank.hpp"
#include "Diagnostic.hpp"

#include <algorithm>
#include <bitset>
#include <cerrno>
#include <cstdio>
#include <cstring>
#include <fcntl.h>
#include <stdexcept>
#include <sys/mman.h>
#include <sys/stat.h>
#include <system_error>
#include <unistd.h>

namespace neiro {

namespace {
void require(bool condition, const char *message) {
    if (!condition) throw Failure{NEIRO_ERROR_CORRUPT, message};
}

// Byte loads also work when RIFF records start on a two-byte boundary.
uint16_t u16(const uint8_t *p) { return uint16_t(p[0]) | (uint16_t(p[1]) << 8); }
uint32_t u32(const uint8_t *p) { return u16(p) | (uint32_t(u16(p + 2)) << 16); }
bool tag(const uint8_t *p, const char *id) { return std::memcmp(p, id, 4) == 0; }

// Check a short prefix before allocating for a copy. Validate it again on the
// finished copy or mapping, since a provider may have changed the source.
void validateHeader(const uint8_t *p, size_t size) {
    if ((size >= 4 && (tag(p, "OggS") || tag(p, "PK\003\004"))) ||
        (size >= 6 && !std::memcmp(p, "7z\274\257\047\034", 6)) ||
        (size >= 2 && p[0] == 0x1f && p[1] == 0x8b))
        throw Failure{NEIRO_ERROR_UNSUPPORTED, "Extract the SoundFont or supply an uncompressed SF2"};
    if ((size >= 4 && !tag(p, "RIFF")) || (size >= 12 && !tag(p + 8, "sfbk")))
        throw Failure{NEIRO_ERROR_NOT_SF2, "Expected a RIFF SoundFont bank (sfbk)"};
    require(size >= 12, "Truncated SoundFont header");
    require(size <= uint64_t(UINT32_MAX) + 8, "SoundFont exceeds RIFF size");
    require(u32(p + 4) >= 4 && u32(p + 4) <= size - 8, "Truncated SoundFont");
}

void readFully(int fd, uint8_t *dst, size_t count) {
    for (size_t pos = 0; pos < count;) {
        auto n = pread(fd, dst + pos, std::min<size_t>(count - pos, 1024 * 1024), off_t(pos));
        if (n < 0 && errno == EINTR) continue;
        if (n < 0) throw std::system_error(errno, std::generic_category(), "Read SoundFont");
        require(n > 0, "SoundFont was truncated during reading");
        pos += size_t(n);
    }
}

std::string label(const uint8_t *p, size_t length = 20) {
    auto end = std::find(p, p + length, 0);
    while (end > p && end[-1] == ' ') --end;
    return std::string(reinterpret_cast<const char *>(p), end - p);
}

struct Chunk {
    const uint8_t *p = nullptr;
    size_t size = 0;

    Chunk child(const char *id, const char *list = nullptr) const {
        for (size_t pos = 0; pos < size;) {
            require(size - pos >= 8, "Truncated RIFF header");
            auto header = p + pos;
            size_t n = u32(header + 4);
            pos += 8;
            require(n <= size - pos, "RIFF chunk extends beyond its parent");
            if (tag(header, id)) {
                if (!list) return {p + pos, n};
                if (n >= 4 && tag(p + pos, list)) return {p + pos + 4, n - 4};
            }
            pos += n + (n & 1);
        }
        return {};
    }

    template<size_t N> size_t records() const {
        require(size >= N && size % N == 0 && size / N <= 65537, "Invalid SF2 table size");
        return size / N;
    }
};

struct Zone {
    std::array<int, generatorCount> value{};
    std::bitset<generatorCount> set;
    std::vector<Modulator> mods;

    int get(Generator gen, int fallback = 0) const { return set[gen] ? value[gen] : fallback; }

    void add(Modulator mod) {
        auto old = std::find_if(mods.begin(), mods.end(), [&](const auto &m){ return m.matches(mod); });
        if (old != mods.end()) *old = mod;
        else mods.push_back(mod);
    }
};

// Validate all the monotonic indices, including the terminal records, once.
// Only adjacent pairs of the validated indices are used when resolving zones.
struct Zones {
    Chunk headers, bags, generators, modulators;
    size_t recordSize, headerCount;
    Generator link;

    Zones(const Chunk &pdta, bool isPreset) {
        headers = pdta.child(isPreset ? "phdr" : "inst");
        bags = pdta.child(isPreset ? "pbag" : "ibag");
        generators = pdta.child(isPreset ? "pgen" : "igen");
        modulators = pdta.child(isPreset ? "pmod" : "imod");
        recordSize = isPreset ? 38 : 22;
        headerCount = isPreset ? headers.records<38>() : headers.records<22>();
        link = isPreset ? instrument : sampleID;
        size_t bagCount = bags.records<4>();
        size_t genCount = generators.records<4>();
        size_t modCount = modulators.size ? modulators.records<10>() : 0;
        for (size_t i = 0; i < headerCount; ++i) {
            require(bag(i) < bagCount && (!i || bag(i) >= bag(i - 1)), "Invalid SF2 zone index");
        }
        for (size_t i = 0; i < bagCount; ++i) {
            require(gen(i) <= genCount && mod(i) <= modCount &&
                    (!i || (gen(i) >= gen(i - 1) && mod(i) >= mod(i - 1))), "Invalid SF2 bag index");
        }
    }

    const uint8_t *header(size_t i) const { return headers.p + i * recordSize; }
    size_t bag(size_t i) const { return u16(header(i) + (link == instrument ? 24 : 20)); }
    size_t gen(size_t i) const { return u16(bags.p + i * 4); }
    size_t mod(size_t i) const { return u16(bags.p + i * 4 + 2); }

    template<typename F> void visit(size_t index, F visitZone) const {
        require(index + 1 < headerCount, "Invalid instrument index");
        Zone global;
        const size_t first = bag(index), last = bag(index + 1);
        for (size_t b = first; b < last; ++b) {
            Zone zone = global;
            for (size_t j = gen(b); j < gen(b + 1); ++j) {
                const uint8_t *g = generators.p + j * 4;
                auto id = u16(g);
                if (id >= generatorCount) continue;
                auto raw = u16(g + 2);
                zone.set.set(id);
                zone.value[id] = (id == link || id == keyRange || id == velRange)
                                   ? int(raw) : int(static_cast<int16_t>(raw));
            }
            require(mod(b + 1) - mod(b) <= 256, "Too many modulators in one zone");
            for (size_t j = mod(b); j < mod(b + 1); ++j) {
                const uint8_t *m = modulators.p + j * 10;
                if (u16(m + 2) >= generatorCount) continue;
                zone.add({u16(m), u16(m + 2), static_cast<int16_t>(u16(m + 4)), u16(m + 6), u16(m + 8)});
            }
            if (zone.set[link]) visitZone(zone);
            else if (b == first) global = std::move(zone);
        }
    }
};

constexpr Modulator defaults[] = {
    {0x0502, attenuation, 960, 0, 0}, {0x0102, filterCutoff, -2400, 0, 0},
    {0x000d, vibLFOPitch, 50, 0, 0},  {0x0081, vibLFOPitch, 50, 0, 0},
    {0x0587, attenuation, 960, 0, 0}, {0x028a, pan, 1000, 0, 0},
    {0x058b, attenuation, 960, 0, 0}, {0x00db, reverb, 200, 0, 0},
    {0x00dd, chorus, 200, 0, 0},      {0x020e, fineTune, 12700, 0x0010, 0},
};

int initial(Generator g) {
    switch (g) {
        case filterCutoff: return 13500;
        case modLFODelay: case vibLFODelay:
        case modDelay: case modAttack: case modHold: case modDecay: case modRelease:
        case volDelay: case volAttack: case volHold: case volDecay: case volRelease: return -12000;
        case forcedKey: case forcedVelocity: case rootKey: return -1;
        case scaleTuning: return 100;
        default: return 0;
    }
}

bool presetAllowed(Generator g) {
    switch (g) {
        case startOffset: case endOffset: case loopStartOffset: case loopEndOffset:
        case startCoarse: case endCoarse: case loopStartCoarse: case loopEndCoarse:
        case forcedKey: case forcedVelocity: case sampleID: case modes:
        case exclusiveClass: case rootKey: return false;
        default: return true;
    }
}

bool intersect(const Zone &a, const Zone &b, Generator gen, uint8_t &low, uint8_t &high) {
    int x = a.get(gen, 0x7f00), y = b.get(gen, 0x7f00);
    low = std::max(x & 255, y & 255);
    high = std::min({127, x >> 8, y >> 8});
    return low <= high;
}

bool makeRegion(Region &r, const Zone &preset, const Zone &inst, const uint8_t *s, size_t sampleCount) {
    if (!intersect(preset, inst, keyRange, r.lowKey, r.highKey) ||
        !intersect(preset, inst, velRange, r.lowVelocity, r.highVelocity)) return false;
    uint16_t type = u16(s + 44);
    if (type != 1 && type != 2 && type != 4 && type != 8) return false; // ROM or compressed samples
    for (int i = 0; i < generatorCount; ++i) {
        auto g = static_cast<Generator>(i);
        r.gen[i] = inst.get(g, initial(g)) + (presetAllowed(g) ? preset.get(g) : 0);
    }
    auto address = [&](int offset, Generator fine, Generator coarse) {
        int64_t a = int64_t(u32(s + offset)) + r.gen[fine] + int64_t(r.gen[coarse]) * 32768;
        return static_cast<uint32_t>(std::clamp<int64_t>(a, 0, sampleCount));
    };
    r.begin = address(20, startOffset, startCoarse);
    r.end = address(24, endOffset, endCoarse);
    r.loopBegin = address(28, loopStartOffset, loopStartCoarse);
    r.loopEnd = address(32, loopEndOffset, loopEndCoarse);
    r.sampleRate = u32(s + 36);
    if (r.end <= r.begin || r.sampleRate == 0 || r.sampleRate > 768000) return false;
    if (r.loopBegin < r.begin || r.loopEnd > r.end || r.loopBegin >= r.loopEnd) r.gen[modes] = 0;
    if (r.gen[rootKey] < 0 || r.gen[rootKey] > 127) r.gen[rootKey] = s[40] <= 127 ? s[40] : 60;
    r.correction = static_cast<int8_t>(s[41]);

    // Instrument modulators override matching defaults. Preset contributions add.
    for (auto m : defaults) {
        if (std::none_of(inst.mods.begin(), inst.mods.end(), [&](auto &x){ return m.matches(x); }))
            r.modulators.push_back(m);
    }
    for (const auto &m : inst.mods) if (m.amount) r.modulators.push_back(m);
    for (const auto &m : preset.mods) if (m.amount) r.modulators.push_back(m);
    return true;
}
} // namespace

BankBytes::BankBytes(int fd, unsigned storage) {
    if (fd < 0 || storage > NEIRO_BANK_COPY)
        throw Failure{NEIRO_ERROR_ARGUMENT, "Invalid file descriptor or storage mode"};
    struct stat st{};
    if (fstat(fd, &st) != 0) throw std::system_error(errno, std::generic_category(), "Inspect SoundFont");
    if (!S_ISREG(st.st_mode) || st.st_size < 0)
        throw Failure{NEIRO_ERROR_IO, "Expected a regular file"};
    length = size_t(st.st_size);
    uint8_t header[12]{};
    readFully(fd, header, std::min(length, sizeof header));
    validateHeader(header, length);
    if (storage == NEIRO_BANK_COPY) {
        copy.reset(new uint8_t[length]);
        readFully(fd, copy.get(), length);
        bytes = copy.get();
    } else {
        void *address = mmap(nullptr, length, PROT_READ, MAP_PRIVATE, fd, 0);
        if (address == MAP_FAILED) throw std::system_error(errno, std::generic_category(), "Map SoundFont");
        bytes = static_cast<const uint8_t *>(address);
    }
}

BankBytes::BankBytes(const void *source, size_t size) : length(size) {
    if (!source) throw Failure{NEIRO_ERROR_ARGUMENT, "Missing SoundFont data"};
    validateHeader(static_cast<const uint8_t *>(source), size);
    copy.reset(new uint8_t[size]);
    std::memcpy(copy.get(), source, size);
    bytes = copy.get();
}

BankBytes::~BankBytes() {
    if (bytes && !copy) munmap(const_cast<uint8_t *>(bytes), length);
}

void Bank::parse() {
    const auto *p = file.bytes;
    validateHeader(p, file.length);
    size_t declared = u32(p + 4);
    Chunk riff{p + 12, declared - 4};
    auto info = riff.child("LIST", "INFO");
    auto version = info.child("ifil");
    require(version.size >= 4, "Missing SoundFont version");
    if (u16(version.p) != 2)
        throw Failure{NEIRO_ERROR_UNSUPPORTED, "Only SoundFont 2.x PCM banks are supported"};
    auto title = info.child("INAM");
    if (title.size) name = label(title.p, std::min<size_t>(title.size, 256));
    auto sdta = riff.child("LIST", "sdta");
    auto smpl = sdta.child("smpl");
    require(smpl.size && !(smpl.size & 1), "Invalid SF2 sample pool");
    high = smpl.p;
    auto sm24 = sdta.child("sm24");
    size_t points = smpl.size / 2;
    if (u16(version.p + 2) >= 4 && (sm24.size == points || sm24.size == points + (points & 1))) {
        low = sm24.p;
        bitDepth = 24;
    }

    auto pdta = riff.child("LIST", "pdta");
    Zones ph(pdta, true), ih(pdta, false);
    auto shdr = pdta.child("shdr");
    size_t sampleHeaders = shdr.records<46>();
    for (size_t i = 0; i + 1 < sampleHeaders; ++i) {
        if (u16(shdr.p + 46 * i + 44) & 0x10)
            throw Failure{NEIRO_ERROR_UNSUPPORTED, "Compressed SoundFont samples are unsupported"};
    }
    size_t expanded = 0, modCount = 0;
    for (size_t i = 0; i + 1 < ph.headerCount; ++i) {
        auto h = ph.header(i);
        Preset preset{label(h), u16(h + 22), u16(h + 20), {}};
        ph.visit(i, [&](const Zone &pz) {
            ih.visit(pz.get(instrument), [&](const Zone &iz) {
                size_t sampleIndex = iz.get(sampleID);
                require(sampleIndex + 1 < sampleHeaders, "Invalid SF2 sample index");
                require(++expanded <= 524288, "Too many expanded instrument zones");
                Region r;
                if (makeRegion(r, pz, iz, shdr.p + 46 * sampleIndex, points)) {
                    modCount += r.modulators.size();
                    require(modCount <= 8000000, "Too many expanded modulators");
                    preset.regions.push_back(std::move(r));
                }
            });
        });
        if (!preset.regions.empty()) presets.push_back(std::move(preset));
    }
    require(!presets.empty(), "No playable PCM presets in this SoundFont");
    std::stable_sort(presets.begin(), presets.end(), [](const Preset &a, const Preset &b) {
        return std::tie(a.bank, a.program) < std::tie(b.bank, b.program);
    });
}

const Preset *Bank::find(unsigned bank, unsigned program) const {
    auto it = std::lower_bound(presets.begin(), presets.end(), std::make_pair(bank, program),
        [](const Preset &p, const auto &key) { return std::make_pair(unsigned(p.bank), unsigned(p.program)) < key; });
    return it != presets.end() && it->bank == bank && it->program == program ? &*it : nullptr;
}
} // namespace neiro

NeiroBank *neiro_bank_open(const char *path, char *error, size_t capacity) {
    NeiroErrorInfo info;
    auto bank = neiro_bank_open_ex(path, NEIRO_BANK_MAPPED, &info);
    if (error && capacity) std::snprintf(error, capacity, "%s", info.message);
    return bank;
}
NeiroBank *neiro_bank_open_ex(const char *path, unsigned storage, NeiroErrorInfo *info) {
    return neiro::attempt<NeiroBank *>(info, nullptr, [&] {
        if (!path || !*path || storage > NEIRO_BANK_COPY)
            throw neiro::Failure{NEIRO_ERROR_ARGUMENT, "Invalid SoundFont path or storage mode"};
        int fd = open(path, O_RDONLY | O_CLOEXEC | O_NONBLOCK);
        if (fd < 0) throw std::system_error(errno, std::generic_category(), "Open SoundFont");
        struct Descriptor { int fd; ~Descriptor() { close(fd); } } descriptor{fd};
        return new NeiroBank{std::make_shared<neiro::Bank>(fd, storage)};
    });
}
NeiroBank *neiro_bank_open_fd(int fd, unsigned storage, NeiroErrorInfo *info) {
    return neiro::attempt<NeiroBank *>(info, nullptr, [&] {
        return new NeiroBank{std::make_shared<neiro::Bank>(fd, storage)};
    });
}
NeiroBank *neiro_bank_open_memory(const void *bytes, size_t length, NeiroErrorInfo *info) {
    return neiro::attempt<NeiroBank *>(info, nullptr, [&] {
        return new NeiroBank{std::make_shared<neiro::Bank>(bytes, length)};
    });
}
void neiro_bank_free(NeiroBank *bank) { delete bank; }
const char *neiro_bank_name(const NeiroBank *bank) { return bank ? bank->data->name.c_str() : nullptr; }
unsigned neiro_bank_bit_depth(const NeiroBank *bank) { return bank ? bank->data->bitDepth : 0; }
size_t neiro_bank_preset_count(const NeiroBank *bank) { return bank ? bank->data->presets.size() : 0; }
const char *neiro_bank_preset(const NeiroBank *bank, size_t index, uint16_t *number, uint16_t *program) {
    if (!bank || index >= bank->data->presets.size()) return nullptr;
    const auto &p = bank->data->presets[index];
    if (number) *number = p.bank;
    if (program) *program = p.program;
    return p.name.c_str();
}
