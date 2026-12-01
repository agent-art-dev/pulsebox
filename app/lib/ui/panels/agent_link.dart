import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../../logic/logic.dart';
import '../../theme/pulse_theme.dart';

Color agentStatusColor(AgentLinkStatus s) => switch (s) {
  AgentLinkStatus.off => Pc.textDim,
  AgentLinkStatus.connecting => Pc.lcdText,
  AgentLinkStatus.connected => Pc.agent,
  AgentLinkStatus.error => Pc.record,
};

String agentStatusLabel(AgentLinkStatus s) => switch (s) {
  AgentLinkStatus.off => 'Off',
  AgentLinkStatus.connecting => 'Connecting…',
  AgentLinkStatus.connected => 'Connected',
  AgentLinkStatus.error => 'Error – retrying',
};

/// Small top-bar indicator: visible while the Agent Link is enabled; a dot
/// that pulses whenever the agent does something.
class AgentLinkIndicator extends StatelessWidget {
  const AgentLinkIndicator({super.key, this.onTap, this.showLabel = true});

  final VoidCallback? onTap;
  final bool showLabel;

  @override
  Widget build(BuildContext context) {
    final link = SessionScope.of(context).agentLink;
    return ListenableBuilder(
      listenable: link,
      builder: (context, _) {
        final status = link.status;
        if (status == AgentLinkStatus.off) return const SizedBox.shrink();
        final color = agentStatusColor(status);
        final tip = status == AgentLinkStatus.connected
            ? 'Agent Link connected${link.serverName == null ? '' : ' to ${link.serverName}'}'
            : 'Agent Link: ${agentStatusLabel(status)}'
                  '${link.lastError == null ? '' : '\n${link.lastError}'}';
        return Tooltip(
          message: tip,
          child: Semantics(
            button: onTap != null,
            label: tip,
            excludeSemantics: true,
            onTap: onTap,
            child: InkWell(
              key: const ValueKey<String>('agent-indicator'),
              borderRadius: BorderRadius.circular(20),
              onTap: onTap,
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 44, minWidth: 44),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      _PulsingDot(
                        color: color,
                        activity: link.activity,
                        active: status == AgentLinkStatus.connected,
                      ),
                      if (showLabel) ...<Widget>[
                        const SizedBox(width: 6),
                        Text(
                          'AGENT',
                          style: PulseText.caption.copyWith(color: color),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

class _PulsingDot extends StatefulWidget {
  const _PulsingDot({
    required this.color,
    required this.activity,
    required this.active,
  });

  final Color color;
  final ValueListenable<String?> activity;
  final bool active;

  @override
  State<_PulsingDot> createState() => _PulsingDotState();
}

class _PulsingDotState extends State<_PulsingDot>
    with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 700),
  );

  @override
  void initState() {
    super.initState();
    widget.activity.addListener(_pulse);
  }

  @override
  void didUpdateWidget(_PulsingDot old) {
    super.didUpdateWidget(old);
    if (!identical(old.activity, widget.activity)) {
      old.activity.removeListener(_pulse);
      widget.activity.addListener(_pulse);
    }
  }

  void _pulse() {
    if (widget.active && mounted) _c.forward(from: 0);
  }

  @override
  void dispose() {
    widget.activity.removeListener(_pulse);
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return RepaintBoundary(
      child: SizedBox.square(
        dimension: 22,
        child: AnimatedBuilder(
          animation: _c,
          builder: (context, _) {
            final t = _c.isAnimating ? _c.value : 1.0;
            return Stack(
              alignment: Alignment.center,
              children: <Widget>[
                if (t < 1)
                  Container(
                    width: 10 + 12 * t,
                    height: 10 + 12 * t,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: widget.color.withValues(alpha: 0.5 * (1 - t)),
                    ),
                  ),
                Container(
                  width: 10,
                  height: 10,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: widget.color,
                    boxShadow: <BoxShadow>[
                      BoxShadow(
                        color: widget.color.withValues(alpha: 0.6),
                        blurRadius: 6,
                      ),
                    ],
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}

/// Settings section "Agent Link (MCP)".
class AgentLinkSettings extends StatefulWidget {
  const AgentLinkSettings({super.key});

  @override
  State<AgentLinkSettings> createState() => _AgentLinkSettingsState();
}

class _AgentLinkSettingsState extends State<AgentLinkSettings> {
  late final TextEditingController _url;
  late final TextEditingController _token;
  bool _showToken = false;

  @override
  void initState() {
    super.initState();
    final link = SessionScope.of(context).agentLink;
    _url = TextEditingController(text: link.url);
    _token = TextEditingController(text: link.token);
  }

  @override
  void dispose() {
    _url.dispose();
    _token.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final link = SessionScope.of(context).agentLink;
    return ListenableBuilder(
      listenable: link,
      builder: (context, _) {
        final status = link.status;
        final color = agentStatusColor(status);
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Text(
              'Start the Pulsebox MCP server (see docs/MCP.md), then enable '
              'this to let Claude Code and other agents edit and play your '
              'patterns live.',
              style: TextStyle(color: Pc.textMuted, fontSize: 13),
            ),
            const SizedBox(height: 8),
            SwitchListTile(
              key: const ValueKey<String>('agent-enable'),
              contentPadding: EdgeInsets.zero,
              title: const Text('Enable Agent Link'),
              value: link.enabled,
              onChanged: link.setEnabled,
            ),
            Row(
              children: <Widget>[
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 6,
                  ),
                  decoration: BoxDecoration(
                    color: color.withValues(alpha: 0.15),
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(color: color),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      Icon(Icons.circle, size: 10, color: color),
                      const SizedBox(width: 6),
                      Text(
                        agentStatusLabel(status),
                        style: TextStyle(
                          color: color,
                          fontWeight: FontWeight.w700,
                          fontSize: 12,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 10),
                if (status == AgentLinkStatus.connected &&
                    link.serverName != null)
                  Expanded(
                    child: Text(
                      link.serverName!,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(color: Pc.text),
                    ),
                  ),
              ],
            ),
            if (link.lastError != null && status != AgentLinkStatus.connected)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text(
                  link.lastError!,
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: Pc.record,
                    fontSize: 12,
                  ),
                ),
              ),
            const SizedBox(height: 12),
            TextField(
              key: const ValueKey<String>('agent-url'),
              controller: _url,
              decoration: const InputDecoration(
                labelText: 'Server URL',
                hintText: 'ws://127.0.0.1:47800/pcp',
                border: OutlineInputBorder(),
                isDense: true,
              ),
              keyboardType: TextInputType.url,
              autocorrect: false,
              onSubmitted: link.setUrl,
              onTapOutside: (_) {
                if (_url.text != link.url) link.setUrl(_url.text);
              },
            ),
            const SizedBox(height: 10),
            TextField(
              key: const ValueKey<String>('agent-token'),
              controller: _token,
              obscureText: !_showToken,
              autocorrect: false,
              decoration: InputDecoration(
                labelText: 'Pairing token (optional)',
                border: const OutlineInputBorder(),
                isDense: true,
                suffixIcon: IconButton(
                  tooltip: _showToken ? 'Hide token' : 'Show token',
                  icon: Icon(
                    _showToken
                        ? Icons.visibility_off_rounded
                        : Icons.visibility_rounded,
                  ),
                  onPressed: () => setState(() => _showToken = !_showToken),
                ),
              ),
              onSubmitted: link.setToken,
              onTapOutside: (_) {
                if (_token.text != link.token) link.setToken(_token.text);
              },
            ),
            const SizedBox(height: 10),
            ValueListenableBuilder<String?>(
              valueListenable: link.activity,
              builder: (context, a, _) => Row(
                children: <Widget>[
                  Icon(
                    Icons.smart_toy_rounded,
                    size: 18,
                    color: Pc.agent,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      a == null ? 'No agent activity yet' : 'Last action: $a',
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: Pc.textMuted,
                        fontSize: 13,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        );
      },
    );
  }
}
