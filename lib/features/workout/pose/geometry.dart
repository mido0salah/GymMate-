import 'dart:math' as math;

/// A 2D body landmark, decoupled from ML Kit so the logic is unit-testable.
class Point2 {
  const Point2(this.x, this.y, {this.likelihood = 1});
  final double x;
  final double y;
  final double likelihood;
}

/// Angle at [b] formed by a-b-c, in degrees (0-180).
double jointAngle(Point2 a, Point2 b, Point2 c) {
  final ab = math.atan2(a.y - b.y, a.x - b.x);
  final cb = math.atan2(c.y - b.y, c.x - b.x);
  var deg = ((ab - cb) * 180 / math.pi).abs();
  if (deg > 180) deg = 360 - deg;
  return deg;
}

/// Angle in degrees between the segment a->b and the vertical axis.
double angleFromVertical(Point2 a, Point2 b) {
  final dx = (b.x - a.x).abs();
  final dy = (b.y - a.y).abs();
  return math.atan2(dx, dy) * 180 / math.pi;
}
