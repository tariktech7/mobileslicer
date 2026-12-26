# Drucker-Sync

Der Druckerbereich nutzt den lesenden MQTT-Verbindungsaufbau von PrinterKit. Die App speichert Seriennummer und Zugangscode im lokalen iOS-Schlüsselbund. Im ersten Verbindungstest wird der SHA-256-Fingerabdruck bestätigt. Eine Änderung am Zertifikat führt zum Abbruch. Status und verbaute Platte bleiben je Drucker lokal gespeichert. Beim erneuten Synchronisieren fordert PrinterKit den aktuellen Status an.

## Abgleich

- `SyncFilamentIDs` liest `printers/bambu_filament_ids.json` aus den Engine-Ressourcen. Kennungen ohne Übersetzung bleiben erhalten. Gewählt werden ausschließlich verfügbare, zum Projektgerät kompatible Orca-Profile. Bei mehreren Treffern bleibt die Auswahl offen, solange das Projektprofil den Treffer nicht eindeutig macht. Orcas Systemprofile und deren Varianten liefern die Zuordnung. [Orca-Ressource am Engine-Commit](https://github.com/OrcaSlicer/OrcaSlicer/blob/1ee0b730a1e6484e55a631dd567b41c986fc1d6a/resources/printers/bambu_filament_ids.json)
- Den verbauten Plattentyp gibt der Nutzer an. Ein vorhandenes 3MF-Projekt mit abweichender Platte löst eine Rückfrage aus. Auf ein leeres Projekt oder eine importierte Geometrie kann die angegebene Platte direkt angewandt werden.
- Die vorgeschlagene Filamentübernahme zeigt die vorhandenen Projektfarben, Fächer, Profile und Warnungen. Erst die Bestätigung ändert Profile und Farben über `EngineClient`. In einem leeren Projekt können zusätzliche Plätze angelegt werden. Gemischte Filamente und nicht eindeutig auflösbare Zuordnungen bleiben erhalten.
- Unbekannte Zuordnungen bleiben sichtbar. PrinterKit führt kein Druckermodell im Status. Deshalb wird das Modell ausdrücklich aus vorhandenen Orca-Druckerprofilen gewählt. Bei automatischer Düsenwahl kann die Engine die Düsenzuordnung erst beim Slicen bestimmen.
- Vor Slicen und Export prüfen App und Engine den gewählten Drucker gegen das Projekt. Der Abgleich enthält keine Drucksteuerung und keinen Datei-Upload.

## Prüfung

`app/check.sh` führt die UI-freien Tests aus und baut das iOS-Ziel. Zur Geräteabnahme gehören Schlüsselbund, Zertifikatsfrage, Verbindung bei App-Start, Offline-Stand, Wiederverbinden, AMS-Düsenzuordnung und ein 3MF mit abweichender Platte sowie bestehenden Farben.
