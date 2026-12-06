import 'package:flutter/foundation.dart';
import 'package:geolocator/geolocator.dart';

import 'replay.dart';

Future<void> ensureAndroidLocationPermission() async {
  if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return;
  var perm = await Geolocator.checkPermission();
  if (perm == LocationPermission.denied) {
    perm = await Geolocator.requestPermission();
  }
  if (perm == LocationPermission.denied || perm == LocationPermission.deniedForever) {
    throw StateError('Location permission is required for GPS and for joining a dashcam Wi-Fi.');
  }
}

Stream<GeoFix> gpsFixes() async* {
  if (kIsWeb ||
      defaultTargetPlatform == TargetPlatform.linux ||
      defaultTargetPlatform == TargetPlatform.macOS ||
      defaultTargetPlatform == TargetPlatform.windows) {
    throw StateError('GPS mode is for the Android app. Use replay on this desktop.');
  }
  final enabled = await Geolocator.isLocationServiceEnabled();
  if (!enabled) {
    throw StateError('Location services are off.');
  }
  await ensureAndroidLocationPermission();
  yield* Geolocator.getPositionStream(
    locationSettings: const LocationSettings(accuracy: LocationAccuracy.high, distanceFilter: 8),
  ).map(
    (p) => GeoFix(
      lat: p.latitude,
      lon: p.longitude,
      time: p.timestamp,
      speedMps: p.speed,
    ),
  );
}
