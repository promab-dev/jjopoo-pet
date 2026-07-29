# jjopoo macOS simple-motion assets

This package contains a lightweight 15-action, 146-frame desktop-pet animation set derived from one canonical mother master, including a natural stand-to-prone sleep transition and a velocity-aware throw/impact state set.

## Runtime recommendation

- Display the 192 × 208 px Retina frames at 96 × 104 pt.
- Prefer the horizontal sprite atlases for runtime playback.
- Use the individual PNG files for QA and single-frame replacement.
- Use the GIF files only as previews.
- Keep the animation window stationary for `move-left` and `move-right`; move the macOS window in application code.
- During a throw, use `toss-up` only while `vy > 0`, switch to the eight-frame `fall` loop when `vy <= 0`, and move the macOS window from the physics timer rather than moving the character inside the PNG canvas.
- At ground contact, use `land` below 720 pt/s impact speed and `hard-land` at or above 720 pt/s. The latter plays compression → rebound → fur settle → two clean spiral-eye frames.
- On side-edge collision, play `wall-bump-left` or `wall-bump-right` once, reverse horizontal velocity with 0.66 restitution, then resume `toss-up`/`fall` from the current `vy`.
- `move-left` and `move-right` start exactly from `idle/00`. Frames 1–3 turn through near-idle (about 2.5 px muzzle offset), mid-turn (about 5 px) and a side-pose bridge; frames 4–8 contain five distinct limb drawings; frames 9–11 are separately drawn deceleration, foot-recovery and near-idle settling poses. No exit frame is copied from the entry. All twelve numbered PNGs in each direction are byte-distinct. The final frame is genuinely near idle, and its next step back to frame 0 is measured like every other adjacent step. The gait segment keeps one scale-locked three-quarter head/neck/torso/belly design, while the complete assembled character follows its weight with a baked ±0.35° ground-pivot lean, ±0.45 px horizontal follow-through and 0–2 px vertical bob. No part is independently scaled or pinned at runtime.
- `look` contains 8 directions × 4 ear phases. Select direction by mouse angle, then drive the four ear phases with a non-uniform timer; do not add runtime head rotation or scaling.
- `idle` includes one non-uniform rooted ball-tail wag per loop. During `look` hover, the same four phases add a lighter tail response; do not rotate the tail as a separate rigid sprite.
- For `sleep`, play frames 0–7 once, then loop frames 4–7.
- Standing `sleep` frames 3–7 use the exact canonical closed-eye drawing from `idle/05`: one warm-brown arc per eye with no residual open-eye outline, pupil or catchlight.
- For `sleep-lying`, play frames 0–19 once, then loop frames 16–19 using their manifest durations. The loop holds quietly, gives the upper ear a quick rooted fold, lets the foreground ear answer slightly later, and softly settles; do not replace these timings with one constant duration.
- Recommended idle behavior: after 20–45 seconds without interaction, start `sleep-lying`. On click or drag while sleeping, play frames 14→0 in reverse, then return to `idle`.
- For `drag-ear`, use the fixed mouse anchor `(112, 8)`.
- `idle` uses per-frame timing from the manifest; do not replace it with one constant duration.

## Playback

| Action | Frames | Duration per frame | Loop |
| --- | ---: | --- | --- |
| idle | 10 | 40–460 ms (per-frame) | yes |
| move-left | 12 | 90 ms | yes |
| move-right | 12 | 90 ms | yes |
| wave | 12 | 55–80 ms (per-frame) | no |
| clicked | 6 | 100 ms | no |
| drag-ear | 6 | 85 ms | yes |
| toss-up | 4 | 85–105 ms | yes while vy > 0 |
| fall | 8 | 80–100 ms | yes while vy ≤ 0 |
| land | 6 | 95 ms | no |
| hard-land | 6 | 70–180 ms | no |
| wall-bump-left | 2 | 65/85 ms | no |
| wall-bump-right | 2 | 65/85 ms | no |
| look | 32 | runtime: direction lookup + non-uniform ear timer | no |
| sleep | 8 | 0–3: 180 ms; 4–7: 320 ms | 4–7 loop |
| sleep-lying | 20 | entry: 105–180 ms; sleep: 1180/95/145/720 ms | 16–19 loop |

## Recommended sleep state flow

1. Continue looping `idle` while the user is active.
2. After 20–45 seconds of inactivity, finish the current `idle` cycle.
3. Play `sleep-lying` frames 0–15 once: drowsy blink → half crouch → deep crouch → all fours → floor crouch → side turn → curl → settle.
4. Loop frames 16–19 for quiet sleeping breaths with an occasional non-uniform, rooted two-ear reflex.
5. On interaction, stop the breath loop, play frames 14→0 in reverse, then resume `idle`.

## File layout

- `frames/`: 192 × 208 RGBA PNG master frames
- `frames-1x/`: high-quality 96 × 104 downscales
- `atlases/`: one horizontal sprite atlas per action
- `previews/`: full-size transparent GIF previews
- `previews/half-size/`: half-size transparent GIF previews
- `previews/look-hover-right.gif`: fixed-direction preview of the non-uniform hover ear cadence
- `previews/look-hover-head-detail.gif`: enlarged review preview showing ear-root deformation
- `previews/idle-tail-detail.gif`: enlarged review preview of the idle tail sweep/rebound
- `previews/look-hover-tail-detail.gif`: enlarged review preview of the lighter hover tail response
- `previews/sleep-lying-ear-detail.gif`: enlarged review preview of the rooted, non-uniform sleeping ear reflex
- `animation-manifest.json`: playback metadata and atlas rectangles
- `qa-report.json`: automated validation results

## Identity and animation method

All frames are derived from the same canonical mother master or identity-locked full-character redraws. Stable actions preserve the exact alpha silhouette except for explicitly localized ear and tail flex; motion uses limited local pixel displacement, eye/eyelid redraws inside fixed face regions, full-pose redraw keys, small rigid-body sway, or pure vertical translation. The revised `idle` has ten frames: frames 0–1 retain the canonical open eyes; frames 2–4 progressively narrow one connected eye shape from both lids; frame 5 uses the clean closed-eye key; frames 6–7 reopen through two intermediate states; frames 8–9 restore the canonical open eyes. Two added 40 ms keys split the old one-step close/reopen jump. No frame cross-fade, whole-face scaling, duplicated eyelid arc, detached black iris remnant or extra catchlight is used. Its ball tail performs one asymmetric sweep/rebound/settle cycle with at most 2.65 Retina pixels of tip travel; the hidden root follows only 20% and feathers into the fixed torso. In `look`, the two circular white catchlights move through the eight requested directions and the complete canonical head follows around a fixed neck pivot by at most 1.4° and one pixel. Every direction has four frames—neutral, both ears folding backward, inward rebound and a smaller second backward flick—so hover can keep its gaze while the ears and tail respond like they were just petted. Ear-tip travel reaches approximately 3.0–3.3 Retina pixels; the ear roots follow at 42% of the tip displacement, while the lighter hover tail response stays near one Retina pixel. The central face remains pixel-fixed across the four phases. The neck and top-chest fur follow the look direction by only about 0.3–0.5 pixel through a separate feathered falloff, so there is no rigid cut or detached-head effect; outside the isolated tail box, the lower torso and feet remain pixel-stable. `move-left` and `move-right` start pixel-identically from `idle/00`; frames 1–3 split the turn into near-idle, mid-turn and side-pose keys, frames 4–8 preserve one scale-locked head/neck/torso/belly design while five redrawn limb keys create contact, passing and push-off, and frames 9–11 use three independent deceleration and foot-recovery drawings combined with separately parameterized upper-body turns. All twelve numbered frames in each direction are byte-distinct. The fully assembled character pivots around ground contact by at most 0.35°, follows horizontally by at most 0.45 px and bobs by at most 2 px, so the head, neck, belly and hips transfer weight together instead of leaving the head pinned. QA caps each cyclic adjacent muzzle jump at 4 px and effective-height jump at 3 px, while white-belly area/width/height variation remains below 5%. Green is removed into true alpha before fitting to 192 × 208. The throw set separates upward and downward motion instead of reusing one pose: `toss-up` has four tucked rising frames, `fall` has eight braced descending frames with under-one-degree sway, directional wall bumps compress and rebound once, and `hard-land` adds six impact/recovery frames ending in two clean spiral-eye drawings with the original open eyes fully removed. The rebuilt `wave` uses twelve frames: two rooted lift transitions, a directly redrawn low key, a low/high bridge, two top wave keys and the same path reversed. Six in-between drawings use continuous premultiplied-alpha deformation whose displacement grows from the shoulder toward the paw, so the broad shoulder connection stays seated. The worst adjacent jump is reduced by at least 20% versus the former six-frame sequence; the opposite hand, head, face and torso remain fixed, the resting arm is removed, and no transparent cross-fade or runtime scaling is used. `sleep-lying` uses seven identity-locked, physically supported key poses—half crouch, deep crouch, forward support, all fours, floor crouch, side turn and final curl—with no transparent cross-fades. Its loop adds a non-uniform sleeping reflex: the upper ear folds first, the foreground ear follows after a short delay, and both roots now participate at 68% before settling without changing the face or head scale.

## QA status

`PASS` — see `qa-report.json` for the measured checks.
