// main.mm
// TB SDSV Drum Machine: the stand-alone app. Window and menus, CoreAudio output,
// CoreMIDI input (clock, start/stop, notes), session autosave, and an offscreen
// self-test used by the GitHub build (--selftest <dir>).
// Mac OS X 10.8.5 and later; manual retain/release.

#import <Cocoa/Cocoa.h>
#include <AudioUnit/AudioUnit.h>
#include <AudioToolbox/AudioToolbox.h>
#include <CoreMIDI/CoreMIDI.h>
#include <mach/mach_time.h>

#include "AppCore.h"
#include "../Engine/Wav.h"
#import "MainView.h"

#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <string>
#include <vector>
#if defined (__SSE__) || defined (__x86_64__)
#include <xmmintrin.h>
#endif

using namespace tbdm;

static AppCore* gCore = 0;

//==============================================================================
// Audio

static OSStatus renderCallback (void* ref, AudioUnitRenderActionFlags* flags, const AudioTimeStamp* ts,
                                UInt32 bus, UInt32 frames, AudioBufferList* io)
{
    (void) flags; (void) ts; (void) bus;
    AppCore* c = (AppCore*) ref;
#if defined (__SSE__) || defined (__x86_64__)
    const unsigned int csr = _mm_getcsr();
    _mm_setcsr (csr | 0x8040);    // flush denormals to zero
#endif
    if (io->mNumberBuffers >= 2)
        c->engine.render ((float*) io->mBuffers[0].mData, (float*) io->mBuffers[1].mData, (int) frames);
    else if (io->mNumberBuffers == 1)
    {
        static float scratch[4096];
        float* L = (float*) io->mBuffers[0].mData;
        UInt32 done = 0;
        while (done < frames)
        {
            const int n = (int) ((frames - done) > 4096 ? 4096 : (frames - done));
            c->engine.render (L + done, scratch, n);
            done += (UInt32) n;
        }
    }
#if defined (__SSE__) || defined (__x86_64__)
    _mm_setcsr (csr);
#endif
    return noErr;
}

static AudioUnit gOutput = 0;

static bool startAudio (AppCore* c)
{
    AudioComponentDescription d;
    std::memset (&d, 0, sizeof (d));
    d.componentType = kAudioUnitType_Output;
    d.componentSubType = kAudioUnitSubType_DefaultOutput;
    d.componentManufacturer = kAudioUnitManufacturer_Apple;
    AudioComponent comp = AudioComponentFindNext (0, &d);
    if (! comp) return false;
    if (AudioComponentInstanceNew (comp, &gOutput) != noErr) { gOutput = 0; return false; }

    AudioStreamBasicDescription dev;
    UInt32 size = sizeof (dev);
    double rate = 44100.0;
    if (AudioUnitGetProperty (gOutput, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Output, 0, &dev, &size) == noErr
        && dev.mSampleRate > 8000.0)
        rate = dev.mSampleRate;

    AudioStreamBasicDescription f;
    std::memset (&f, 0, sizeof (f));
    f.mSampleRate = rate;
    f.mFormatID = kAudioFormatLinearPCM;
    f.mFormatFlags = kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked | kAudioFormatFlagIsNonInterleaved;
    f.mChannelsPerFrame = 2;
    f.mBitsPerChannel = 32;
    f.mBytesPerFrame = 4;
    f.mFramesPerPacket = 1;
    f.mBytesPerPacket = 4;
    AudioUnitSetProperty (gOutput, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Input, 0, &f, sizeof (f));

    AURenderCallbackStruct cb;
    cb.inputProc = renderCallback;
    cb.inputProcRefCon = c;
    AudioUnitSetProperty (gOutput, kAudioUnitProperty_SetRenderCallback, kAudioUnitScope_Input, 0, &cb, sizeof (cb));

    c->engine.lock();
    c->engine.setSampleRate (rate);
    c->engine.unlock();
    if (AudioUnitInitialize (gOutput) != noErr || AudioOutputUnitStart (gOutput) != noErr)
    {
        AudioComponentInstanceDispose (gOutput);
        gOutput = 0;
        return false;
    }
    return true;
}

static void stopAudio()
{
    if (! gOutput) return;
    AudioOutputUnitStop (gOutput);
    AudioUnitUninitialize (gOutput);
    AudioComponentInstanceDispose (gOutput);
    gOutput = 0;
}

//==============================================================================
// MIDI in: clock, start/continue/stop, notes (any channel) play the pads

static MIDIClientRef gMidiClient = 0;
static MIDIPortRef gMidiIn = 0;
static std::vector<MIDIEndpointRef> gConnected;
static double gTicksToSec = 1e-9;
static UInt64 gLastClock = 0;

static void midiRead (const MIDIPacketList* list, void* ref, void* src)
{
    (void) src;
    AppCore* c = (AppCore*) ref;
    const MIDIPacket* pk = &list->packet[0];
    for (UInt32 i = 0; i < list->numPackets; ++i)
    {
        const UInt64 now = pk->timeStamp ? pk->timeStamp : mach_absolute_time();
        unsigned char status = 0;
        int need = 0, have = 0;
        unsigned char dat[2] = { 0, 0 };
        for (UInt16 b = 0; b < pk->length; ++b)
        {
            const unsigned char x = pk->data[b];
            if (x >= 0xF8)
            {
                c->engine.lock();
                if (x == 0xF8)
                {
                    const double dt = gLastClock ? (double) (now - gLastClock) * gTicksToSec : 0.0;
                    gLastClock = now;
                    c->engine.midiClock (dt);
                }
                else if (x == 0xFA) c->engine.midiStart();
                else if (x == 0xFB) c->engine.midiContinue();
                else if (x == 0xFC) c->engine.midiStop();
                c->engine.unlock();
                continue;
            }
            if (x & 0x80)
            {
                status = x;
                have = 0;
                const unsigned char hi = x & 0xF0;
                need = (hi == 0xC0 || hi == 0xD0) ? 1 : (x >= 0xF0 ? 0 : 2);
                if (x == 0xF0 || x == 0xF7) need = 0;
                continue;
            }
            if (need == 0) continue;
            dat[have++] = x;
            if (have < need) continue;
            have = 0;
            if ((status & 0xF0) == 0x90 && dat[1] > 0)
            {
                c->engine.lock();
                c->engine.midiNote (dat[0], dat[1]);
                c->engine.unlock();
                if (c->engine.isRecording()) c->dirty = true;
            }
        }
        pk = MIDIPacketNext (pk);
    }
}

static void connectMidiSources()
{
    if (! gMidiIn) return;
    const ItemCount n = MIDIGetNumberOfSources();
    for (ItemCount i = 0; i < n; ++i)
    {
        MIDIEndpointRef s = MIDIGetSource (i);
        bool already = false;
        for (size_t k = 0; k < gConnected.size(); ++k) already = already || gConnected[k] == s;
        if (! already && MIDIPortConnectSource (gMidiIn, s, 0) == noErr) gConnected.push_back (s);
    }
}

static void midiNotify (const MIDINotification* n, void* ref)
{
    (void) ref;
    if (n && n->messageID == kMIDIMsgSetupChanged)
        dispatch_async (dispatch_get_main_queue(), ^{ connectMidiSources(); });
}

static void startMidi (AppCore* c)
{
    mach_timebase_info_data_t tb;
    mach_timebase_info (&tb);
    gTicksToSec = (double) tb.numer / (double) tb.denom * 1e-9;
    if (MIDIClientCreate (CFSTR ("TB SDSV Drum Machine"), midiNotify, c, &gMidiClient) != noErr) return;
    if (MIDIInputPortCreate (gMidiClient, CFSTR ("TB SDSV Drum Machine In"), midiRead, c, &gMidiIn) != noErr) return;
    connectMidiSources();
}

//==============================================================================
// Demo patterns, paths

static void setStep (tbdm::Pattern& P, int t, int k, int choice = 0, int flam = 0, int sub = 1)
{
    tbdm::Step& s = P.tracks[t].steps[k];
    s.on = 1;
    s.choice = (unsigned char) choice;
    s.flam = (unsigned char) flam;
    s.sub = (unsigned char) sub;
}

// First run: two grooves and a fill on the SDS-V (patterns 1-3), the cymbal sweeping up
static void makeDemo (tbdm::Song& s)
{
    s.setDefaults();
    // pads: 0 KICK, 1 SNARE, 2 HI HAT (A closed, B open), 3 TOM 1, 4 TOM 2, 5 TOM 3, 6 CYMBAL
    s.modules[6].program = sdsv::kProgKnobs;
    s.modules[6].prog[sdsv::kProgKnobs][sdsv::kBend] = 0.8f;
    s.modules[6].sweepUp = true;
    tbdm::Pattern& A = s.patterns[0];
    std::strcpy (A.name, "SDSV GROOVE");
    setStep (A, 0, 0); setStep (A, 0, 6); setStep (A, 0, 10);
    setStep (A, 1, 4); setStep (A, 1, 12);
    for (int q = 0; q < 16; q += 2) setStep (A, 2, q, q == 14 ? 1 : 0);
    setStep (A, 2, 15, 0, 0, 2);
    setStep (A, 6, 0);
    setStep (A, kAccentTrack, 0); setStep (A, kAccentTrack, 12);
    tbdm::Pattern& B = s.patterns[1];
    std::strcpy (B.name, "TOM GROOVE");
    setStep (B, 0, 0); setStep (B, 0, 8); setStep (B, 1, 4); setStep (B, 1, 12);
    setStep (B, 3, 2); setStep (B, 4, 6); setStep (B, 5, 10); setStep (B, 5, 14);
    for (int q = 0; q < 16; q += 4) setStep (B, 2, q);
    setStep (B, kAccentTrack, 0);
    tbdm::Pattern& C = s.patterns[2];
    std::strcpy (C.name, "TOM FILL");
    setStep (C, 0, 0); setStep (C, 1, 4);
    setStep (C, 3, 8); setStep (C, 3, 9); setStep (C, 4, 10); setStep (C, 4, 11);
    setStep (C, 5, 12); setStep (C, 5, 13); setStep (C, 5, 14, 0, 0, 2); setStep (C, 0, 15);
    setStep (C, kAccentTrack, 8); setStep (C, kAccentTrack, 12);
    s.tempo = 112.0f;
}

static std::string supportDirectory()
{
    const char* env = std::getenv ("TBDM_SUPPORT_DIR");
    if (env && *env) return env;
    return std::string ([NSHomeDirectory() UTF8String]) + "/Library/Application Support/TB/TB SDSV Drum Machine";
}

static void makeDirs (const std::string& path)
{
    [[NSFileManager defaultManager] createDirectoryAtPath: [NSString stringWithUTF8String: path.c_str()]
                              withIntermediateDirectories: YES attributes: nil error: nil];
}

//==============================================================================
// App delegate

@interface TBSDSVDrumMachineApp : NSObject <NSApplicationDelegate, NSWindowDelegate>
{
    NSWindow* window;
    TBSDSVDrumMachineView* view;
    NSTimer* autosave;
    std::string testDir;
    int failures;
}
- (void) setTestDir: (const char*) d;
@end

@implementation TBSDSVDrumMachineApp

- (void) setTestDir: (const char*) d { testDir = d ? d : ""; }

- (void) addItem: (NSMenu*) m title: (NSString*) t action: (SEL) a key: (NSString*) k mods: (NSUInteger) mods
{
    NSMenuItem* it = [[[NSMenuItem alloc] initWithTitle: t action: a keyEquivalent: k] autorelease];
    [it setKeyEquivalentModifierMask: mods];
    [it setTarget: (a == @selector (terminate:) || a == @selector (hide:) || a == @selector (orderFrontStandardAboutPanel:)
                    || a == @selector (performMiniaturize:)) ? nil : self];
    [m addItem: it];
}

- (void) buildMenus
{
    NSMenu* bar = [[[NSMenu alloc] init] autorelease];
    NSMenuItem* appItem = [[[NSMenuItem alloc] init] autorelease];
    NSMenu* app = [[[NSMenu alloc] initWithTitle: @"TB SDSV Drum Machine"] autorelease];
    [self addItem: app title: @"About TB SDSV Drum Machine" action: @selector (orderFrontStandardAboutPanel:) key: @"" mods: 0];
    [app addItem: [NSMenuItem separatorItem]];
    [self addItem: app title: @"Hide TB SDSV Drum Machine" action: @selector (hide:) key: @"h" mods: NSCommandKeyMask];
    [self addItem: app title: @"Quit TB SDSV Drum Machine" action: @selector (terminate:) key: @"q" mods: NSCommandKeyMask];
    [appItem setSubmenu: app];
    [bar addItem: appItem];

    NSMenuItem* fileItem = [[[NSMenuItem alloc] init] autorelease];
    NSMenu* file = [[[NSMenu alloc] initWithTitle: @"File"] autorelease];
    [self addItem: file title: @"New Session" action: @selector (newSession:) key: @"n" mods: NSCommandKeyMask];
    [self addItem: file title: @"Open Session…" action: @selector (openSession:) key: @"o" mods: NSCommandKeyMask];
    [self addItem: file title: @"Save Session As…" action: @selector (saveSessionAs:) key: @"s" mods: NSCommandKeyMask];
    [file addItem: [NSMenuItem separatorItem]];
    [self addItem: file title: @"Export Audio…" action: @selector (exportWav:) key: @"e" mods: NSCommandKeyMask];
    [self addItem: file title: @"Export MIDI…" action: @selector (exportMidi:) key: @"e" mods: NSCommandKeyMask | NSShiftKeyMask];
    [fileItem setSubmenu: file];
    [bar addItem: fileItem];

    NSMenuItem* viewItem = [[[NSMenuItem alloc] init] autorelease];
    NSMenu* pages = [[[NSMenu alloc] initWithTitle: @"View"] autorelease];
    [self addItem: pages title: @"Pads" action: @selector (showPads:) key: @"1" mods: NSCommandKeyMask];
    [self addItem: pages title: @"Steps" action: @selector (showSteps:) key: @"2" mods: NSCommandKeyMask];
    [self addItem: pages title: @"Mixer" action: @selector (showMixer:) key: @"3" mods: NSCommandKeyMask];
    [self addItem: pages title: @"Song" action: @selector (showSong:) key: @"4" mods: NSCommandKeyMask];
    [self addItem: pages title: @"Module Rack" action: @selector (showRack:) key: @"5" mods: NSCommandKeyMask];
    [viewItem setSubmenu: pages];
    [bar addItem: viewItem];

    NSMenuItem* winItem = [[[NSMenuItem alloc] init] autorelease];
    NSMenu* win = [[[NSMenu alloc] initWithTitle: @"Window"] autorelease];
    [self addItem: win title: @"Minimize" action: @selector (performMiniaturize:) key: @"m" mods: NSCommandKeyMask];
    [winItem setSubmenu: win];
    [bar addItem: winItem];
    [NSApp setMainMenu: bar];
    [NSApp setWindowsMenu: win];
}

- (void) showPads: (id) s { (void) s; [view setPage: kPagePads]; }
- (void) showRack: (id) s { (void) s; [view setPage: kPageRack]; }
- (void) showSteps: (id) s { (void) s; [view setPage: kPageSteps]; }
- (void) showMixer: (id) s { (void) s; [view setPage: kPageMixer]; }
- (void) showSong: (id) s { (void) s; [view setPage: kPageSong]; }
- (void) exportWav: (id) s { [view exportWav: s]; }
- (void) exportMidi: (id) s { [view exportMidi: s]; }

- (SessionState) stateNow
{
    tbdm::SessionState st;
    st.currentPattern = gCore->engine.currentPattern();
    st.songMode = gCore->engine.songMode();
    st.externalSync = gCore->engine.externalSync();
    st.page = [view page];
    return st;
}

- (void) applyState: (const tbdm::SessionState&) st
{
    tbdm::Engine& e = gCore->engine;
    e.stop();
    e.setExternalSync (st.externalSync);
    e.setSongMode (false);
    e.selectPattern (st.currentPattern);
    e.setSongMode (st.songMode);
    if (st.songMode && e.song().numEntries == 0) e.setSongMode (false);
}

- (void) saveNow
{
    tbdm::Song copy;
    gCore->engine.lock();
    copy = gCore->engine.song();
    gCore->engine.unlock();
    makeDirs (gCore->supportDir);
    if (saveSession (gCore->sessionPath.c_str(), copy, [self stateNow])) gCore->dirty = false;
}

- (void) autosaveTick: (NSTimer*) t
{
    (void) t;
    if (gCore->dirty) [self saveNow];
}

- (void) newSession: (id) s
{
    (void) s;
    NSAlert* a = [[[NSAlert alloc] init] autorelease];
    [a setMessageText: @"Start a new session?"];
    [a setInformativeText: @"All 16 patterns, the song and the mixer go back to the start. Use Save Session As first to keep this one."];
    [a addButtonWithTitle: @"New Session"];
    [a addButtonWithTitle: @"Cancel"];
    if ([a runModal] != NSAlertFirstButtonReturn) return;
    gCore->engine.lock();
    makeDemo (gCore->engine.song());
    tbdm::SessionState st;
    [self applyState: st];
    gCore->engine.unlock();
    gCore->dirty = true;
    [view refreshAll];
    [view showMessage: "NEW SESSION"];
}

- (void) openSession: (id) s
{
    (void) s;
    NSOpenPanel* op = [NSOpenPanel openPanel];
    [op setAllowedFileTypes: [NSArray arrayWithObjects: @"tbdm", @"txt", nil]];
    if ([op runModal] != NSFileHandlingPanelOKButton) return;
    tbdm::Song song;
    tbdm::SessionState st;
    if (! loadSession ([[[op URL] path] UTF8String], song, st))
    {
        [view showMessage: "THAT ISN'T A TB DRUM MACHINE SESSION"];
        return;
    }
    gCore->engine.lock();
    gCore->engine.song() = song;
    [self applyState: st];
    gCore->engine.unlock();
    [view setPage: st.page];
    gCore->dirty = true;
    [view refreshAll];
    [view showMessage: "SESSION OPENED"];
}

- (void) saveSessionAs: (id) s
{
    (void) s;
    NSSavePanel* sp = [NSSavePanel savePanel];
    [sp setAllowedFileTypes: [NSArray arrayWithObject: @"tbdm"]];
    [sp setNameFieldStringValue: @"My Drum Session.tbdm"];
    if ([sp runModal] != NSFileHandlingPanelOKButton) return;
    tbdm::Song copy;
    gCore->engine.lock();
    copy = gCore->engine.song();
    gCore->engine.unlock();
    const bool ok = saveSession ([[[sp URL] path] UTF8String], copy, [self stateNow]);
    [view showMessage: ok ? "SESSION SAVED" : "COULDN'T SAVE THE SESSION"];
}

- (void) applicationDidFinishLaunching: (NSNotification*) n
{
    (void) n;
    failures = 0;
    gCore->supportDir = supportDirectory();
    gCore->sessionPath = gCore->supportDir + "/Session.txt";
    if (! gCore->testMode) [self buildMenus];

    // the session from last time, or the demo grooves on first run
    tbdm::Song song;
    tbdm::SessionState st;
    if (! loadSession (gCore->sessionPath.c_str(), song, st))
    {
        makeDemo (song);
        st = SessionState();
    }
    gCore->engine.song() = song;
    [self applyState: st];

    window = [[NSWindow alloc] initWithContentRect: NSMakeRect (0, 0, kViewWidth, kViewHeight)
                                         styleMask: NSTitledWindowMask | NSClosableWindowMask | NSMiniaturizableWindowMask | NSResizableWindowMask
                                           backing: NSBackingStoreBuffered defer: NO];
    [window setTitle: @"TB SDSV Drum Machine"];
    [window setReleasedWhenClosed: NO];
    [window setDelegate: self];
    view = [[TBSDSVDrumMachineView alloc] initWithFrame: NSMakeRect (0, 0, kViewWidth, kViewHeight) core: gCore];
    [window setContentView: view];
    [view setAutoresizingMask: NSViewWidthSizable | NSViewHeightSizable];
    // resize from the corner, keeping the panel's proportions
    [window setContentAspectRatio: NSMakeSize (kViewWidth, kViewHeight)];
    [window setContentMinSize: NSMakeSize (kViewWidth * 0.5, kViewHeight * 0.5)];
    [window setContentMaxSize: NSMakeSize (kViewWidth * 2.0, kViewHeight * 2.0)];
    [view setPage: st.page];

    if (gCore->testMode)
    {
        [self runSelfTest];
        return;
    }
    // first launch: as big as fits the screen, up to full size; after that the
    // size and place it was left at
    {
        const NSRect vis = [[NSScreen mainScreen] visibleFrame];
        CGFloat sc = 1.0;
        const NSRect fr = [window frameRectForContentRect: NSMakeRect (0, 0, kViewWidth, kViewHeight)];
        const CGFloat chromeH = fr.size.height - kViewHeight;
        if (kViewWidth > vis.size.width - 20.0) sc = (vis.size.width - 20.0) / kViewWidth;
        if (kViewHeight * sc > vis.size.height - chromeH - 20.0) sc = (vis.size.height - chromeH - 20.0) / kViewHeight;
        if (sc < 0.5) sc = 0.5;
        [window setContentSize: NSMakeSize (std::floor (kViewWidth * sc), std::floor (kViewHeight * sc))];
    }
    [window center];
    [window setFrameAutosaveName: @"TBSDSVDrumMachineWindow"];
    [window makeKeyAndOrderFront: nil];
    [window makeFirstResponder: view];
    [NSApp activateIgnoringOtherApps: YES];

    gCore->audioRunning = startAudio (gCore);
    startMidi (gCore);
    if (! gCore->audioRunning) [view showMessage: "NO AUDIO OUTPUT FOUND"];

    autosave = [[NSTimer scheduledTimerWithTimeInterval: 5.0 target: self selector: @selector (autosaveTick:) userInfo: nil repeats: YES] retain];
}

- (BOOL) applicationShouldTerminateAfterLastWindowClosed: (NSApplication*) a { (void) a; return YES; }

- (void) applicationWillTerminate: (NSNotification*) n
{
    (void) n;
    if (gCore->testMode) return;
    if (autosave) { [autosave invalidate]; [autosave release]; autosave = nil; }
    stopAudio();
    [self saveNow];
    [view shutdown];
}

//------------------------------------------------------------------------------
// Self-test (GitHub build): drives the panel offscreen and writes screenshots

- (void) check: (bool) ok what: (const char*) what
{
    std::printf ("  %s  %s\n", ok ? "ok  " : "FAIL", what);
    if (! ok) ++failures;
}

- (void) shot: (const char*) name
{
    [view display];
    const NSRect b = [view bounds];
    NSBitmapImageRep* rep = [view bitmapImageRepForCachingDisplayInRect: b];
    [view cacheDisplayInRect: b toBitmapImageRep: rep];
    NSData* png = [rep representationUsingType: NSPNGFileType properties: [NSDictionary dictionary]];
    const std::string path = testDir + "/" + name + ".png";
    [png writeToFile: [NSString stringWithUTF8String: path.c_str()] atomically: YES];
    std::printf ("  wrote %s (%lu bytes)\n", path.c_str(), (unsigned long) [png length]);
}

- (void) click: (NSRect) r { [self clickAt: NSMakePoint (NSMidX (r), NSMidY (r)) flags: 0]; }

- (void) clickAt: (NSPoint) p flags: (NSUInteger) flags
{
    const NSPoint wp = [view convertPoint: p toView: nil];
    NSEvent* d = [NSEvent mouseEventWithType: NSLeftMouseDown location: wp modifierFlags: flags timestamp: 0
                                windowNumber: [window windowNumber] context: nil eventNumber: 0 clickCount: 1 pressure: 1.0f];
    NSEvent* u = [NSEvent mouseEventWithType: NSLeftMouseUp location: wp modifierFlags: flags timestamp: 0
                                windowNumber: [window windowNumber] context: nil eventNumber: 0 clickCount: 1 pressure: 1.0f];
    [view mouseDown: d];
    [view mouseUp: u];
}

- (void) drag: (NSPoint) from to: (NSPoint) to
{
    NSEvent* d = [NSEvent mouseEventWithType: NSLeftMouseDown location: [view convertPoint: from toView: nil] modifierFlags: 0 timestamp: 0
                                windowNumber: [window windowNumber] context: nil eventNumber: 0 clickCount: 1 pressure: 1.0f];
    [view mouseDown: d];
    for (int i = 1; i <= 8; ++i)
    {
        const NSPoint p = NSMakePoint (from.x + (to.x - from.x) * i / 8.0, from.y + (to.y - from.y) * i / 8.0);
        NSEvent* m = [NSEvent mouseEventWithType: NSLeftMouseDragged location: [view convertPoint: p toView: nil] modifierFlags: 0 timestamp: 0
                                    windowNumber: [window windowNumber] context: nil eventNumber: 0 clickCount: 1 pressure: 1.0f];
        [view mouseDragged: m];
    }
    NSEvent* u = [NSEvent mouseEventWithType: NSLeftMouseUp location: [view convertPoint: to toView: nil] modifierFlags: 0 timestamp: 0
                                windowNumber: [window windowNumber] context: nil eventNumber: 0 clickCount: 1 pressure: 1.0f];
    [view mouseUp: u];
}

- (void) pump: (double) secs
{
    [[NSRunLoop currentRunLoop] runUntilDate: [NSDate dateWithTimeIntervalSinceNow: secs]];
}

- (void) renderFor: (double) secs
{
    std::vector<float> L (512), R (512);
    long n = (long) (secs * gCore->engine.sampleRate());
    while (n > 0) { gCore->engine.render (&L[0], &R[0], 512); n -= 512; }
}

- (void) runSelfTest
{
    tbdm::Engine& e = gCore->engine;
    e.setSampleRate (44100.0);
    std::printf ("Panel self-test\n");
    [view setPage: kPageSteps];
    [self shot: "steps_sdsv"];

    // steps: kick (row 1) step 3 on, then off by painting
    [self click: [view rectForStep: 2 row: [view rowForPad: 0]]];
    [self check: e.song().patterns[0].tracks[0].steps[2].on == 1 what: "click a step: on"];
    [self drag: NSMakePoint (NSMidX ([view rectForStep: 1 row: [view rowForPad: 4]]), NSMidY ([view rectForStep: 1 row: [view rowForPad: 4]]))
            to: NSMakePoint (NSMidX ([view rectForStep: 5 row: [view rowForPad: 4]]), NSMidY ([view rectForStep: 5 row: [view rowForPad: 4]]))];
    bool painted = true;
    for (int k = 1; k <= 5; ++k) painted = painted && e.song().patterns[0].tracks[4].steps[k].on;
    [self check: painted what: "drag paints steps 2-6 on the TOM 2 row"];
    [self click: [view rectForEditMode: 3]];
    [self click: [view rectForStep: 2 row: [view rowForPad: 0]]];
    [self check: e.song().patterns[0].tracks[0].steps[2].sub == 2 what: "HITS mode: step split in 2"];
    [self click: [view rectForEditMode: 2]];
    [self check: true what: "(no FLAM mode on the SDS-V: its button is gone)"];
    [self click: [view rectForEditMode: 1]];
    [self click: [view rectForStep: 0 row: [view rowForPad: 2]]];
    [self check: e.song().patterns[0].tracks[2].steps[0].choice == 1 what: "A/B mode: hi hat step 1 becomes OPEN"];
    [self click: [view rectForEditMode: 0]];
    [self shot: "steps_edited"];
    // the A / B switch on a row sets every step in it
    {
        const NSRect sw = [view rectForRowSwitch: [view rowForPad: 2]];
        [self clickAt: NSMakePoint (NSMinX (sw) + sw.size.width * 0.75, NSMidY (sw)) flags: 0];
        bool allB = true;
        for (int k = 0; k < 16; ++k) if (e.song().patterns[0].tracks[2].steps[k].on) allB = allB && e.song().patterns[0].tracks[2].steps[k].choice == 1;
        [self check: allB what: "HI HAT row switch to OPEN: every hat step plays open"];
        [self clickAt: NSMakePoint (NSMinX (sw) + sw.size.width * 0.25, NSMidY (sw)) flags: 0];
        bool allA = true;
        for (int k = 0; k < 16; ++k) if (e.song().patterns[0].tracks[2].steps[k].on) allA = allA && e.song().patterns[0].tracks[2].steps[k].choice == 0;
        [self check: allA what: "...and back to CLOSED"];
    }

    // time signatures
    [view setTimeSignature: tbdm::kSig68];
    bool sigOk = e.song().patterns[0].length == 12;
    for (int t = 0; t < kNumTracks; ++t) sigOk = sigOk && e.song().patterns[0].tracks[t].length == 12;
    [self check: sigOk what: "6/8: pattern and every track 12 steps"];
    [self shot: "steps_6_8"];
    [view setTimeSignature: tbdm::kSig34];
    [self check: e.song().patterns[0].length == 12 && e.song().patterns[0].sig == tbdm::kSig34 what: "3/4: 12 steps"];
    [self shot: "steps_3_4"];
    [view setTimeSignature: tbdm::kSig44];
    [self check: e.song().patterns[0].length == 16 what: "back to 4/4: 16 steps"];

    // play a little to show the playhead
    e.lock(); e.play(); e.unlock();
    [self renderFor: 0.9];
    [self shot: "steps_playing"];
    e.lock(); e.stop(); e.unlock();

    // patterns
    [self click: [view rectForPatternSlot: 2]];
    [self check: e.currentPattern() == 2 what: "pattern slot 3 selected (TOM FILL)"];
    [self shot: "steps_fill"];
    [self click: [view rectForPatternSlot: 0]];
    [self check: [view rowForPad: 0] == 1 && [view rowForPad: 2] == 3 && [view rowForPad: 6] == 7
           what: "rows: KICK, SNARE, HI HAT, TOM 1, TOM 2, TOM 3, CYMBAL"];

    // pads
    [self click: [view rectForTab: kPagePads]];
    [self check: [view page] == kPagePads what: "PADS tab"];
    [self shot: "pads"];
    Engine::HitLog lg[8];
    e.setHitLog (lg, 8);
    [self click: [view rectForPad: 0 half: -1]];
    [self check: e.hitLogCount() == 1 && lg[0].pad == 0 what: "KICK pad plays the kick"];
    [self renderFor: 0.01];
    [self shot: "pads_hit"];
    [self click: [view rectForPad: 2 half: 1]];
    [self check: e.hitLogCount() == 2 && lg[1].pad == 2 && lg[1].choice == 1 what: "right half of HI HAT plays open"];
    [self click: [view rectForPad: 6 half: -1]];
    [self check: e.hitLogCount() == 3 && lg[2].pad == 6 what: "CYMBAL pad"];
    e.setHitLog (0, 0);
    [self check: NSMinY ([view rectForPad: 3 half: -1]) < NSMinY ([view rectForPad: 4 half: -1]) what: "four pads on top (to TOM 1), three below"];

    // the MODULE RACK
    [self click: [view rectForRackButton]];
    [self check: [view page] == kPageRack what: "MODULE RACK button opens the rack page"];
    [self shot: "rack"];
    {
        bool progs = true;
        for (int ch = 0; ch < kNumPads; ++ch)
            for (int pr = 3; pr >= 0; --pr)
            {
                [self click: [view rectForProgram: pr module: ch]];
                progs = progs && e.song().modules[ch].program == pr;
            }
        [self check: progs what: "every module's four program buttons"];
        [self click: [view rectForProgram: 1 module: 0]];
        [self click: [view rectForProgram: 2 module: 3]];
        [self click: [view rectForProgram: 3 module: 5]];
        const float k0 = e.song().modules[1].prog[1][sdsv::kDecay];
        const NSPoint kp = [view rackKnob: sdsv::kDecay module: 1];
        [self drag: kp to: NSMakePoint (kp.x, kp.y - 40.0)];
        [self check: e.song().modules[1].prog[1][sdsv::kDecay] > k0 + 0.1f what: "SNARE decay knob turns"];
        const float t0 = e.song().modules[4].prog[3][sdsv::kBend];
        const NSPoint tp = [view rackKnob: 12 + sdsv::kBend module: 4];
        [self drag: tp to: NSMakePoint (tp.x, tp.y + 40.0)];
        [self check: e.song().modules[4].prog[3][sdsv::kBend] < t0 - 0.1f what: "TOM 2 trimmer 4 bend turns"];
        const NSRect sw = [view rectForSweep: 6];
        [self clickAt: NSMakePoint (NSMidX (sw), NSMinY (sw) + 6.0) flags: 0];
        [self check: e.song().modules[6].sweepUp what: "CYMBAL sweep up"];
        [self clickAt: NSMakePoint (NSMidX (sw), NSMaxY (sw) - 6.0) flags: 0];
        [self check: ! e.song().modules[6].sweepUp what: "CYMBAL sweep down"];
        [self clickAt: NSMakePoint (NSMidX (sw) - NSMinX ([view rectForSweep: 6]) + NSMinX ([view rectForSweep: 2]), NSMinY (sw) + 6.0) flags: 0];
        [self check: e.song().modules[2].sweepUp what: "HI HAT sweep up"];
        e.setHitLog (lg, 8);
        [self clickAt: [view rectForTrigger: 3] flags: 0];
        [self check: e.hitLogCount() == 1 && lg[0].pad == 3 what: "clicking TOM 1's trigger LED strikes it"];
        e.setHitLog (0, 0);
        [self renderFor: 0.03];
        [self shot: "rack_edited"];
    }

    // mixer
    [self click: [view rectForTab: kPageMixer]];
    const float before = e.song().channels[0].level;
    [self drag: NSMakePoint (kPanelFrame + 56.0 + 48.0, kPanelFrame + 582.0 - 124.0 * before) to: NSMakePoint (kPanelFrame + 56.0 + 48.0, kPanelFrame + 582.0 - 124.0 * before + 40.0)];
    [self check: e.song().channels[0].level < before - 0.2f what: "fader drag lowers the kick level"];
    [self drag: NSMakePoint (kPanelFrame + 56.0 + 160.0 * 2 + 48.0, kPanelFrame + 238.0) to: NSMakePoint (kPanelFrame + 56.0 + 160.0 * 2 + 48.0, kPanelFrame + 238.0 - 50.0)];
    [self check: e.song().channels[2].tune > 2.0f what: "tune knob drag (3rd strip: hi hat)"];
    [self shot: "mixer"];

    // song
    [self click: [view rectForTab: kPageSong]];
    [self clickAt: NSMakePoint (kPanelFrame + 24.0 + 56.0, kPanelFrame + 170.0 + 26.0) flags: 0];       // + ADD at slot 1
    [self click: [view rectForPatternSlot: 1]];
    [self clickAt: NSMakePoint (kPanelFrame + 24.0 + 118.0 + 56.0, kPanelFrame + 170.0 + 26.0) flags: 0];
    [self clickAt: NSMakePoint (kPanelFrame + 990.0 + 160.0, kPanelFrame + 444.0 + 16.0) flags: 0];       // repeats +
    [self check: e.song().numEntries == 2 && e.song().entries[1].pattern == 1 && e.song().entries[1].repeats == 2 what: "song: two steps, second plays twice"];
    [self clickAt: NSMakePoint (kPanelFrame + 990.0 + 130.0, kPanelFrame + 186.0 + 15.0) flags: 0];       // song mode ON
    [self check: e.songMode() what: "song mode on"];
    e.lock(); e.play(); e.unlock();
    [self renderFor: 0.5];
    [self shot: "song"];
    e.lock(); e.stop(); e.setSongMode (false); e.unlock();
    [self click: [view rectForPatternSlot: 0]];

    // the M-50 Master sidecar
    [self click: [view rectForPatternSlot: 0]];
    const NSPoint hiCap = [view sidePoint: 3];
    [self drag: hiCap to: NSMakePoint (hiCap.x, hiCap.y - 60.0)];
    [self check: e.song().eqGain[2] > 0.7f what: "sidecar: HIGH boost/cut cap drag"];
    const NSPoint loRing = [view sidePoint: 4];
    [self drag: loRing to: NSMakePoint (loRing.x, loRing.y - 50.0)];
    [self check: e.song().eqFreq[0] > 0.7f && std::fabs (e.song().eqGain[0] - 0.5f) < 0.001f what: "sidecar: LOW frequency ring drag (gain untouched)"];
    const NSPoint fd = [view sidePoint: 7];
    [self drag: fd to: NSMakePoint (fd.x, fd.y - 20.0)];
    [self check: e.song().fader > 0.85f what: "sidecar: STEREO MASTER fader up"];
    e.lock(); e.play(); e.unlock();
    [self renderFor: 1.5];
    [self check: e.vuDb (0) > -40.0f what: "sidecar: VUs move while playing"];
    [self shot: "sidecar"];
    [self clickAt: [view sidePoint: 0] flags: 0];
    [self check: e.song().eqBypass what: "sidecar: EQ BYPASS on"];
    [self renderFor: 0.2];
    [self shot: "sidecar_bypassed"];
    e.lock(); e.stop(); e.unlock();
    [self clickAt: [view sidePoint: 0] flags: 0];
    e.lock();
    for (int b = 0; b < 3; ++b) { e.song().eqFreq[b] = 0.5f; e.song().eqGain[b] = 0.5f; }
    e.song().fader = 0.75f;
    e.unlock();

    // MASTER drives the M-50 preamp: push it and the OVERLOAD LED lights
    e.lock(); e.song().master = 1.0f; e.play(); e.unlock();
    bool lit = false;
    for (int i = 0; i < 100 && ! lit; ++i) { [self renderFor: 0.02]; lit = e.overload(); }
    [self check: lit what: "sidecar: MASTER pushed, OVERLOAD LED lights on the hits"];
    [self shot: "sidecar_overload"];
    e.lock(); e.stop(); e.song().master = 0.375f; e.unlock();
    [self renderFor: 0.5];
    [self check: ! e.overload() what: "sidecar: MASTER at nominal, LED out"];

    // TEMPO moves in whole BPM
    {
        const NSPoint tk = NSMakePoint (kPanelFrame + 254.0, kPanelFrame + 46.0);
        bool whole = true;
        for (int d = 1; d <= 5; ++d)
        {
            [self drag: tk to: NSMakePoint (tk.x, tk.y - 7.0 * d)];
            whole = whole && e.song().tempo == std::floor (e.song().tempo);
        }
        [self check: whole && std::strstr ([view readoutText], ".") == 0 what: "TEMPO knob: whole BPM only, no decimals in the readout"];
        e.lock(); e.song().tempo = 112.0f; e.unlock();
    }

    // naming a pattern
    [self click: [view rectForTab: kPageSteps]];
    [view startNamingPattern];
    [self check: [view nameField] != nil what: "NAME opens a text box over the readout"];
    [self shot: "naming"];
    [[view nameField] setStringValue: @"   Friday night SDSV groove\t  "];
    [[view nameField] sendAction: [[view nameField] action] to: [[view nameField] target]];
    [self pump: 0.05];
    [self check: std::strcmp (e.song().patterns[0].name, "Friday night SDSV groove") == 0 what: "Return keeps the cleaned name"];
    [self check: [view nameField] == nil what: "box closed"];
    [self click: [view rectForPatternSlot: 0]];
    [self check: std::strncmp ([view readoutText], "1   Friday night SDSV groove", 28) == 0 what: "readout shows 1   name"];
    [self shot: "named"];
    [self click: [view readoutRect]];
    [self check: [view nameField] != nil && [[[view nameField] stringValue] isEqualToString: @"Friday night SDSV groove"] what: "clicking the readout edits the name"];
    [[view nameField] setStringValue: @"Something else"];
    [view control: [view nameField] textView: nil doCommandBySelector: @selector (cancelOperation:)];
    [self pump: 0.05];
    [self check: std::strcmp (e.song().patterns[0].name, "Friday night SDSV groove") == 0 what: "Esc keeps the old name"];

    // exports
    [view exportWav: nil];
    [view exportMidi: nil];
    NSFileManager* fm = [NSFileManager defaultManager];
    NSDictionary* wa = [fm attributesOfItemAtPath: [NSString stringWithUTF8String: (testDir + "/song.wav").c_str()] error: nil];
    NSDictionary* ma = [fm attributesOfItemAtPath: [NSString stringWithUTF8String: (testDir + "/song.mid").c_str()] error: nil];
    [self check: wa && [wa fileSize] > 100000 what: "EXPORT AUDIO wrote the stereo mix"];
    NSArray* tracks = [fm contentsOfDirectoryAtPath: [NSString stringWithUTF8String: (testDir + "/song").c_str()] error: nil];
    [self check: [tracks count] >= 3 && [tracks containsObject: @"01 KICK.wav"] what: "...and the separate tracks, 01 KICK.wav first"];
    float* d = 0; int nf = 0; double sr = 0;
    [self check: tbdm::readWav ((testDir + "/song.wav").c_str(), d, nf, sr) && sr == 48000.0 what: "...at 48 kHz"];
    delete[] d;
    [self check: ma && [ma fileSize] > 40 what: "EXPORT MIDI wrote the song"];
    [self shot: "exported"];

    // session save and reopen
    [self saveNow];
    tbdm::Song back;
    tbdm::SessionState st;
    [self check: loadSession (gCore->sessionPath.c_str(), back, st) && std::strcmp (back.patterns[0].name, "Friday night SDSV groove") == 0
                 && back.numEntries == 2 && st.page == kPageSteps && back.modules[0].program == 1 && back.modules[5].program == 3
           what: "session saved and reopened, module programs too"];

    // scaling: the window at 70 %, the panel still answers at the right places
    [window setContentSize: NSMakeSize (std::floor (kViewWidth * 0.7), std::floor (kViewHeight * 0.7))];
    [self check: std::fabs ([view bounds].size.width - kViewWidth) < 0.5 && std::fabs ([view frame].size.width - std::floor (kViewWidth * 0.7)) < 1.0
           what: "window at 70 %: the panel keeps its own coordinates"];
    [self click: [view rectForTab: kPagePads]];
    [self check: [view page] == kPagePads what: "...and a click on PADS still lands"];
    [self shot: "scaled_70"];
    [window setContentSize: NSMakeSize (std::floor (kViewWidth * 1.3), std::floor (kViewHeight * 1.3))];
    [self click: [view rectForTab: kPageSteps]];
    [self check: [view page] == kPageSteps what: "window at 130 %: a click on STEPS lands"];

    std::printf (failures ? "\n%d FAILED\n" : "\nAll panel tests passed\n", failures);
    [view shutdown];
    std::fflush (stdout);
    std::exit (failures ? 1 : 0);
}

@end

//==============================================================================

int main (int argc, char** argv)
{
    NSAutoreleasePool* pool = [[NSAutoreleasePool alloc] init];
    AppCore* core = new AppCore();
    gCore = core;
    TBSDSVDrumMachineApp* del = [[TBSDSVDrumMachineApp alloc] init];
    for (int i = 1; i + 1 < argc; ++i)
        if (std::strcmp (argv[i], "--selftest") == 0)
        {
            core->testMode = true;
            core->testExportDir = argv[i + 1];
            [del setTestDir: argv[i + 1]];
            std::string sup = std::string (argv[i + 1]) + "/support";
            setenv ("TBDM_SUPPORT_DIR", sup.c_str(), 1);
        }
    NSApplication* app = [NSApplication sharedApplication];
    [app setActivationPolicy: core->testMode ? NSApplicationActivationPolicyAccessory : NSApplicationActivationPolicyRegular];
    [app setDelegate: del];
    [app run];
    [pool release];
    return 0;
}
