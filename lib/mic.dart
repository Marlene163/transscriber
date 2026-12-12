// Mikrofon -> 16 kHz Mono Float32
import 'dart:async';
import 'dart:typed_data';

import 'package:record/record.dart';

class Mic {
  final _recorder = AudioRecorder();
  StreamSubscription<Uint8List>? _sub;
  int? _leftover; // ungerades Byte aus dem letzten Block

  bool get isRunning => _sub != null;

  /// Startet die Aufnahme. Gibt false zurück, wenn keine Berechtigung.
  Future<bool> start(void Function(Float32List samples) onSamples) async {
    if (_sub != null) return true;
    if (!await _recorder.hasPermission()) return false;

    final stream = await _recorder.startStream(RecordConfig(
      encoder: AudioEncoder.pcm16bits,
      sampleRate: 16000,
      numChannels: 1,
    ));
    _leftover = null;
    _sub = stream.listen((data) {
      final samples = _toFloat(data);
      if (samples.isNotEmpty) onSamples(samples);
    });
    return true;
  }

  Future<void> stop() async {
    await _sub?.cancel();
    _sub = null;
    if (await _recorder.isRecording()) {
      await _recorder.stop();
    }
  }

  Float32List _toFloat(Uint8List data) {
    Uint8List bytes = data;
    if (_leftover != null) {
      bytes = Uint8List(data.length + 1)
        ..[0] = _leftover!
        ..setRange(1, data.length + 1, data);
      _leftover = null;
    }
    final n = bytes.length ~/ 2;
    if (bytes.length.isOdd) _leftover = bytes.last;
    final bd = ByteData.sublistView(bytes);
    final out = Float32List(n);
    for (var i = 0; i < n; i++) {
      out[i] = bd.getInt16(i * 2, Endian.little) / 32768.0;
    }
    return out;
  }

  Future<void> dispose() async {
    await stop();
    await _recorder.dispose();
  }
}
