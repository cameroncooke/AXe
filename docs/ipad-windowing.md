# iPad windowing modes

Where AXe stands with iPadOS 27's three multitasking modes, what was measured, and a plan. Written on
4 December 2026 from a research session's measurements on the physical iPad Pro (iPadOS 27.2.1,
Windowed Apps) and from what the iPad simulator support already does. That session was cut short
before it switched modes, so Stage Manager and Full-Screen Apps on the device are not measured yet.

## The modes

iPadOS 27 sets one of three modes in Settings › Multitasking & Gestures:

- **Full-Screen Apps.** One app fills the screen; two can be tiled side by side. This is what AXe has
  always automated.
- **Windowed Apps.** Apps are windows that can be moved and resized anywhere, overlap, and stay on
  screen over the home screen, much as on a Mac.
- **Stage Manager.** Windows are grouped into stages, with recent stages in a strip at the side; the
  windows of the current stage overlap as in Windowed Apps.

For an automation tool the differences that matter are where each app's window is, which one is on
top, and whether the app the system calls frontmost is the one the user sees in front.

## What AXe does today

| | Simulator (iPadOS 27.3) | Physical iPad, Windowed Apps (measured 4 Dec) |
|---|---|---|
| One app, full screen | Everything works | Everything works |
| One app in a window, focused, off the corner | `describe-ui` places it where it is (SpringBoard's window frames) | Placed: the Playground's frame read (126, 32, 437, 869); plain sweep 22 of 22, agent sweep 21 of 21 |
| Two overlapping windows | `describe-ui` lists every app window on screen, frontmost first, each placed | Reads one app only, and it is the app iPadOS calls frontmost, which follows the **leftmost** window, not the one on top |
| Selector tap on the window behind | Refused when another element is at the point (P37) | Its elements come back unplaced, at the window's corner, so `tap --id` landed elsewhere and reported success (`tap` count unchanged); agent mode refused with `targetCovered` |
| Home screen with windows open | Home screen tree | The tree still showed Calculator's window |
| `split-view` | `left`, `right`, `swap`, `full`, `status` tile windows | `status` says "No split view"; tiling is not supported on a device |
| Bottom-edge home swipe | Goes home | Does not go home, in landscape (P34); top edge opens Notification Centre |
| `axe agent` | Works | Simulator only, by design |

Reads on the device took 1.8 to 2.9 s with windows open, as without.

## Telling the modes apart

Not measured yet. What to try, simplest first:

1. **The tree's own evidence.** An application whose frame is smaller than the screen, or several
   application windows, means windows are on: AXe can act on that without knowing the mode's name.
2. **SpringBoard's state.** On a simulator, SpringBoard's preferences hold the setting (to be found
   with `xcrun simctl spawn <udid> defaults read com.apple.springboard` before and after a switch).
   On a device, the same setting is not readable without a profile; SpringBoard's accessibility
   elements (the window cards, the stage strip) are.

## Gaps

1. **The wrong app on a device with two windows.** The device's notion of the frontmost app follows
   the leftmost window, so `describe-ui`, selector taps and scroll-until act on an app that may be
   behind another.
2. **Unplaced windows on a device.** Only the frontmost window's position is applied, so the other
   app's elements are reported at the screen's corner and taps aimed at them land somewhere else.
   The plain tap checks what is at the point only when its tree shows another element there, which a
   one-app tree never does, so the mis-tap reports success.
3. **The home screen on a device** reads as the last window.
4. **Stage Manager and Full-Screen Apps on a device, and every mode on the simulator,** are not
   measured.

## Plan

| Option | Work | Gives | Gives up |
|---|---|---|---|
| **A. Refuse what AXe cannot place** (simplest) | Small: on a device whose tree shows a window smaller than the screen, look up the tap point before a plain selector tap, as the simulator now does, and refuse with `elementNotHittable` when it is not the element | No silent mis-taps on a device | Taps on the window behind still fail; one extra device read (about 1 s) per selector tap while windows are on |
| **B. Read every window on a device** | Medium to large: list the windows from SpringBoard's accessibility (the research probe's approach), read each app, place each, frontmost first, as the simulator does | `describe-ui`, taps and agent mode work across windows | Several device reads per command (1 to 2 s each); needs measuring in all three modes |
| **C. Window commands** | Large: move, resize and focus windows (`split-view` for freeform windows) | Tests can arrange windows | New public commands; Stage Manager stages need their own design |

Recommendation: A first, because it turns a silent wrong answer into an honest refusal and is small;
then B, measured mode by mode, since agent mode already behaves well and the gap is in reading.

## Decisions for the owner

- Whether a device selector tap may cost one more read (about 1 s) while windows are on (option A).
- Whether B is worth several reads per command on a device.
- Whether AXe should arrange windows (option C) or leave that to the app under test.
