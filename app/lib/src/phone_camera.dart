import 'dart:io';
import 'dart:typed_data';

import 'package:camera/camera.dart';

import 'dashcam.dart';

/// The phone's own rear camera as a frame source, for dashcams the app cannot
/// read. Stills only, no audio. Works while the app is on screen (a mounted
/// phone); Android does not let an app open the camera from the background.
class PhoneCameraAdapter implements DashcamAdapter {
  CameraController? _controller;

  Future<CameraController> _ready() async {
    final existing = _controller;
    if (existing != null && existing.value.isInitialized) return existing;
    final cameras = await availableCameras();
    if (cameras.isEmpty) throw DashcamException('This phone reports no camera.');
    final back = cameras.firstWhere(
      (c) => c.lensDirection == CameraLensDirection.back,
      orElse: () => cameras.first,
    );
    final controller = CameraController(
      back,
      ResolutionPreset.medium,
      enableAudio: false,
      imageFormatGroup: ImageFormatGroup.jpeg,
    );
    await controller.initialize();
    try {
      await controller.setFlashMode(FlashMode.off);
    } on Object {
      // Some cameras have no flash control.
    }
    _controller = controller;
    return controller;
  }

  @override
  Future<Capture> capture(int n) async {
    if (n < 1) throw DashcamException('frame count must be at least 1');
    final CameraController controller;
    try {
      controller = await _ready();
    } on CameraException catch (e) {
      throw DashcamException('Phone camera: ${e.description ?? e.code}');
    }
    final frames = <Uint8List>[];
    for (var i = 0; i < n; i++) {
      try {
        final shot = await controller.takePicture();
        frames.add(await shot.readAsBytes());
        try {
          await File(shot.path).delete();
        } on Object {
          // The picture sits in the app's cache folder and is cleared by Android.
        }
      } on CameraException catch (e) {
        if (frames.isEmpty) throw DashcamException('Phone camera: ${e.description ?? e.code}');
        break;
      }
      if (i + 1 < n) await Future<void>.delayed(const Duration(milliseconds: 200));
    }
    return Capture(source: 'phone-camera', jpegs: frames);
  }

  Future<void> dispose() async {
    final c = _controller;
    _controller = null;
    await c?.dispose();
  }
}
