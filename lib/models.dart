// Modell-Dateien: wo sie herkommen, wo sie liegen, wie sie geladen werden.
import 'dart:io';

import 'package:archive/archive_io.dart';
import 'package:flutter/foundation.dart' show compute;
import 'package:path_provider/path_provider.dart';

const _release = 'https://github.com/k2-fsa/sherpa-onnx/releases/download';
const parakeetDirName = 'sherpa-onnx-nemo-parakeet-tdt-0.6b-v3-int8';

class ModelFile {
  final String label;
  final String url;
  final String fileName;
  final bool isArchive;
  final int approxBytes;
  const ModelFile(this.label, this.url, this.fileName, this.approxBytes,
      {this.isArchive = false});
}

const modelFiles = <ModelFile>[
  ModelFile('Sprachpausen-Erkennung', '$_release/asr-models/silero_vad.onnx',
      'silero_vad.onnx', 643854),
  ModelFile(
      'Stimmerkennung',
      '$_release/speaker-recongition-models/wespeaker_en_voxceleb_resnet34.onnx',
      'speaker.onnx',
      26534404),
  ModelFile(
      'Spracherkennung (Deutsch u. a.)',
      '$_release/asr-models/$parakeetDirName.tar.bz2',
      'parakeet.tar.bz2',
      487211443,
      isArchive: true),
];

int get totalModelBytes => modelFiles.fold(0, (s, f) => s + f.approxBytes);

class ModelPaths {
  final String base;
  const ModelPaths(this.base);

  String get vad => '$base/silero_vad.onnx';
  String get speaker => '$base/speaker.onnx';
  String get asrDir => '$base/$parakeetDirName';
  String get encoder => '$asrDir/encoder.int8.onnx';
  String get decoder => '$asrDir/decoder.int8.onnx';
  String get joiner => '$asrDir/joiner.int8.onnx';
  String get tokens => '$asrDir/tokens.txt';

  bool get asrComplete =>
      [encoder, decoder, joiner, tokens].every((p) => File(p).existsSync());

  bool get complete =>
      asrComplete && File(vad).existsSync() && File(speaker).existsSync();
}

Future<ModelPaths> getModelPaths() async {
  final dir = await getApplicationSupportDirectory();
  return ModelPaths('${dir.path}/models');
}

typedef ProgressCallback = void Function(String status, double? fraction);

/// Lädt alle fehlenden Modelle herunter und entpackt das Spracherkennungs-Archiv.
/// Bereits vorhandene Dateien werden übersprungen, d. h. ein Abbruch kann
/// einfach durch erneutes Starten fortgesetzt werden.
Future<void> downloadModels(ModelPaths paths, ProgressCallback onProgress) async {
  await Directory(paths.base).create(recursive: true);
  final client = HttpClient();
  final total = totalModelBytes;
  var doneBytes = 0;

  try {
    for (final f in modelFiles) {
      final target = File('${paths.base}/${f.fileName}');

      final alreadyDone =
          f.isArchive ? paths.asrComplete : target.existsSync();
      if (alreadyDone) {
        doneBytes += f.approxBytes;
        continue;
      }

      // Archiv evtl. schon geladen, aber Entpacken wurde unterbrochen.
      if (!target.existsSync()) {
        final part = File('${target.path}.part');
        final request = await client.getUrl(Uri.parse(f.url));
        final response = await request.close();
        if (response.statusCode != 200) {
          throw HttpException(
              'Download fehlgeschlagen (HTTP ${response.statusCode}): ${f.label}');
        }
        final sink = part.openWrite();
        var got = 0;
        var lastReported = -1.0;
        try {
          await for (final chunk in response) {
            sink.add(chunk);
            got += chunk.length;
            final frac = (doneBytes + got) / total;
            if (frac - lastReported > 0.002) {
              lastReported = frac;
              onProgress('Lade ${f.label} …', frac.clamp(0.0, 1.0));
            }
          }
        } finally {
          await sink.flush();
          await sink.close();
        }
        await part.rename(target.path);
      }
      doneBytes += f.approxBytes;

      if (f.isArchive) {
        onProgress(
            'Entpacke ${f.label} …\nDas kann einige Minuten dauern.', null);
        final archivePath = target.path;
        final outDir = paths.base;
        try {
          await compute(_extract, [archivePath, outDir]);
          if (!paths.asrComplete) {
            throw const FileSystemException(
                'Entpacken unvollständig – bitte erneut versuchen.');
          }
        } finally {
          // Bei Fehler: beim nächsten Versuch frisch herunterladen.
          if (target.existsSync()) await target.delete();
        }
      }
    }
    onProgress('Fertig', 1.0);
  } finally {
    client.close(force: true);
  }
}

/// Läuft in einem eigenen Isolate (über compute), damit die App nicht hängt.
Future<void> _extract(List<String> args) => extractFileToDisk(args[0], args[1]);
