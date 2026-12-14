import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:gymmate/core/models/split.dart';
import 'package:gymmate/features/workout/pose/exercise_specs.dart';
import 'package:gymmate/features/workout/pose/geometry.dart';
import 'package:gymmate/features/workout/pose/rep_counter.dart';

/// Front-view pose in pixel coordinates (y grows downward).
/// [elbowL]/[elbowR]: elbow angle in degrees (180 = straight arm hanging).
/// [scale] simulates standing closer/farther from the camera.
PoseFrame frontPose({
  double elbowL = 175,
  double elbowR = 175,
  double armRaiseL = 5,
  double armRaiseR = 5,
  double elbowDriftL = 0,
  double scale = 100,
  double earGap = 0.8,
  Point2? wristL,
  Point2? wristR,
}) {
  final ls = Point2(400 - 0.5 * scale, 300), rs = Point2(400 + 0.5 * scale, 300);
  Point2 elbow(Point2 s, double raiseDeg, int dir, double drift) {
    final r = raiseDeg * math.pi / 180;
    return Point2(s.x + dir * (math.sin(r) * 1.2 * scale + drift * scale), s.y + math.cos(r) * 1.2 * scale);
  }

  Point2 wrist(Point2 s, Point2 e, double elbowDeg, int dir) {
    // Upper arm direction from shoulder to elbow, rotate by (180 - elbowDeg).
    final ux = (e.x - s.x), uy = (e.y - s.y);
    final len = math.sqrt(ux * ux + uy * uy);
    final base = math.atan2(uy, ux);
    final a = base - dir * (180 - elbowDeg) * math.pi / 180;
    return Point2(e.x + math.cos(a) * len, e.y + math.sin(a) * len);
  }

  final le = elbow(ls, armRaiseL, -1, elbowDriftL), re = elbow(rs, armRaiseR, 1, 0);
  return {
    Joint.leftShoulder: ls,
    Joint.rightShoulder: rs,
    Joint.leftElbow: le,
    Joint.rightElbow: re,
    Joint.leftWrist: wristL ?? wrist(ls, le, elbowL, -1),
    Joint.rightWrist: wristR ?? wrist(rs, re, elbowR, 1),
    Joint.leftHip: Point2(400 - 0.4 * scale, 300 + 2.5 * scale),
    Joint.rightHip: Point2(400 + 0.4 * scale, 300 + 2.5 * scale),
    Joint.leftEar: Point2(400 - 0.3 * scale, 300 - earGap * scale),
    Joint.rightEar: Point2(400 + 0.3 * scale, 300 - earGap * scale),
  };
}

List<RepEvent> run(RepCounter c, Iterable<PoseFrame> frames) {
  final out = <RepEvent>[];
  for (final f in frames) {
    for (var i = 0; i < 6; i++) {
      final e = c.addFrame(f);
      if (e != null) out.add(e);
    }
  }
  return out;
}

void main() {
  test('every tracked exercise has a spec', () {
    for (final m in TrackedMovement.values) {
      expect(exerciseSpecs[m], isNotNull, reason: m.name);
    }
  });

  test('bicep curl counts clean reps with both arms', () {
    final c = RepCounter(TrackedMovement.bicepCurl);
    final ev = run(c, [
      for (var i = 0; i < 3; i++) ...[for (final a in [175.0, 120.0, 50.0, 40.0, 120.0, 175.0]) frontPose(elbowL: a, elbowR: a)],
    ]);
    expect(c.count, 3);
    expect(ev.every((e) => e.goodForm), isTrue, reason: ev.map((e) => e.issues).toString());
  });

  test('bicep curl flags arms out of sync', () {
    final c = RepCounter(TrackedMovement.bicepCurl);
    final ev = run(c, [for (final a in [175.0, 50.0, 175.0]) frontPose(elbowL: a == 50 ? 35 : a, elbowR: a == 50 ? 65 : a)]);
    expect(c.count, 1);
    expect(ev.single.issues, contains(FormIssue.armsUneven));
  });

  test('bicep curl flags elbows drifting away from the body', () {
    final c = RepCounter(TrackedMovement.bicepCurl);
    final ev = run(c, [for (final a in [175.0, 50.0, 175.0]) frontPose(elbowL: a, elbowR: a, elbowDriftL: a == 50 ? 0.7 : 0)]);
    expect(ev.single.issues, contains(FormIssue.elbowsAwayFromBody));
  });

  test('works the same at any distance from the camera', () {
    for (final scale in [40.0, 100.0, 400.0]) {
      final c = RepCounter(TrackedMovement.bicepCurl);
      final ev = run(c, [for (final a in [175.0, 50.0, 175.0]) frontPose(elbowL: a, elbowR: a, scale: scale, elbowDriftL: a == 50 ? 0.7 : 0)]);
      expect(c.count, 1, reason: 'scale $scale');
      expect(ev.single.issues, contains(FormIssue.elbowsAwayFromBody), reason: 'scale $scale');
      expect(ev.single.issues, isNot(contains(FormIssue.armsUneven)), reason: 'scale $scale');
    }
  });

  test('lateral raise counts and flags raising above the shoulder', () {
    final c = RepCounter(TrackedMovement.lateralRaise);
    final ok = run(c, [for (final r in [10.0, 60.0, 90.0, 60.0, 10.0]) frontPose(armRaiseL: r, armRaiseR: r)]);
    expect(ok.single.goodForm, isTrue);
    final high = run(c, [for (final r in [10.0, 115.0, 10.0]) frontPose(armRaiseL: r, armRaiseR: r)]);
    expect(high.single.issues, contains(FormIssue.raisingTooHigh));
    expect(c.count, 2);
  });

  test('chest fly counts wrists closing, measured in shoulder widths', () {
    final c = RepCounter(TrackedMovement.chestFly);
    // Wrists at shoulder height: wide open (3 shoulder widths) then together.
    PoseFrame fly(double gap) =>
        frontPose(wristL: Point2(400 - gap * 50, 300), wristR: Point2(400 + gap * 50, 300));
    final ev = run(c, [fly(3.0), fly(1.5), fly(0.5), fly(1.5), fly(3.0)]);
    expect(c.count, 1);
    expect(ev.single.goodForm, isTrue);
  });

  test('shrugs: partial shrug is counted but asked to go higher', () {
    final c = RepCounter(TrackedMovement.shrugs);
    final ev = run(c, [for (final g in [0.8, 0.5, 0.8]) frontPose(earGap: g)]);
    expect(c.count, 1);
    expect(ev.single.issues, contains(FormIssue.shrugHigher));
    final ev2 = run(c, [for (final g in [0.8, 0.4, 0.8]) frontPose(earGap: g)]);
    expect(ev2.single.goodForm, isTrue);
  });

  test('specs: decreasing vs increasing movements', () {
    expect(exerciseSpecs[TrackedMovement.bicepCurl]!.decreasing, isTrue);
    expect(exerciseSpecs[TrackedMovement.lateralRaise]!.decreasing, isFalse);
    expect(exerciseSpecs[TrackedMovement.legExtension]!.view, CameraView.side);
  });
}
