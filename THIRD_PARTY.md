# Third-party code

**In the app**

| Project | License | Used for |
|---|---|---|
| [OrcaSlicer](https://github.com/OrcaSlicer/OrcaSlicer) `1ee0b73` | AGPL-3.0 | engine, profiles, 3D view, fonts and other resources. It is based on Bambu Studio, PrusaSlicer and Slic3r |
| [LucasCoraca/orcaslicer-android](https://github.com/LucasCoraca/orcaslicer-android) `16b00a0` | AGPL-3.0 | mobile core `mobile/core` and its patch for OrcaSlicer |
| [Open CASCADE Technology](https://github.com/Open-Cascade-SAS/OCCT) 8.0.1 | LGPL-2.1 with the OCCT exception | opening STEP and SVG files, linked statically. The build scripts in `engine/` let you replace it |

The libraries OrcaSlicer needs (Boost, CGAL, TBB, OpenSSL, curl and others) are downloaded and built by the scripts `engine/build-deps-ios.sh` and `engine/build-curl-ios.sh`, with versions and sources listed there. Our own changes are in `engine/patches/`.

**Read for reference, no code included**

PrinterKit's local printer protocols and filament readers were written in Swift using
[OrcaSlicer, src/slic3r/Utils](https://github.com/OrcaSlicer/OrcaSlicer/tree/1ee0b730a1e6484e55a631dd567b41c986fc1d6a/src/slic3r/Utils)
(AGPL-3.0, commit `1ee0b730a1e6484e55a631dd567b41c986fc1d6a`) as the behavioral reference.

| Project | License | Looked up |
|---|---|---|
| [bambulab/BambuStudio](https://github.com/bambulab/BambuStudio) | AGPL-3.0 | protocol fields and controls |
| pavel0009/PocketSlice `d6b1259` | AGPL-3.0 | sending without developer mode |
| maziggy/bambuddy `a752b70` | AGPL-3.0 | FTPS behaviour and H2D storage |
| gccammelli/pandy `305b9b4` | MIT | iOS app for Bambu printers on the local network |
