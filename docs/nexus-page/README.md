# The mod's Nexus page: last known state

**Read this before opening Nexus.** Fetch the page only for something not recorded here, or when it was changed by hand since; then update this file. After any change to the page, update it in the same session. (New posts and bug reports are live data: `docs/reports/inbox.md`.)

As of **2026-12-23**, seen signed out. Page: https://www.nexusmods.com/spyroreignitedtrilogy/mods/286

| What | State |
|---|---|
| Title, version | High FPS Gameplay Fixes, 1.7.0 |
| Category, tags | Miscellaneous; AI-Generated Content, Gameplay, Bug Fixes |
| Description | `nexus-description.bbcode` |
| Short description | Spyro slides around, jumps lower, and the Alpine Ridge druids stop working above 30 FPS. Fixes those and more, so every framerate plays like 30 FPS. No FPS cap needed. |
| Header | `header.jpg`, since 2026-12-23: Stone Hill glide, Skelos Badlands lava lizard, Buzz charging; no text |
| Images, videos | 11 images, no video; the last two are also in the description, under What it does |

`main.jpg` is the main picture, added 2026-12-23. `page-top.jpg` (the top of the page) and `gallery.jpg` (images 2 to 9) are from before it; full-size copies are in the main checkout's `build/gallery/current/`.

## Gallery

`gallery.jpg` is in upload order, not page order. Page order (the first is the main picture):

1. Slide fixed: slide trail with and without the mod, `main.jpg`; **main picture**
2. Jump Height (compare): Spyro over the Stone Hill well, "AFTER", `286-1789363160-486662839`
3. Alpine Ridge druids fixed: `286-1789446817-1638932741`
4. Buzz Fight fixes: `286-1789767625-763997187`
5. LONG DRAGON (compare), Fireworks Factory: `286-1789495519-273009621`
6. Charge Dust: `286-1789446854-622507068`
7. Flames fixed (compare): `286-1789598286-647054918`
8. Camera Lock fixed (compare): `286-1789598361-1576923767`
9. No Camera Spin on Balloon: `286-1789767444-840793441`
10. (no title) jump height before/after, `pair-jump.jpg`: `286-1798032643-1655085273`
11. (no title) Fireworks Factory dragon before/after, `pair-dragon.jpg`: `286-1798032643-834530477`

The description links to the files of 10 and 11: deleting either from the gallery probably breaks it there.

Captions are yellow Arial capitals with a thin black outline; unreadable at thumbnail size.

## Sizes, measured on the page

- **Header**: served as 1300x372 (3.49:1), `object-fit: cover`, centred. The breadcrumb, mod title, stats and download button cover the left half, and a black gradient covers the bottom, so keep the subject and any text on the right, in the upper two thirds.
- **Main picture**: gallery images are 16:9 (1920x1080 or 2560x1440). Nexus makes a 385x216 thumbnail, shown about 325x182 in search results, 224x126 on the images tab and 176x99 under the header, all uncropped for a 16:9 picture. On the images tab the name covers the bottom left.
- **Upload limits** (edit page, needs a sign-in in the user's Chrome: `https://www.nexusmods.com/games/spyroreignitedtrilogy/mods/286/edit/media`): .jpg, .png or .gif up to 8 MB; recommended 1300x372 for the header, 1920x1080 for images. "Set as thumbnail" in an image's menu makes it the main picture and moves it first. The header can only be deleted and added again. The first change after an upload fails with a 403: reload the page, then make it. The description's `[ ]` button shows its BBCode.

## Making the pictures

Game captures only, text drawn by `New-NexusImages.ps1` (never an image generator), so every version matches. The probe rig is `tools/nexus/gallery-rig.lua`. Captures and the steps that shot them are in the main checkout's `build/gallery/`.

1. `tools/tests/game/gallery_session.ps1` holds the game and runs capture steps (`steps*/*.done` are examples). An exclusive request ends after 420 s.
2. `console HighResShot 2560x1440` shoots without the HUD. Read Spyro's location first: a level's world offset differs per launch.
3. Main picture: `New-SlideTrail.ps1 -Dir captures\s5 -Out trail.png`, then `New-NexusImages.ps1 -Main -Left trail.png -Right captures\s5\with.png -Out main.jpg` (the defaults are the published picture's). The spots are staged along a slide, 38 units apart; the real one without the mod drifts 45 units/s.
4. Header: `New-NexusImages.ps1 -Header -Scenes captures\g\f.png,captures\sk\w2.png,captures\bz\b3.png -FocusX 0.75,0.46,0.5 -FocusY 0.33,0.6,0.6 -Zoom 1.25,1.2,1.35`: a real glide, a lava lizard posed at the step it gets stuck on, Buzz posed in his charge animation.
5. Before/after pictures for the description (on the page since 2026-12-23): `pair-jump.jpg` and `pair-dragon.jpg`, from both halves of the gallery's Jump Height and LONG DRAGON comparisons (before halves: `286-1789363157-1149642679`, `286-1789495504-598593089`). The files are WebP, so turn them into PNG with ffmpeg first, then `New-NexusImages.ps1 -Pair` (jump: the script's example) and `-Pair -Stack -CropLeft 608,190,1312,437 -CropRight 608,0,1312,437` (dragon). The jump's after shot was taken 8 pixels higher; its crop makes up for that, so the height lines compare the same spot.
