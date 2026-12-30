<p align="center"><img src="docs/titelbild.png" alt="MobileSlicer: slice 3D models right on your iPhone and iPad" width="100%"></p>

<p align="center">
  <a href="https://github.com/tariktech7/mobileslicer/releases/latest"><img src="https://img.shields.io/github/v/release/tariktech7/mobileslicer?label=Version&color=2ead6b&style=flat-square" alt="Latest version"></a>
  <img src="https://img.shields.io/badge/iPhone%20and%20iPad-early%20beta-12241b?style=flat-square" alt="Early beta for iPhone and iPad">
  <a href="LICENSE"><img src="https://img.shields.io/badge/License-AGPL--3.0-12241b?style=flat-square" alt="License AGPL-3.0"></a>
</p>

MobileSlicer opens 3MF, STL, STEP, OBJ and other model files, lets you edit them and turns them into a print file, all on the device. Inside runs the engine of [OrcaSlicer](https://github.com/OrcaSlicer/OrcaSlicer). No cloud, no account, no ads.

| Edit | Paint | Settings | Preview |
|:---:|:---:|:---:|:---:|
| <img src="docs/iphone-edit.png" alt="Three models on the build plate on an iPhone" width="200"> | <img src="docs/iphone-paint.png" alt="Painting colors onto a model" width="200"> | <img src="docs/iphone-settings.png" alt="Print settings with a pinned 3D window" width="200"> | <img src="docs/iphone-preview.png" alt="Sliced models with toolpaths, print time and filament use" width="200"> |

<p align="center"><img src="docs/ipad-preview.png" alt="Toolpath preview next to the settings on an iPad" width="820"></p>

<p align="center"><sub>Taken in version 1.0.8 with sample models. Details may look different in newer versions.</sub></p>

## Install

You need [AltStore](https://altstore.io) or [SideStore](https://sidestore.io). The app is not in the App Store.

1. Set up AltStore or SideStore on your iPhone or iPad.
2. Add this address under **Sources**:

   ```
   https://raw.githubusercontent.com/tariktech7/mobileslicer/main/apps.json
   ```

3. Install MobileSlicer. New versions show up there as updates.

With a free Apple ID, Apple limits installed apps to 7 days. AltStore and SideStore renew them, but you have to open them in time. You can also download the app file from [Releases](https://github.com/tariktech7/mobileslicer/releases/latest).

## New in [1.1.7](https://github.com/tariktech7/mobileslicer/releases/tag/v1.1.7)

- **Print finer details where they matter.** Select an object in **Edit → More → Height ranges**. Set a start and end height in millimetres, then choose the layer height for that range. The rest of the model keeps its usual settings.
- **Make a batch.** Select an object and choose **More → Duplicate**. Choose 12 for one original and 11 copies. Undo removes the whole batch in one step. Check the spacing before slicing.
- **See which plates need slicing.** Open **Plates** to find the active plate, locked plates and current previews.

## What it can do

- **Edit:** move, rotate, scale, cut, lay on face, arrange, use several plates, add basic shapes and negative parts. Paint colors, supports and seams onto the model.
- **Settings:** the profiles and settings of OrcaSlicer, grouped like on the desktop. The ones you change most are under Favorites. Save your own process profiles.
- **Preview:** toolpaths by filament color, line type, speed, layer time and more, layer by layer.
- **Printers:** profiles for more than 450 models from about 70 makers. Bambu Lab printers get a `.gcode.3mf`, all others plain G-code.
- **Printing from the app:** Klipper (Moonraker), OctoPrint, PrusaLink, Duet, Creality, Elegoo, Flashforge, Repetier-Server, UltiMaker, MKS, ESP3D and AstroBox. You confirm, the app sends the file and starts the print. FlashAir cards and the Elegoo Centauri Carbon 2 only take the file. The connections follow OrcaSlicer's and are only tested against simulated printers so far.
- **Printer tab:** temperatures, fans, light, speed, pause and cancel, as far as your printer offers them. Tool changers get a bar with every tool. The app can search your Wi-Fi for Bambu Lab (works with an H2D), Klipper, OctoPrint and PrusaLink printers, and opens the maker's own app if there is one.
- **Filament sync:** take over the loaded filaments from Bambu Lab, Klipper multi-material systems, Creality, Elegoo and Flashforge.
- **Bambu Lab on your home network:** read the filaments in the AMS and the installed nozzles, and send the print file to the printer's storage. This works without LAN-only mode. Only tested with an H2D so far.
- **Bambu Lab controls:** you can switch the light (works on an H2D). If your printer runs in LAN-only mode with developer mode on, temperatures, fans, speed, pause and cancel appear by themselves. Bambu's firmware refuses them otherwise. Those are not tested on a real printer yet.
- **Camera:** off by default. Switch it on in the Printer tab to watch the print. Bambu Lab printers have to allow it first (LAN Only Liveview in the printer's settings). Works on an H2D, other printers are untested.
- **Calibration:** temperature, flow, pressure advance, retraction and more.
- **Languages:** English and German.

## What to expect

> [!WARNING]
> This is an early beta. Check every print file in the preview and stay with the printer for the first print.

- **Starting a print on a Bambu Lab printer** does not work from the app. It copies the file to the printer, you start it in Bambu Handy under Files or on the printer's screen.
- **Other printers than the H2D:** slicing is checked automatically for a few models, but nobody has reported a real print yet. If you try one, please [tell us](https://github.com/tariktech7/mobileslicer/issues/new/choose).
- **FBX and Draco files** can be opened, but nobody has tested them yet. STEP, OBJ, AMF, GLB and SVG are tested with small sample models.
- **iOS 17** is untested. Since 1.1.5 the app should start there, please report if it does not.

## Open source, and it stays that way

MobileSlicer is open source and always will be. It has to be, because it builds on OrcaSlicer and its AGPL license. But it's also meant to be a project for the community, made by the community.

## Help out

- **Just try it.** Testing helps most right now. [Report a problem or suggest something](https://github.com/tariktech7/mobileslicer/issues/new/choose).
- **You know your way around code?** Build whatever you'd like to see, or pick a task from [CONTRIBUTING.md](CONTRIBUTING.md).
- **You don't, but want to help?** Send your AI the link to this page and let it work on a task from that list. [Here is a prompt you can copy](CONTRIBUTING.md#let-your-ai-help).

| Folder | Content |
|---|---|
| [`app`](app) | the app in SwiftUI |
| [`engine`](engine) | builds the OrcaSlicer engine for iOS, including our patches |
| [`PrinterKit`](PrinterKit) | connection to the printers |

[BUILDING.md](BUILDING.md) explains how to build it. Each version has a tag with its source code. Code comments and texts are mostly German, questions in English are fine.

## License and credits

[AGPL-3.0](LICENSE). MobileSlicer builds on [OrcaSlicer](https://github.com/OrcaSlicer/OrcaSlicer) and the [Android port by LucasCoraca](https://github.com/LucasCoraca/orcaslicer-android). All projects used are listed in [THIRD_PARTY.md](THIRD_PARTY.md).

Not a product of Bambu Lab or OrcaSlicer and not affiliated with them.
