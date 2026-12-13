import '../../../core/models/split.dart';
import 'geometry.dart';

/// Body landmarks we need, keyed by a simple name.
/// Mirrors the ML Kit / BlazePose landmark set.
enum Joint {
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
}

class RepEvent {
  const RepEvent({required this.count, required this.goodForm, required this.issues});
  final int count;
  final bool goodForm;
  final Set<FormIssue> issues;
}

/// Thresholds for one movement: the tracked joint angle goes from [upAngle]
/// (start position) to below [downAngle] (bottom) and back to complete a rep.
class _MovementSpec {
  const _MovementSpec({required this.downAngle, required this.upAngle, required this.depthTarget});
  final double downAngle;
  final double upAngle;

  /// Angle the user should reach at the bottom for a full-range rep.
  final double depthTarget;
}

const _specs = {
  TrackedMovement.squat: _MovementSpec(downAngle: 110, upAngle: 160, depthTarget: 95),
  TrackedMovement.lunge: _MovementSpec(downAngle: 115, upAngle: 160, depthTarget: 100),
  TrackedMovement.pushUp: _MovementSpec(downAngle: 100, upAngle: 155, depthTarget: 90),
  TrackedMovement.bicepCurl: _MovementSpec(downAngle: 60, upAngle: 140, depthTarget: 50),
  TrackedMovement.shoulderPress: _MovementSpec(downAngle: 100, upAngle: 155, depthTarget: 90),
};

/// Counts reps with a two-state machine on a primary joint angle, and collects
/// form issues seen during each rep. Feed it one [PoseFrame] per camera frame.
///
/// The angle is smoothed with an exponential moving average to ignore jitter.
class RepCounter {
  RepCounter(this.movement) : _spec = _specs[movement]!;

  final TrackedMovement movement;
  final _MovementSpec _spec;

  int count = 0;
  int goodReps = 0;
  bool _down = false;
  double? _smoothed;
  double _minAngleThisRep = 180;
  final Set<FormIssue> _issues = {};

  static const _alpha = 0.4;
  static const minLikelihood = 0.5;

  int get formScore => count == 0 ? 100 : (goodReps * 100 / count).round();
  double? get currentAngle => _smoothed;

  /// Returns a [RepEvent] when a rep completes, otherwise null.
  RepEvent? addFrame(PoseFrame f) {
    final raw = _primaryAngle(f);
    if (raw == null) return null;
    _smoothed = _smoothed == null ? raw : _alpha * raw + (1 - _alpha) * _smoothed!;
    final a = _smoothed!;

    _checkForm(f);

    if (!_down && a < _spec.downAngle) {
      _down = true;
      _minAngleThisRep = a;
    } else if (_down) {
      if (a < _minAngleThisRep) _minAngleThisRep = a;
      if (a > _spec.upAngle) {
        _down = false;
        count++;
        if (_minAngleThisRep > _spec.depthTarget) {
          _issues.add(FormIssue.notDeepEnough);
        }
        final good = _issues.isEmpty;
        if (good) goodReps++;
        final event = RepEvent(count: count, goodForm: good, issues: {..._issues});
        _issues.clear();
        _minAngleThisRep = 180;
        return event;
      }
    }
    return null;
  }

  void reset() {
    count = 0;
    goodReps = 0;
    _down = false;
    _smoothed = null;
    _issues.clear();
    _minAngleThisRep = 180;
  }

  /// Picks the side of the body facing the camera (higher landmark confidence).
  bool _useLeft(PoseFrame f, Joint l, Joint r) =>
      (f[l]?.likelihood ?? 0) >= (f[r]?.likelihood ?? 0);

  double? _angle(PoseFrame f, Joint a, Joint b, Joint c) {
    final pa = f[a], pb = f[b], pc = f[c];
    if (pa == null || pb == null || pc == null) return null;
    if ([pa, pb, pc].any((p) => p.likelihood < minLikelihood)) return null;
    return jointAngle(pa, pb, pc);
  }

  double? _primaryAngle(PoseFrame f) {
    switch (movement) {
      case TrackedMovement.squat:
      case TrackedMovement.lunge:
        return _useLeft(f, Joint.leftKnee, Joint.rightKnee)
            ? _angle(f, Joint.leftHip, Joint.leftKnee, Joint.leftAnkle)
            : _angle(f, Joint.rightHip, Joint.rightKnee, Joint.rightAnkle);
      case TrackedMovement.pushUp:
      case TrackedMovement.bicepCurl:
      case TrackedMovement.shoulderPress:
        return _useLeft(f, Joint.leftElbow, Joint.rightElbow)
            ? _angle(f, Joint.leftShoulder, Joint.leftElbow, Joint.leftWrist)
            : _angle(f, Joint.rightShoulder, Joint.rightElbow, Joint.rightWrist);
    }
  }

  void _checkForm(PoseFrame f) {
    final left = _useLeft(f, Joint.leftHip, Joint.rightHip);
    final shoulder = f[left ? Joint.leftShoulder : Joint.rightShoulder];
    final hip = f[left ? Joint.leftHip : Joint.rightHip];
    final knee = f[left ? Joint.leftKnee : Joint.rightKnee];
    final ankle = f[left ? Joint.leftAnkle : Joint.rightAnkle];
    final elbow = f[left ? Joint.leftElbow : Joint.rightElbow];

    switch (movement) {
      case TrackedMovement.squat:
      case TrackedMovement.lunge:
        if (_down && shoulder != null && hip != null) {
          if (angleFromVertical(hip, shoulder) > 50) _issues.add(FormIssue.backLeaning);
        }
        final lk = f[Joint.leftKnee], rk = f[Joint.rightKnee];
        final la = f[Joint.leftAnkle], ra = f[Joint.rightAnkle];
        if (_down && movement == TrackedMovement.squat &&
            lk != null && rk != null && la != null && ra != null &&
            [lk, rk, la, ra].every((p) => p.likelihood > 0.8)) {
          final kneeWidth = (lk.x - rk.x).abs();
          final ankleWidth = (la.x - ra.x).abs();
          if (ankleWidth > 0 && kneeWidth < ankleWidth * 0.7) {
            _issues.add(FormIssue.kneesCaving);
          }
        }
      case TrackedMovement.pushUp:
        if (shoulder != null && hip != null && ankle != null) {
          if (jointAngle(shoulder, hip, ankle) < 150) _issues.add(FormIssue.hipsSagging);
        } else if (shoulder != null && hip != null && knee != null) {
          if (jointAngle(shoulder, hip, knee) < 150) _issues.add(FormIssue.hipsSagging);
        }
      case TrackedMovement.bicepCurl:
        if (shoulder != null && elbow != null && hip != null && _down) {
          // Upper arm should stay close to the torso.
          if (jointAngle(hip, shoulder, elbow) > 35) _issues.add(FormIssue.swinging);
        }
      case TrackedMovement.shoulderPress:
        if (shoulder != null && hip != null && angleFromVertical(hip, shoulder) > 20) {
          _issues.add(FormIssue.backLeaning);
        }
    }
  }
}
