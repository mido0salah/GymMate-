import 'dart:io';

import 'package:camera/camera.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:google_mlkit_pose_detection/google_mlkit_pose_detection.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/providers.dart';
import '../../core/models/split.dart';
import '../../core/services/voice_coach.dart';
import 'pose/geometry.dart';
import 'pose/rep_counter.dart';

class TrackerResult {
  const TrackerResult(this.reps, this.formScore, {this.badReps = 0, this.confidence = 1});
  final int reps;
  final int formScore;
  final int badReps;

  /// Share of analysed frames in which the whole body was found (0–1).
  final double confidence;

  /// Model id stored with AI-tracked sets so results can be compared later.
  static const model = 'mlkit-pose+rules-1';
}

/// Live camera screen: on-device pose detection (ML Kit) feeds [RepCounter],
/// and [VoiceCoach] speaks counts and form cues. No video leaves the device.
class CameraTrackerScreen extends ConsumerStatefulWidget {
  const CameraTrackerScreen({super.key, required this.exercise});
  final Exercise exercise;

  @override
  ConsumerState<CameraTrackerScreen> createState() => _CameraTrackerScreenState();
}

class _CameraTrackerScreenState extends ConsumerState<CameraTrackerScreen> {
  CameraController? _controller;
  late final PoseDetector _detector =
      PoseDetector(options: PoseDetectorOptions(mode: PoseDetectionMode.stream));
  late final RepCounter _counter = RepCounter(widget.exercise.tracked!);
  late final VoiceCoach _voice = VoiceCoach(ref.read(stringsProvider));
  bool _busy = false;
  String? _error;
  String? _lastCue;
  bool _bodyVisible = false;
  int _frames = 0, _framesWithBody = 0;

  static const _jointMap = {
    PoseLandmarkType.leftEar: Joint.leftEar,
    PoseLandmarkType.rightEar: Joint.rightEar,
    PoseLandmarkType.leftShoulder: Joint.leftShoulder,
    PoseLandmarkType.rightShoulder: Joint.rightShoulder,
    PoseLandmarkType.leftElbow: Joint.leftElbow,
    PoseLandmarkType.rightElbow: Joint.rightElbow,
    PoseLandmarkType.leftWrist: Joint.leftWrist,
    PoseLandmarkType.rightWrist: Joint.rightWrist,
    PoseLandmarkType.leftHip: Joint.leftHip,
    PoseLandmarkType.rightHip: Joint.rightHip,
    PoseLandmarkType.leftKnee: Joint.leftKnee,
    PoseLandmarkType.rightKnee: Joint.rightKnee,
    PoseLandmarkType.leftAnkle: Joint.leftAnkle,
    PoseLandmarkType.rightAnkle: Joint.rightAnkle,
  };

  @override
  void initState() {
    super.initState();
    _start();
  }

  Future<void> _start() async {
    try {
      await _voice.init();
      final cameras = await availableCameras();
      final cam = cameras.firstWhere(
        (c) => c.lensDirection == CameraLensDirection.front,
        orElse: () => cameras.first,
      );
      final controller = CameraController(
        cam,
        ResolutionPreset.medium,
        enableAudio: false,
        imageFormatGroup: Platform.isAndroid ? ImageFormatGroup.nv21 : ImageFormatGroup.bgra8888,
      );
      await controller.initialize();
      await controller.startImageStream(_onFrame);
      if (!mounted) return;
      setState(() => _controller = controller);
    } on CameraException catch (e) {
      setState(() => _error = e.code == 'CameraAccessDenied'
          ? ref.read(stringsProvider).cameraPermission
          : e.description ?? e.code);
    }
  }

  InputImage? _toInputImage(CameraImage image) {
    final controller = _controller;
    if (controller == null) return null;
    final rotation = InputImageRotationValue.fromRawValue(controller.description.sensorOrientation);
    final format = InputImageFormatValue.fromRawValue(image.format.raw as int);
    if (rotation == null || format == null || image.planes.length != 1) return null;
    final plane = image.planes.first;
    return InputImage.fromBytes(
      bytes: plane.bytes,
      metadata: InputImageMetadata(
        size: Size(image.width.toDouble(), image.height.toDouble()),
        rotation: rotation,
        format: format,
        bytesPerRow: plane.bytesPerRow,
      ),
    );
  }

  Future<void> _onFrame(CameraImage image) async {
    if (_busy) return;
    _busy = true;
    try {
      final input = _toInputImage(image);
      if (input == null) return;
      final poses = await _detector.processImage(input);
      _frames++;
      if (poses.isNotEmpty) _framesWithBody++;
      if (poses.isEmpty) {
        if (_bodyVisible && mounted) setState(() => _bodyVisible = false);
        return;
      }
      final frame = <Joint, Point2>{
        for (final e in poses.first.landmarks.entries)
          if (_jointMap[e.key] != null) _jointMap[e.key]!: Point2(e.value.x, e.value.y, likelihood: e.value.likelihood),
      };
      final event = _counter.addFrame(frame);
      if (!mounted) return;
      setState(() {
        _bodyVisible = true;
        if (event != null) {
          _lastCue = event.goodForm ? null : ref.read(stringsProvider).issue(event.issues.first);
        }
      });
      if (event != null) {
        HapticFeedback.lightImpact();
        _voice.onRep(event);
      }
    } catch (e) {
      debugPrint('pose error: $e');
    } finally {
      _busy = false;
    }
  }

  @override
  void dispose() {
    final c = _controller;
    _controller = null;
    if (c != null) {
      if (c.value.isStreamingImages) c.stopImageStream();
      c.dispose();
    }
    _detector.close();
    _voice.dispose();
    super.dispose();
  }

  void _done() => Navigator.of(context).pop(TrackerResult(
        _counter.count,
        _counter.formScore,
        badReps: _counter.count - _counter.goodReps,
        confidence: _frames == 0 ? 0 : _framesWithBody / _frames,
      ));

  @override
  Widget build(BuildContext context) {
    final s = ref.watch(stringsProvider);
    final c = _controller;
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        title: Text(widget.exercise.name(s.lang)),
        actions: [
          IconButton(
            icon: Icon(_voice.enabled ? Icons.volume_up : Icons.volume_off),
            onPressed: () => setState(() => _voice.enabled = !_voice.enabled),
          ),
        ],
      ),
      body: _error != null
          ? Center(child: Padding(padding: const EdgeInsets.all(24), child: Text(_error!, textAlign: TextAlign.center)))
          : c == null
              ? const Center(child: CircularProgressIndicator())
              : Stack(fit: StackFit.expand, children: [
                  Center(child: CameraPreview(c)),
                  Positioned(
                    top: 16,
                    left: 16,
                    right: 16,
                    child: Column(children: [
                      Text('${_counter.count}',
                          style: const TextStyle(fontSize: 96, fontWeight: FontWeight.bold, color: Colors.white)),
                      Text('${s.formScore}: ${_counter.formScore}%',
                          style: const TextStyle(color: Colors.white70, fontSize: 18)),
                      if (!_bodyVisible)
                        Padding(
                          padding: const EdgeInsets.only(top: 8),
                          child: Chip(label: Text(s.viewHint(_counter.spec.view))),
                        ),
                      if (_lastCue != null)
                        Padding(
                          padding: const EdgeInsets.only(top: 8),
                          child: Chip(
                            avatar: const Icon(Icons.warning_amber, color: Colors.orange),
                            label: Text(_lastCue!),
                          ),
                        ),
                    ]),
                  ),
                  Positioned(
                    bottom: 24,
                    left: 24,
                    right: 24,
                    child: FilledButton(onPressed: _done, child: Text(s.done)),
                  ),
                ]),
    );
  }
}
