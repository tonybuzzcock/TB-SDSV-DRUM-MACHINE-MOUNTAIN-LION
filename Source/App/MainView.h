// MainView.h: the TB SDSV Drum Machine panel (one window, drawn in code).

#import <Cocoa/Cocoa.h>

struct AppCore;

// The face, and the mahogany frame round it (the M-50 strip's look)
const CGFloat kPanelFrame = 24.0;
const CGFloat kFaceWidth = 1180.0;
const CGFloat kFaceHeight = 780.0;
const CGFloat kMainWidth = kFaceWidth + 2 * kPanelFrame;      // the drum machine in its frame
const CGFloat kSideFaceWidth = 216.0;                            // the M-50 Master sidecar's face
const CGFloat kSideX = kMainWidth;                               // where the sidecar's frame starts
const CGFloat kViewWidth = kMainWidth + kSideFaceWidth + 2 * kPanelFrame;
const CGFloat kViewHeight = kFaceHeight + 2 * kPanelFrame;

enum { kPagePads = 0, kPageSteps = 1, kPageMixer = 2, kPageSong = 3, kPageRack = 4 };

@interface TBSDSVDrumMachineView : NSView <NSTextFieldDelegate>
{
@public
    AppCore* core;
}
- (id) initWithFrame: (NSRect) frame core: (AppCore*) c;
- (void) shutdown;
- (void) setPage: (int) p;
- (int) page;
- (void) showMessage: (const char*) text;
- (void) togglePlay;
- (void) exportWav: (id) sender;
- (void) exportMidi: (id) sender;
- (void) startNamingPattern;
- (void) refreshAll;
// test hooks
- (NSRect) rectForStep: (int) k row: (int) row;
- (NSRect) rectForRowSwitch: (int) row;
- (NSRect) rectForPad: (int) pad half: (int) half;
- (NSRect) rectForTab: (int) i;
- (NSRect) rectForPatternSlot: (int) i;
- (NSRect) rectForRackButton;      // the MODULE RACK button (where TB Drum Machine's KIT menu was)
- (NSRect) rectForProgram: (int) p module: (int) ch;
- (NSRect) rectForSweep: (int) ch;
- (NSPoint) rackKnob: (int) j module: (int) ch;     // 0-5 front knobs, 6-11 trimmers 3, 12-17 trimmers 4
- (NSPoint) rectForTrigger: (int) ch;
- (NSRect) rectForPlay;
- (NSRect) rectForEditMode: (int) i;
- (NSRect) readoutRect;
- (int) rowForPad: (int) pad;
- (void) setTimeSignature: (int) sig;
- (NSPoint) sidePoint: (int) which;   // 0 EQ BYPASS, 1-3 gain caps LOW/MID/HIGH, 4-6 freq rings, 7 fader cap
- (NSTextField*) nameField;
- (const char*) readoutText;
@end
