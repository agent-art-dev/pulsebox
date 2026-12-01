import 'package:flutter/foundation.dart';

import '../groovebox_session.dart';
import '../perf/perf_counters.dart';
import '../slices.dart';

/// Base class of the view-model controllers: a [ChangeNotifier] that
/// re-notifies only when the part of the session it depends on changes.
///
/// Subclasses list the slices they read in [dependencies] (§17; default:
/// the whole session – legacy) and return the relevant state from
/// [selectKey] (a record of identities/values). [selectKey] is evaluated
/// only when one of the dependencies fired; a change that leaves the key
/// equal does not notify. Own state changes call [notifyListeners]
/// directly.
abstract class SessionController extends ChangeNotifier {
  SessionController(this.session) {
    _key = selectKey();
    final deps = dependencies;
    _deps = deps.isEmpty
        ? null
        : (deps.length == 1 ? deps.first : Listenable.merge(deps));
    _deps?.addListener(_onSession);
  }

  final GrooveboxSession session;
  Listenable? _deps;
  Object? _key;
  bool _disposed = false;

  /// Shortcut for `session.slices`.
  SessionSlices get slices => session.slices;

  /// Listenables whose changes may change [selectKey]. Evaluated once in
  /// the constructor (subclass fields are not initialized yet: use
  /// `session`/`slices` only).
  @protected
  List<Listenable> get dependencies => <Listenable>[session];

  /// Value(s) this controller's listeners depend on.
  @protected
  Object? selectKey();

  void _onSession() {
    final k = selectKey();
    if (k != _key) {
      _key = k;
      notifyListeners();
    }
  }

  @override
  void notifyListeners() {
    if (_disposed) return;
    PerfCounters.notify();
    super.notifyListeners();
  }

  bool get isDisposed => _disposed;

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _deps?.removeListener(_onSession);
    super.dispose();
  }
}
