# Third-party code

**In the app**

| Project | License | Used for |
|---|---|---|
| [OrcaSlicer](https://github.com/OrcaSlicer/OrcaSlicer) `1ee0b73` | AGPL-3.0 | engine, profiles, 3D view, fonts and other resources. It is based on Bambu Studio, PrusaSlicer and Slic3r |
| [LucasCoraca/orcaslicer-android](https://github.com/LucasCoraca/orcaslicer-android) `16b00a0` | AGPL-3.0 | mobile core `mobile/core` and its patch for OrcaSlicer |

The libraries OrcaSlicer needs (Boost, CGAL, TBB, OpenSSL, curl and others) are downloaded and built by the scripts `engine/build-deps-ios.sh` and `engine/build-curl-ios.sh`, with versions and sources listed there. Our own changes are in `engine/patches/`.

**Read for reference, no code included**

| Project | License | Looked up |
|---|---|---|
| [bambulab/BambuStudio](https://github.com/bambulab/BambuStudio) | AGPL-3.0 | protocol fields and controls |
| pavel0009/PocketSlice `d6b1259` | AGPL-3.0 | sending without developer mode |
| maziggy/bambuddy `a752b70` | AGPL-3.0 | FTPS behaviour and H2D storage |
| gccammelli/pandy `305b9b4` | MIT | iOS app for Bambu printers on the local network |
