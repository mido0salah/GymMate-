import 'dart:math' as math;

import '../../../core/models/split.dart';
import 'geometry.dart';
import 'rep_counter.dart';

/// Where the user should stand relative to the phone.
enum CameraView { front, side }

typedef FormRule = FormIssue? Function(PoseFrame f, RepContext ctx);

/// Rep-counting thresholds and form rules for one exercise.
///
/// [measure] returns the tracked value: a joint angle in degrees, or a
/// distance divided by shoulder width (so it works at any distance from the
/// camera and in pixel coordinates). Thresholds for the front-facing
/// exercises come from the GymMate form-correction notebook, converted from
/// MediaPipe's 0–1 frame units to shoulder widths (0.1 frame ≈ 0.45 shoulder
/// widths for a person filling the frame). Tune here after device testing.
class ExerciseSpec {
  const ExerciseSpec({
    required this.view,
    required this.measure,
    required this.start,
    required this.peak,
    this.fullRange,
    this.rangeIssue = FormIssue.notDeepEnough,
    this.rules = const [],
  });

  final CameraView view;
  final double? Function(PoseFrame f) measure;

  /// Value in the start position (e.g. arm straight = 160°).
  final double start;

  /// Value the rep must reach to count (e.g. curled = 60°).
  final double peak;

  /// Stricter value for a full range of motion. Missing it flags [rangeIssue].
  final double? fullRange;
  final FormIssue rangeIssue;
  final List<FormRule> rules;

  bool get decreasing => peak < start;
}

const minLikelihood = 0.5;

bool _ok(Point2? p) => p != null && p.likelihood >= minLikelihood;

double _dist(Point2 a, Point2 b) => math.sqrt(math.pow(a.x - b.x, 2) + math.pow(a.y - b.y, 2));

/// Distance between the shoulders, the unit for front-view distances.
double? shoulderWidth(PoseFrame f) {
  final l = f[Joint.leftShoulder], r = f[Joint.rightShoulder];
  if (!_ok(l) || !_ok(r)) return null;
  final d = _dist(l!, r!);
  return d < 1e-6 ? null : d;
}

/// Shoulder-to-hip length, the unit for side-view distances.
double? torsoLength(PoseFrame f) {
  final left = _sideIsLeft(f, Joint.leftHip, Joint.rightHip);
  final s = f[left ? Joint.leftShoulder : Joint.rightShoulder];
  final h = f[left ? Joint.leftHip : Joint.rightHip];
  if (!_ok(s) || !_ok(h)) return null;
  final d = _dist(s!, h!);
  return d < 1e-6 ? null : d;
}

bool _sideIsLeft(PoseFrame f, Joint l, Joint r) => (f[l]?.likelihood ?? 0) >= (f[r]?.likelihood ?? 0);

typedef JointTriple = (Joint, Joint, Joint);

double? _angle(PoseFrame f, JointTriple t) {
  final a = f[t.$1], b = f[t.$2], c = f[t.$3];
  if (!_ok(a) || !_ok(b) || !_ok(c)) return null;
  return jointAngle(a!, b!, c!);
}

/// Angle on the side of the body facing the camera (side-view exercises).
double? Function(PoseFrame) _bestSide(JointTriple left, JointTriple right) =>
    (f) => _sideIsLeft(f, left.$2, right.$2) ? _angle(f, left) : _angle(f, right);

/// Average of both sides when both are visible (front-view exercises).
double? Function(PoseFrame) _bothSides(JointTriple left, JointTriple right) => (f) {
      final l = _angle(f, left), r = _angle(f, right);
      if (l != null && r != null) return (l + r) / 2;
      return l ?? r;
    };

const _armL = (Joint.leftShoulder, Joint.leftElbow, Joint.leftWrist);
const _armR = (Joint.rightShoulder, Joint.rightElbow, Joint.rightWrist);
const _legL = (Joint.leftHip, Joint.leftKnee, Joint.leftAnkle);
const _legR = (Joint.rightHip, Joint.rightKnee, Joint.rightAnkle);

// ---- Rules ----

/// "Keep arms moving together": left and right angles differ too much.
FormRule armsUneven(JointTriple left, JointTriple right, double maxDiff) => (f, _) {
      final l = _angle(f, left), r = _angle(f, right);
      if (l == null || r == null) return null;
      return (l - r).abs() > maxDiff ? FormIssue.armsUneven : null;
    };

/// Elbow drifts sideways away from the shoulder line (front view).
FormRule elbowsOffShoulders(double maxShoulderWidths, FormIssue issue) => (f, _) {
      final sw = shoulderWidth(f);
      if (sw == null) return null;
      for (final (s, e) in [(Joint.leftShoulder, Joint.leftElbow), (Joint.rightShoulder, Joint.rightElbow)]) {
        final ps = f[s], pe = f[e];
        if (_ok(ps) && _ok(pe) && (ps!.x - pe!.x).abs() / sw > maxShoulderWidths) return issue;
      }
      return null;
    };

FormRule maxAngle(JointTriple left, JointTriple right, double max, FormIssue issue) => (f, _) {
      final l = _angle(f, left), r = _angle(f, right);
      return ((l ?? 0) > max || (r ?? 0) > max) ? issue : null;
    };

FormRule torsoLean(double maxDegrees) => (f, _) {
      final left = _sideIsLeft(f, Joint.leftHip, Joint.rightHip);
      final s = f[left ? Joint.leftShoulder : Joint.rightShoulder];
      final h = f[left ? Joint.leftHip : Joint.rightHip];
      if (!_ok(s) || !_ok(h)) return null;
      return angleFromVertical(h!, s!) > maxDegrees ? FormIssue.backLeaning : null;
    };

FormIssue? _kneesCaving(PoseFrame f, RepContext _) {
  final lk = f[Joint.leftKnee], rk = f[Joint.rightKnee];
  final la = f[Joint.leftAnkle], ra = f[Joint.rightAnkle];
  if ([lk, rk, la, ra].any((p) => p == null || p.likelihood <= 0.8)) return null;
  final kneeWidth = (lk!.x - rk!.x).abs();
  final ankleWidth = (la!.x - ra!.x).abs();
  return ankleWidth > 0 && kneeWidth < ankleWidth * 0.7 ? FormIssue.kneesCaving : null;
}

FormIssue? _hipsSagging(PoseFrame f, RepContext _) {
  final left = _sideIsLeft(f, Joint.leftHip, Joint.rightHip);
  final s = f[left ? Joint.leftShoulder : Joint.rightShoulder];
  final h = f[left ? Joint.leftHip : Joint.rightHip];
  final a = f[left ? Joint.leftAnkle : Joint.rightAnkle];
  final k = f[left ? Joint.leftKnee : Joint.rightKnee];
  final end = _ok(a) ? a : (_ok(k) ? k : null);
  if (!_ok(s) || !_ok(h) || end == null) return null;
  return jointAngle(s!, h!, end) < 150 ? FormIssue.hipsSagging : null;
}

FormIssue? _curlSwing(PoseFrame f, RepContext _) {
  // Upper arm should stay close to the torso (side or front view).
  final left = _sideIsLeft(f, Joint.leftElbow, Joint.rightElbow);
  final h = f[left ? Joint.leftHip : Joint.rightHip];
  final s = f[left ? Joint.leftShoulder : Joint.rightShoulder];
  final e = f[left ? Joint.leftElbow : Joint.rightElbow];
  if (!_ok(h) || !_ok(s) || !_ok(e)) return null;
  return jointAngle(h!, s!, e!) > 35 ? FormIssue.swinging : null;
}

/// Hip should stay still for isolation leg moves (notebook: 0.03 frame).
FormIssue? _hipStill(PoseFrame f, RepContext ctx) {
  final base = ctx.baseline['hipY'];
  final torso = torsoLength(f);
  final hip = f[Joint.leftHip] ?? f[Joint.rightHip];
  if (base == null || torso == null || !_ok(hip)) return null;
  return (hip!.y - base).abs() / torso > 0.1 ? FormIssue.hipMoving : null;
}

FormIssue? _neckPull(PoseFrame f, RepContext _) {
  final left = _sideIsLeft(f, Joint.leftShoulder, Joint.rightShoulder);
  final ear = f[left ? Joint.leftEar : Joint.rightEar];
  final s = f[left ? Joint.leftShoulder : Joint.rightShoulder];
  final h = f[left ? Joint.leftHip : Joint.rightHip];
  if (!_ok(ear) || !_ok(s) || !_ok(h)) return null;
  return jointAngle(ear!, s!, h!) < 130 ? FormIssue.neckPulling : null;
}

FormIssue? _armsAtShoulderHeight(PoseFrame f, RepContext _) {
  final sw = shoulderWidth(f);
  if (sw == null) return null;
  for (final (s, w) in [(Joint.leftShoulder, Joint.leftWrist), (Joint.rightShoulder, Joint.rightWrist)]) {
    final ps = f[s], pw = f[w];
    if (_ok(ps) && _ok(pw) && (ps!.y - pw!.y).abs() / sw > 0.45) return FormIssue.armsNotShoulderHeight;
  }
  return null;
}

FormIssue? _elbowsTooNarrow(PoseFrame f, RepContext _) {
  final sw = shoulderWidth(f);
  final l = f[Joint.leftElbow], r = f[Joint.rightElbow];
  if (sw == null || !_ok(l) || !_ok(r)) return null;
  return (l!.x - r!.x).abs() / sw < 0.9 ? FormIssue.elbowsTooNarrow : null;
}

// ---- Distance measures (in shoulder widths) ----

double? _wristGap(PoseFrame f) {
  final sw = shoulderWidth(f);
  final l = f[Joint.leftWrist], r = f[Joint.rightWrist];
  if (sw == null || !_ok(l) || !_ok(r)) return null;
  return _dist(l!, r!) / sw;
}

double? _shoulderToEar(PoseFrame f) {
  final sw = shoulderWidth(f);
  if (sw == null) return null;
  final ds = <double>[];
  for (final (s, e) in [(Joint.leftShoulder, Joint.leftEar), (Joint.rightShoulder, Joint.rightEar)]) {
    final ps = f[s], pe = f[e];
    if (_ok(ps) && _ok(pe)) ds.add((ps!.y - pe!.y).abs() / sw);
  }
  return ds.isEmpty ? null : ds.reduce((a, b) => a + b) / ds.length;
}

final Map<TrackedMovement, ExerciseSpec> exerciseSpecs = {
  // ---- Side view ----
  TrackedMovement.squat: ExerciseSpec(
    view: CameraView.side,
    measure: _bestSide(_legL, _legR),
    start: 160,
    peak: 110,
    fullRange: 95,
    rules: [torsoLean(50), _kneesCaving],
  ),
  TrackedMovement.lunge: ExerciseSpec(
    view: CameraView.side,
    measure: _bestSide(_legL, _legR),
    start: 160,
    peak: 115,
    fullRange: 100,
    rules: [torsoLean(50)],
  ),
  TrackedMovement.pushUp: ExerciseSpec(
    view: CameraView.side,
    measure: _bestSide(_armL, _armR),
    start: 155,
    peak: 100,
    fullRange: 90,
    rules: [_hipsSagging],
  ),
  TrackedMovement.frontRaise: ExerciseSpec(
    // Side view: from the front the arm moves toward the camera and the 2D
    // angle barely changes.
    view: CameraView.side,
    measure: _bestSide(
      (Joint.leftHip, Joint.leftShoulder, Joint.leftWrist),
      (Joint.rightHip, Joint.rightShoulder, Joint.rightWrist),
    ),
    start: 30,
    peak: 85,
    rules: [
      maxAngle((Joint.leftHip, Joint.leftShoulder, Joint.leftWrist),
          (Joint.rightHip, Joint.rightShoulder, Joint.rightWrist), 100, FormIssue.raisingTooHigh),
      torsoLean(20),
    ],
  ),
  TrackedMovement.legCurl: ExerciseSpec(
    view: CameraView.side,
    measure: _bestSide(_legL, _legR),
    start: 160,
    peak: 80,
    rules: [_hipStill],
  ),
  TrackedMovement.legExtension: ExerciseSpec(
    view: CameraView.side,
    measure: _bestSide(_legL, _legR),
    start: 90,
    peak: 150,
    fullRange: 160,
    rangeIssue: FormIssue.extendFully,
    rules: [_hipStill],
  ),
  TrackedMovement.crunch: ExerciseSpec(
    view: CameraView.side,
    measure: _bestSide(
      (Joint.leftShoulder, Joint.leftHip, Joint.leftKnee),
      (Joint.rightShoulder, Joint.rightHip, Joint.rightKnee),
    ),
    start: 120,
    peak: 80,
    rules: [_neckPull],
  ),

  // ---- Front view (both arms), from the notebook ----
  TrackedMovement.bicepCurl: ExerciseSpec(
    view: CameraView.front,
    measure: _bothSides(_armL, _armR),
    start: 150,
    peak: 60,
    rules: [elbowsOffShoulders(0.45, FormIssue.elbowsAwayFromBody), armsUneven(_armL, _armR, 20), _curlSwing],
  ),
  TrackedMovement.lateralRaise: ExerciseSpec(
    view: CameraView.front,
    measure: _bothSides(
      (Joint.leftHip, Joint.leftShoulder, Joint.leftElbow),
      (Joint.rightHip, Joint.rightShoulder, Joint.rightElbow),
    ),
    start: 30,
    peak: 85,
    rules: [
      maxAngle((Joint.leftHip, Joint.leftShoulder, Joint.leftElbow),
          (Joint.rightHip, Joint.rightShoulder, Joint.rightElbow), 100, FormIssue.raisingTooHigh),
      armsUneven((Joint.leftHip, Joint.leftShoulder, Joint.leftElbow),
          (Joint.rightHip, Joint.rightShoulder, Joint.rightElbow), 15),
    ],
  ),
  TrackedMovement.tricepPushdown: ExerciseSpec(
    view: CameraView.front,
    measure: _bothSides(_armL, _armR),
    start: 70,
    peak: 150,
    fullRange: 160,
    rangeIssue: FormIssue.partialLockout,
    rules: [elbowsOffShoulders(0.45, FormIssue.elbowsAwayFromBody), armsUneven(_armL, _armR, 20)],
  ),
  TrackedMovement.shoulderPress: ExerciseSpec(
    view: CameraView.front,
    measure: _bothSides(_armL, _armR),
    start: 75,
    peak: 150,
    fullRange: 160,
    rangeIssue: FormIssue.partialLockout,
    rules: [elbowsOffShoulders(0.9, FormIssue.elbowsNotUnderShoulders), armsUneven(_armL, _armR, 20)],
  ),
  TrackedMovement.latPulldown: ExerciseSpec(
    view: CameraView.front,
    measure: _bothSides(_armL, _armR),
    start: 150,
    peak: 80,
    rules: [_elbowsTooNarrow, armsUneven(_armL, _armR, 15)],
  ),
  TrackedMovement.seatedRow: ExerciseSpec(
    view: CameraView.front,
    measure: _bothSides(_armL, _armR),
    start: 140,
    peak: 80,
    rules: [elbowsOffShoulders(0.45, FormIssue.elbowsAwayFromBody), armsUneven(_armL, _armR, 15)],
  ),
  TrackedMovement.chestFly: ExerciseSpec(
    view: CameraView.front,
    measure: _wristGap,
    start: 2.6,
    peak: 0.9,
    rules: [_armsAtShoulderHeight],
  ),
  TrackedMovement.shrugs: ExerciseSpec(
    view: CameraView.front,
    measure: _shoulderToEar,
    start: 0.68,
    peak: 0.52,
    fullRange: 0.48,
    rangeIssue: FormIssue.shrugHigher,
  ),
};
