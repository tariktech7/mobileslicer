# Contributing

Contributions are welcome in English or German. *Beiträge sind auf Deutsch oder Englisch willkommen, die Regeln auf Deutsch stehen in [CLAUDE.md](CLAUDE.md).*

## Rules

1. **Nothing private.** This project is public and stays public in its history. Never post passwords, API keys, printer access codes, serial numbers, IP addresses, real names or your own print files, in code, issues or screenshots. Run this before every commit:

   ```
   python tools/check_private.py
   ```

2. **A print never starts without the user confirming it.** No telemetry, no ads, no accounts.
3. **No Bambu Lab binaries, no extracted keys,** no way around their authorization.
4. **One pull request, one topic.** Say what it does, how you tested it and what is untested. Please open an issue first for bigger changes.
5. **Changes to the Orca core** are patches in `engine/patches/`, never copies of its source.
6. **Texts in the app** use `tr("…")` with the German text as key and the English one in `app/Sources/EngineClient/Resources/English.json`. If you don't speak German, write English and say so, we add the rest.

This repository is published from an internal project. Accepted pull requests are taken over there and appear, with credit, in the next version. They are not merged here directly.

Security problems: please [report them privately](https://github.com/tariktech7/mobileslicer/security/advisories/new).

## Let your AI help

You don't have to be a programmer. If you use an AI that can work with code, like Claude Code, Codex or Gemini, give it this:

```
Look at https://github.com/tariktech7/mobileslicer. Read CLAUDE.md and CONTRIBUTING.md first and follow them.
Pick one open task from the list in CONTRIBUTING.md, tell me what you want to change, then do it and test it.
Run python tools/check_private.py before you commit. Open one pull request that says what you tested and what you didn't.
```

Please try the result yourself before you send it in, and say in the pull request that an AI wrote it.

## Where help is useful

These are suggestions. If you have your own idea, go for it.

**Without code**
- Slice for a printer other than the Bambu Lab H2D, check the G-code in the preview, print it with someone nearby and report how it went.
- Try sending to other Bambu Lab printers (X1, P1, A1, H2S). Only the H2D is tested.
- Print from the app on any printer that isn't a Bambu Lab: Klipper, OctoPrint, PrusaLink, Duet, Creality, Elegoo, Flashforge and more. All of them are only tested against simulated printers, and so are tool changers and the camera.
- Open your own STEP, OBJ, GLB, FBX or SVG files and tell us what goes wrong.
- Try big or unusual 3MF projects. Describe the file, please don't upload private ones.
- Tell us whether the app starts on iOS 17.

**With code**
- iOS 17: since 1.1.5 the app no longer links `SwiftUICore`, which should let it start there. Nobody has tried it on a device yet.
- Purge volumes and wipe tower controls. Height ranges are available under **Edit → More** since 1.1.7.
- Slice every non-empty plate in one go. Keep cancel, warnings and export specific to each plate.
- Import OBJ materials from a companion MTL file selected by the user.
- Finding more printers in the Wi-Fi: `PrinterFinder.swift` knows Bambu Lab, Klipper, OctoPrint and PrusaLink.
- More languages: `English.json` shows all texts. The app only knows English and German so far.
- Building on a Mac or another Linux distribution, see [BUILDING.md](BUILDING.md).
