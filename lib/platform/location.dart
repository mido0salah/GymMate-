import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:geolocator/geolocator.dart';

/// The phone's position, or null when location is off or refused.
Future<Position?> currentPosition() async {
  try {
    var p = await Geolocator.checkPermission();
    if (p == LocationPermission.denied) p = await Geolocator.requestPermission();
    if (p == LocationPermission.denied || p == LocationPermission.deniedForever) return null;
    return await Geolocator.getCurrentPosition(locationSettings: const LocationSettings(accuracy: LocationAccuracy.medium, timeLimit: Duration(seconds: 10)));
  } catch (_) {
    return null;
  }
}

/// (latitude, longitude) for "near me" lists; null without permission.
final positionProvider = FutureProvider<(double, double)?>((ref) async {
  final p = await currentPosition();
  return p == null ? null : (p.latitude, p.longitude);
});
