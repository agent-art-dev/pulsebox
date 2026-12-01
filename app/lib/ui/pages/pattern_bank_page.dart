import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../logic/logic.dart';
import '../../theme/pulse_theme.dart';
import '../flows.dart';
import '../widgets/common.dart';

/// The 250-pattern bank: search, grid/list, select, write, save as, copy,
/// rename, init.
class PatternBankPage extends StatefulWidget {
  const PatternBankPage({super.key});

  @override
  State<PatternBankPage> createState() => _PatternBankPageState();
}

enum _Action { select, copy, init, rename }

class _PatternBankPageState extends State<PatternBankPage> {
  String _query = '';
  bool _grid = true;
  bool _hideEmpty = false;

  Future<void> _menu(int i) async {
    final gb = SessionScope.of(context);
    final pc = gb.patterns;
    final a = await showModalBottomSheet<_Action>(
      context: context,
      builder: (context) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            ListTile(
              title: Text('${pad3(i + 1)} ${pc.nameOf(i)}', style: PulseText.caption),
            ),
            ListTile(
              leading: const Icon(Icons.play_arrow_rounded),
              title: const Text('Select'),
              onTap: () => Navigator.of(context).pop(_Action.select),
            ),
            if (i == pc.currentIndex)
              ListTile(
                leading: const Icon(Icons.edit_rounded),
                title: const Text('Rename'),
                onTap: () => Navigator.of(context).pop(_Action.rename),
              ),
            ListTile(
              leading: const Icon(Icons.content_copy_rounded),
              title: const Text('Copy to…'),
              onTap: () => Navigator.of(context).pop(_Action.copy),
            ),
            ListTile(
              leading: const Icon(Icons.restart_alt_rounded),
              title: const Text('Init'),
              onTap: () => Navigator.of(context).pop(_Action.init),
            ),
          ],
        ),
      ),
    );
    if (a == null || !mounted) return;
    switch (a) {
      case _Action.select:
        pc.select(i);
      case _Action.copy:
        await copyPatternFlow(context, i);
      case _Action.init:
        await initPatternFlow(context, i);
      case _Action.rename:
        await renamePatternFlow(context);
    }
  }

  @override
  Widget build(BuildContext context) {
    final gb = SessionScope.of(context);
    final pc = gb.patterns;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Pattern bank'),
        actions: <Widget>[
          IconButton(
            tooltip: _grid ? 'List view' : 'Grid view',
            onPressed: () => setState(() => _grid = !_grid),
            icon: Icon(_grid ? Icons.view_list_rounded : Icons.grid_view_rounded),
          ),
          IconButton(
            tooltip: 'Write current pattern',
            onPressed: () => unawaited(writeFlow(context)),
            icon: const Icon(Icons.save_rounded),
          ),
          IconButton(
            tooltip: 'Save current pattern as…',
            onPressed: () => unawaited(saveAsFlow(context)),
            icon: const Icon(Icons.save_as_rounded),
          ),
          IconButton(
            tooltip: 'Rename current pattern',
            onPressed: () => unawaited(renamePatternFlow(context)),
            icon: const Icon(Icons.edit_rounded),
          ),
        ],
      ),
      body: SafeArea(
        child: Column(
          children: <Widget>[
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
              child: Row(
                children: <Widget>[
                  Expanded(
                    child: TextField(
                      key: const ValueKey<String>('bank-search'),
                      decoration: const InputDecoration(
                        prefixIcon: Icon(Icons.search_rounded),
                        hintText: 'Search name or number',
                        isDense: true,
                        border: OutlineInputBorder(),
                      ),
                      onChanged: (v) => setState(() => _query = v),
                    ),
                  ),
                  const SizedBox(width: 8),
                  FilterChip(
                    label: const Text('Hide empty'),
                    selected: _hideEmpty,
                    onSelected: (v) => setState(() => _hideEmpty = v),
                  ),
                ],
              ),
            ),
            Expanded(
              child: ListenableBuilder(
                listenable: Listenable.merge(<Listenable>[
                  pc,
                  pc.playingIndex,
                  pc.queuedIndex,
                ]),
                builder: (context, _) {
                  final q = _query.trim().toLowerCase();
                  final items = <int>[
                    for (var i = 0; i < Project.patternCount; i++)
                      if ((!_hideEmpty || !pc.isEmptySlot(i)) &&
                          (q.isEmpty ||
                              pc.nameOf(i).toLowerCase().contains(q) ||
                              '${i + 1}' == q))
                        i,
                  ];
                  Widget tile(int i) => _BankTile(
                    key: ValueKey<String>('bank-$i'),
                    index: i,
                    name: pc.nameOf(i),
                    empty: pc.isEmptySlot(i),
                    current: i == pc.currentIndex,
                    playing: i == pc.playingIndex.value && gb.transport.isPlaying,
                    queued: i == pc.queuedIndex.value,
                    list: !_grid,
                    onTap: () => pc.select(i),
                    onMenu: () => unawaited(_menu(i)),
                  );
                  if (_grid) {
                    return GridView.builder(
                      padding: const EdgeInsets.all(12),
                      gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                        maxCrossAxisExtent: 150,
                        mainAxisExtent: 64,
                        crossAxisSpacing: 6,
                        mainAxisSpacing: 6,
                      ),
                      itemCount: items.length,
                      itemBuilder: (context, n) => tile(items[n]),
                    );
                  }
                  return ListView.builder(
                    itemCount: items.length,
                    itemExtent: 56,
                    itemBuilder: (context, n) => tile(items[n]),
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _BankTile extends StatelessWidget {
  const _BankTile({
    super.key,
    required this.index,
    required this.name,
    required this.empty,
    required this.current,
    required this.playing,
    required this.queued,
    required this.list,
    required this.onTap,
    required this.onMenu,
  });

  final int index;
  final String name;
  final bool empty;
  final bool current;
  final bool playing;
  final bool queued;
  final bool list;
  final VoidCallback onTap;
  final VoidCallback onMenu;

  @override
  Widget build(BuildContext context) {
    final status = playing ? '▶' : (queued ? '…' : '');
    if (list) {
      return ListTile(
        selected: current,
        leading: Text(pad3(index + 1), style: PulseText.lcd),
        title: Text(
          name,
          style: TextStyle(color: empty ? Pc.textDim : null),
        ),
        subtitle: queued ? const Text('Queued') : null,
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            if (playing) Icon(Icons.play_arrow_rounded, color: Pc.play),
            IconButton(
              tooltip: 'Pattern actions',
              onPressed: onMenu,
              icon: const Icon(Icons.more_horiz_rounded),
            ),
          ],
        ),
        onTap: onTap,
        onLongPress: onMenu,
      );
    }
    return Semantics(
      button: true,
      selected: current,
      label: 'Pattern ${index + 1} $name${playing ? ', playing' : ''}'
          '${queued ? ', queued' : ''}',
      excludeSemantics: true,
      onTap: onTap,
      onLongPress: onMenu,
      child: Material(
        color: current ? Pc.accent.withValues(alpha: 0.2) : Pc.panelRaised,
        borderRadius: BorderRadius.circular(8),
        child: InkWell(
          borderRadius: BorderRadius.circular(8),
          onTap: onTap,
          onLongPress: onMenu,
          child: Container(
            padding: const EdgeInsets.all(8),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(8),
              border: Border.all(
                color: current
                    ? Pc.accent
                    : (queued ? Pc.lcdText : Pc.panelEdge),
                width: current || queued ? 2 : 1,
              ),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisAlignment: MainAxisAlignment.center,
              children: <Widget>[
                Text(
                  '${pad3(index + 1)} $status',
                  style: PulseText.lcd.copyWith(
                    fontSize: 12,
                    color: playing ? Pc.play : Pc.lcdText,
                  ),
                ),
                Text(
                  name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: empty ? Pc.textDim : Pc.text,
                    fontWeight: FontWeight.w700,
                    fontSize: 13,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
