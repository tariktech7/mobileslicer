# Engine-Befehle und UI-Zuordnung

Referenz [orcaslicer-android, 16b00a0](https://github.com/LucasCoraca/orcaslicer-android/tree/16b00a0/mobile/core/src). Fundstellen relativ zu `mobile/core/src`. Die 298 Einträge stammen aus den Registrierungen in `Commands` und `PureCommands`. Ein Haken bezeichnet die typisierte Swift-Anbindung. Die native Umsetzung und die Abnahme der Ansichten stehen aus. Nur mit „pure“ markierte Befehle laufen ohne Engine-Thread.

## Abgleich mit UI-SPEC

- [ ] **Projekte** – `home.recent`, `project.new`, `project.load`, `project.save` und `prefs.get`. Import und Dateizugriff liegen in der App. STEP benötigt OCCT. Vorschaubilder und Verwaltung der letzten lokalen Dokumente fehlen im Gerüst.
- [ ] **Bearbeiten** – `project.state`, `selection.set`, `object.transform`, `object.lay_on_face`, `arrange`, `orient`, `plate.*`, `project.undo`, `project.redo`. Werkzeugleiste und numerische Eingabe über `gizmo.*`. Mehr über `menu.*`, `boolean.*`, `simplify.*`, `vlh.*`, `text.*`, `svg.*`, `object.load_part`, `objects.clone`, Spiegelung über `mirror`, `object.split`, `selection.delete`, `measure.*`. Malmodus und Pinsel über `paint.*` und `gizmo.set`.
- [x] **Einstellungen** – Prozesswerte mit sechs erzeugten Orca-Seiten, Favoriten, Suche und Profilwahl für Drucker, Filament und Prozess. Globale und objektbezogene Werte auf dem iPad. Quellen und Generator stehen in [SETTINGS-LAYOUT.md](SETTINGS-LAYOUT.md). Geräteabnahme folgt mit der Engine.
- [ ] **Slicen** – `slice.start`, `slice.cancel`, `slice.preview_shown`. Fortschritt, Warnungen und Ergebnis über Host-Ereignis `slice` mit Zeit, Gewicht, Kosten und Filamentlänge. `slice_finished` beendet den Lauf. Veraltete Ergebnisse über `project.state` → `plates[].sliced` verwerfen. Aktionsleiste und Ergebnisanzeige fehlen.
- [ ] **Vorschau und 3D** – direktes ABI aus Jni.cpp:116–150. `glCreated/glResize/glDraw`, `vpOrbit/Pan/Zoom/Pick/Drag*`, `vpView/ZoomTo/Overlay`, `vpLayers*`, `vpPaintTap`, `vpPreview` und `previewSet` für Schichten, Bewegungen und Farbmodus. Legende und Gestenzuordnung fehlen. Kein separater JSON-Befehl für das Rendering.
- [ ] **Pin-Fenster** – App-Zustand, Ecke, Größe, Freiraum, Persistenz und Wechsel zum letzten Tab fehlen. Der Kern hat einen gemeinsamen Viewport.
- [ ] **Drucker** – `device.state` und `printhost.*` für Orca-Hosts. Bambu, Moonraker und OctoPrint über PrinterKit. Status, Temperaturen, Restzeit, AMS, Pause, Fortsetzen, Stopp und Licht dort anbinden. Kamera-Stream, Bewegen, Lüfter und Ansichten fehlen.
- [ ] **Senden** – `project.export_sliced` und PrinterKit für Upload, Start, AMS-Zuordnung und Druckoptionen. Material-, Fach- und Modellwarnungen, Stopp-Bestätigung und Sendesheet fehlen. H2D mit Signaturpflicht nur hochladen. Alternative Orca-Hosts über `printhost.send_prepare`, `printhost.send`, `upload.*`.
- [ ] **iPad und Bedienung** – Navigation, Seitenleiste und Split View in SwiftUI. Werkzeugleiste, Pencil, Trackpad, Tastatur über `shortcuts.*` und Viewport-Eingaben ergänzen. Rasten, Fehlerzustände, Barrierefreiheit und Hell/Dunkel auf allen Zielgrößen prüfen.

## Registrierungen

### Projekte

**App-Information**

- [ ] `app.about` · About.cpp:58

**Archive und Profilimport**

- [ ] `zip.list` · Archives.cpp:111
- [ ] `zip.extract` · Archives.cpp:112
- [ ] `configs.import` · Archives.cpp:113

**Sicherung und Wiederherstellung**

- [ ] `project.restore_check` · Backup.cpp:73
- [ ] `project.restore` · Backup.cpp:84
- [ ] `project.backup_now` · Backup.cpp:95

**App-Konfiguration und Rückrufwarteschlange**

- [x] `core.call_after` · Core.cpp:99
- [ ] `app.get` · Core.cpp:264
- [ ] `app.set` · Core.cpp:265

**Zuletzt geöffnet und Startseite**

- [ ] `home.open` · Home.cpp:139
- [ ] `home.message` · Home.cpp:145
- [ ] `home.recent` · Home.cpp:146

**App-Optionen**

- [ ] `prefs.get` · Prefs.cpp:204
- [ ] `prefs.set` · Prefs.cpp:205
- [ ] `app.appearance` · Prefs.cpp:206

**Speichern und Export**

- [x] `project.save` · ProjectIO.cpp:347
- [x] `project.export_sliced` · ProjectIO.cpp:348
- [x] `export.stl` · ProjectIO.cpp:349
- [x] `export.generic_3mf` · ProjectIO.cpp:350

**Projektinformationen**

- [ ] `projectinfo.aux` · ProjectInfo.cpp:289
- [ ] `projectinfo.aux_set` · ProjectInfo.cpp:290
- [ ] `projectinfo.open` · ProjectInfo.cpp:291
- [ ] `projectinfo.message` · ProjectInfo.cpp:298
- [ ] `projectinfo.reload` · ProjectInfo.cpp:307

**Veröffentlichungsdialog**

- [ ] `publish.open` · PublishDialog.cpp:621
- [ ] `publish.action` · PublishDialog.cpp:645
- [ ] `publish.ok` · PublishDialog.cpp:672
- [ ] `publish.cancel` · PublishDialog.cpp:679
- [ ] `publish.export` · PublishDialog.cpp:680

**Tipps**

- [ ] `tips.get` · Tips.cpp:126
- [ ] `tips.action` · Tips.cpp:127

**Diagnose**

- [ ] `troubleshoot.open` · Troubleshoot.cpp:338
- [ ] `troubleshoot.action` · Troubleshoot.cpp:339
- [ ] `troubleshoot.write` · Troubleshoot.cpp:340

**Aktualisierungen**

- [ ] `update.check` · Updates.cpp:153
- [ ] `update.set` · Updates.cpp:154

**Webdialoge**

- [ ] `webdialog.open` · WebDialogs.cpp:529
- [ ] `webdialog.message` · WebDialogs.cpp:530
- [ ] `webdialog.close` · WebDialogs.cpp:531

**Einrichtung**

- [ ] `guide.open` · Guide.cpp:447
- [ ] `guide.message` · Guide.cpp:448
- [ ] `guide.cancelled` · Guide.cpp:449

### Bearbeiten

**Ausrichten**

- [ ] `align.state` · Align.cpp:201
- [ ] `align.run` · Align.cpp:201

**Anordnen und Zentrieren**

- [x] `arrange` · Arrange.cpp:446
- [ ] `fill_bed` · Arrange.cpp:447
- [x] `orient` · Arrange.cpp:448
- [ ] `object.center` · Arrange.cpp:449

**Montageansicht**

- [ ] `assemble.set` · Assemble.cpp:136
- [ ] `assemble.available` · Assemble.cpp:137

**Haftung und Brim-Ohren**

- [ ] `brim_ears.state` · BrimEars.cpp:409
- [ ] `brim_ears.set` · BrimEars.cpp:410
- [ ] `brim_ears.action` · BrimEars.cpp:411
- [ ] `brim_ears.tap` · BrimEars.cpp:412

**Zwischenablage**

- [ ] `clipboard.copy` · Clipboard.cpp:192
- [ ] `clipboard.cut` · Clipboard.cpp:193
- [ ] `clipboard.paste` · Clipboard.cpp:194
- [ ] `clipboard.can_paste` · Clipboard.cpp:195

**Werkzeugwahl, Transformation und Schnitt**

- [ ] `gizmo.set` · GizmoCommands.cpp:975
- [ ] `gizmo.info` · GizmoCommands.cpp:976
- [ ] `gizmo.input` · GizmoCommands.cpp:977
- [ ] `gizmo.cut_info` · GizmoCommands.cpp:978
- [ ] `gizmo.cut_set` · GizmoCommands.cpp:979
- [ ] `gizmo.cut_perform` · GizmoCommands.cpp:980
- [ ] `gizmo.cut_connectors_edit` · GizmoCommands.cpp:981
- [ ] `gizmo.cut_connector_tap` · GizmoCommands.cpp:982
- [ ] `gizmo.cut_connector_params` · GizmoCommands.cpp:983
- [ ] `gizmo.cut_connector_move` · GizmoCommands.cpp:984
- [ ] `gizmo.cut_part_toggle` · GizmoCommands.cpp:985
- [ ] `gizmo.cut_connectors_clear` · GizmoCommands.cpp:986
- [ ] `gizmo.cut_groove` · GizmoCommands.cpp:987
- [ ] `selection.transform_world` · GizmoCommands.cpp:988
- [ ] `selection.key_move` · GizmoCommands.cpp:989
- [ ] `selection.key_rotate` · GizmoCommands.cpp:990
- [ ] `object.lay_on_face` · GizmoCommands.cpp:991

**Platten und IMEX**

- [ ] `plate.imex_mode` · ImexPlate.cpp:428
- [ ] `imex.ghost` · ImexPlate.cpp:428
- [ ] `imex.ghost_set` · ImexPlate.cpp:428

**Schichtbereiche**

In **Bearbeiten → Objekt auswählen → Mehr → Höhenbereiche** lassen sich die Z-Grenzen und die Schichthöhe pro Bereich ändern. Sie gelten für alle Instanzen des ausgewählten Objekts. Öffnen ändert nichts. Ein neuer Bereich wird am Ende angefügt; bestehende Filamentzuordnungen und andere Bereichseinstellungen bleiben beim Bearbeiten erhalten.

Manuelle Gegenprobe: Auf einem Würfel zwei Bereiche anlegen, den zweiten auf 3 bis 5 mm und 0,16 mm Schichthöhe setzen. Eine Überschneidung mit dem ersten Bereich muss abgelehnt werden. Als 3MF sichern und wieder öffnen, zweiten Bereich entfernen und über **Mehr → Rückgängig** wiederherstellen. Mit einem passenden Druckerprofil slicen und den Schichtwechsel in der Vorschau prüfen. Kein Drucker ist dafür notwendig.

- [x] `layers.state` · Layers.cpp:198
- [x] `layers.add` · Layers.cpp:199
- [x] `layers.add_after` · Layers.cpp:200
- [x] `layers.delete` · Layers.cpp:201
- [x] `layers.edit` · Layers.cpp:202

**Variable Schichthöhe**

- [ ] `vlh.enable` · LayersEditing.cpp:370
- [ ] `vlh.state` · LayersEditing.cpp:371
- [ ] `vlh.command` · LayersEditing.cpp:372

**Messen**

- [ ] `measure.state` · MeasureGizmo.cpp:982
- [ ] `measure.tap` · MeasureGizmo.cpp:983
- [ ] `measure.command` · MeasureGizmo.cpp:984
- [ ] `measure.labels` · MeasureGizmo.cpp:985

**Kontextmenü und Formen**

- [ ] `menu.get` · Menu.cpp:1059
- [ ] `menu.run` · Menu.cpp:1060
- [ ] `object.scale_to_fit` · Menu.cpp:1061
- [ ] `object.add_shape` · Menu.cpp:1062

**Boolesche Operationen**

- [ ] `boolean.open` · MeshBooleanGizmo.cpp:304
- [ ] `boolean.close` · MeshBooleanGizmo.cpp:305
- [ ] `boolean.state` · MeshBooleanGizmo.cpp:306
- [ ] `boolean.set` · MeshBooleanGizmo.cpp:307
- [ ] `boolean.tap` · MeshBooleanGizmo.cpp:308
- [ ] `boolean.apply` · MeshBooleanGizmo.cpp:309

**Objektwerte**

- [ ] `table.get` · ObjectTable.cpp:176
- [ ] `table.set` · ObjectTable.cpp:177
- [ ] `table.reset` · ObjectTable.cpp:178

**Stützen, Naht und Farbe malen**

- [ ] `paint.set` · Painter.cpp:848
- [ ] `paint.state` · Painter.cpp:854
- [ ] `paint.erase_all` · Painter.cpp:855
- [ ] `paint.gap_fill` · Painter.cpp:856

**Reinigungsturm**

- [ ] `wipe_tower.move` · PrimeTower.cpp:366

**Projekt öffnen, Objekte, Platten und Verlauf**

- [ ] `plate.move_front` · Project.cpp:1172
- [x] `project.state` · Project.cpp:1173
- [x] `project.new` · Project.cpp:1174
- [x] `project.load` · Project.cpp:1175
- [x] `project.undo` · Project.cpp:1176
- [x] `project.redo` · Project.cpp:1177
- [x] `selection.set` · Project.cpp:1178
- [ ] `selection.all` · Project.cpp:1179
- [x] `selection.delete` · Project.cpp:1180
- [ ] `selection.translate` · Project.cpp:1181
- [ ] `objects.delete_all` · Project.cpp:1182
- [x] `objects.clone` · Project.cpp:1183. Unter **Bearbeiten → Mehr → Duplizieren** zählt das Original mit. 2 bis 50 Stück entsprechen 1 bis 49 neuen Kopien in einem einzigen Aufruf. Anordnen bleibt ein eigener Schritt.
- [ ] `objects.instances` · Project.cpp:1184
- [x] `object.transform` · Project.cpp:1185
- [ ] `project.nearest_empty_cell` · Project.cpp:1186
- [x] `object.transform_get` · Project.cpp:1192
- [x] `object.rename` · Project.cpp:1193
- [ ] `object.extruder` · Project.cpp:1194
- [ ] `object.printable` · Project.cpp:1195
- [ ] `object.split` · Project.cpp:1196
- [x] `plate.add` · Project.cpp:1197
- [x] `plate.duplicate` · Project.cpp:1198
- [x] `plate.delete` · Project.cpp:1199
- [x] `plate.select` · Project.cpp:1200
- [x] `plate.set` · Project.cpp:1201
- [ ] `plate.dialog` · Project.cpp:1202
- [ ] `plate.dialog_apply` · Project.cpp:1203
- [ ] `plate.get` · Project.cpp:1204

**Geometrie ersetzen und Teile laden**

- [ ] `object.reload` · Reload.cpp:414
- [ ] `object.reload_all` · Reload.cpp:415
- [ ] `object.replace` · Reload.cpp:416
- [ ] `object.replace_all` · Reload.cpp:417
- [ ] `object.load_part` · Reload.cpp:418

**Schnittansicht**

- [ ] `section.state` · SectionView.cpp:173
- [ ] `section.set` · SectionView.cpp:174
- [ ] `section.toggle` · SectionView.cpp:178
- [ ] `section.align` · SectionView.cpp:182

**Vereinfachen**

- [ ] `simplify.state` · Simplify.cpp:320
- [ ] `simplify.set` · Simplify.cpp:321
- [ ] `simplify.apply` · Simplify.cpp:322

**Schnellzugriff**

- [ ] `speeddial.settings` · SpeedDial.cpp:259
- [ ] `speeddial.toggle_developer_mode` · SpeedDial.cpp:259

**SVG**

- [ ] `svg.open` · SvgGizmo.cpp:551
- [ ] `svg.state` · SvgGizmo.cpp:552
- [ ] `svg.set` · SvgGizmo.cpp:553
- [ ] `svg.file` · SvgGizmo.cpp:554

**Text**

- [ ] `text.open` · TextGizmo.cpp:948
- [ ] `text.state` · TextGizmo.cpp:949
- [ ] `text.set` · TextGizmo.cpp:950
- [ ] `text.style` · TextGizmo.cpp:951
- [ ] `text.fonts` · TextGizmo.cpp:952

**Textur und UV-Bearbeitung**

- [ ] `texdisp.uv` · TextureDisp.cpp:1568
- [ ] `texdisp.adjust` · TextureDisp.cpp:1569
- [ ] `texdisp.prepare` · TextureDisp.cpp:1570
- [ ] `texdisp.state` · TextureDisp.cpp:1571
- [ ] `texdisp.add_layer` · TextureDisp.cpp:1572
- [ ] `texdisp.remove_layer` · TextureDisp.cpp:1573
- [ ] `texdisp.move_layer` · TextureDisp.cpp:1574
- [ ] `texdisp.activate` · TextureDisp.cpp:1575
- [ ] `texdisp.set_texture` · TextureDisp.cpp:1576
- [ ] `texdisp.import_texture` · TextureDisp.cpp:1588
- [ ] `texdisp.remove_texture` · TextureDisp.cpp:1596
- [ ] `texdisp.layer` · TextureDisp.cpp:1617
- [ ] `texdisp.projector` · TextureDisp.cpp:1619
- [ ] `texdisp.adjust_placement` · TextureDisp.cpp:1647
- [ ] `texdisp.capture_view` · TextureDisp.cpp:1664
- [ ] `texdisp.options` · TextureDisp.cpp:1677
- [ ] `texdisp.select_all` · TextureDisp.cpp:1678
- [ ] `texdisp.bake` · TextureDisp.cpp:1679
- [ ] `texdisp.cancel` · TextureDisp.cpp:1687 · pure

**Ansichtsoptionen**

- [ ] `view.options` · ViewOptions.cpp:82
- [ ] `view.set` · ViewOptions.cpp:83

### Einstellungen

**Leistungsmessung**

- [ ] `benchmark.start` · Benchmark.cpp:328
- [ ] `benchmark.cancel` · Benchmark.cpp:329

**Kalibrierung**

- [ ] `calib.dialog` · Calibration.cpp:490
- [ ] `calib.run` · Calibration.cpp:491
- [ ] `calib.update` · Calibration.cpp:492

**Orca-Cloud und Profilabgleich**

- [ ] `cloud.state` · Cloud.cpp:629
- [ ] `cloud.open_pane` · Cloud.cpp:630
- [ ] `cloud.close_pane` · Cloud.cpp:631
- [ ] `cloud.pane_message` · Cloud.cpp:632
- [ ] `cloud.sync` · Cloud.cpp:634
- [ ] `cloud.logout` · Cloud.cpp:644
- [ ] `cloud.conflict` · Cloud.cpp:650
- [ ] `cloud.delete_preset` · Cloud.cpp:659

**Druckerprofil anlegen**

- [ ] `create_printer.open` · CreatePrinter.cpp:383
- [ ] `create_printer.page1` · CreatePrinter.cpp:384
- [ ] `create_printer.page2` · CreatePrinter.cpp:385
- [ ] `create_printer.create` · CreatePrinter.cpp:386
- [ ] `create_printer.close` · CreatePrinter.cpp:387

**Profilpaket exportieren**

- [ ] `bundle.state` · ExportBundle.cpp:154
- [ ] `bundle.export` · ExportBundle.cpp:155

**Filamente, Mischungen und Spülen**

- [ ] `filaments.add` · Filaments.cpp:1394
- [ ] `filaments.delete` · Filaments.cpp:1395
- [ ] `filaments.merge` · Filaments.cpp:1399
- [ ] `filaments.auto_flush` · Filaments.cpp:1401
- [ ] `mixed.add` · Filaments.cpp:1402
- [ ] `mixed.edit` · Filaments.cpp:1403
- [ ] `mixed.delete` · Filaments.cpp:1404
- [ ] `mixed.delete_last` · Filaments.cpp:1405
- [ ] `mixed.remove_all` · Filaments.cpp:1411
- [ ] `filaments.decompose` · Filaments.cpp:1413
- [ ] `filaments.state` · Filaments.cpp:1414
- [ ] `purge_mode.get` · Filaments.cpp:1416
- [ ] `purge_mode.set` · Filaments.cpp:1433
- [ ] `texture.cancel` · Filaments.cpp:1637 · pure
- [ ] `mixed.blend` · Filaments.cpp:1637 · pure
- [ ] `mixed.lerp` · Filaments.cpp:1637 · pure
- [ ] `mixed.lerp_ramp` · Filaments.cpp:1637 · pure
- [ ] `mixed.curve` · Filaments.cpp:1637 · pure
- [ ] `mixed.triangle` · Filaments.cpp:1637 · pure

**G-Code-Platzhalter**

- [ ] `gcode.placeholders` · GCodePlaceholders.cpp:214
- [ ] `gcode.describe` · GCodePlaceholders.cpp:215

**IMEX-Modi**

- [ ] `imex.state` · IMEXModes.cpp:326
- [ ] `imex.edit` · IMEXModes.cpp:327

**Tastaturkürzel**

- [ ] `shortcuts.table` · KeyShortcuts.cpp:250
- [ ] `shortcuts.labels` · KeyShortcuts.cpp:252
- [ ] `shortcuts.app_bool` · KeyShortcuts.cpp:259
- [ ] `shortcuts.match` · KeyShortcuts.cpp:260
- [ ] `shortcuts.pages` · KeyShortcuts.cpp:262
- [ ] `shortcuts.capture_open` · KeyShortcuts.cpp:301
- [ ] `shortcuts.capture` · KeyShortcuts.cpp:311
- [ ] `shortcuts.apply` · KeyShortcuts.cpp:322
- [ ] `shortcuts.reset` · KeyShortcuts.cpp:329

**Profilmigration**

- [ ] `presets.migrate_legacy` · LegacyPresets.cpp:68

**Plugins, gemäß E7 deaktiviert**

- [ ] `plugins.status` · Plugins.cpp:158
- [ ] `plugins.pages` · Plugins.cpp:264
- [ ] `plugins.page_open` · Plugins.cpp:276
- [ ] `plugins.page_message` · Plugins.cpp:297
- [ ] `plugins.page_close` · Plugins.cpp:311
- [ ] `plugins.refresh` · Plugins.cpp:361
- [ ] `plugins.open_hub` · Plugins.cpp:362
- [ ] `plugins.install_local` · Plugins.cpp:363
- [ ] `plugins.pick` · Plugins.cpp:431

**Plugin-Fenster, gemäß E7 deaktiviert**

- [ ] `plugins.window_message` · PluginsUi.cpp:607
- [ ] `plugins.window_close` · PluginsUi.cpp:621
- [ ] `plugins.dock_message` · PluginsUi.cpp:634
- [ ] `plugins.dock_close` · PluginsUi.cpp:650
- [ ] `plugins.progress_cancel` · PluginsUi.cpp:663
- [ ] `plugins.notification_click` · PluginsUi.cpp:669

**Drucker-, Filament- und Prozessprofile**

- [ ] `presets.filament_count` · Presets.cpp:586
- [ ] `presets.filament_color` · Presets.cpp:587
- [x] `presets.list` · Presets.cpp:588
- [x] `presets.state` · Presets.cpp:589
- [x] `presets.select` · Presets.cpp:590
- [ ] `presets.bed_type` · Presets.cpp:591
- [ ] `presets.validate_name` · Presets.cpp:592
- [ ] `presets.suggest_name` · Presets.cpp:593
- [x] `presets.save` · Presets.cpp:594
- [ ] `presets.delete` · Presets.cpp:595
- [ ] `presets.discard` · Presets.cpp:596

**Schema, Werte, Änderungen und Rücksetzen**

- [x] `objconfig.get` · Settings.cpp:818
- [x] `objconfig.set` · Settings.cpp:819
- [x] `objconfig.reset` · Settings.cpp:820
- [ ] `layout.lists` · Settings.cpp:821
- [ ] `bedshape.load_stl` · Settings.cpp:822
- [ ] `bedshape.strings` · Settings.cpp:823
- [x] `config.schema` · Settings.cpp:824
- [x] `config.get` · Settings.cpp:825
- [x] `config.set` · Settings.cpp:826
- [x] `config.reset` · Settings.cpp:827
- [x] `config.set_mode` · Settings.cpp:828

### Vorschau

**G-Code und OBJ-Export**

- [ ] `preview.gcode_lines` · Preview.cpp:855
- [ ] `preview.export_obj` · Preview.cpp:873

**Slicen, Abbruch und Export**

- [x] `slice.start` · Slicer.cpp:302
- [ ] `slice.preview_shown` · Slicer.cpp:303
- [x] `slice.cancel` · Slicer.cpp:304
- [x] `slice.export_gcode` · Slicer.cpp:305
- [x] `slice.gcode_name` · Slicer.cpp:306

**Schichtwechsel und Pausen**

- [ ] `ticks.get` · Ticks.cpp:154
- [ ] `ticks.change` · Ticks.cpp:155

### Drucker

**Host-Anmeldung**

- [ ] `printhost.auth_cancel` · CloudHosts.cpp:79

**Senden und Warteschlange**

- [ ] `device.state` · Device.cpp:371
- [ ] `printhost.send_prepare` · Device.cpp:372
- [ ] `printhost.send` · Device.cpp:373
- [ ] `upload.cancel` · Device.cpp:374
- [ ] `upload.jobs` · Device.cpp:375

**Netzwerktest**

- [ ] `nettest.open` · NetworkTest.cpp:156
- [ ] `nettest.start` · NetworkTest.cpp:157
- [ ] `nettest.close` · NetworkTest.cpp:158

**Druckserver verwalten**

- [ ] `printhost.dialog` · PhysicalPrinter.cpp:486
- [ ] `printhost.set` · PhysicalPrinter.cpp:487
- [ ] `printhost.test` · PhysicalPrinter.cpp:488
- [ ] `printhost.logout` · PhysicalPrinter.cpp:489
- [ ] `printhost.refresh` · PhysicalPrinter.cpp:490
- [ ] `printhost.browse` · PhysicalPrinter.cpp:491
- [ ] `printhost.pick` · PhysicalPrinter.cpp:492
- [ ] `printhost.ok` · PhysicalPrinter.cpp:493
- [ ] `printhost.close` · PhysicalPrinter.cpp:494
