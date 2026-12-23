# The mod's Nexus page: last known state

**Read this before opening Nexus.** Fetch the page only for something not recorded here, or when it was changed by hand since; then update this file. After any change to the page, update it in the same session. (New posts and bug reports are live data: `docs/reports/inbox.md`.)

As of **2026-12-23**, seen signed out. Page: https://www.nexusmods.com/spyroreignitedtrilogy/mods/286

| What | State |
|---|---|
| Title, version | High FPS Gameplay Fixes, 1.7.0 |
| Category, tags | Miscellaneous; AI-Generated Content, Gameplay, Bug Fixes |
| Description | `nexus-description.bbcode` |
| Header | `header.jpg`: laughing Spyro in front of a desert fort, yellow "HIGH FPS SLIDE AND GLIDE FIX" (the mod's old name) |
| Images, videos | 8 images, no video |

`page-top.jpg` is the top of the page as a visitor sees it. `gallery.jpg` shows the eight images; full-size copies are in the main checkout's `build/gallery/current/`.

## Gallery

`gallery.jpg` is in upload order, not page order. Page order (the first is the main picture):

1. Jump Height (compare): Spyro over the Stone Hill well, "AFTER"; **main picture**, `286-1789363160-486662839`
2. Alpine Ridge wizards fixed: `286-1789446817-1638932741`
3. Buzz Fight fixes: `286-1789767625-763997187`
4. LONG DRAGON (compare), Fireworks Factory: `286-1789495519-273009621`
5. Charge Dust: `286-1789446854-622507068`
6. Flames fixed (compare): `286-1789598286-647054918`
7. Camera Lock fixed (compare): `286-1789598361-1576923767`
8. No Camera Spin on Balloon: `286-1789767444-840793441`

Captions are yellow Arial capitals with a thin black outline; unreadable at thumbnail size.

## Sizes, measured on the page

- **Header**: served as 1300x372 (3.49:1), `object-fit: cover`, centred. The breadcrumb, mod title, stats and download button cover the left half, and a black gradient covers the bottom, so keep the subject and any text on the right, in the upper two thirds.
- **Main picture**: gallery images are 16:9 (1920x1080 or 2560x1440). Nexus makes a 385x216 thumbnail, shown about 325x182 in search results, 224x126 on the images tab and 176x99 under the header, all uncropped for a 16:9 picture. On the images tab the name covers the bottom left.
- **Upload limits**: not confirmed. The edit page (`https://www.nexusmods.com/games/spyroreignitedtrilogy/mods/286/edit/media`, the user's Chrome) needs a sign-in; the old Nexus wiki says 1400x400 for headers.

## Making the pictures

Game captures only, text drawn by `New-NexusImages.ps1` (never an image generator), so every version matches. Captures, the probe rig (`rig.lua`) and the steps that shot them are in the main checkout's `build/gallery/`.

1. `tools/tests/game/gallery_session.ps1` holds the game and runs capture steps (`steps*/*.done` are examples). An exclusive request ends after 420 s.
2. `console HighResShot 2560x1440` shoots without the HUD. Read Spyro's location first: a level's world offset differs per launch.
3. Main picture: `New-SlideTrail.ps1 -Dir captures\s5 -Colors '#00E5FF','#FFF200','#FF2BD6' -Tint 0.75 -Glow 0 -Opacity 0.75 -Oldest 0.4 -Bright 0.8`, then `New-NexusImages.ps1 -Main -Split 0.73 -LeftX 0.11 -RightX 0.08`. The spots are staged along a slide, 38 units apart; the real one without the mod drifts 45 units/s.
4. Header: `New-NexusImages.ps1 -Header`, from real glides started in the air with real keys (`captures\g\f`, `gs4\120`, `gs3\p2`).
