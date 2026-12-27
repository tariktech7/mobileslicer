<p align="center"><img src="docs/titelbild.png" alt="MobileSlicer: 3D-Modelle direkt auf iPhone und iPad slicen" width="100%"></p>

<p align="center">
  <a href="https://github.com/tariktech7/mobileslicer/releases/latest"><img src="https://img.shields.io/github/v/release/tariktech7/mobileslicer?label=Version&color=2ead6b&style=flat-square" alt="Neueste Version"></a>
  <img src="https://img.shields.io/badge/iPhone%20und%20iPad-Testversion-12241b?style=flat-square" alt="Testversion für iPhone und iPad">
  <a href="LICENSE"><img src="https://img.shields.io/badge/Lizenz-AGPL--3.0-12241b?style=flat-square" alt="Lizenz AGPL-3.0"></a>
</p>

MobileSlicer öffnet STL- und 3MF-Dateien, bearbeitet sie und macht daraus eine fertige Druckdatei, alles auf dem Gerät. Im Inneren arbeitet die Engine von [OrcaSlicer](https://github.com/OrcaSlicer/OrcaSlicer).

*A 3D printing slicer for iPhone and iPad, built on the OrcaSlicer engine. Test version, in English and German.*

| Modell | Druckwege | Schicht für Schicht |
|:---:|:---:|:---:|
| <img src="docs/modell.png" alt="Grüne Modelle auf der Druckplatte" width="280"> | <img src="docs/druckwege.png" alt="Dieselben Modelle als Druckwege, nach Linientyp gefärbt" width="280"> | <img src="docs/schicht.png" alt="Vase auf halber Höhe aufgeschnitten, die Füllung ist sichtbar" width="280"> |

<p align="center"><sub>Gezeichnet mit der 3D-Ansicht der App.</sub></p>

## Installieren

1. [AltStore](https://altstore.io) oder [SideStore](https://sidestore.io) auf dem iPhone oder iPad einrichten.
2. Dort unter **Quellen** diese Adresse hinzufügen:

   ```
   https://raw.githubusercontent.com/tariktech7/mobileslicer/main/apps.json
   ```

3. MobileSlicer installieren. Neue Versionen erscheinen danach als Update.

Die App-Datei gibt es auch einzeln unter [Releases](https://github.com/tariktech7/mobileslicer/releases/latest).

## Was die App kann

**Bearbeiten.** Bewegen, drehen, skalieren, schneiden, auf eine Fläche legen, anordnen und mehrere Platten nutzen. Farbe, Stützen und Naht lassen sich direkt auf das Modell malen.

**Einstellen.** Die Profile und Einstellungen von OrcaSlicer, sortiert wie am PC. Wände, Schichthöhe und Füllung liegen zusätzlich unter „Favorites“ (Deutsch: „Häufig“).

**Prüfen.** Druckwege nach Linientyp, Tempo oder Filament ansehen und mit dem Regler durch die Schichten gehen.

**Abgleichen.** Filamente im AMS und die Düsen eines Bambu-Lab-Druckers im Heimnetz auslesen und ins Projekt übernehmen. Getestet bisher nur mit dem H2D.

**Senden.** Die fertige Druckdatei per WLAN auf den Speicher eines Bambu-Lab-Druckers laden, ohne LAN-only-Modus. Ganz neu und bisher kaum erprobt.

**Kalibrieren.** Testdrucke unter anderem für Temperatur, Fluss, Pressure Advance und Rückzug.

**Sprache.** Englisch ist voreingestellt, Deutsch wählst du unter Projekte über das Zahnrad.

## Stand

> [!WARNING]
> MobileSlicer ist eine frühe Testversion. Sieh dir jede Druckdatei vor dem Start in der Vorschau an und bleib beim ersten Druck dabei.

- **Der Druckstart** geht noch nicht aus der App heraus. Sie lädt die Datei auf den Drucker, gestartet wird in Bambu Handy oder am Display.
- **STEP-Dateien** lassen sich noch nicht öffnen.
- **iOS 17** ist ungetestet, vermutlich braucht die App iOS 18 oder neuer.

Etwas klappt nicht? Beschreib es am besten mit einem Screenshot unter [Issues](https://github.com/tariktech7/mobileslicer/issues).

## Quellcode

| Ordner | Inhalt |
|---|---|
| [`app`](app) | die App in SwiftUI |
| [`engine`](engine) | Bau der OrcaSlicer-Engine für iOS, samt Anpassungen |
| [`PrinterKit`](PrinterKit) | Verbindung zu den Druckern |

Zu jeder Version gehört der Stand mit dem gleichnamigen Tag. Wie die Engine gebaut wird, steht in [engine/README.md](engine/README.md).

## Lizenz und Dank

[AGPL-3.0](LICENSE). MobileSlicer baut auf [OrcaSlicer](https://github.com/OrcaSlicer/OrcaSlicer) und dem [Android-Port von LucasCoraca](https://github.com/LucasCoraca/orcaslicer-android) auf. Alle verwendeten Projekte stehen in [THIRD_PARTY.md](THIRD_PARTY.md).

Kein Produkt von Bambu Lab oder OrcaSlicer und nicht mit ihnen verbunden.
