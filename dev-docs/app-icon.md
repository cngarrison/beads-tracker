# App icon design

*Built in `bt-qnd`.*

![Main, small, flat and one-colour versions of the icon](images/app-icon-plan.png)

## Idea

A thread enters low on the left, passes over and through one large bead, and leaves higher on the
right. The bead moves the thread: each bead moves the project forward.

The previous icon (three beads, the middle one with a plus) was about adding a bead. The app now
also covers notes, answering "Needs you" questions and general beads admin, so the icon shows what
all of those do, not any one of them.

Rules that keep the idea intact:

- **The thread always steps up from left to right.** Never mirror or flip it.
- **One bead, one thread.** No plus, tick, badge, letter or extra beads.
- **The bead dominates.** The thread is always thinner than the bead's ring, so the bead reads first.
- **The ends of the thread are level.** The rise happens only inside the bead.

## Geometry

Drawn on a 512 x 512 square, then placed on the macOS icon grid by the existing wrapper
`translate(50 50) scale(0.8046875)` (an 824 px body on a 1024 px canvas, see `bt-cd7`).

| | Main | Small |
|---|---|---|
| Used for | 64 px and up | 16 and 32 px |
| Bead centre | 256, 256 | 256, 256 |
| Bead radius (middle of the ring) | 124 | 128 |
| Ring width | 84 | 76 |
| Hole diameter | 164 | 180 |
| Thread width | 52 | 60 |
| Thread levels, left / right | y 344 / y 168 | y 348 / y 164 |
| Bend radius | 88 | 92 |
| Over/under shown by | soft shadow | 14-unit gaps |

Main thread path:

```
M-30 344 H168 A88 88 0 0 0 256 256 A88 88 0 0 1 344 168 H542
```

The thread is in front of the bead below y 256 and behind it above. It runs off both sides of the
icon and is clipped by the rounded square (corner radius 114).

## Colour

| Part | Main and small | Flat |
|---|---|---|
| Background | `#22408F` to `#0B1736`, top left to bottom right | `#1B3277` |
| Bead | `#74B2FF` to `#2CC495`, top left to bottom right | `#3CC9A3` |
| Thread | `#F4F8FF` (small: `#FFFFFF`) | `#FFFFFF` |
| One colour | n/a | `#14234F` on light, `#FFFFFF` on dark |

Contrast is strong against the background (thread about 9:1, bead at least 4:1), but only about
2:1 between thread and bead. Colour alone can't separate those two, so every version needs either
the shadow or the gaps where they cross.

The thread is white and reaches the edge of the icon, where a light Dock or Finder window could
make it look like a notch. A thin dark rim (4 units, `#0B1736` at 28%) over the edge prevents that.

## Versions

| File | Purpose |
|---|---|
| `BeadsTracker.svg` | Main icon: app and README |
| `BeadsTracker-small.svg` | 16 and 32 px images inside the `.icns` |
| `docs/images/logo-flat.svg` | Flat icon, for places where shadows and gradients don't suit |
| `docs/images/logo-mark-dark.svg`, `logo-mark-light.svg` | Bead and thread only, transparent background |

Use the one-colour mark at 32 px or larger. At 16 px the gaps close up; a menu bar or other tiny
use would need its own drawing.

## Build

`make icon` (outside the sandbox: `iconutil` fails inside it) renders the 16 and 32 px images from
`BeadsTracker-small.svg` and the rest from `BeadsTracker.svg`, then writes `BeadsTracker.icns` and
`BeadsTracker.png`. Run `make` afterwards to put the new icon in the app.

The release workflow doesn't build the icon: it bundles the committed `.icns`, so commit the
`.icns` and `.png` together with the SVGs.

## Checks

- Every image extracted from the `.icns` has the right size and drawing, and the body measures
  824 px on the 1024 px image.
- At 16 px, the thread's step and the bead's hole are both visible, on light and dark backgrounds.
- In greyscale, thread and bead are still distinct.
- In the running app: Dock (light and dark), Cmd-Tab, Finder list and icon views, the About window
  and the `.dmg` window, next to other apps' icons for size and weight.
- On macOS 26, which restyles app icons: the icon keeps its shape and isn't placed on a grey tile.
  This needs a Mac running macOS 26.

## Not included

- A layered `.icon` version for macOS 26, with its dark and tinted appearances. It is feasible:
  Icon Composer and `actool` (the command-line icon compiler) come with Xcode, which the release
  runner already uses, and neither needs an Xcode project. The catch is that `actool` needs the full
  Xcode, while contributors can build the app with only the Command Line Tools, so its output would
  have to be committed, like the `.icns`.
- A menu bar icon, a document icon or any change to the app's own interface.
