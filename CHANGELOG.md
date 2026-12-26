# Changelog

All notable changes to HoloDisc are documented in this file. Format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/).

## [Unreleased]

## [2.3.5] - 2026-12-26

- **Mirrored DVDs** — DVD pictures came out as a mirror image, so text read backwards. HoloDisc now prints them the right way round on Mac, Windows and Linux. CDs and Blu-rays were never affected. Your DVD packs still work.
- **Thanks** — A burn report helped us find this. If you sent one without an email address, we can't reply, so please update and try again.
- **Not burned yet** — We checked the fix on the disc image. We haven't burned a real DVD with it. If yours still looks wrong, send a burn report.

## [2.3.4] - 2026-12-25

- **Find the cause** — Did your picture come out swirled or twisted? After the burn, choose **Distorted image**, press **Find the cause** and add a photo of the disc. HoloDisc compares the photo with your design and tells you what is wrong with the disc pack. Press **Fix this pack** and your next burn uses the corrected pack.
- **Your agent can help** — A connected agent can place the circles on your photo. Without one, drag them yourself. The check itself runs on your computer.
- **When it can't tell** — HoloDisc says so and doesn't guess. It works for discs you burn with a disc pack from this version on. It needs a picture, not only rings.
- **Still new** — We have tested it on one real photo and many simulated ones. We haven't burned a disc with a corrected pack yet.

## [2.3.3] - 2026-12-25

- **Unknown Blu-rays** — Some Blu-rays printed as tight rings because HoloDisc didn't know their track. HoloDisc now stops before it burns a disc like that and offers to set up a pack. You can still burn anyway.
- **Drive calibration** — If HoloDisc doesn't know your Blu-ray, the five-ring test now offers **Set up a pack**. Before, its button stayed gray and never worked.
- **Burn reports** — A report now says if you used a disc pack and which track it set. It never includes the name of your pack.
- **Windows and Linux** — A 600 DPI decal PNG now holds its print size. Before, some programs could print it too large.
- **Windows and Linux** — Long names in the More Tools menu no longer wrap. If HoloDisc can't save a review picture, it now tells you.

## [2.3.2] - 2026-12-25

- **Twisted pictures** — Some drives answer one block of data late. We saw this with an hp GT50N. A DVD pack measured in that drive swirled the picture around the hub. HoloDisc now corrects a DVD or Blu-ray pack while it measures, if it knows your discs. For other discs, or a pack you measured before, set **Drive delay** in the pack’s settings. We haven’t burned a disc with a corrected pack yet.
- **Measuring** — HoloDisc now stops with a clear message when a drive reads too slowly to measure a disc. You can save a timing log and send it to us.
- **Partly filled discs** — HoloDisc no longer measures a disc that is less than 80% full, because the result could twist your picture. Use a full disc, or burn a test disc.
- **Choose from the list** — You can now filter the list by CD, DVD or Blu-ray.
- **Disc packs** — A pack now shows where it came from: the drive that measured it, or the product you picked.
- **Windows and Linux** — Export now asks where to save the file and shows where it went. Before, Windows put it in Downloads without telling you.
- **Windows and Linux** — Test spokes now use your disc pack. The trim slider no longer shows when a pack is chosen, because it had no effect.
- **AI models** — Choose Astra 6.3, Opus 5.6 or Sonnet 5.6 in Settings. On Windows and Linux, Claude works again. The old model had been switched off.

## [2.3.1] - 2026-12-24

- **Every disc type** — HoloDisc now measures DVDs and Blu-rays the same way it measures CDs. Burn one test disc. Let your drive measure it. Use the result for the whole pack.
- **Measuring** — A CD measurement could look fine and still be wrong. HoloDisc now checks both edges of the disc and measures again when it is not sure. If a pack you measured with 2.3.0 prints twisted, measure it again.
- **Pack names** — HoloDisc names a new pack after a product only if the measured track matches that product. Discs with the same maker code can have different tracks.
- **DVD-R** — HoloDisc now tells your drive which write settings to use. The start of our last test DVD could not be read. This should fix that. We haven’t burned a DVD with it yet.
- **Mac** — HoloDisc now finds your drive again when it disconnects for a moment.
- We tested this on one drive, with one brand each of CD, DVD and Blu-ray. Your results can differ. Look at one finished disc before you burn the whole pack.

## [2.3.0] - 2026-12-23

- **Set up your discs** — Put in a CD and HoloDisc shows one button for the next step. A blank CD becomes a test disc. A finished CD gets measured. HoloDisc saves the result as a pack and uses it for every burn from that pack, including the print queue and exported ISO files.
- Change a pack at any time in Settings, under **Disc packs**. Adjust it, measure again, export it or import one from somebody else.
- **CD** — A picture goes on a CD as the picture itself, flat and across the whole disc. Black stays dark.
- **CD** — CDs burn at the top speed your drive offers. On the drive we tested, 24× finished and 16× lost its USB connection. On that drive HoloDisc also leaves a thin plain ring, which may help. You can turn it off.
- **DVD** — Choose your exact product from the list. HoloDisc uses its track measurements and a pattern with more contrast. We’ve seen this work on one DVD test disc. HoloDisc can’t measure DVDs in the drive yet.
- **DVD and Blu-ray** — A logo or label with a closed outer ring no longer becomes a solid shape. The space inside letters and frames stays open. A round disc label covers the whole disc.
- **Print queue** — Each job keeps the settings you approved, even if you change the project.
- **Full parallax discs** — HoloDisc shows where to place the light before and after the burn.
- Starter templates and saved discs show in four columns on Home.
- We measured one brand of CD on one drive. Results on yours can differ. Look at a finished disc before you burn a whole pack.

## [2.2.7] - 2026-12-17

- **Windows** — The MSI installer now accepts the default HoloDisc folder if Windows Installer returns no drive check result. Custom folders still have to pass the check.
- **Windows and Linux** — If a Blu-ray sector doesn’t match after burning, HoloDisc reads it again directly from the disc. Two consecutive reads must match the original data. Otherwise, verification fails and the tray stays closed. This checks the data. You’ll still need to look at the disc to check the artwork.
- **Mac** — No change to how HoloDisc burns discs.

## [2.2.6] - 2026-12-16

- Choose **Blu-ray, DVD or CD** below your project name in Studio.
- **Burn Disc** shows how much of the disc Quick, Half and Full each use. Compare them before you burn.
- Open a private report from **Burn History**. Review the details in your browser and add a photo or short video before sending.
- Install 2.2.6 the usual way. For future updates on **Mac, Windows and Linux**, finish the print queue, turn off Auto and click the update icon. HoloDisc checks for active burns, installs the update and restarts. Your system may ask for permission. If automatic installation is unavailable, open the verified download to finish.

## [2.2.5] - 2026-12-16

- Drive Calibration guides you through Prepare, Burn, Inspect and Save. Start with a blank BD-R or check a disc you already burned.
- Preview the five-ring test before you confirm the burn. Compare your disc with pictures of straight bars, curved bars and circles.
- If you see only circles, copy the burn details and open the GitHub report form. You choose what to post.

## [2.2.4] - 2026-12-15

- On first launch, choose **Check my setup** or **Start designing**. You can calibrate later.
- Open **Drive calibration → Guide me** on Mac, Windows or Linux. Start with a disc you already burned. If you see only circles, the guide walks you through lighting and checks before you use another blank.
- Prepare the five-ring test in Studio for recognized 25 GB HTL BD-R media. Allow 9 GiB of free space. You approve the write. Photos and reports stay on your device.
- Check **Burn History** for drive errors and record what you saw. A successful data check alone cannot tell you whether the image is visible.
- **Burn Disc** checks readiness and keeps advanced settings out of the way. HoloDisc blocks detected LTH discs. Auto pauses if the saved calibration changes.
- Select a measured BD-R batch or enter measured spiral endpoints. Matching media IDs alone cannot identify the batch.

## [2.2.3] - 2026-12-14

- **Windows and Linux** · HoloDisc now closes the DVD track before closing the session. This addresses the `5/72/03` error some drives reported at 100%. The fix passed simulated burns. We have not tested it on a physical Pioneer drive.
- **Mac, Windows and Linux** · Open **Burn Disc → Drive calibration → Import photo** to analyze a photo of an existing five-ring BD-R test. You don’t need to load a blank disc.
- If the spokes curve beyond the test range, HoloDisc can suggest a correction for one burn. Check the print before saving the correction for that drive, firmware, media and speed. Your project stays unchanged.

## [2.2.2] - 2026-12-14

### Fixed

- **Mac** · Opening the calibration pattern no longer risks overwriting your project.
- The Mac installer waits for you to save your work and quit HoloDisc. It no longer forces the app to close.
- The Mac preview refreshes when you switch projects. Side panels fit smaller screens. Saving during a drag keeps the latest position.
- **Windows and Linux** · Opening and saving projects preserves custom models, images and animation frames. Reset Camera keeps your light settings.
- DVD-R and DVD+R now use DVD-specific patterns and apply the spiral adjustment. The burn window shows which frame will print as a still. Use BD-R for motion and stereo.
- Calibration discs leave out your artwork and files. HoloDisc checks the drive and disc again before writing. The preview shows where the art and files fit.
- Virtual burns no longer mark a real disc as printed. The MCP tool directs you to Studio to export or burn your artwork.

We tested the DVD changes in software. We haven’t verified them on a physical DVD. DVD-RW and DVD+RW remain unsupported.

## [2.0.0] - 2026-12-10

### Added
- Native SwiftUI + MetalKit macOS studio (`Design`, `Motion`, `Mixtape`) with real-time BD-R diffraction preview, Full Disc 2D panning, and camera axis locking.
- True binocular 3D stereo parallax encoding (`StereoParallax3D`), sculpted relief (`Sculpted3D`), crisp 2D holograms, and multi-frame tilt flipbooks.
- Direct IOKit `SCSITask` MMC-5 BD-R writer with live media ID detection (`CMCMAG BA5`, `VERBATIM`, `RITEK`), per-spindle spiral straightness calibration, Smart Outer-Ring Trim, native macOS Live Activities + Notifications, and Virtual Dry-Run mode.
- Hybrid playable ISO-9660 + Joliet filesystem writer (`Mixtape` mode) with automatic file sorting into `/Audio/`, `/Video/`, `/Images/`, `/3D/`, and `/Extras/`.
- 3D Gaussian Splat importer (`.ply` and `.splat`) and mesh Trim & Straighten sheet with orbiting crop box, marquee keep/erase, and brush eraser tools; STL/OBJ/USDZ import; curved 3D text with on-demand Google Fonts; and 600 DPI / vector PDF Zoetrope top-label decal exporter.
- Headless MCP + MCP Apps server (`holodisc-mcp`) with 1-click Connect in Settings for Claude Code, Claude Desktop, Cursor, Codex CLI, and Antigravity.
- Optional BYOK AI tools: on-device Apache-2.0 Depth Anything V2 Core ML & Nano Banana 3 depth/normal relief, Meshy 3D, unified Antigravity / Codex / Claude onboarding, AI Disc Designer with visual analysis, and Multi-Agent Pre-Burn Review.
- Four bundled photorealistic Real-BD-R macOS app icons (`Cat Scan` default) with live Dock switching in Settings (`⌘,`).
- Open-source hygiene gate (`./script/e2e.sh`), `SECURITY.md`, `CONTRIBUTING.md`, `ARCHITECTURE.md`, `THIRD_PARTY_NOTICES.md`, and reproducible release packager (`./script/release.sh`).
