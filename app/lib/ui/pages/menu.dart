import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../logic/logic.dart';
import '../../theme/pulse_theme.dart';
import '../ui_state.dart';
import 'about_page.dart';
import 'chains_page.dart';
import 'event_recorder_page.dart';
import 'export_page.dart';
import 'midi_page.dart';
import 'motion_page.dart';
import 'part_settings_page.dart';
import 'part_utility_page.dart';
import 'pattern_bank_page.dart';
import 'pattern_sets_page.dart';
import 'pattern_settings_page.dart';
import 'recordings_page.dart';
import 'sampler_page.dart';
import 'settings_page.dart';
import 'song_page.dart';
import 'step_edit_page.dart';

/// All menu / edit screens (modern equivalents of the hardware menus).
enum PulsePage {
  patternSettings('Pattern settings', 'Name, tempo, swing, length, key, groove, MFX, arp',
      Icons.tune_rounded),
  partSettings('Part settings', 'Voice assign, motion seq, sample, name',
      Icons.piano_rounded),
  stepEdit('Step edit', 'Notes, velocity, gate and tie per step',
      Icons.grid_view_rounded),
  motion('Motion', 'Motion lanes, clear motion / MFX motion', Icons.timeline_rounded),
  partUtility('Part utility', 'Clear sequence / motion, copy part, init',
      Icons.content_copy_rounded),
  patternBank('Pattern bank', '256 patterns (A–D × 64): select, save as, copy, rename, init',
      Icons.library_music_rounded),
  patternSets('Pattern sets', '8 groups × 16 pads', Icons.apps_rounded),
  song('Song', '64 songs × 256 positions, events, export WAV',
      Icons.queue_music_rounded),
  chains('Chains', 'Chain repeat / chain to', Icons.link_rounded),
  sampler('Sampler', 'Sample, resample, edit, slice, import / export WAV',
      Icons.graphic_eq_rounded),
  events('Event recorder', 'Record and replay performances', Icons.event_note_rounded),
  export('Export / import', 'Audio WAV, pattern and project files',
      Icons.ios_share_rounded),
  settings('Settings', 'Metronome, tube, tune, display, MIDI, Agent Link, reset',
      Icons.settings_rounded),
  midi('MIDI map', 'Channel, drum note, CC map, program change per part',
      Icons.cable_rounded),
  about('About', 'Pulsebox', Icons.info_outline_rounded),
  recordings('Recordings', 'Audio and event recordings: play, download WAV, use as sample',
      Icons.library_music_outlined);

  const PulsePage(this.title, this.subtitle, this.icon);
  final String title;
  final String subtitle;
  final IconData icon;
}

Widget buildPage(PulsePage p) => switch (p) {
  PulsePage.patternSettings => const PatternSettingsPage(),
  PulsePage.partSettings => const PartSettingsPage(),
  PulsePage.stepEdit => const StepEditPage(),
  PulsePage.motion => const MotionPage(),
  PulsePage.partUtility => const PartUtilityPage(),
  PulsePage.patternBank => const PatternBankPage(),
  PulsePage.patternSets => const PatternSetsPage(),
  PulsePage.chains => const ChainsPage(),
  PulsePage.sampler => const SamplerPage(),
  PulsePage.events => const EventRecorderPage(),
  PulsePage.export => const ExportPage(),
  PulsePage.settings => const SettingsPage(),
  PulsePage.song => const SongPage(),
  PulsePage.midi => const MidiPage(),
  PulsePage.about => const AboutPage(),
  PulsePage.recordings => const RecordingsPage(),
};

/// Pushes [p] as a full page. Re-provides the session/UI scopes so pages
/// work no matter where the navigator sits.
Future<void> openPage(BuildContext context, PulsePage p) {
  final gb = SessionScope.of(context);
  final ui = UiScope.of(context);
  return Navigator.of(context).push<void>(
    MaterialPageRoute<void>(
      builder: (_) => SessionScope(
        groovebox: gb,
        child: UiScope(state: ui, child: buildPage(p)),
      ),
    ),
  );
}

/// Opens the menu (list of all pages).
Future<void> openMenu(BuildContext context) {
  final gb = SessionScope.of(context);
  final ui = UiScope.of(context);
  return Navigator.of(context).push<void>(
    MaterialPageRoute<void>(
      builder: (_) => SessionScope(
        groovebox: gb,
        child: UiScope(state: ui, child: const MenuScreen()),
      ),
    ),
  );
}

/// List of all menu pages.
class MenuList extends StatelessWidget {
  const MenuList({super.key, this.padding});

  final EdgeInsetsGeometry? padding;

  @override
  Widget build(BuildContext context) {
    return ListView(
      padding: padding,
      children: <Widget>[
        for (final p in PulsePage.values)
          ListTile(
            key: ValueKey<String>('menu-${p.name}'),
            leading: Icon(p.icon, color: Pc.accent),
            title: Text(p.title),
            subtitle: Text(p.subtitle, maxLines: 1, overflow: TextOverflow.ellipsis),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => unawaited(openPage(context, p)),
          ),
      ],
    );
  }
}

class MenuScreen extends StatelessWidget {
  const MenuScreen({super.key});

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Menu')),
    body: const MenuList(),
  );
}

/// Scaffold for pages: app bar + scrollable, width-limited body.
class PulsePageScaffold extends StatelessWidget {
  const PulsePageScaffold({
    super.key,
    required this.title,
    required this.children,
    this.actions,
    this.maxWidth = 900,
  });

  final String title;
  final List<Widget> children;
  final List<Widget>? actions;
  final double maxWidth;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text(title), actions: actions),
      body: SafeArea(
        child: Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: BoxConstraints(maxWidth: maxWidth),
            child: ListView(
              padding: const EdgeInsets.all(16),
              children: children,
            ),
          ),
        ),
      ),
    );
  }
}

/// Section heading inside a page.
class PageSection extends StatelessWidget {
  const PageSection(this.title, {super.key});

  final String title;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: 18, bottom: 8),
    child: Semantics(
      header: true,
      child: Text(
        title,
        style: TextStyle(
          color: Pc.accent,
          fontSize: 14,
          fontWeight: FontWeight.w700,
          letterSpacing: 0.2,
        ),
      ),
    ),
  );
}
