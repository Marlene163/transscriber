// Spracherkennungs-Engine: läuft in zwei Hintergrund-Isolates.
//
//   Mikrofon (UI-Isolate) --Audio--> VAD-Isolate --Satz--> Verarbeitungs-Isolate
//                                        |                     |
//                                        v                     v
//                                 SpeechState,           SegmentDone
//                                 SegmentStarted     (Text + Stimmabdruck)
//
// Das VAD-Isolate schneidet den Audiostrom an Sprechpausen in Sätze.
// Das Verarbeitungs-Isolate erzeugt pro Satz Text (Parakeet) und einen
// Stimmabdruck (Speaker Embedding). Die Zuordnung zu Personen passiert im
// UI-Isolate (speakers.dart).
import 'dart:async';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:sherpa_onnx/sherpa_onnx.dart' as so;

import 'models.dart';

const int sampleRate = 16000;
const int vadWindow = 512;

// ---------------------------------------------------------------------------
// Öffentliche Ereignisse
// ---------------------------------------------------------------------------

sealed class EngineEvent {}

class SpeechState extends EngineEvent {
  final bool speaking;
  SpeechState(this.speaking);
}

class SegmentStarted extends EngineEvent {
  final int index;
  final double seconds;
  SegmentStarted(this.index, this.seconds);
}

class SegmentDone extends EngineEvent {
  final int index;
  final String text;
  final Float32List? embedding; // normalisiert, null wenn zu kurz
  final double seconds;
  SegmentDone(this.index, this.text, this.embedding, this.seconds);
}

/// Zwischenstand eines Satzes, der noch gesprochen wird.
class PartialResult extends EngineEvent {
  final int index;
  final String text;
  final Float32List? embedding; // Stimme der letzten ~3 s
  final double seconds;
  PartialResult(this.index, this.text, this.embedding, this.seconds);
}

/// Die VAD hat einen angefangenen Satz verworfen (z. B. nur ein Geräusch).
class SegmentCancelled extends EngineEvent {
  final int index;
  SegmentCancelled(this.index);
}

class EnrollResult {
  final List<Float32List> embeddings;
  final double speechSeconds;
  EnrollResult(this.embeddings, this.speechSeconds);
}

// ---------------------------------------------------------------------------
// Interne Nachrichten
// ---------------------------------------------------------------------------

class _Ready {
  final String who;
  final SendPort port;
  _Ready(this.who, this.port);
}

class _InitError {
  final String who;
  final String error;
  _InitError(this.who, this.error);
}

class _ProcInit {
  final SendPort ui;
  final ModelPaths paths;
  _ProcInit(this.ui, this.paths);
}

class _VadInit {
  final SendPort ui;
  final SendPort proc;
  final ModelPaths paths;
  _VadInit(this.ui, this.proc, this.paths);
}

class _SegmentJob {
  final int index;
  final Float32List samples;
  _SegmentJob(this.index, this.samples);
}

class _PartialJob {
  final int index;
  final Float32List samples;
  _PartialJob(this.index, this.samples);
}

class _EnrollJob {
  final int id;
  final Float32List samples;
  _EnrollJob(this.id, this.samples);
}

class _EnrollReply {
  final int id;
  final List<Float32List> embeddings;
  final double speechSeconds;
  _EnrollReply(this.id, this.embeddings, this.speechSeconds);
}

const _cmdFlush = 'flush';
const _cmdPartialFree = 'partialFree';

class _SetPause {
  final double seconds;
  _SetPause(this.seconds);
}

// ---------------------------------------------------------------------------
// Engine (UI-Seite)
// ---------------------------------------------------------------------------

class Engine {
  final _events = StreamController<EngineEvent>.broadcast();
  Stream<EngineEvent> get events => _events.stream;

  Isolate? _vadIso;
  Isolate? _procIso;
  SendPort? _vadPort;
  SendPort? _procPort;
  ReceivePort? _rx;

  final _pending = <double>[];
  final _enrollWaiters = <int, Completer<EnrollResult>>{};
  int _enrollId = 0;

  Future<void> init(ModelPaths paths) async {
    final rx = ReceivePort();
    _rx = rx;
    final procReady = Completer<SendPort>();
    final vadReady = Completer<SendPort>();

    rx.listen((msg) {
      if (msg is _Ready) {
        final c = msg.who == 'proc' ? procReady : vadReady;
        if (!c.isCompleted) c.complete(msg.port);
      } else if (msg is _InitError) {
        final c = msg.who == 'proc' ? procReady : vadReady;
        if (!c.isCompleted) c.completeError(Exception(msg.error));
      } else if (msg is _EnrollReply) {
        _enrollWaiters
            .remove(msg.id)
            ?.complete(EnrollResult(msg.embeddings, msg.speechSeconds));
      } else if (msg is PartialResult) {
        _events.add(msg);
        _vadPort?.send(_cmdPartialFree);
      } else if (msg is EngineEvent) {
        _events.add(msg);
      }
    });

    _procIso = await Isolate.spawn(_procEntry, _ProcInit(rx.sendPort, paths));
    _procPort = await procReady.future.timeout(const Duration(minutes: 3));

    _vadIso = await Isolate.spawn(
        _vadEntry, _VadInit(rx.sendPort, _procPort!, paths));
    _vadPort = await vadReady.future.timeout(const Duration(minutes: 1));
  }

  /// Audio (16 kHz, mono, Float32) in die Pipeline geben.
  void acceptAudio(Float32List samples) {
    final port = _vadPort;
    if (port == null) return;
    _pending.addAll(samples);
    while (_pending.length >= vadWindow) {
      port.send(Float32List.fromList(_pending.sublist(0, vadWindow)));
      _pending.removeRange(0, vadWindow);
    }
  }

  /// Nach dem Stoppen: letzten angefangenen Satz noch verarbeiten.
  void flush() {
    _pending.clear();
    _vadPort?.send(_cmdFlush);
  }

  /// Wie lange Stille einen Satz beendet (Sekunden).
  void setPause(double seconds) => _vadPort?.send(_SetPause(seconds));

  /// Stimmprobe verarbeiten: liefert mehrere Stimmabdrücke.
  Future<EnrollResult> enroll(Float32List samples) {
    final id = _enrollId++;
    final c = Completer<EnrollResult>();
    _enrollWaiters[id] = c;
    _procPort!.send(_EnrollJob(id, samples));
    return c.future.timeout(const Duration(minutes: 2));
  }

  void dispose() {
    _vadIso?.kill(priority: Isolate.immediate);
    _procIso?.kill(priority: Isolate.immediate);
    _rx?.close();
    _events.close();
  }
}

// ---------------------------------------------------------------------------
// Gemeinsame Helfer (laufen in den Isolates)
// ---------------------------------------------------------------------------

so.VadModelConfig _vadConfig(String model, {double minSilence = 0.25}) =>
    so.VadModelConfig(
      sileroVad: so.SileroVadModelConfig(
        model: model,
        threshold: 0.5,
        minSilenceDuration: minSilence, // Pause, die Sätze trennt (Sprecherwechsel)
        minSpeechDuration: 0.25,
        windowSize: vadWindow,
        maxSpeechDuration: 8.0, // lange Monologe in Stücken anzeigen
      ),
      sampleRate: sampleRate,
      numThreads: 1,
      debug: false,
    );

Float32List normalize(Float32List v) {
  var sum = 0.0;
  for (final x in v) {
    sum += x * x;
  }
  final n = math.sqrt(sum);
  if (n == 0) return v;
  final out = Float32List(v.length);
  for (var i = 0; i < v.length; i++) {
    out[i] = v[i] / n;
  }
  return out;
}

Float32List? _embed(so.SpeakerEmbeddingExtractor ex, Float32List samples) {
  final stream = ex.createStream();
  stream.acceptWaveform(samples: samples, sampleRate: sampleRate);
  stream.inputFinished();
  Float32List? out;
  if (ex.isReady(stream)) {
    out = ex.compute(stream);
  }
  stream.free();
  if (out == null || out.isEmpty) return null;
  return normalize(out);
}

String _transcribe(so.OfflineRecognizer r, Float32List samples) {
  final stream = r.createStream();
  stream.acceptWaveform(samples: samples, sampleRate: sampleRate);
  r.decode(stream);
  final text = r.getResult(stream).text.trim();
  stream.free();
  return text;
}

// ---------------------------------------------------------------------------
// VAD-Isolate
// ---------------------------------------------------------------------------

Future<void> _vadEntry(_VadInit init) async {
  try {
    await so.initBindingsAsync();
    var vad = so.VoiceActivityDetector(
      config: _vadConfig(init.paths.vad),
      bufferSizeInSeconds: 60,
    );
    final rx = ReceivePort();
    init.ui.send(_Ready('vad', rx.sendPort));

    var index = 0;
    var speaking = false;

    // Für Live-Text: Audio des aktuell offenen Satzes mitschreiben.
    const prerollWindows = 10; // ~0,3 s vor der Erkennung mitnehmen
    const partialEvery = sampleRate * 6 ~/ 10; // höchstens alle ~0,6 s
    const partialMax = 8 * sampleRate;
    final preroll = <Float32List>[];
    final current = <Float32List>[];
    var currentLen = 0;
    var segmentOpen = false;
    var silentSamples = 0;
    var sinceLastPartial = 0;
    var partialBusy = false;

    void closeSegment() {
      segmentOpen = false;
      current.clear();
      currentLen = 0;
      sinceLastPartial = 0;
    }

    void drain() {
      while (!vad.isEmpty()) {
        final samples = vad.front().samples;
        vad.pop();
        final i = index++;
        init.ui.send(SegmentStarted(i, samples.length / sampleRate));
        init.proc.send(_SegmentJob(i, samples));
        closeSegment();
      }
    }

    void setSpeaking(bool s) {
      if (s != speaking) {
        speaking = s;
        init.ui.send(SpeechState(s));
      }
    }

    void maybePartial() {
      if (!segmentOpen || !speaking || partialBusy) return;
      if (currentLen < sampleRate * 6 ~/ 10 || sinceLastPartial < partialEvery) {
        return;
      }
      final buf = Float32List(currentLen);
      var off = 0;
      for (final x in current) {
        buf.setAll(off, x);
        off += x.length;
      }
      partialBusy = true;
      sinceLastPartial = 0;
      init.proc.send(_PartialJob(index, buf));
    }

    rx.listen((msg) {
      if (msg is Float32List) {
        vad.acceptWaveform(msg);
        final s = vad.isDetected();

        if (s && !segmentOpen) {
          segmentOpen = true;
          current
            ..clear()
            ..addAll(preroll);
          currentLen = current.fold(0, (n, x) => n + x.length);
          sinceLastPartial = currentLen;
        }
        if (segmentOpen) {
          current.add(msg);
          currentLen += msg.length;
          sinceLastPartial += msg.length;
          while (currentLen > partialMax && current.isNotEmpty) {
            currentLen -= current.removeAt(0).length;
          }
        }
        preroll.add(msg);
        if (preroll.length > prerollWindows) preroll.removeAt(0);

        silentSamples = s ? 0 : silentSamples + msg.length;
        setSpeaking(s);
        drain();

        // Satz angefangen, aber von der VAD verworfen (zu kurz/Geräusch).
        if (segmentOpen && silentSamples > sampleRate) {
          closeSegment();
          init.ui.send(SegmentCancelled(index));
        }
        maybePartial();
      } else if (msg is _SetPause) {
        // VAD mit neuer Pausenlänge neu anlegen (offener Satz geht verloren).
        vad.free();
        vad = so.VoiceActivityDetector(
          config: _vadConfig(init.paths.vad, minSilence: msg.seconds),
          bufferSizeInSeconds: 60,
        );
        if (segmentOpen) {
          closeSegment();
          init.ui.send(SegmentCancelled(index));
        }
      } else if (msg == _cmdPartialFree) {
        partialBusy = false;
      } else if (msg == _cmdFlush) {
        vad.flush();
        drain();
        vad.reset();
        if (segmentOpen) {
          closeSegment();
          init.ui.send(SegmentCancelled(index));
        }
        setSpeaking(false);
      }
    });
  } catch (e) {
    init.ui.send(_InitError('vad', 'Sprachpausen-Erkennung: $e'));
  }
}

// ---------------------------------------------------------------------------
// Verarbeitungs-Isolate (Text + Stimmabdruck)
// ---------------------------------------------------------------------------

Future<void> _procEntry(_ProcInit init) async {
  try {
    await so.initBindingsAsync();
    final p = init.paths;

    final recognizer = so.OfflineRecognizer(so.OfflineRecognizerConfig(
      model: so.OfflineModelConfig(
        transducer: so.OfflineTransducerModelConfig(
          encoder: p.encoder,
          decoder: p.decoder,
          joiner: p.joiner,
        ),
        tokens: p.tokens,
        modelType: 'nemo_transducer',
        numThreads: 4,
        debug: false,
      ),
    ));

    final extractor = so.SpeakerEmbeddingExtractor(
      config: so.SpeakerEmbeddingExtractorConfig(
        model: p.speaker,
        numThreads: 2,
        debug: false,
        provider: 'cpu',
      ),
    );

    so.VoiceActivityDetector? enrollVad;

    final rx = ReceivePort();
    init.ui.send(_Ready('proc', rx.sendPort));

    rx.listen((msg) {
      if (msg is _SegmentJob) {
        final secs = msg.samples.length / sampleRate;
        final emb = secs >= 0.6 ? _embed(extractor, msg.samples) : null;
        final text = _transcribe(recognizer, msg.samples);
        init.ui.send(SegmentDone(msg.index, text, emb, secs));
      } else if (msg is _PartialJob) {
        final n = msg.samples.length;
        final secs = n / sampleRate;
        final text = _transcribe(recognizer, msg.samples);
        Float32List? emb;
        if (secs >= 1.0) {
          // Nur die letzten ~3 s: wer spricht GERADE.
          final from = n > 3 * sampleRate ? n - 3 * sampleRate : 0;
          emb = _embed(extractor, Float32List.sublistView(msg.samples, from));
        }
        init.ui.send(PartialResult(msg.index, text, emb, secs));
      } else if (msg is _EnrollJob) {
        enrollVad ??= so.VoiceActivityDetector(
          config: _vadConfig(p.vad),
          bufferSizeInSeconds: 120,
        );
        final vad = enrollVad!;
        vad.reset();

        // 1. Nur die Sprachanteile behalten (Stille raus).
        final parts = <Float32List>[];
        void drain() {
          while (!vad.isEmpty()) {
            parts.add(vad.front().samples);
            vad.pop();
          }
        }

        final s = msg.samples;
        for (var i = 0; i + vadWindow <= s.length; i += vadWindow) {
          vad.acceptWaveform(Float32List.sublistView(s, i, i + vadWindow));
          drain();
        }
        vad.flush();
        drain();
        vad.reset();

        final total = parts.fold<int>(0, (n, x) => n + x.length);
        final speech = Float32List(total);
        var off = 0;
        for (final x in parts) {
          speech.setAll(off, x);
          off += x.length;
        }

        // 2. In überlappende 3-s-Fenster schneiden -> mehrere Stimmabdrücke.
        //    Mehrere kurze Abdrücke passen besser zu kurzen Sätzen im Gespräch
        //    als ein einziger langer.
        const win = 3 * sampleRate;
        const hop = 3 * sampleRate ~/ 2;
        final embeddings = <Float32List>[];
        if (speech.length >= win) {
          for (var start = 0; start + win <= speech.length; start += hop) {
            final e = _embed(
                extractor, Float32List.sublistView(speech, start, start + win));
            if (e != null) embeddings.add(e);
          }
        } else if (speech.length >= sampleRate * 1.5) {
          final e = _embed(extractor, speech);
          if (e != null) embeddings.add(e);
        }

        init.ui.send(
            _EnrollReply(msg.id, embeddings, speech.length / sampleRate));
      }
    });
  } catch (e) {
    init.ui.send(_InitError('proc', 'Spracherkennung: $e'));
  }
}
