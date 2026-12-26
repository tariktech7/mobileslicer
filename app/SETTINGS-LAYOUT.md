# Prozesslayout

`Sources/EngineClient/Resources/ProcessLayout.json` enthält die sechs Prozessseiten aus Orcas `TabPrint::build`. Der Generator behält Seiten-, Gruppen- und Schlüsselreihenfolge bei. Mehrfachzeilen werden nacheinander aufgefächert. Trennlinien haben keinen Schlüssel. Falls der Desktop einen Schlüssel mehrfach platziert, behält die App dessen erste Position.

## Quellen

- [OrcaSlicer Tab.cpp](https://github.com/OrcaSlicer/OrcaSlicer/blob/1ee0b730a1e6484e55a631dd567b41c986fc1d6a/src/slic3r/GUI/Tab.cpp) am Commit `1ee0b730a1e6484e55a631dd567b41c986fc1d6a`, AGPL-3.0. Git-Blob `9d67e7c0fba824e0232be59996780bc8101c170b`.
- [Generator und Layout-Overrides](https://github.com/LucasCoraca/orcaslicer-android/tree/16b00a0/mobile) aus dem Android-Port am Commit `16b00a0`, AGPL-3.0. Der Originalgenerator läuft aus der vorhandenen Referenz.
- [Deutscher Orca-Katalog](https://github.com/OrcaSlicer/OrcaSlicer/blob/1ee0b730a1e6484e55a631dd567b41c986fc1d6a/localization/i18n/de/OrcaSlicer_de.po) am selben Commit. Die Seiten- und Gruppennamen stehen in `tools/process_layout_de.json`. Namen, Werte und Beschreibungen der Felder liefert die Engine.

Vom Projektordner mit dem festgelegten Orca-Checkout ausführen. Das Skript bestätigt den Blob und ruft den Referenzgenerator auf.

```bash
python app/tools/generate_settings_layout.py /pfad/zum/orcaslicer-src
python app/tools/generate_settings_layout.py /pfad/zum/orcaslicer-src --check
```

Der Generator vergleicht seine Schlüssel mit den Rohdaten aus `Tab.cpp`. Der Swift-Test gleicht die 374 Schlüssel der gebündelten Datei mit der separat erzeugten Referenzliste ab. `app/check.sh` führt die Tests unter Linux aus und baut das iOS-Ziel. Die Vorschau der Füllmuster ist schematisch und dient der Auswahl.
