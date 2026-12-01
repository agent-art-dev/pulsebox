# Pulsebox UX v5 – Aufnahme, Songs, FX-Slots, Steps, Ribbon

Leitprinzip: **so einfach wie möglich.** Jede Aktion hat sichtbares Feedback, jedes Ergebnis
hat einen festen, auffindbaren Ort. Fortgeschrittenes liegt hinter „Erweitert“.
Begriffe sind eindeutig (kein „REC“ mit zwei Bedeutungen).

## 1. Aufnahme – zwei klar getrennte Dinge
| Button | Bedeutung | Ergebnis landet in |
|---|---|---|
| **● Noten aufnehmen** (Pads-Kachel, „● Rec notes“, siehe §7) | Gespieltes (Pads, Keyboard, Ribbon, Touch-Pad-Noten, Knob-Motion) wird **ins aktuelle Pattern** geschrieben, während es läuft | im Pattern (sichtbar in Steps/Motion), Undo möglich |
| **⏺ Audio aufnehmen** (Kopfleiste, eigenes Symbol mit Timer) | nimmt den **hörbaren Master-Ausgang** (oder Mikrofon/Line-In, wählbar) als Audio auf | **Aufnahmen-Bibliothek** |

- Audio-Aufnahme: Start → läuft (Timer + Pegel in der Kopfleiste, roter Rahmen). **Pause** pausiert,
  **Stop** beendet und speichert **sofort automatisch** in der Bibliothek (Toast „Aufnahme gespeichert
  – Öffnen“). Keine Dialoge, nichts geht verloren.
- **Aufnahmen-Bibliothek** (Kachel „Aufnahmen“ + Seite): Liste aller Audio-Aufnahmen **und** Event-Aufnahmen
  mit Metadaten: Name (editierbar, Default „Aufnahme 2026-11-30 19:15“), **Datum/Uhrzeit**, **Quelle**
  (Master / Mikrofon / Resampling / Event-Recorder), Dauer, BPM, Pattern/Song, Abtastrate/Kanäle, Größe.
  Aktionen: ▶ Vorhören (mit Wellenform + Positionsanzeige), **Herunterladen (WAV)**, Umbenennen,
  Als Sample verwenden, Löschen (Undo-Toast). Persistenz: Web **IndexedDB** (Audio-Blobs!), nativ Dateien.
- Event-Recorder (Performance-Mitschnitt) ist ein Unterfall: Quelle „Events“, Abspielen = Wiedergabe in der App.

## 2. Ribbon
- Ribbon spielt live den **ausgewählten Part** (Name + Farbe sichtbar am Ribbon) im Kontext des laufenden
  Patterns (Hintergrund läuft weiter, wenn Play an ist).
- Aufnahme über den globalen **● Noten aufnehmen** (Pads-Kachel; der Ribbon-REC spiegelt ihn): Ribbon-Noten werden quantisiert in den ausgewählten
  Part des aktuellen Patterns geschrieben (bei gestopptem Transport: Hinweis „Starte Play, um aufzunehmen“
  bzw. Rec startet Play automatisch mit optionalem Vorzähler). Der eigene „REC“-Knopf im Ribbon entfällt
  bzw. ist nur ein Spiegel des globalen Rec-Zustands.
- Nach der Aufnahme sieht man die Noten sofort in der Steps-Kachel dieses Parts.

## 3. Songs – Playlist statt Expertenmaske
- **Song = geordnete Liste von Blöcken** (Pattern × Wiederholungen). Kachel zeigt eine horizontale
  Timeline der Blöcke (Pattern-Name, Farbe, ×N), der gerade spielende Block ist hervorgehoben.
- Bedienung: **+ Block** (Pattern auswählen) · Block antippen → Wiederholungen −/+ · ziehen zum Umsortieren ·
  wischen/Menü → Duplizieren/Löschen · **▶ Song abspielen** / ■ · Songname · **WAV exportieren**.
- Mehrere Songs: einfache Liste (neu, umbenennen, duplizieren, löschen).
- **Erweitert** (eingeklappt): Tempo pro Block, Transponierung pro Block, Mutes pro Block, Song-Events
  aufnehmen, „Nächster Song“. Song-Events-Aufnahme nur dort, mit Erklärung.

## 4. FX-Slots dynamisch
- Beliebig viele Slots von 1 bis **8** (Engine-Maximum): **+ Slot** / Slot entfernen / umsortieren.
- Routing pro Slot statt globaler Chain-Modi: **Eingang = „Parts“ oder „Slot n“** (Kette), Ausgang immer
  in den Mix (wenn nicht weiterverkettet). Parts wählen ihr Ziel per „FX: Aus / Slot 1…n“.
- Touch-Pad und Master-FX-Kachel können jeden Slot steuern. Leere Slots kosten keine CPU (Idle-Skip).
- Migration: bestehende 3 Slots + Chain-Modus → äquivalentes Slot-Routing (klanggleich).

## 5. Steps-Kachel
- Die Spur-Auswahl (Noten / Accent Drum / Accent Synth / Roll) muss sichtbar wirken: andere Farbe/Beschriftung
  pro Spur, Erklärzeile („Accent: Steps lauter spielen“), Accent-Pegel-Regler direkt in der Kachel, Roll-Steps
  sichtbar markiert. Part-Wahl in der Kachel ist synchron zur Sound-Kachel.
- Tippen setzt/löscht Steps, langes Drücken = Step-Detail. Playhead sichtbar.

## 6. Allgemein
- Jede Kachel hat einen kurzen Hilfetext (ⓘ im Kachelmenü).
- Leere Zustände erklären, was zu tun ist (z. B. „Noch keine Aufnahmen – tippe ⏺“).
- Alles mit Undo, wo Daten verändert werden; Toasts mit „Rückgängig“.

## 7. Noten aufnehmen in der Pads-Kachel (Nachtrag)
- Der REC-Knopf der Kopfleiste (neben STOP, ohne sichtbare Wirkung im Stopp-Zustand) entfällt.
  Noten-Aufnahme sitzt dort, wo gespielt wird: Knopf **„● Rec notes“** in der Pads-Kachel
  (Zeile über den Pads, Key `pads-rec`), aktiv = rot gefüllt, im Vorzähler blinkend.
- Verhalten (wie Ribbon-REC, `TransportController.toggleTake`): gestoppt → Play startet mit
  **1 Takt Vorzähler** (Metronom-Klick; Modus „Rec 2“ = 2 Takte, „Rec 0“ = ohne) und nimmt auf;
  läuft bereits → Overdub sofort; erneut tippen → Aufnahme aus, Transport läuft weiter.
  Ein Undo-Schritt pro Take. Tastatur: **Shift+R**.
- Statuszeile daneben: „Tap ● Rec notes to record …“ → „Count-in 3… then recording into 03 Bass“
  → „● Recording into 03 Bass – play pads or turn knobs“ (+ „· knob motion recording“, wenn
  Motion aufgenommen wird; im Trigger-Modus „into the pattern“, weil jedes Pad seinen Part spielt).
- Kopfleiste zeigt weiterhin „Count-in n“ / „Recording“ / „Rec armed“ im Pattern-Display.
- Frisch aufgenommene Steps blitzen in der Steps-Kachel kurz rot auf (`LiveRecorder.lastRecorded`).
