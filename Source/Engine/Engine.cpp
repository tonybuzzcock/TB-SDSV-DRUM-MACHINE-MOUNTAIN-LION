// Engine.cpp

#include "Engine.h"
#include "Wav.h"

#include <cmath>
#include <cstdio>
#include <cstring>
#include <string>
#include <vector>

namespace tbdm
{

//==============================================================================
// The SDS-V rack as the one "kit": a pad per module, in the user's order. The
// hi hat pad holds closed (A) and open (B), on one voice like the 707's. MIDI
// notes follow the General MIDI drum map (the same as TB SDSV Modules), so
// exported files play the right sounds in the plugin or any GM drum kit.

#define NOFILE { 0, 0, 0 }

static const KitDef kKits[kNumKits] = {
    { "SDS V", "", {
        { "KICK",   1, { "", "" },           { NOFILE, NOFILE }, { 36, 0 } },
        { "SNARE",  1, { "", "" },           { NOFILE, NOFILE }, { 38, 0 } },
        { "HI HAT", 2, { "CLOSED", "OPEN" }, { NOFILE, NOFILE }, { 42, 46 } },
        { "TOM 1",  1, { "", "" },           { NOFILE, NOFILE }, { 48, 0 } },
        { "TOM 2",  1, { "", "" },           { NOFILE, NOFILE }, { 45, 0 } },
        { "TOM 3",  1, { "", "" },           { NOFILE, NOFILE }, { 41, 0 } },
        { "CYMBAL", 1, { "", "" },           { NOFILE, NOFILE }, { 49, 0 } } },
      { 0 } }
};

#undef NOFILE

const KitDef& kitDef (int kit)
{
    if (kit < 0 || kit >= kNumKits) kit = 0;
    return kKits[kit];
}

// Generic pad notes: a controller playing these reaches the pad in any kit
static const int kPadNotes[kNumPads][2] = {
    { 36, 35 }, { 38, 40 }, { 42, 46 }, { 48, 50 }, { 45, 47 }, { 41, 43 }, { 49, 57 }
};

bool noteToPad (int kit, int note, int& pad, int& choice)
{
    const KitDef& k = kitDef (kit);
    {
        // the plugin's full General MIDI map first (37-40 snare, 44 pedal = closed hat, 51-59 cymbal...)
        int ch = 0;
        bool closed = false, pedal = false;
        if (sdsv::Rack::noteToModule (note, ch, closed, pedal))
        {
            pad = ch;
            choice = (ch == sdsv::kHiHatCh && ! closed) ? 1 : 0;
            return true;
        }
    }
    for (int p = 0; p < kNumPads; ++p)
        for (int c = 0; c < k.pads[p].numChoices; ++c)
            if (k.pads[p].midiNote[c] == note) { pad = p; choice = c; return true; }
    for (int p = 0; p < kNumPads; ++p)
        for (int c = 0; c < 2; ++c)
            if (kPadNotes[p][c] == note && note > 0 && k.pads[p].numChoices > 0)
            {
                pad = p;
                choice = c < k.pads[p].numChoices ? c : 0;
                return true;
            }
    return false;
}

//==============================================================================
// KitBank: no samples any more; the SDS-V modules are always there.

KitBank::KitBank() { for (int k = 0; k < kNumKits; ++k) loaded[k] = kNumPads; }
KitBank::~KitBank() {}
void KitBank::clear() {}
int KitBank::load (const char*) { return kNumPads; }
int KitBank::samplesExpected (int) const { return kNumPads; }
const Sample* KitBank::sample (int, int, int, int) const { return 0; }
bool KitBank::padAvailable (int kit, int pad) const
{
    return kit >= 0 && kit < kNumKits && pad >= 0 && pad < kNumPads && kitDef (kit).pads[pad].numChoices > 0;
}
bool KitBank::flamAvailable (int, int, int) const { return false; }
void KitBank::setSample (int, int, int, int, float* d, int, double) { delete[] d; }

//==============================================================================
// Patterns and song

static const SigDef kSigs[kNumSigs] = {
    { "4/4", 16, 4, 4, 2 },
    { "3/4", 12, 4, 3, 2 },
    { "6/4", 24, 4, 6, 2 },
    { "6/8", 12, 6, 6, 3 },
    { "12/8", 24, 6, 12, 3 }
};

const SigDef& sigDef (int sig)
{
    if (sig < 0 || sig >= kNumSigs) sig = 0;
    return kSigs[sig];
}

void Pattern::clear()
{
    std::memset (name, 0, sizeof (name));
    kit = kKitSDSV;
    length = 16;
    sig = kSig44;
    for (int t = 0; t < kNumTracks; ++t)
    {
        tracks[t].length = 16;
        for (int s = 0; s < kMaxSteps; ++s)
        {
            Step& st = tracks[t].steps[s];
            st.on = 0;
            st.choice = 0;
            st.flam = 0;
            st.sub = 1;
        }
    }
}

bool Pattern::isEmpty() const
{
    for (int t = 0; t < kNumTracks; ++t)
        for (int s = 0; s < kMaxSteps; ++s)
            if (tracks[t].steps[s].on) return false;
    return true;
}

void Song::setDefaults()
{
    for (int p = 0; p < kNumPatterns; ++p) patterns[p].clear();
    for (int i = 0; i < kMaxSong; ++i) { entries[i].pattern = 0; entries[i].repeats = 1; }
    numEntries = 0;
    for (int c = 0; c < kNumPads; ++c)
    {
        channels[c].level = 0.8f;
        channels[c].pan = 0.0f;
        channels[c].tune = 0.0f;
        channels[c].decay = 1.0f;
        channels[c].mute = false;
        channels[c].solo = false;
    }
    tempo = 120.0f;
    swing = 0.0f;
    accent = 0.5f;
    master = 0.375f;     // 0 dB into the M-50 sidecar
    std::memset (name, 0, sizeof (name));
    for (int b = 0; b < 3; ++b) { eqFreq[b] = 0.5f; eqGain[b] = 0.5f; }
    eqBypass = false;
    fader = 0.75f;
    for (int c = 0; c < kNumPads; ++c) sdsv::defaultSettings (c, modules[c]);
}

double stepStart (int k, int L, double swing)
{
    if (k >= L) return (double) L;
    if (k < 0) return 0.0;
    return (double) k + ((k & 1) ? swing : 0.0);
}

//==============================================================================
// Engine

Engine::Engine (const KitBank* k)
    : kits (k), fs (44100.0),
      playing (false), recording (false), songOn (false),
      curPattern (0), queued (-1), songIndex (0), songRepeat (0),
      pos (0.0), lastStep (0), stopAfter (0), patternEnds (0), onlyPad (-1), seqFinished (false),
      extSync (false), extRunning (false), extClocks (0), extAbs (0.0), extTempo (0.0f), clockAvg (0.0),
      sampleClock (0), fired (0), log (0), logCap (0), logCount (0)
{
    pthread_mutex_init (&mtx, 0);
    data.setDefaults();
    for (int p = 0; p < kNumPads; ++p)
    {
        numPend[p] = 0;
        skipStep[p] = -1;
        flash[p] = 0.0f;
        flashChoice[p] = 0;
    }
}

Engine::~Engine() { pthread_mutex_destroy (&mtx); }

void Engine::setSampleRate (double sr) { fs = (sr > 1000.0 && sr < 1.0e6) ? sr : 44100.0; master.setSampleRate (fs); master.reset(); rack.setSampleRate (fs); }

void Engine::play()
{
    playing = true;
    seqFinished = false;
    patternEnds = 0;
    pos = 0.0;
    lastStep = 0;
    extAbs = 0.0;
    for (int p = 0; p < kNumPads; ++p) skipStep[p] = -1;
    if (songOn && data.numEntries > 0)
    {
        if (songIndex < 0 || songIndex >= data.numEntries) songIndex = 0;
        songRepeat = 0;
        curPattern = data.entries[songIndex].pattern;
        queued = -1;
    }
    else if (queued >= 0)
    {
        curPattern = queued;
        queued = -1;
    }
}

void Engine::stop()
{
    playing = false;
    if (queued >= 0) { curPattern = queued; queued = -1; }
    if (songOn && data.numEntries > 0) { songIndex = 0; songRepeat = 0; curPattern = data.entries[0].pattern; }
}

void Engine::setSongMode (bool on)
{
    songOn = on;
    queued = -1;
    if (on && data.numEntries > 0)
    {
        songIndex = 0;
        songRepeat = 0;
        if (! playing) curPattern = data.entries[0].pattern;
    }
}

void Engine::selectPattern (int p)
{
    if (p < 0 || p >= kNumPatterns) return;
    if (! playing) { curPattern = p; queued = -1; }
    else if (! songOn) queued = (p == curPattern) ? -1 : p;
}

void Engine::setSongPosition (int i)
{
    if (i < 0 || i >= data.numEntries) return;
    songIndex = i;
    songRepeat = 0;
    if (! playing) curPattern = data.entries[i].pattern;
}

void Engine::setExternalSync (bool on)
{
    extSync = on;
    extRunning = false;
    extClocks = 0;
    extAbs = 0.0;
}

void Engine::midiStart()
{
    if (! extSync) return;
    extClocks = 0;
    extRunning = true;
    play();
}

void Engine::midiContinue()
{
    if (! extSync) return;
    extRunning = true;
    if (! playing) { playing = true; seqFinished = false; }
}

void Engine::midiStop()
{
    if (! extSync) return;
    extRunning = false;
    playing = false;
}

void Engine::midiClock (double dt)
{
    if (! extSync) return;
    ++extClocks;
    if (dt > 0.0005 && dt < 0.25)
    {
        clockAvg = clockAvg <= 0.0 ? dt : clockAvg + (dt - clockAvg) * 0.1;
        extTempo = (float) (60.0 / (clockAvg * 24.0));
    }
}

double Engine::stepsPerSample() const
{
    double bpm = data.tempo;
    if (extSync && extTempo > 1.0f) bpm = extTempo;
    if (bpm < 20.0) bpm = 20.0;
    if (bpm > 400.0) bpm = 400.0;
    return bpm * 4.0 / 60.0 / fs;       // 16th-note steps per sample
}

bool Engine::padAudible (int pad) const
{
    bool anySolo = false;
    for (int c = 0; c < kNumPads; ++c) anySolo = anySolo || data.channels[c].solo;
    const Channel& ch = data.channels[pad];
    if (ch.mute) return false;
    return anySolo ? ch.solo : true;
}

void Engine::schedule (int pad, int choice, int flam, float gain, int delay)
{
    if (numPend[pad] >= 8) return;
    Pending& q = pend[pad][numPend[pad]++];
    q.choice = choice;
    q.flam = flam;
    q.gain = gain;
    q.delay = delay < 0 ? 0 : delay;
    ++fired;
    if (log && logCount < logCap)
    {
        HitLog& h = log[logCount++];
        h.pad = pad;
        h.choice = choice;
        h.flam = flam;
        h.accent = gain >= 0.999f;
        h.sampleTime = sampleClock + q.delay;
    }
}

void Engine::startVoice (int pad, int choice, int flam, float gain)
{
    (void) flam;
    // The module is struck: its settings are the song's, the mixer adds TUNE and
    // DECAY, and the step's level (accent or normal) is how hard the pad is hit.
    // A new hit restarts the module, so the closed hat cuts the open one, as on the 707.
    const Channel& ch = data.channels[pad];
    rack.settings (pad) = data.modules[pad];
    const bool closed = pad == sdsv::kHiHatCh && choice == 0;
    rack.hit (pad, gain, closed, ch.tune, ch.decay);
    flash[pad] = 1.0f;
    flashChoice[pad] = choice;
}

void Engine::hitPad (int pad, int choice, int flam, bool accent)
{
    if (pad < 0 || pad >= kNumPads) return;
    if (choice < 0 || choice > 1) choice = 0;
    if (flam < 0 || flam >= kNumFlams) flam = 0;
    const float normal = 1.0f - 0.5f * data.accent;
    schedule (pad, choice, flam, accent ? 1.0f : normal, 0);

    if (recording && playing)
    {
        Pattern& P = data.patterns[curPattern];
        int k = (int) std::floor (pos + 0.5);
        bool ahead = stepStart (k, P.length, data.swing) > pos;
        if (k >= P.length) { k = 0; ahead = true; }
        Track& T = P.tracks[pad];
        Step& st = T.steps[k % T.length];
        st.on = 1;
        st.choice = (unsigned char) choice;
        st.flam = (unsigned char) flam;
        st.sub = 1;
        skipStep[pad] = ahead ? k : -1;
    }
}

void Engine::midiNote (int note, int velocity)
{
    if (velocity <= 0) return;
    int pad = 0, choice = 0;
    if (noteToPad (data.patterns[curPattern].kit, note, pad, choice))
        hitPad (pad, choice, 0, velocity >= 112);
}

int Engine::trackStep (int track) const
{
    if (! playing || track < 0 || track >= kNumTracks) return -1;
    const int tl = data.patterns[curPattern].tracks[track].length;
    return tl > 0 ? lastStep % tl : -1;
}

void Engine::advancePattern()
{
    ++patternEnds;
    for (int p = 0; p < kNumPads; ++p) skipStep[p] = -1;
    if (stopAfter > 0 && patternEnds >= stopAfter)
    {
        seqFinished = true;
        playing = false;
        return;
    }
    if (songOn && data.numEntries > 0)
    {
        if (songIndex < 0 || songIndex >= data.numEntries) songIndex = 0;
        if (++songRepeat >= data.entries[songIndex].repeats)
        {
            songRepeat = 0;
            songIndex = (songIndex + 1) % data.numEntries;
        }
        curPattern = data.entries[songIndex].pattern;
    }
    else if (queued >= 0)
    {
        curPattern = queued;
        queued = -1;
    }
}

void Engine::render (float* L, float* R, int n)
{
    lock();
    for (int i = 0; i < n; ++i) { L[i] = 0.0f; R[i] = 0.0f; }

    // Sequencer: find the hits in this block
    if (playing && ! seqFinished && n > 0)
    {
        double w = stepsPerSample() * n;
        if (extSync)
        {
            const double allowed = extClocks / 6.0;
            double room = allowed - extAbs;
            if (! extRunning || room < 0.0) room = 0.0;
            if (room > 0.5) w = room;          // far behind the clock: catch up
            else if (w > room) w = room;
            extAbs += w;
        }
        const double inc = w > 0.0 ? w / n : 1.0;
        double p = pos, remaining = w, off = 0.0;
        int guard = 0;
        while (remaining > 1e-12 && playing && ++guard < 64)
        {
            Pattern& P = data.patterns[curPattern];
            if (P.length < 1) P.length = 1;
            if (P.length > kMaxSteps) P.length = kMaxSteps;
            const int Lp = P.length;
            const double end = (p + remaining < Lp) ? p + remaining : (double) Lp;
            const double sw = data.swing < 0.0f ? 0.0 : (data.swing > 0.5f ? 0.5 : data.swing);
            const float normal = 1.0f - 0.5f * data.accent;

            int k0 = (int) std::floor (p) - 1;
            if (k0 < 0) k0 = 0;
            int k1 = (int) std::floor (end);
            if (k1 > Lp - 1) k1 = Lp - 1;
            for (int k = k0; k <= k1; ++k)
            {
                const double st = stepStart (k, Lp, sw);
                const double dur = stepStart (k + 1, Lp, sw) - st;
                const Track& AT = P.tracks[kAccentTrack];
                const int al = AT.length < 1 ? 1 : AT.length;
                const bool acc = AT.steps[k % al].on != 0;
                for (int t = 0; t < kNumPads; ++t)
                {
                    const Track& T = P.tracks[t];
                    const int tl = T.length < 1 ? 1 : (T.length > kMaxSteps ? kMaxSteps : T.length);
                    const Step& s = T.steps[k % tl];
                    if (! s.on) continue;
                    const int sub = s.sub < 1 ? 1 : (s.sub > 4 ? 4 : s.sub);
                    for (int j = 0; j < sub; ++j)
                    {
                        const double ht = st + dur * j / sub;
                        if (ht < p || ht >= end) continue;
                        if (j == 0 && skipStep[t] == k) { skipStep[t] = -1; continue; }
                        const int delay = (int) ((off + (ht - p)) / inc + 0.5);
                        schedule (t, s.choice, s.flam, acc ? 1.0f : normal, delay);
                    }
                }
            }
            remaining -= end - p;
            off += end - p;
            p = end;
            lastStep = (int) std::floor (p);
            if (lastStep >= Lp) lastStep = Lp - 1;
            if (p >= Lp - 1e-9)
            {
                advancePattern();
                p = 0.0;
                lastStep = 0;
            }
        }
        pos = p;
    }

    // Modules: the song's settings (SWEEP, VOL...) follow edits on the RACK page live
    for (int c = 0; c < kNumPads; ++c)
    {
        sdsv::ModuleSettings& m = rack.settings (c);
        m.sweepUp = data.modules[c].sweepUp;
        m.vol = data.modules[c].vol;
    }
    bool anySolo = false;
    for (int c = 0; c < kNumPads; ++c) anySolo = anySolo || data.channels[c].solo;
    for (int pad = 0; pad < kNumPads; ++pad)
    {
        const Channel& ch = data.channels[pad];
        const bool audible = onlyPad >= 0 ? pad == onlyPad : (! ch.mute && (anySolo ? ch.solo : true));
        const float pan = ch.pan < -1.0f ? -1.0f : (ch.pan > 1.0f ? 1.0f : ch.pan);
        const double ang = (pan + 1.0) * 0.25 * M_PI;
        const float lvl = audible ? ch.level * ch.level : 0.0f;    // MASTER is the sidecar's drive now
        const float gl = (float) (lvl * std::cos (ang) * 1.41421356);
        const float gr = (float) (lvl * std::sin (ang) * 1.41421356);

        // pending starts, in order
        for (int i = 1; i < numPend[pad]; ++i)
            for (int j = i; j > 0 && pend[pad][j].delay < pend[pad][j - 1].delay; --j)
            {
                Pending tmp = pend[pad][j];
                pend[pad][j] = pend[pad][j - 1];
                pend[pad][j - 1] = tmp;
            }
        int pi = 0;
        int t = 0;
        while (t < n)
        {
            while (pi < numPend[pad] && pend[pad][pi].delay <= t)
            {
                startVoice (pad, pend[pad][pi].choice, pend[pad][pi].flam, pend[pad][pi].gain);
                ++pi;
            }
            int segEnd = n;
            if (pi < numPend[pad] && pend[pad][pi].delay < n) segEnd = pend[pad][pi].delay;
            // the module, segment by segment between new hits
            for (int i = t; i < segEnd; )
            {
                const int len = (segEnd - i) < kBuf ? (segEnd - i) : kBuf;
                if (rack.moduleActive (pad))
                {
                    for (int j = 0; j < len; ++j) modBuf[j] = 0.0f;
                    rack.renderModule (pad, modBuf, len);
                    for (int j = 0; j < len; ++j)
                    {
                        L[i + j] += modBuf[j] * gl;
                        R[i + j] += modBuf[j] * gr;
                    }
                }
                else rack.renderModule (pad, modBuf, 0);
                i += len;
            }
            t = segEnd;
        }
        // later starts move to the next block
        int keep = 0;
        for (int i = pi; i < numPend[pad]; ++i)
        {
            pend[pad][keep] = pend[pad][i];
            pend[pad][keep].delay -= n;
            ++keep;
        }
        numPend[pad] = keep;
        flash[pad] *= (float) std::exp (-n / (0.15 * fs));
    }

    // The M-50 Master sidecar: EQ, STEREO MASTER fader, VUs (not on single-pad renders)
    if (onlyPad < 0) master.process (L, R, n, data);

    // Gentle limiter above -2 dB so loud kits never wrap round
    for (int i = 0; i < n; ++i)
    {
        float* o[2] = { &L[i], &R[i] };
        for (int c = 0; c < 2; ++c)
        {
            float v = *o[c];
            if (v != v) v = 0.0f;
            const float a = v < 0.0f ? -v : v;
            if (a > 0.8f)
            {
                const float m = 0.8f + 0.2f * (float) std::tanh ((a - 0.8f) / 0.2f);
                v = v < 0.0f ? -m : m;
            }
            *o[c] = v;
        }
    }
    sampleClock += n;
    unlock();
}

bool Engine::voicesSilent() const
{
    for (int p = 0; p < kNumPads; ++p)
    {
        if (numPend[p] > 0) return false;
        if (rack.moduleActive (p)) return false;
    }
    return true;
}

} // namespace tbdm
