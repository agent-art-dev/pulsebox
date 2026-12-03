# Pulsebox v2 – Feature-Katalog

Ziel: Alle musikalisch relevanten Funktionen klassischer Hardware-Grooveboxen (Groovebox + Sampler)
als Software. Eigenes Design, eigene Namen und Klänge (keine Herstellermarken oder -samples).
Hardware-Spezifika werden auf App-Äquivalente abgebildet oder bewusst ausgelassen.

Legende: **E** = C++-Engine, **D** = Dart-Logik (Controller/Model), **U** = UI

## 1. Struktur
| Funktion | Umsetzung | Ort |
|---|---|---|
| 16 Parts pro Pattern | 16 Parts | E D U |
| Pattern-Länge 1–4 Takte (LENGTH), BEAT | 128 Steps, Länge 1–8 Takte (graue Takt-Buttons verlängern das Pattern: wiederholen oder leer; Long-Press = Länge setzen); Beat 16tel / 32tel / 8tel-Triole / 16tel-Triole | E D U |
| Step-Button (Takt/Oktave wählen) | Bar-Selector 1–8 (Sequencer-Modus) bzw. Oktave (Keyboard/Chord) | D U |
| LAST STEP pro Part (Polymetrik) | Eigene Part-Länge 1–128 Steps („LEN“ in der Steps-Kachel); der Part loopt unabhängig vom Pattern (`PE_P_PART_LENGTH`) | E D U |
| 250 Patterns, Name, Write, Copy (Shift+Write) | 250 Slots, Name, „Write“, „Save as…“ (Copy) | D U |
| Pattern während Playback wechseln | Wechsel am Pattern-Ende (Engine-Double-Buffer) | E D |
| PATTERN LEVEL | Pattern-Lautstärke | E D U |
| SWING | −0.75…+0.75 | E D U |
| GROOVE TYPE / DEPTH | Groove-Templates (Timing+Velocity), Tiefe | E D U |
| KEY / SCALE | pro Pattern, für Keyboard, Chord, Touch-Scale | D U |
| CHAIN REPEAT / CHAIN TO | Song-artige Verkettung | D U |
| Pattern Chain / Arrangement | Song = Blöcke (Pattern × Wiederholungen), Breite ∝ Takte; „+ Song“ an jeder Pattern-Zeile; **● REC** im Song-Tile nimmt live gespielte Pattern-Wechsel als Song auf (jeder Loop = Position, Wiederholungen = Block, ein Undo-Schritt) | D U |

## 2. Klangerzeugung pro Part (Edit-Section)
| Funktion | Umsetzung | Ort |
|---|---|---|
| Oscillator-Typ (Saw, Square, Noise, PCM …) | Oszillator-Tabelle: Analog (Saw, Square, Pulse, Triangle, Sine, Supersaw, Sync, Ring, FM, Noise …), Drum-Modelle (Kick ×n, Snare ×n, Hats, Clap, Tom, Rim, Cowbell, Cymbal …), User-Sample, Audio In | E |
| Pitch / Glide (Shift) | ±24 HT / Glide | E U |
| Osc Edit | modellabhängig (Pulsbreite, Detune, FM-Index, Tone …); Sample: Startpunkt + Richtung | E |
| Filter: Cutoff, Resonance, EG Int, LPF/HPF/BPF + Typen | Filter-Tabelle (mehrere LP/HP/BP-Charaktere + Off) | E U |
| Modulation: Typ, Depth, Speed | Mod-Tabelle (LFO-Formen × Ziele, EG-Modulationen, tempo-sync); Live-Anzeige der LFO-Kurve + Statuszeile; Ziel/Sync wählen schaltet MOD ein (Triangle, 50 %); Cutoff-Modulation ohne Filter läuft durch einen Tiefpass | E U |
| Amp/EG: Level, Pan, Attack, Decay/Release, Amp-EG on/off | klassisches Verhalten; bei Samples & Amp-EG off: Decay = Gate-Time | E U |
| MFX Send (on/off) | Part läuft durch Master-FX | E U |
| Insert FX: Typ, Edit, On | IFX-Tabelle (Distortion, Bitcrusher, Compressor, EQ-Boost, Chorus, Flanger, Phaser, Ring-Mod, Auto-Pan, Tremolo …) | E U |
| VOICE ASSIGN (Mono1/Mono2/Poly1/Poly2) | Mono-Retrig, Mono-Legato, Poly 4 Stimmen, Poly 4 Stimmen ohne Retrigger-Steal | E D U |

## 3. Master-FX & Touch-Pad
| Funktion | Umsetzung | Ort |
|---|---|---|
| MFX-Typen, Touch-Pad X/Y, Master-FX on/off, MFX Hold | MFX-Tabelle (Delays, Reverbs, Filter-Sweeps, LoFi, Chorus/Flanger/Phaser, Looper/Roll, Pitch-Shift-Delay, Compressor …) | E D U |
| Touch Scale (Key/Scale, Range) | X = Note auf Skala über Range, Y = Cutoff | D U |
| Gate Arp (X = Gate-Speed, Y = Gate-Länge, Arp-Typen) | Arp-Engine in der Engine (tempo-synchron), Typen-Tabelle | E D U |

## 4. Pad-Modi
| Funktion | Umsetzung | Ort |
|---|---|---|
| Trigger | Pads spielen Parts 1–16 | D U |
| Sequencer | Step-Eingabe für gewählten Part, aktueller Takt | D U |
| Keyboard | Skala/Key des Patterns, Oktave per Step-Buttons | D U |
| Chord | Akkord-Pads, CHORD SET-Variationen, Key/Scale | D U |
| Step Jump | gehaltene Steps loopen | E D U |
| Pattern Set | 4 Gruppen × 16 Pads = 64 Pattern-Zuordnungen | D U |
| Part Mute | Mute-Modus | D U |
| Part Erase | beim Halten werden Noten des Parts während Playback gelöscht | D U |

## 5. Aufnahme & Editing
| Funktion | Umsetzung | Ort |
|---|---|---|
| Realtime-Recording (Pads, Touch-Pad) | quantisiert in Steps, inkl. Akkorde | D |
| Step Edit (Detail pro Step) | Noten (bis 4), Velocity, Gate (inkl. Tie) | D U |
| Trig-Bedingungen (v3.1) | Chance 1–100 %, Bedingung A:B (1:2 … 4:4), 1ST, !1ST, FILL, !FILL; Badge in der Step-Zelle; FILL-Taste in der Pads-Kachel (halten = Fill, tippen = einrasten) | E D U |
| Microtiming (v3.1) | pro Step −8…+7 Sechzehntel eines Steps (früh/spät, auch vor dem Raster) | E D U |
| Motion Sequence (Smooth / Trigger Hold) für OSC Edit, Pitch, Cutoff, Reso, EG Int, Mod Speed/Depth, Level, Pan, Attack, Decay, IFX Edit, IFX On, MFX Send, Master-FX On/X/Y | Aufnahme in Dart, Wiedergabe samplegenau in der Engine; Clear Motion / Clear MFX Motion | E D U |
| Metronom (Off/On/Rec0/Rec1/Rec2) | Klick in Engine; Rec-Modi = nur bei Aufnahme mit 0/1/2 Takten Vorzähler | E D U |
| Part Utility: Clear Sequence, Clear Motion, Copy Part | ja | D U |
| Undo (Shift + <) | Undo/Redo-Stack | D U |

## 6. Sampler
| Funktion | Umsetzung | Ort |
|---|---|---|
| Sampling über Audio In (Mono/Stereo) | Mikrofon/Line-In (Web: getUserMedia; nativ: Duplex-Device) | E D U |
| Resampling der Gesamtausgabe | Capture des Master-Outputs | E D U |
| Sample-Edit: Start/End/Loop, Slices | Start/End/Loop-Start; Slicing = Sample in n gleiche Slices auf Pads (Roadmap: Transienten) | E D U |
| User-Samples, Import/Export | WAV-Import/Export, bis 128 Slots | D U |
| Audio In Thru, Input Level | ja | E D U |
| Sample Play Level +12 dB | Sample-Gain | E |

## 7. Daten & Globales
| Funktion | Umsetzung | Ort |
|---|---|---|
| Write / Global Write | Autosave + explizites Write je Pattern | D |
| Export/Import Pattern (SD-Karte) | Datei-Export/Import (JSON `.pulse`) | D U |
| Export Audio (Pattern, Pattern-Set) als WAV | Offline-Render (gleiche Engine), WAV-Download | E D U |
| (Ableton-Export) | MIDI-Datei-Export (.mid, Typ 1, eine Spur pro Part) für Pattern und Songs – in jeder DAW nutzbar | D U |
| Event Recorder / Event Player | Performance-Aufnahme (Pattern-Wechsel, Pads, Knobs, Tempo) & Wiedergabe | D U |
| Factory Reset | ja | D U |
| MIDI Global Channel, Clock Mode (Internal/Auto/Ext) | Web MIDI (Noten in/out, Clock in/out); nativ: Roadmap | D U |
| Tap Tempo, BPM | ja (vorhanden) | D U |

## Bewusst ausgelassen (Hardware)
Batterietyp, LCD-Kontrast, Power-Save, Auto-Power-Off, SD-Formatierung, Sync-In/Out-Buchsen (→ MIDI-Clock), Ableton-Live-Set-Export (→ MIDI-Datei-Export).

## Sound tables (Engine v2.1)

Indizes und Namen sind persistiert (Projekte, Factory-Content, MCP-Server): Einträge werden nur
**angehängt**, nie umsortiert/umbenannt/entfernt. Quelle: `packages/pulse_engine/src/engine/dsp/`
(`dsp_osc.cpp`, `dsp_filter.cpp`, `dsp_ifx.cpp`, `dsp_mfx.cpp`). Alle Klänge sind Eigenentwicklungen.
Drum-Kategorien (Kick … Cymbal) sind One-Shots: OSC EDIT = Ton/Helligkeit beim Anschlag, DECAY skaliert die Länge.
Synth/Noise: OSC EDIT wirkt live (siehe Spalte „Edit“). Neu in v2.1 = Index ≥ 52 (OSC), ≥ 11 (Filter), ≥ 17 (IFX), ≥ 16 (MFX).

### Oszillatoren (PE_TABLE_OSC)
| # | Name | Kategorie | Beschreibung / Edit |
|---|---|---|---|
| 0 | Kick Deep | Kick | tiefe Sinus-Kick, weicher Pitch-Sweep |
| 1 | Kick Punch | Kick | kurze, druckvolle Kick mit Klick |
| 2 | Kick Boom | Kick | lange Boom-Kick |
| 3 | Kick Hard | Kick | harte, gesättigte Kick |
| 4 | Kick Lo-Fi | Kick | Kick mit Bit/Rate-Reduktion |
| 5 | Kick Distorted | Kick | stark verzerrte, gefilterte Kick |
| 6 | Snare Analog | Snare | 2 Töne + Rauschen |
| 7 | Snare Tight | Snare | kurz, hell |
| 8 | Snare Fat | Snare | tief, lang |
| 9 | Snare Brush | Snare | besenartig, rauschbetont |
| 10 | Snare Electro | Snare | elektronischer Blip + Rauschen |
| 11 | Hat Closed Metal | Hat | 6 Rechtecke, metallisch |
| 12 | Hat Closed Noise | Hat | rauschbasiert |
| 13 | Hat Closed Tick | Hat | sehr kurz |
| 14 | Hat Open Metal | Hat | offen, metallisch |
| 15 | Hat Open Noise | Hat | offen, rauschig |
| 16 | Clap Classic | Clap | 4 Bursts + Hall-Schwanz |
| 17 | Clap Big | Clap | 6 Bursts, länger |
| 18 | Tom Lo | Tom | tiefer Tom |
| 19 | Tom Mid | Tom | mittlerer Tom |
| 20 | Tom Hi | Tom | hoher Tom |
| 21 | Rim | Perc | Rimshot-Klick |
| 22 | Cowbell | Perc | zwei Rechtecktöne |
| 23 | Clave | Perc | Holz-Klick |
| 24 | Shaker | Perc | Rauschen mit Attack |
| 25 | Conga | Perc | Membran, mittel |
| 26 | Bongo | Perc | Membran, hoch |
| 27 | Zap | Perc | schneller Pitch-Zap |
| 28 | Noise Burst | Perc | Rausch-Hit |
| 29 | Crash | Cymbal | Crash-Becken |
| 30 | Ride | Cymbal | Ride mit Glocke |
| 31 | Saw | Synth | Sägezahn; Edit = zweiter verstimmter Saw |
| 32 | Pulse | Synth | Puls; Edit = Pulsbreite |
| 33 | Triangle | Synth | Dreieck; Edit = Schräge |
| 34 | Sine | Synth | Sinus; Edit = Feedback (Obertöne) |
| 35 | Supersaw | Synth | 7 Saws; Edit = Detune |
| 36 | Sync Saw | Synth | Hard-Sync; Edit = Sync-Verhältnis |
| 37 | Ring Mod | Synth | Ringmodulation; Edit = Verhältnis |
| 38 | FM 2-Op | Synth | FM; Edit = Index |
| 39 | Wavefold | Synth | Wavefolder; Edit = Fold |
| 40 | PWM | Synth | Puls mit LFO; Edit = Rate/Tiefe |
| 41 | Sub Saw | Synth | Saw + Sub; Edit = Sub-Pegel |
| 42 | Organ | Synth | Additiv; Edit = Registrierung |
| 43 | FM Bell | Synth | FM-Glocke; Edit = Helligkeit |
| 44 | Pluck | Synth | Karplus-Strong; Edit = Helligkeit/Ausklang |
| 45 | Vowel | Synth | Saw durch Formanten; Edit = Vokal |
| 46 | Noise White | Noise | Edit = Tiefpass |
| 47 | Noise Pink | Noise | Edit = Tiefpass |
| 48 | Noise Digital | Noise | LFSR; Edit = Takt/Modus |
| 49 | Noise Tuned | Noise | Rauschen auf Tonhöhe; Edit = Resonanz |
| 50 | User Sample | Sample | Edit = Start/Richtung |
| 51 | Audio In | Audio In | Eingang |
| 52 | Kick Sub Long | Kick | sehr lange Sinus-Boom-Kick (808-artig, eigener Klang) mit Pitch-Sweep |
| 53 | Kick Acoustic | Kick | Membranmodell (5 Kesselmoden, Spannungs-Pitchbend, Filz-Klick) |
| 54 | Kick Gabber | Kick | extrem verzerrte Kick mit Hold (Gabber/Hardcore) |
| 55 | Kick Hardtekk | Kick | kurze, harte, verzerrte Kick mit Tok (Hardtekk) |
| 56 | Snare Rimshot | Snare | heller Rimshot-Crack, hohe Töne |
| 57 | Snare Noise Long | Snare | langer Rauschschwanz, wenig Körper |
| 58 | Clap Reverse | Clap | anschwellendes Rauschen, das in einen Clap mündet |
| 59 | Hat Pedal | Hat | Fußhihat-„Chick“ |
| 60 | Hat Metallic A | Hat | 6 dicht liegende Rechtecke, rein metallisch (geschlossen) |
| 61 | Hat Metallic B | Hat | 6 Rechtecke, anderes Verhältnis-Set (offen) |
| 62 | Tom Electronic | Tom | elektronischer Tom mit langem Pitch-Drop |
| 63 | Perc Metal | Perc | Modal: angeschlagene Metallplatte |
| 64 | Perc Wood | Perc | Modal: Holzblock |
| 65 | Tambourine | Perc | Schellen-Resonatoren + Schüttel-Bursts |
| 66 | Triangle Ding | Perc | Modal: Triangel (Instrument), langer Nachklang |
| 67 | Agogo | Perc | Modal: konische Glocke |
| 68 | Timbale | Perc | gespanntes Fell mit metallischem Kesselklang |
| 69 | Laser Drop | Perc | Laser-/Pew-FX: exponentieller Pitch-Fall; Edit = Buzz |
| 70 | Vinyl Crackle | Noise | Knistern + Rumpeln (dauerhaft); Edit = Dichte |
| 71 | Wavetable Basic | Synth | Wavetable Sinus→Dreieck→Saw→Square→Puls→Sync; Edit = Position |
| 72 | Wavetable Formant | Synth | Vokal-Spektren; Edit = Position |
| 73 | Wavetable Digital | Synth | harte, „digitale“ Spektren; Edit = Position |
| 74 | Wavetable Glass | Synth | hohle/gläserne Teiltonsets; Edit = Position |
| 75 | Organ Drawbar | Synth | 9-Zugriegel-Orgel, Perkussion + Key-Click; Edit = Registrierung |
| 76 | Granular Pad | Synth | Granular aus internen Sinus-Grains; Edit = glatt → funkelnd (Oktaven) |
| 77 | Modal Mallet | Synth | Resonatorbank; Edit = Material Holz (Marimba) → Metall (Vibes) → Glas (Glocke) |
| 78 | String | Synth | Karplus-Strong-Saite; Edit = gezupft → gestrichen |
| 79 | Chip Pulse | Synth | 8-Bit-Puls; Edit = Duty 12.5/25/50/75 % |
| 80 | Chip Triangle | Synth | 4-Bit-Stufendreieck; Edit = + periodisches Chip-Rauschen |
| 81 | Acid Saw | Synth | Saw/Square-Morph (Edit), Velocity > 0.8 = Accent-Drive |
| 82 | Hoover | Synth | verstimmte PWM-Saws + Sub mit Pitch-Dip; Edit = Dip/Detune |
| 83 | Reese | Synth | verstimmte Saws + Sub; Edit = Detune |
| 84 | Hard Lead | Synth | 7-Saw-Stack durch Anti-Alias-Sättigung (Hardstyle/Hardtekk); Edit = Drive |
| 85 | Formant Vox | Synth | Stimme: Glottis-Quelle, 4 Formanten, Vibrato; Edit = Vokal a-e-i-o-u |
| 86 | Piano | Synth | Klaviermodell: inharmonische Teiltöne, Doppelsaiten, Hammer; Edit = Härte |
| 87 | E-Piano FM | Synth | FM-E-Piano mit Tine-Anschlag; Edit = Tine/Bell |
| 88 | Sub Sine Bass | Synth | Sinusbass; Edit = Wärme/Drive |
| 89 | Pluck Bell | Synth | FM-Pluck; Edit = harmonisch → glockig |

### Filter (PE_TABLE_FILTER) — Cutoff / Resonance
| # | Name | Kat. | Beschreibung |
|---|---|---|---|
| 0 | Off | – | Bypass |
| 1 | LPF 12dB | LP | SVF 2-Pol, Q 0.5–25 |
| 2 | LPF 24dB | LP | 4-Pol-Ladder (ZDF) |
| 3 | LPF Dirty | LP | gesättigter SVF |
| 4 | LPF 6dB | LP | 1-Pol |
| 5 | HPF 12dB | HP | SVF 2-Pol |
| 6 | HPF 24dB | HP | 4-Pol, resonant |
| 7 | BPF Narrow | BP | schmal |
| 8 | BPF Wide | BP | breit |
| 9 | Notch | BP | Kerbfilter |
| 10 | Comb | BP | Cutoff = Tonhöhe, Reso = Feedback |
| 11 | LPF 36dB | LP | 6-Pol, Reso auf letzter Stufe |
| 12 | LPF Ladder Classic | LP | warmer 4-Pol-Ladder, Bass bleibt bei hoher Reso |
| 13 | LPF Scream | LP | 2-Pol mit asymmetrisch gesättigter, „schreiender“ Resonanz |
| 14 | HPF Ladder | HP | 4-Pol-Hochpass-Ladder |
| 15 | BPF 24dB | BP | 2 × Bandpass |
| 16 | Formant | BP | Cutoff = Vokal (tief a → hoch u), Reso = Schärfe |
| 17 | Peak EQ | BP | Glocke bei Cutoff, Reso = Gain 0…+18 dB |
| 18 | Morph LP-BP-HP | LP | Cutoff = Frequenz, Reso = Morph LP (0) → BP (0.5) → HP (1) |
| 19 | Phaser Filter | BP | 6 Allpässe bei Cutoff, Reso = Feedback |
| 20 | All-pass Comb | BP | Cutoff = Tonhöhe, Reso = Allpass-Gain (metallische Kerben) |

### Insert FX (PE_TABLE_IFX) — Edit 0…1
| # | Name | Edit |
|---|---|---|
| 0 | Distortion | Drive (+ dunkler) |
| 1 | Overdrive | Drive + Mitten |
| 2 | Fuzz | Gain, ab 0.5 Oktave hoch |
| 3 | Bitcrusher | Bits 16→3 + Rate |
| 4 | Decimator | Samplerate voll → 600 Hz |
| 5 | Compressor | Threshold/Ratio |
| 6 | Punch | Attack-Betonung |
| 7 | EQ Tilt | dunkel ↔ hell (±12 dB) |
| 8 | Lo/Hi Cut | LP (0…0.5) / HP (0.5…1) |
| 9 | Chorus | Tiefe + Mix |
| 10 | Flanger | Tiefe + Feedback |
| 11 | Phaser | Bereich + Feedback |
| 12 | Ring Mod | Träger 40 Hz…2.5 kHz |
| 13 | Tremolo | Rate 1/4…1/32 (Tempo) |
| 14 | Auto-Pan | Rate wie Tremolo |
| 15 | Stutter | Slice 1/8…1/64 |
| 16 | Talk Box | Vokal |
| 17 | Tape Saturation | Drive (weiche Sättigung, Höhenverlust, Bass-Bump) |
| 18 | Exciter | Menge gesättigter Höhen (> 3.5 kHz) |
| 19 | Transient Shaper | 0 = weicher Attack/langes Sustain, 0.5 neutral, 1 = harter Attack/kurz |
| 20 | Auto-Wah | Empfindlichkeit/Bereich (Hüllkurve) |
| 21 | Wah | LFO-Rate 1/1…1/16 (Tempo) |
| 22 | Octaver | Sub-Oktave; > 0.75 zusätzlich Oktave hoch |
| 23 | Stereo Widener | 0 mono, 0.5 unverändert, 1 extra breit (monokompatibel) |
| 24 | Ducker | Pump-Tiefe (Viertel, Tempo) |
| 25 | Lo-Fi Vinyl | Menge: Wow/Flutter, Bandbegrenzung, Knistern (folgt dem Signal) |
| 26 | Reverse | Slice 1/16, 1/8, 1/4, 1/2 (max 0.5 s), spielt vorherige Slice rückwärts |
| 27 | Granular Smear | Verschmierung (Mix, Grain-Größe, Streuung) |
| 28 | Gate | Schwelle −60…−10 dB |
| 29 | Hard Clip | Drive (anti-aliased, Hardtekk) |
| 30 | Wavefolder | Fold-Menge (anti-aliased) |
| 31 | Resonator | Tonhöhe C2…C6 in Halbtönen (Kammfilter) |

### Master FX (PE_TABLE_MFX) — Touch-Pad X / Y
| # | Name | X | Y |
|---|---|---|---|
| 0 | Delay | Zeit 1/32…1/2 (Tempo) | Feedback 0…92 % |
| 1 | Ping-Pong Delay | wie Delay | Feedback |
| 2 | Tape Delay | Zeit 60 ms…1.2 s | Feedback (bis Eigenschwingung) |
| 3 | Reverb Hall | Decay 1.2…7.8 s | Wet |
| 4 | Reverb Room | Decay 0.25…1.5 s | Wet |
| 5 | Shimmer | Decay 2…6 s | Wet |
| 6 | LPF Sweep | Cutoff | Resonanz |
| 7 | HPF Sweep | Cutoff | Resonanz |
| 8 | BPF Sweep | Frequenz | Q |
| 9 | Lo-Fi | Samplerate | Bits |
| 10 | Chorus/Flanger | LFO-Rate | Chorus → Flanger |
| 11 | Phaser | LFO-Rate | Tiefe + Feedback |
| 12 | Roll | Slice 1/4…1/64 | Mix (> 0.7 ausblenden) |
| 13 | Pitch Delay | Pitch ±12 HT | Feedback |
| 14 | Pump | Release | Tiefe |
| 15 | Freeze | Grain-Größe | Mix |
| 16 | Dotted Delay | Zeit 1/16., 1/8., 1/4., 1/8T, 1/4T (Ping-Pong) | Feedback 0…90 % |
| 17 | Multi-Tap Delay | Tap-Abstand 1/32, 1/16, 3/32, 1/8 (4 Taps L/R) | Feedback 0…85 % |
| 18 | Reverse Delay | Chunk 1/8, 1/4, 1/2 (rückwärts) | Feedback 0…75 % |
| 19 | Spring Reverb | Decay 0.6…3.2 s (dispersives „Boing“) | Wet |
| 20 | Gated Reverb | Gate-Zeit 80…600 ms (öffnet auf Hits) | Wet |
| 21 | Plate Reverb | Decay 0.6…5 s (hell, dicht) | Wet |
| 22 | Tape Stop | Stopp-Zeit 80 ms…2 s ab Berührung | Tiefe: End-Speed 100 %…0 % |
| 23 | Vinyl Brake | Brems-Zeit 60 ms…1.5 s ab Berührung | Scratch (1/16 vor/zurück) nach dem Stopp |
| 24 | Filter Delay | LP-Cutoff 150 Hz…13 kHz in der Schleife (3/16) | Feedback 0…86 % |
| 25 | Beat Slicer | Gate-Rate 1/8, 1/16, 1/32, 1/16T, 1/32T | Gate-Länge 15…90 % |
| 26 | Bit Rush | Anstiegszeit 1/2…8 Beats ab Berührung | End-Intensität (16→3 Bit, Rate runter) |
| 27 | Granular Cloud | Grain-Größe 30…250 ms + Streuung | Wet + Pitch-Streuung (Oktaven) |

Zeitbasierte MFX (Delays, Reverbs, Granular Cloud) klingen nach dem Loslassen aus; Tape Stop,
Vinyl Brake, Beat Slicer und Bit Rush starten bei jeder Berührung neu.

## Sound tables (Engine v3, DSP API v3)

Nur angehängt (v2.1-Indizes/Namen/Klang unverändert). Neu: OSC ≥ 90, Filter 21, MFX ≥ 28, ROM-Tabelle,
Tube Drive, Auto-BPM. Quelle: `dsp_osc_v3.inc`, `dsp_filter.cpp`, `dsp_mfx_v3.inc`, `dsp_tube.cpp`,
`dsp_bpm.cpp`, `dsp_rom.cpp` + `rom_recipes.inc`. v2.1-Oszillatoren: WAVE-Anzahl 0, EDIT 2 unbenutzt.
EDIT 2 Default 0.5 für alle Modelle (bei „Osc 2 Pitch“: Mitte = Osc 2 aus).
Wellenform-Modelle laufen 2× überabgetastet mit bandbegrenzten Mip-Tabellen + Halbband-Dezimator
(Aliasing ≤ −77 dBc bei 1–8 kHz, Sync-Extremfall −52 dBc; v2 Supersaw zum Vergleich −47 dBc).

### Oszillatoren v3 (PE_TABLE_OSC)
| # | Name | Kat. | WAVE | EDIT 1 (Einheit) | EDIT 2 (Einheit) |
|---|---|---|---|---|---|
| 90 | Analog Shape | Synth | Saw, Square, Triangle, Sine | Shape: Saw→Square, Pulsbreite→stumm, Tri +Okt+Quinte, Sine-Obertöne (NORM) | Osc 2 Pitch ±24 HT, Mitte = aus (SEMITONES24) |
| 91 | Dual Osc | Synth | 20: Osc1 {Saw,Square,Tri,Sine} × Osc2 {…, Noise} | Balance (equal power) | Osc 2 Pitch ±24 HT |
| 92 | Chord Saw | Synth | 16 Akkorde: Maj, Min, 7, m7, Maj7, Sus4, 7sus4, Dim, m7b5, Aug, 6, m6, 9, add9, 5th, Octave | Voicing −3…+3 Umkehrungen (VOICING) | Spread: Verstimmung der Stimmen |
| 93 | Chord Soft | Synth | wie 92 (weiche Wellenform) | Voicing | Spread |
| 94 | Unison | Synth | 16: {Saw,Square,Tri,Sine} × 3…6 Stimmen | Detune | Stereo Spread (0 = mono) |
| 95 | Ring Duo | Synth | 20 Kombinationen | Ringmod-Tiefe | Mod Pitch ±24 HT |
| 96 | Sync Duo | Synth | Slave Saw, Pulse, Triangle, Sine | Slave-Shape | Sync Pitch 0…+4 Okt (OCTAVES4) |
| 97 | Cross Mod | Synth | 20 (Träger × Modulator) | Through-Zero-FM-Tiefe | Mod Pitch ±24 HT |
| 98 | Phase Mod | Synth | Träger Saw, Square, Tri, Sine | Index | Harmonic 0.25…32 (25 Stufen, HARMONIC) |
| 99 | Shaper | Synth | Fold, Cheby | Tiefe | Osc 2 Pitch ±24 HT, Mitte = aus |
| 100 | Additive 3 | Synth | Osc-1-Welle Saw, Square, Tri, Sine | Osc 2 Harmonic (HARMONIC) | Osc 3 Harmonic (HARMONIC) |
| 101 | Comb Osc | Synth | Saw, Square, Tri, Sine, Noise | Feedback | Comb Pitch 0…+4 Okt |
| 102 | Formant Duo | Synth | – | Formant-Abstand | Offset ± (BIPOLAR) |
| 103 | Noise Color | Noise | – | S&H Hold (0 weiß … 1 S&H auf Notenrate) | Color LP ← → HP (BIPOLAR) |
| 104 | ROM Synth | Synth | 71 tonale ROM-Wellen (Pulse ROM) | Start-Offset (beim Anschlag) | Tone-Tilt ± |
| 105 | ROM Comb | Synth | wie 104 | Feedback | Comb Pitch 0…+4 Okt |
| 106 | ROM Shaper | Synth | wie 104 | Shape-Tiefe (2× OS) | Character (Asymmetrie, BIPOLAR) |
| 107 | Drum ROM | Drum ROM (11) | 207 Drum-ROM-Wellen | Tune ±24 HT (SEMITONES24) | Start (> 0.5) / Reverse (< 0.5) |
| 108 | Audio In Comb | Audio In | – | Feedback | Comb Pitch 0…+4 Okt |

### Oszillatoren v3.1 (PE_TABLE_OSC, angehängt)
| # | Name | Kat. | WAVE | EDIT 1 | EDIT 2 |
|---|---|---|---|---|---|
| 109 | Zaag Bass | Synth | – | Zaag: Wavefold + asymmetrischer Drive (Hardtekk-Säge) | Detune der 2. Säge |
| 110 | Screech Lead | Synth | – | Scream: Drive + Formant-Peak (Hardstyle/Raw) | Detune (3 Sägen) |
| 111 | 808 Bass | Synth | – | Drive | Pitch Drop beim Anschlag 0…+24 HT |
| 112 | FM Growl | Synth | – | Growl: FM-Index + Feedback | Formant (Bandpass-Lage) |
| 113 | Kick Zaag | Kick | – | Zaag: Sägen-Buzz im Kick-Tail | Tune ±24 HT (SEMITONES24) |
| 114 | Kick Hardstyle | Kick | – | Distortion | Tail Pitch ±24 HT (SEMITONES24) |

Alle v3.1-Modelle laufen 2× überabgetastet (Halbband-Dezimator), Pegel über `level_trims.inc` auf −16 LUFS.

Drum ROM: One-Shot, Velocity intern, PITCH = Abspielrate, DECAY < 1 verkürzt (exp. Fade).

### Filter v3
| # | Name | Kat. | Beschreibung |
|---|---|---|---|
| 21 | BPF Plus | BP | Original + Bandpass-Anhebung 0…+24 dB, Q 0.7…8 (Reso); Reso 0 = unity; Band weich begrenzt |

**Drive** (`PE_P_DRIVE`, alle Typen außer Off): Vorverstärkung 0…+24 dB in einen ADAA-Softclipper,
pegelkompensiert (< 2.2 dB Pegeländerung über den Sweep, THD 0 → 39 %), Drive 0 = bitgleich v2.1.

### FX-Slot-Typen v3 (PE_TABLE_MFX; 3 unabhängige Slots, Chain = Ausgang → Eingang des nächsten Slots)
| # | Name | P1 (X) | P2 (Y) |
|---|---|---|---|
| 28 | Short Delay | Zeit 1…80 ms (frei, L↔R gekreuzt) | Depth: Feedback 0…90 % + Wet |
| 29 | Mod Delay | Zeit 1/64…1/1 (Tempo) + langsamer LFO | Depth: Feedback 0…85 % + LFO-Tiefe |
| 30 | L/R Delay | Zeit 1/32…1/2 (L), R = 1.5 × L | Feedback 0…90 % |
| 31 | Grain Shifter | Grain 1/4…1/64 (jedes Grain 2×) | Balance dry → wet |
| 32 | Talk Mod | Formant (Vokal a-e-i-o-u) | Offset ±1 Oktave |
| 33 | Pitch Shifter | Pitch ±2400 Cent (±20 Cent Raste auf 0) | Balance (Genauigkeit < 0.3 Cent gemessen) |
| 34 | Distortion | Gain 0…+36 dB (asymmetrisch, Tonfilter) | Output Level |
| 35 | Ring Modulator | Träger 20 Hz…5 kHz | Balance |
| 36 | Compressor | Sensitivity: Threshold −6…−40 dB (4:1, Auto-Makeup) | Attack 0.1…50 ms |
| 37 | EQ 2-Band | Low Shelf 150 Hz ±15 dB | High Shelf 5 kHz ±15 dB |

Parameter-Namen/Einheiten für alle 38 Typen: `mfxParamName/mfxParamUnit` (0 Delay „Time/Feedback“,
3 Reverb Hall „Decay/Level“, 6 LPF Sweep „Cutoff/Resonance“, 9 Lo-Fi „Sample Rate/Bit Depth“,
10 Chorus/Flanger „Speed/Depth“, 12 Roll „Slice/Mix“, … siehe `kFxParams` in `dsp_mfx_v3.inc`).

### Tube Drive (Master, `TubeStage`)
2 Triodenstufen (asymmetrisch vorgespannt → gerade Harmonische, invertierende 2. Stufe, Koppel-HP,
HF-Verlust, Sag-Kompression), 4× Oversampling + ADAA, lautheitskompensiert (Sinus ±1 dB, Drumloop-Spread
2.1 dB über Gain 0…1), Gain 0: THD 0.016 %, Gain 1: 33 %; Aliasing 5 kHz/Gain 1: −83 dBc (< 20 kHz).
Aus = bitgenaue Identität (nach 10-ms-Fade); an: 35 Samples Latenz.

### Auto BPM (`BpmDetector`)
Multiband-Onset-Hüllkurve → Autokorrelation + Comb-Score + Prior → 3:2-/Oktav-Entscheidung → Pulse-Train-
Verfeinerung (0.1 BPM), 60…200 BPM, Konfidenz; Stille/Rauschen = fehlgeschlagen.

### Pulse ROM (PE_TABLE_ROM) — 278 eigene, prozedural gerenderte Wellen
Gerendert aus Pulsebox-eigenen Modellen (Varianten: Tuning, Decay, Sättigung, Crush, Filter, Raum,
Layering, Reverse, Scratch); deterministisch, Peak −1 dBFS mit Lautheits-Deckel, tonale Wellen mit
nahtlosen Sustain-Loops (Root-Note pro Welle). Drums zuerst (Index 0…206), dann tonal (207…277).
Renderzeit gesamt: 0.4 s nativ / 0.8 s WASM bei 48 kHz (32.7 MB float; 32 kHz: 0.25 s, 21.8 MB).

| Kategorie | erster Index | Wellen |
|---|---|---|
| Kick | 0 | Kick Deep, Kick Deep Short, Kick Deep Room, Kick Deep Crush, Kick Punch, Kick Punch Low, Kick Punch Dirty, Kick Punch Bright, Kick Boom, Kick Boom Short, Kick Boom High, Kick Boom Dark, Kick Hard, Kick Hard Long, Kick Hard Crush, Kick Hard Low, Kick Lo-Fi, Kick Lo-Fi Room, Kick Lo-Fi High, Kick Lo-Fi Soft, Kick Driven, Kick Driven Short, Kick Driven Low, Kick Driven Dark, Kick Sub, Kick Sub Short, Kick Sub High, Kick Sub Dirty, Kick Wood, Kick Wood Room, Kick Wood Bright, Kick Wood Soft, Kick Gabba, Kick Gabba Short, Kick Gabba High, Kick Gabba Room, Kick Tekk, Kick Tekk Low, Kick Tekk Long, Kick Tekk Crush, Kick Sub Click |
| Snare | 41 | Snare Analog, Snare Analog Short, Snare Analog Room, Snare Analog High, Snare Analog Crush, Snare Tight, Snare Tight Low, Snare Tight Dirty, Snare Tight Bright, Snare Tight Room, Snare Fat, Snare Fat Short, Snare Fat Room, Snare Fat Dark, Snare Fat Hard, Snare Brush, Snare Brush Short, Snare Brush Long, Snare Brush Soft, Snare Brush Room, Snare Electro, Snare Electro Low, Snare Electro High, Snare Electro Dirty, Snare Electro Crush, Snare Crack, Snare Crack Room, Snare Crack Low, Snare Crack Bright, Snare Crack Short, Snare Hiss, Snare Hiss Short, Snare Hiss Dark, Snare Hiss High, Snare Hiss Crush, Snare Clap Stack, Snare Rim Stack, Snare Fat Burst, Snare Electro Clap, Snare Crack Hat |
| Rim | 81 | Rim, Rim High, Rim Low, Rim Room, Rim Click Short, Rim Clave |
| Clap | 87 | Clap, Clap Room, Clap High, Clap Crush, Clap Big, Clap Big Long, Clap Snap |
| Hi-Hat | 94 | Hat Closed, Hat Closed Short, Hat Closed High, Hat Closed Crush, Hat Closed Hiss, Hat Closed Hiss Short, Hat Closed Hiss Dark, Hat Tick, Hat Tick Bright, Hat Tick Crush, Hat Open, Hat Open Short, Hat Open Long, Hat Open Dark, Hat Open Hiss, Hat Open Hiss Short, Hat Open Hiss Room, Hat Pedal, Hat Pedal High, Hat Metal A, Hat Metal A Low, Hat Metal A Crush, Hat Metal B, Hat Metal B Short, Hat Metal B Dark, Hat Shaker Stack |
| Ride | 120 | Ride, Ride Long, Ride Dark, Ride High, Ride Crush, Ride Bell |
| Crash | 126 | Crash, Crash Long, Crash Dark, Crash Crush |
| Tom | 130 | Tom Low, Tom Low Room, Tom Mid, Tom High, Tom High Room, Tom Synth, Tom Synth Low |
| Percussion | 137 | Cowbell, Cowbell Low, Cowbell Crush, Cowbell Dark, Clave, Clave Low, Clave High, Clave Room, Shaker, Shaker Short, Shaker Long, Shaker High, Conga, Conga Low, Conga High, Conga Room, Bongo, Bongo Low, Bongo High, Bongo Soft, Tambourine, Tambourine Short, Tambourine Long, Tambourine Room, Triangle, Triangle Short, Triangle High, Triangle Low, Agogo, Agogo Low, Agogo High, Agogo Room, Metal Hit, Metal Hit Low, Metal Hit High, Metal Hit Room, Wood Block, Wood Block Low, Wood Block High, Wood Block Room, Timbale, Timbale Low, Timbale High, Timbale Room, Noise Hit, Noise Hit Short, Noise Hit Dark, Noise Hit Bright, Conga Bongo, Cowbell Clave, Tambourine Shake, Wood Rim, Timbale Bell, Agogo Ding |
| Synth Perc | 191 | Zap, Zap Low, Zap Crush, Laser, Laser High, Blip FM, Blip Sync, Blip Bell, Blip Noise Tone |
| Reverse | 200 | Reverse Kick, Reverse Snare, Reverse Crash, Reverse Clap |
| Scratch | 204 | Scratch Vox, Scratch Stab, Scratch Noise |
| Tonal | 207 | Grand Piano, Bright Piano, E-Piano Soft, E-Piano Bell, Organ Full, Organ Jazz, Organ Click, Organ Pipe, Mallet Wood, Mallet Glass, Bell FM, Pluck Nylon, Pluck Steel, String Pluck, Pluck Bell, Vox Ah, Vox Oh, Vox Ee, Choir Ah, Strings Ensemble, Strings Dark, Brass Section, Brass Soft, Flute Soft, Reed, Clarinet, Sub Bass, Acid Bass, Reese Bass, Saw Bass, Pulse Bass, FM Bass, Pick Bass, Hoover, Hard Lead, Supersaw Lead, Sync Lead, Chip Square, Chip Triangle, Wave Basic, Wave Formant, Wave Digital, Wave Glass, Granular Pad, Glass Pad, Warm Pad, Additive Organ, Additive Bell, Phase Mod Keys, Cross Metal, Ring Bell, Comb Pluck, Formant Synth, Fold Lead, Motion Sweep, Motion Formant, Hit Orchestral, Hit Rave Stab, Hit Brass Stab, Hit Dub Chord |
| Chord | 267 | Chord Piano Maj, Chord Piano Min, Chord EP Maj7, Chord EP Min7, Chord Organ Maj, Chord Organ Sus4, Chord Strings Min, Chord Strings Maj7, Chord Guitar Maj, Chord Guitar Min, Chord Pad Min9 |
