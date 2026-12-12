// Sprecher: Stimmabdrücke speichern und Sätze zuordnen.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';

import 'engine.dart' show normalize;

/// Gut lesbare Farben auf schwarzem Hintergrund.
const speakerColors = <Color>[
  Color(0xFFFFD54F), // gelb
  Color(0xFF4DD0E1), // türkis
  Color(0xFFFF8A65), // orange
  Color(0xFFA5D6A7), // grün
  Color(0xFFF48FB1), // rosa
  Color(0xFF90CAF9), // hellblau
  Color(0xFFCE93D8), // lila
  Color(0xFFDCE775), // limette
];

const unsureColor = Color(0xFF9E9E9E);

class Speaker {
  final String id;
  String name;
  Color color;
  final bool isGuest;

  /// Text dieser Person nicht anzeigen (z. B. schwer verständliche Stimme).
  bool hidden;

  /// Die ersten [enrollCount] Abdrücke stammen aus der Stimmprobe,
  /// alles danach aus Korrekturen im Gespräch.
  int enrollCount;
  final List<Float32List> embeddings;
  Float32List centroid = Float32List(0);

  Speaker({
    required this.id,
    required this.name,
    required this.color,
    required this.embeddings,
    this.isGuest = false,
    this.hidden = false,
    int? enrollCount,
  }) : enrollCount = enrollCount ?? embeddings.length {
    updateCentroid();
  }

  void updateCentroid() {
    if (embeddings.isEmpty) {
      centroid = Float32List(0);
      return;
    }
    final dim = embeddings.first.length;
    final sum = Float32List(dim);
    for (final e in embeddings) {
      for (var i = 0; i < dim; i++) {
        sum[i] += e[i];
      }
    }
    centroid = normalize(sum);
  }

  /// Ähnlichkeit: Mittelwert aus Abstand zum Zentrum und zum ähnlichsten
  /// einzelnen Abdruck – robuster als nur einer von beiden.
  double similarity(Float32List e) {
    if (centroid.isEmpty || centroid.length != e.length) return -1;
    final c = _dot(centroid, e);
    var best = -1.0;
    for (final x in embeddings) {
      final s = _dot(x, e);
      if (s > best) best = s;
    }
    return (c + best) / 2;
  }

  static const maxEmbeddings = 40;

  void learn(Float32List e) {
    embeddings.add(e);
    if (embeddings.length > maxEmbeddings) {
      // Älteste gelernte Abdrücke verwerfen, Stimmprobe behalten.
      final removeAt = enrollCount < embeddings.length ? enrollCount : 0;
      embeddings.removeAt(removeAt);
      if (removeAt < enrollCount) enrollCount--;
    }
    updateCentroid();
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'color': color.toARGB32(),
        'enrollCount': enrollCount,
        'hidden': hidden,
        'embeddings': embeddings.map((e) => e.toList()).toList(),
      };

  factory Speaker.fromJson(Map<String, dynamic> j) => Speaker(
        id: j['id'] as String,
        name: j['name'] as String,
        color: Color(j['color'] as int),
        enrollCount: j['enrollCount'] as int?,
        hidden: j['hidden'] as bool? ?? false,
        embeddings: (j['embeddings'] as List)
            .map((e) => Float32List.fromList(
                (e as List).map((x) => (x as num).toDouble()).toList()))
            .toList(),
      );
}

double _dot(Float32List a, Float32List b) {
  var s = 0.0;
  for (var i = 0; i < a.length; i++) {
    s += a[i] * b[i];
  }
  return s;
}

class Match {
  final Speaker? speaker; // beste Vermutung (kann null sein)
  final bool unsure;
  const Match(this.speaker, this.unsure);
}

/// Hält die eingerichteten Personen, Gäste und Einstellungen.
class AppStore extends ChangeNotifier {
  final List<Speaker> people = [];
  final List<Speaker> guests = []; // nur für die laufende Sitzung
  double fontSize = 44;

  /// Ab welcher Ähnlichkeit eine Stimme als erkannt gilt (0..1).
  double threshold = 0.45;

  /// Pause (s), nach der ein neuer Satz beginnt.
  double pause = 0.25;

  /// Mindestabstand zur zweitbesten Person.
  static const margin = 0.05;
  static const maxGuests = 4;

  late File _file;

  Future<void> load() async {
    final dir = await getApplicationSupportDirectory();
    _file = File('${dir.path}/state.json');
    if (!_file.existsSync()) return;
    try {
      final j = jsonDecode(await _file.readAsString()) as Map<String, dynamic>;
      fontSize = (j['fontSize'] as num?)?.toDouble() ?? fontSize;
      threshold = (j['threshold'] as num?)?.toDouble() ?? threshold;
      pause = (j['pause'] as num?)?.toDouble() ?? pause;
      people
        ..clear()
        ..addAll((j['people'] as List? ?? [])
            .map((e) => Speaker.fromJson(e as Map<String, dynamic>)));
    } catch (_) {
      // Kaputte Datei ignorieren – Einrichtung neu machen.
    }
  }

  Future<void> save() async {
    final j = {
      'fontSize': fontSize,
      'threshold': threshold,
      'pause': pause,
      'people': people.map((p) => p.toJson()).toList(),
    };
    await _file.writeAsString(jsonEncode(j));
  }

  void changed() {
    notifyListeners();
    save();
  }

  Color nextColor() {
    final used = people.map((p) => p.color.toARGB32()).toSet();
    return speakerColors.firstWhere((c) => !used.contains(c.toARGB32()),
        orElse: () => speakerColors[people.length % speakerColors.length]);
  }

  void addPerson(String name, Color color, List<Float32List> embeddings) {
    people.add(Speaker(
      id: DateTime.now().microsecondsSinceEpoch.toString(),
      name: name,
      color: color,
      embeddings: embeddings,
    ));
    changed();
  }

  void addSample(Speaker p, List<Float32List> embeddings) {
    // Neue Stimmprobe zählt wie die ursprüngliche (wird nicht verdrängt).
    p.embeddings.insertAll(p.enrollCount, embeddings);
    p.enrollCount += embeddings.length;
    p.updateCentroid();
    changed();
  }

  // ---- Sichern / Wiederherstellen ----------------------------------------

  static const _exportTag = 'opa-untertitel-stimmen';

  String exportJson() => const JsonEncoder.withIndent(' ').convert({
        'app': _exportTag,
        'version': 1,
        'people': people.map((p) => p.toJson()).toList(),
      });

  /// Übernimmt Stimmen aus einer Sicherung. Personen mit gleichem Namen werden
  /// ersetzt, neue hinzugefügt. Gibt die Anzahl übernommener Personen zurück.
  int importJson(String text) {
    final j = jsonDecode(text);
    if (j is! Map<String, dynamic> || j['app'] != _exportTag) {
      throw const FormatException('Das ist keine Stimmen-Sicherung dieser App.');
    }
    final imported = (j['people'] as List)
        .map((e) => Speaker.fromJson(e as Map<String, dynamic>))
        .toList();
    for (final p in imported) {
      people.removeWhere(
          (x) => x.name.trim().toLowerCase() == p.name.trim().toLowerCase());
      people.add(p);
    }
    changed();
    return imported.length;
  }

  bool get anyHidden => people.any((p) => p.hidden);

  void setHidden(Speaker p, bool value) {
    p.hidden = value;
    changed();
  }

  void removePerson(Speaker p) {
    people.remove(p);
    changed();
  }

  void resetGuests() {
    guests.clear();
    notifyListeners();
  }

  (Speaker?, double, double) _rank(Float32List emb) {
    Speaker? best;
    var bestScore = -1.0;
    var secondScore = -1.0;
    for (final s in [...people, ...guests]) {
      final score = s.similarity(emb);
      if (score > bestScore) {
        secondScore = bestScore;
        bestScore = score;
        best = s;
      } else if (score > secondScore) {
        secondScore = score;
      }
    }
    return (best, bestScore, secondScore);
  }

  /// Vermutung für einen Satz, der noch läuft. Ändert nichts (kein Lernen,
  /// keine neuen Gäste).
  Match peek(Float32List? emb) {
    if (emb == null) return const Match(null, true);
    final (best, bestScore, secondScore) = _rank(emb);
    if (best != null && bestScore >= threshold) {
      return Match(best, bestScore - secondScore < margin);
    }
    return Match(bestScore >= threshold - 0.1 ? best : null, true);
  }

  /// Ordnet einen fertigen Satz einer Person zu.
  Match classify(Float32List? emb, double seconds) {
    if (emb == null || seconds < 0.8) return const Match(null, true);
    final (best, bestScore, secondScore) = _rank(emb);

    if (best != null && bestScore >= threshold) {
      final clear = bestScore - secondScore >= margin;
      if (clear && best.isGuest) best.learn(emb); // Gäste lernen automatisch
      return Match(best, !clear);
    }

    // Niemand passt sicher. Ist die Stimme klar anders als alle bekannten
    // und der Satz lang genug, wird ein neuer Gast angelegt.
    if (seconds >= 1.5 &&
        bestScore < threshold - 0.1 &&
        guests.length < maxGuests) {
      final g = Speaker(
        id: 'gast-${guests.length + 1}',
        name: 'Gast ${guests.length + 1}',
        color: speakerColors[speakerColors.length - 1 - guests.length],
        embeddings: [emb],
        isGuest: true,
      );
      guests.add(g);
      return Match(g, false);
    }
    // Knapp daneben: Vermutung mit „?“ anzeigen, sonst nur „?“.
    return Match(bestScore >= threshold - 0.1 ? best : null, true);
  }

  /// Korrektur durch Antippen: Satz gehört zu [s].
  void correct(Speaker s, Float32List? emb) {
    if (emb == null) return;
    s.learn(emb);
    if (!s.isGuest) changed();
  }
}
