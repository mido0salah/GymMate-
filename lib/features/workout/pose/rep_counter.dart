import '../../../core/models/split.dart';
import 'exercise_specs.dart';
import 'geometry.dart';

/// Body landmarks we need, keyed by a simple name.
/// Mirrors the ML Kit / BlazePose landmark set.
enum Joint {
  leftEar, rightEar,
  leftShoulder, rightShoulder, leftElbow, rightElbow, leftWrist, rightWrist,
  leftHip, rightHip, leftKnee, rightKnee, leftAnkle, rightAnkle,
}

typedef PoseFrame = Map<Joint, Point2>;

enum FormIssue {
  notDeepEnough,
  kneesCaving,
  backLeaning,
  hipsSagging,
  elbowsFlaring,
  swinging,
  partialLockout,
  // From the form-correction notebook:
  armsUneven,
  elbowsAwayFromBody,
  elbowsNotUnderShoulders,
  raisingTooHigh,
  elbowsTooNarrow,
  hipMoving,
  extendFully,
  neckPulling,
  armsNotShoulderHeight,
  shrugHigher,
}

class RepEvent {
  const RepEvent({required this.count, required this.goodForm, required this.issues});
  final int count;
  final bool goodForm;
  final Set<FormIssue> issues;
}

/// Counts reps with a two-threshold state machine on one measurement (a joint
/// angle or a normalized distance) and collects form issues during each rep.
///
/// A rep starts when the measurement is past [ExerciseSpec.start], must reach
/// [ExerciseSpec.peak], and is counted when it returns past `start`. This
/// counts every rep and flags the bad ones, so the form score stays honest.
/// Feed it one [PoseFrame] per camera frame.
class RepCounter {
  RepCounter(this.movement) : spec = exerciseSpecs[movement]!;

  final TrackedMovement movement;
  final ExerciseSpec spec;

  int count = 0;
  int goodReps = 0;
  _Phase _phase = _Phase.idle;
  double? _smoothed;
  double _bestThisRep = double.nan;
  final Set<FormIssue> _issues = {};
  final RepContext _ctx = RepContext();

  static const _alpha = 0.4;

  int get formScore => count == 0 ? 100 : (goodReps * 100 / count).round();
  double? get currentValue => _smoothed;

  /// Kept for older callers: the smoothed primary measurement.
  double? get currentAngle => _smoothed;

  bool _pastStart(double v) => spec.decreasing ? v >= spec.start : v <= spec.start;
  bool _pastPeak(double v) => spec.decreasing ? v <= spec.peak : v >= spec.peak;
  bool _better(double v, double than) => spec.decreasing ? v < than : v > than;

  /// Returns a [RepEvent] when a rep completes, otherwise null.
  RepEvent? addFrame(PoseFrame f) {
    final raw = spec.measure(f);
    if (raw == null) return null;
    _smoothed = _smoothed == null ? raw : _alpha * raw + (1 - _alpha) * _smoothed!;
    final v = _smoothed!;

    switch (_phase) {
      case _Phase.idle:
        if (_pastStart(v)) {
          _phase = _Phase.ready;
          _ctx.captureBaseline(f);
        }
      case _Phase.ready:
        if (_pastStart(v)) _ctx.captureBaseline(f);
        if (_pastPeak(v)) {
          _phase = _Phase.inRep;
          _bestThisRep = v;
        }
      case _Phase.inRep:
        if (_better(v, _bestThisRep)) _bestThisRep = v;
    }

    if (_phase == _Phase.inRep) {
      for (final rule in spec.rules) {
        final issue = rule(f, _ctx);
        if (issue != null) _issues.add(issue);
      }
      if (_pastStart(v)) return _completeRep(f);
    }
    return null;
  }

  RepEvent _completeRep(PoseFrame f) {
    count++;
    final full = spec.fullRange;
    if (full != null && !(spec.decreasing ? _bestThisRep <= full : _bestThisRep >= full)) {
      _issues.add(spec.rangeIssue);
    }
    final good = _issues.isEmpty;
    if (good) goodReps++;
    final event = RepEvent(count: count, goodForm: good, issues: {..._issues});
    _issues.clear();
    _phase = _Phase.ready;
    _ctx.captureBaseline(f);
    return event;
  }

  void reset() {
    count = 0;
    goodReps = 0;
    _phase = _Phase.idle;
    _smoothed = null;
    _issues.clear();
    _ctx.baseline.clear();
  }
}

enum _Phase { idle, ready, inRep }

/// Values captured in the start position, for rules like "keep hips still".
class RepContext {
  final Map<String, double> baseline = {};

  void captureBaseline(PoseFrame f) {
    final sw = shoulderWidth(f);
    final hip = f[Joint.leftHip] ?? f[Joint.rightHip];
    final sh = f[Joint.leftShoulder] ?? f[Joint.rightShoulder];
    if (hip != null) baseline['hipY'] = hip.y;
    if (sw != null) baseline['shoulderWidth'] = sw;
    if (hip != null && sh != null) baseline['shoulderHipY'] = (sh.y - hip.y).abs();
  }
}
