import 'audio_engine.dart';
import 'constants.dart';

/// Optional engine capability (web): long audio recordings streamed from the
/// audio thread in chunks ("recorder tap", `pulsebox.recStart/recPause/
/// recStop`). Unlike [AudioEngine.startCapture] nothing is preallocated for
/// the maximum length (the web engine capture allocates `maxFrames` on the
/// audio thread), recordings have no length limit and can be paused.
///
/// Check `engine is RecorderTap && engine.supportsRecorderTap`; otherwise use
/// [AudioEngine.startCapture] / [AudioEngine.stopCapture].
abstract interface class RecorderTap {
  bool get supportsRecorderTap;

  /// Starts streaming the audible output ([CaptureSource.resample]) or the
  /// audio input ([CaptureSource.input]).
  void tapStart(CaptureSource source, {int channels = 2});

  /// Pauses / resumes (paused audio is skipped).
  void tapPause(bool paused);

  /// Ends the recording and returns everything recorded (null if none).
  Future<SampleBuffer?> tapStop();
}

/// Optional engine capability: plays a buffer (e.g. a recording) next to the
/// engine on the same audio output, for previews.
abstract interface class AudioPreviewPlayer {
  bool get supportsPreview;

  /// Starts playing [audio] from [fromSeconds] (stops a running preview).
  Future<void> previewPlay(SampleBuffer audio, {double fromSeconds = 0});

  void previewStop();

  /// Playback position in seconds, or -1 when no preview plays.
  double get previewPosition;
}
