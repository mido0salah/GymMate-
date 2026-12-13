import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:gymmate/core/models/split.dart';
import 'package:gymmate/features/workout/pose/geometry.dart';
import 'package:gymmate/features/workout/pose/rep_counter.dart';

/// Builds a side-view squat frame with the given knee angle (degrees).
PoseFrame squatFrame(double kneeDeg, {double torsoLeanDeg = 10}) {
  const knee = Point2(0, 0);
  const ankle = Point2(0, 1); // shin straight down (y grows downward)
  final r = (180 - kneeDeg) * math.pi / 180;
  // Thigh rotated from straight-up by (180 - kneeDeg).
  final hip = Point2(-math.sin(r), -math.cos(r));
  final lean = torsoLeanDeg * math.pi / 180;
  final shoulder = Point2(hip.x + math.sin(lean), hip.y - math.cos(lean));
  return {
    Joint.leftHip: hip,
    Joint.leftKnee: knee,
    Joint.leftAnkle: ankle,
    Joint.leftShoulder: shoulder,
    Joint.rightHip: Point2(hip.x, hip.y, likelihood: 0.1),
    Joint.rightKnee: const Point2(0, 0, likelihood: 0.1),
    Joint.rightAnkle: const Point2(0, 1, likelihood: 0.1),
  };
}

void feed(RepCounter c, List<double> angles, {double lean = 10, List<RepEvent>? out}) {
  for (final a in angles) {
    // Repeat frames so the moving average settles, like a real 30fps stream.
    for (var i = 0; i < 6; i++) {
      final e = c.addFrame(squatFrame(a, torsoLeanDeg: lean));
      if (e != null) out?.add(e);
    }
  }
}

void main() {
  test('jointAngle measures a right angle', () {
    expect(jointAngle(const Point2(1, 0), const Point2(0, 0), const Point2(0, 1)), closeTo(90, 0.001));
  });

  test('counts full-depth squats as good reps', () {
    final c = RepCounter(TrackedMovement.squat);
    final events = <RepEvent>[];
    for (var i = 0; i < 3; i++) {
      feed(c, [175, 140, 90, 85, 140, 175], out: events);
    }
    expect(c.count, 3);
    expect(c.formScore, 100);
    expect(events.every((e) => e.goodForm), isTrue);
  });

  test('flags shallow squats', () {
    final c = RepCounter(TrackedMovement.squat);
    final events = <RepEvent>[];
    feed(c, [175, 130, 105, 130, 175], out: events);
    expect(c.count, 1);
    expect(events.single.issues, contains(FormIssue.notDeepEnough));
    expect(c.formScore, 0);
  });

  test('flags leaning torso at the bottom', () {
    final c = RepCounter(TrackedMovement.squat);
    final events = <RepEvent>[];
    feed(c, [175, 90, 175], lean: 65, out: events);
    expect(events.single.issues, contains(FormIssue.backLeaning));
  });

  test('ignores half movements that never return to the top', () {
    final c = RepCounter(TrackedMovement.squat);
    feed(c, [175, 90, 140, 90, 140]);
    expect(c.count, 0);
  });

  test('ignores low-confidence landmarks', () {
    final c = RepCounter(TrackedMovement.squat);
    final f = squatFrame(90).map((k, v) => MapEntry(k, Point2(v.x, v.y, likelihood: 0.2)));
    expect(c.addFrame(f), isNull);
    expect(c.currentAngle, isNull);
  });
}
