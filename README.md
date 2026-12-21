# TB SDSV Drum Machine (Mountain Lion)

A stand-alone drum machine app for **Mac OS X 10.8.5 Mountain Lion** (64-bit Intel), playing the
seven **Simmons SDS-V** modules: **KICK, SNARE, HI HAT, TOM 1, TOM 2, TOM 3, CYMBAL**. It is the
TB Drum Machine (the DM2-style pages, the pattern keys, the M-50 Master sidecar, MIDI and audio
export, corner-drag scaling), with the sample kits replaced by the SDS-V modules from
**TB SDSV Modules** (same sound engine, `Source/DSP/SDSV.*`). For personal use; the modern Mac
version is in `TB-SDSV-DRUM-MACHINE-2026-MAC` and the VST instrument in `TB-SDSV-MODULES-MOUNTAIN-LION`.

## Install

1. Actions → latest successful run → Artifacts → **TB-SDSV-DRUM-MACHINE-MOUNTAIN-LION-app** → download.
2. Unzip it twice, then drag **TB SDSV Drum Machine.app** into **Applications**.
3. First launch: right-click the app → **Open** → **Open** (it isn't signed by Apple).

No samples are needed: the sounds are synthesised.

## Pages

Top bar: PLAY/STOP (space bar), REC (R key), TEMPO 30–300 BPM in whole steps, SWING, ACCENT, MASTER (drive into
the M-50 sidecar), SYNC **INT / MIDI**, and **MODULE RACK** (where TB Drum Machine had its KIT menu).

- **PADS**: seven pads, KICK, SNARE, HI HAT, TOM 1 on top, TOM 2, TOM 3, CYMBAL below. The HI HAT pad
  is split: left = closed, right = open (one voice, so the closed hat cuts the open one).
  Option-click plays the hit accented. With **REC** on while playing, hits go into the pattern.
- **STEPS**: an Accent row plus the seven modules, up to 32 steps, each row its own length.
  TIME (4/4, 3/4, 6/4, 6/8, 12/8), LENGTH, M / S. Click modes **STEP**, **A / B** (closed / open
  hat) and **HITS** (1–4 hits in a step).
- **MIXER**: TUNE (±12 semitones on top of the module's pitch), DECAY (shortens the module; 10 =
  as set), PAN, LEVEL fader, MUTE and SOLO for every module.
- **SONG**: up to 64 steps, each a pattern played 1–16 times.
- **MODULE RACK** (also key 5 or ⌘5): the seven modules as in the rack photo, each with its
  **trigger** and **factory(1)** LEDs, the four **program** buttons (1 factory, 2 the knobs, 3 and 4
  the trimmer columns; the one in use lights red), the knobs **noise, tone, bend, decay, noise tone,
  click drum**, trimmer columns 3 and 4 (noise, tone, bend, decay, bal, bal) and, on the HI HAT and
  CYMBAL, the **sweep ↑ / ↓** switch. Click a trigger LED to hear the module. Every module's settings
  are saved with the session.

Accented steps hit the module harder (louder, more bend), the way a harder hit on a pad does on
the SDS-V. The ACCENT knob sets how much softer the other steps are.

## M-50 Master sidecar, sync, MIDI, exports

As on TB Drum Machine: the M-50 Master sidecar (MASTER drive, OVERLOAD LED, VUs, 3-band EQ with
bypass, STEREO MASTER fader) on the stereo output; **SYNC MIDI** follows MIDI clock and Start /
Stop / Continue; **EXPORT AUDIO** (stereo mix and/or one mono track per module, 44.1 or 48 kHz) and
**EXPORT MIDI** (type 0, channel 10).

MIDI notes in and out use the General MIDI drum map, the same as the TB SDSV Modules plugin, so an
exported MIDI file plays the same modules in Pro Tools:

| Module | Notes |
|---|---|
| KICK | 36 (in: 35, 36) |
| SNARE | 38 (in: 37–40) |
| HI HAT | 42 closed, 46 open (in: 44 pedal plays closed) |
| TOM 1 / 2 / 3 | 48 / 45 / 41 (in: also 50 / 47 / 43) |
| CYMBAL | 49 (in: also 51, 52, 53, 55, 57, 59) |

Velocity 112 and up counts as accented.

## Sessions

Everything (patterns, names, song, mixer, the module rack, tempo, page) is saved automatically to
`~/Library/Application Support/TB/TB SDSV Drum Machine/Session.txt`, so the app reopens where it
was left. **File ▸ Save Session As / Open Session** keep extra sessions.

## Build

GitHub Actions builds on `macos-15-intel` with `-mmacosx-version-min=10.8.5`. The build fails
unless the binary declares 10.8.5 and links only system frameworks that exist on 10.8.5
(Cocoa, AudioUnit, AudioToolbox, CoreAudio, CoreMIDI). The engine is plain C++98 and is tested
on Linux (`make -C Tests run`, also under AddressSanitizer). The app's `--selftest` mode
drives the panel offscreen and publishes screenshots to the `gui-preview` branch. GitHub has
no 10.8 machines, so the first launch on the Mac Pro is the real test.
