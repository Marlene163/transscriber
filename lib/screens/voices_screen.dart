// Stimmen einrichten: Personen anlegen, Stimmprobe aufnehmen, löschen.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

import '../engine.dart';
import '../mic.dart';
import '../speakers.dart';

class VoicesScreen extends StatefulWidget {
  final Engine engine;
  final AppStore store;
  const VoicesScreen({super.key, required this.engine, required this.store});

  @override
  State<VoicesScreen> createState() => _VoicesScreenState();
}

class _VoicesScreenState extends State<VoicesScreen> {
  AppStore get store => widget.store;

  Future<void> _enroll({Speaker? existing}) async {
    await Navigator.of(context).push(MaterialPageRoute(
      builder: (_) =>
          EnrollScreen(engine: widget.engine, store: store, existing: existing),
    ));
    if (mounted) setState(() {});
  }

  void _snack(String msg) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(msg, style: const TextStyle(fontSize: 20)),
    ));
  }

  Future<void> _backup() async {
    if (store.people.isEmpty) {
      _snack('Noch keine Stimmen zum Sichern.');
      return;
    }
    try {
      final dir = await getTemporaryDirectory();
      final file = File('${dir.path}/Opa-Untertitel-Stimmen.json');
      await file.writeAsString(store.exportJson());
      await SharePlus.instance.share(ShareParams(
        files: [XFile(file.path, mimeType: 'application/json')],
        subject: 'Opa-Untertitel: Stimmen',
        text: 'Stimmen-Sicherung für die Opa-Untertitel-App '
            '(${store.people.length} Personen).',
      ));
    } catch (e) {
      _snack('Sichern fehlgeschlagen: $e');
    }
  }

  Future<void> _restore() async {
    try {
      final picked = await FilePicker.pickFile();
      if (picked == null) return;
      final text = utf8.decode(await picked.readAsBytes());
      final n = store.importJson(text);
      setState(() {});
      _snack(n == 1 ? '1 Stimme übernommen.' : '$n Stimmen übernommen.');
    } catch (e) {
      _snack('Wiederherstellen fehlgeschlagen: $e');
    }
  }

  Future<void> _delete(Speaker p) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('${p.name} löschen?', style: const TextStyle(fontSize: 26)),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Abbrechen', style: TextStyle(fontSize: 22))),
          TextButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Löschen', style: TextStyle(fontSize: 22))),
        ],
      ),
    );
    if (ok == true) {
      store.removePerson(p);
      setState(() {});
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Stimmen', style: TextStyle(fontSize: 28)),
        backgroundColor: const Color(0xFF111111),
        actions: [
          IconButton(
            tooltip: 'Stimmen sichern / teilen',
            iconSize: 30,
            icon: const Icon(Icons.ios_share),
            onPressed: _backup,
          ),
          IconButton(
            tooltip: 'Stimmen wiederherstellen',
            iconSize: 30,
            icon: const Icon(Icons.file_open_outlined),
            onPressed: _restore,
          ),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () => _enroll(),
        icon: const Icon(Icons.person_add, size: 32),
        label: const Text('Person hinzufügen', style: TextStyle(fontSize: 22)),
      ),
      body: store.people.isEmpty
          ? const Center(
              child: Padding(
                padding: EdgeInsets.all(32),
                child: Text(
                  'Noch niemand eingerichtet.\n\n'
                  'Jede Person spricht einmal etwa 15 Sekunden einen Text vor. '
                  'Danach erkennt die App die Stimme wieder.\n\n'
                  'Schon eine Sicherung? Oben rechts auf das Ordner-Symbol tippen.',
                  style: TextStyle(fontSize: 24, color: Colors.white70),
                  textAlign: TextAlign.center,
                ),
              ),
            )
          : ListView(
              padding: const EdgeInsets.only(bottom: 100),
              children: [
                for (final p in store.people)
                  ListTile(
                    contentPadding: const EdgeInsets.symmetric(
                        horizontal: 20, vertical: 8),
                    leading: CircleAvatar(backgroundColor: p.color, radius: 20),
                    title: Text(p.name,
                        style: TextStyle(fontSize: 28, color: p.color)),
                    subtitle: Text(
                        p.hidden
                            ? 'Text wird ausgeblendet'
                            : '${p.embeddings.length} Stimmabdrücke',
                        style: TextStyle(
                            fontSize: 16,
                            color: p.hidden ? Colors.orangeAccent : null)),
                    trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                      IconButton(
                        tooltip: p.hidden ? 'Text wieder anzeigen' : 'Text ausblenden',
                        iconSize: 32,
                        icon: Icon(p.hidden ? Icons.visibility_off : Icons.visibility,
                            color: p.hidden ? Colors.orangeAccent : null),
                        onPressed: () {
                          store.setHidden(p, !p.hidden);
                          setState(() {});
                        },
                      ),
                      IconButton(
                        tooltip: 'Weitere Stimmprobe',
                        iconSize: 32,
                        icon: const Icon(Icons.mic),
                        onPressed: () => _enroll(existing: p),
                      ),
                      IconButton(
                        tooltip: 'Löschen',
                        iconSize: 32,
                        icon: const Icon(Icons.delete_outline),
                        onPressed: () => _delete(p),
                      ),
                    ]),
                  ),
              ],
            ),
    );
  }
}

// ---------------------------------------------------------------------------

const _sampleText =
    'Guten Tag! Ich lese jetzt ein paar Sätze vor, damit die App meine Stimme '
    'kennenlernt. Heute sitzen wir gemütlich zusammen am Tisch. Es gibt Kaffee '
    'und Kuchen, und alle erzählen, was sie in der letzten Woche erlebt haben. '
    'Draußen ist es kalt, aber hier drinnen ist es schön warm. Ich spreche ganz '
    'normal, so wie ich auch sonst rede.';

class EnrollScreen extends StatefulWidget {
  final Engine engine;
  final AppStore store;
  final Speaker? existing;
  const EnrollScreen(
      {super.key, required this.engine, required this.store, this.existing});

  @override
  State<EnrollScreen> createState() => _EnrollScreenState();
}

enum _EState { idle, recording, processing }

class _EnrollScreenState extends State<EnrollScreen> {
  static const _maxSeconds = 25;
  static const _minSeconds = 10;

  final _mic = Mic();
  final _name = TextEditingController();
  final _audio = <double>[];
  late Color _color;
  _EState _state = _EState.idle;
  Timer? _timer;
  int _elapsed = 0;
  String? _error;

  @override
  void initState() {
    super.initState();
    _color = widget.existing?.color ?? widget.store.nextColor();
    _name.text = widget.existing?.name ?? '';
  }

  Future<void> _start() async {
    if (widget.existing == null && _name.text.trim().isEmpty) {
      setState(() => _error = 'Bitte zuerst einen Namen eingeben.');
      return;
    }
    FocusScope.of(context).unfocus();
    _audio.clear();
    final ok = await _mic.start((s) => _audio.addAll(s));
    if (!ok) {
      setState(() => _error = 'Kein Mikrofon-Zugriff erlaubt.');
      return;
    }
    setState(() {
      _state = _EState.recording;
      _elapsed = 0;
      _error = null;
    });
    _timer = Timer.periodic(const Duration(seconds: 1), (t) {
      setState(() => _elapsed++);
      if (_elapsed >= _maxSeconds) _stop();
    });
  }

  Future<void> _stop() async {
    if (_state != _EState.recording) return;
    _timer?.cancel();
    await _mic.stop();
    if (_elapsed < _minSeconds) {
      setState(() {
        _state = _EState.idle;
        _error = 'Zu kurz. Bitte mindestens $_minSeconds Sekunden sprechen.';
      });
      return;
    }
    setState(() => _state = _EState.processing);
    try {
      final result =
          await widget.engine.enroll(Float32List.fromList(_audio));
      if (result.speechSeconds < 6 || result.embeddings.isEmpty) {
        setState(() {
          _state = _EState.idle;
          _error = 'Zu wenig Sprache erkannt '
              '(${result.speechSeconds.toStringAsFixed(0)} s). '
              'Bitte etwas lauter oder näher am Tablet nochmal.';
        });
        return;
      }
      if (widget.existing != null) {
        widget.store.addSample(widget.existing!, result.embeddings);
      } else {
        widget.store.addPerson(_name.text.trim(), _color, result.embeddings);
      }
      if (mounted) Navigator.of(context).pop();
    } catch (e) {
      setState(() {
        _state = _EState.idle;
        _error = 'Fehler: $e';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final isNew = widget.existing == null;
    return Scaffold(
      appBar: AppBar(
        title: Text(isNew ? 'Neue Person' : 'Stimmprobe: ${widget.existing!.name}',
            style: const TextStyle(fontSize: 26)),
        backgroundColor: const Color(0xFF111111),
      ),
      body: SafeArea(
        child: ListView(padding: const EdgeInsets.all(24), children: [
          if (isNew) ...[
            TextField(
              controller: _name,
              enabled: _state == _EState.idle,
              style: const TextStyle(fontSize: 28),
              textCapitalization: TextCapitalization.words,
              decoration: const InputDecoration(
                labelText: 'Name',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 16),
            Wrap(spacing: 12, runSpacing: 12, children: [
              for (final c in speakerColors)
                GestureDetector(
                  onTap: _state == _EState.idle
                      ? () => setState(() => _color = c)
                      : null,
                  child: CircleAvatar(
                    radius: 24,
                    backgroundColor: c,
                    child: c == _color
                        ? const Icon(Icons.check, color: Colors.black, size: 30)
                        : null,
                  ),
                ),
            ]),
            const SizedBox(height: 24),
          ],
          const Text(
            'So geht’s: Das Tablet dort hinlegen, wo es auch sonst liegt. '
            'Auf „Aufnahme“ tippen und den Text in normaler Lautstärke vorlesen.',
            style: TextStyle(fontSize: 20, color: Colors.white70),
          ),
          const SizedBox(height: 16),
          Container(
            padding: const EdgeInsets.all(20),
            decoration: BoxDecoration(
              border: Border.all(color: _color, width: 3),
              borderRadius: BorderRadius.circular(12),
            ),
            child: const Text(_sampleText,
                style: TextStyle(fontSize: 26, height: 1.4)),
          ),
          const SizedBox(height: 24),
          if (_error != null)
            Padding(
              padding: const EdgeInsets.only(bottom: 16),
              child: Text(_error!,
                  style:
                      const TextStyle(fontSize: 22, color: Colors.redAccent)),
            ),
          if (_state == _EState.recording) ...[
            LinearProgressIndicator(
                value: _elapsed / _maxSeconds, minHeight: 12),
            const SizedBox(height: 8),
            Text('$_elapsed s (mindestens $_minSeconds s)',
                style: const TextStyle(fontSize: 22),
                textAlign: TextAlign.center),
            const SizedBox(height: 16),
          ],
          if (_state == _EState.processing)
            const Padding(
              padding: EdgeInsets.all(16),
              child: Column(children: [
                CircularProgressIndicator(),
                SizedBox(height: 12),
                Text('Stimme wird verarbeitet …',
                    style: TextStyle(fontSize: 22)),
              ]),
            )
          else
            SizedBox(
              height: 80,
              child: FilledButton.icon(
                onPressed: _state == _EState.recording ? _stop : _start,
                style: FilledButton.styleFrom(
                  backgroundColor: _state == _EState.recording
                      ? const Color(0xFFC62828)
                      : const Color(0xFF2E7D32),
                  foregroundColor: Colors.white,
                ),
                icon: Icon(
                    _state == _EState.recording ? Icons.stop : Icons.mic,
                    size: 40),
                label: Text(
                    _state == _EState.recording ? 'Fertig' : 'Aufnahme',
                    style: const TextStyle(fontSize: 30)),
              ),
            ),
        ]),
      ),
    );
  }

  @override
  void dispose() {
    _timer?.cancel();
    _mic.dispose();
    _name.dispose();
    super.dispose();
  }
}
