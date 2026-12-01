import 'package:flutter/widgets.dart';

import 'groovebox.dart';

/// Provides the [Groovebox] (session + controllers) to the widget tree.
///
/// ```dart
/// final gb = SessionScope.of(context);
/// ListenableBuilder(listenable: gb.transport, builder: ...);
/// ```
///
/// Depending on the scope itself never rebuilds (the groovebox instance
/// does not change); listen to the individual controllers / notifiers.
class SessionScope extends InheritedWidget {
  const SessionScope({super.key, required this.groovebox, required super.child});

  final Groovebox groovebox;

  static Groovebox of(BuildContext context) {
    final scope = context.getInheritedWidgetOfExactType<SessionScope>();
    assert(scope != null, 'No SessionScope above this context');
    return scope!.groovebox;
  }

  static Groovebox? maybeOf(BuildContext context) =>
      context.getInheritedWidgetOfExactType<SessionScope>()?.groovebox;

  @override
  bool updateShouldNotify(SessionScope oldWidget) =>
      !identical(groovebox, oldWidget.groovebox);
}
