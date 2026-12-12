// Hauptbildschirm: große Untertitel mit Sprechernamen.
import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../engine.dart';
import '../mic.dart';
import '../speakers.dart';
import 'voices_screen.dart';

class _Line {
  final int index;
  String text = '';
  bool pending = true;
  Float32List? embedding;
  double seconds;
  Speaker? speaker;
  bool unsure = true;
  bool corrected = false;
  _Line(this.index, this.seconds);
}

class CaptionsScreen extends StatefulWidget {
  final Engine engine;
  final AppStore store;
  const CaptionsScreen({super.key, required this.engine, required this.store});

  @override
  State<CaptionsScreen> createState() => _CaptionsScreenState();
}

class _CaptionsScreenState extends State<CaptionsScreen> {
  final _mic = Mic();
  final _lines = <_Line>[];
  final _byIndex = <int, _Line>{};
  StreamSubscription<EngineEvent>? _sub;
  bool _listening = false;
  bool _speaking = false;
  int? _ignorePartialFor; // verworfener Satz: verspätete Zwischenstände ignorieren

  static const _maxLines = 300;

  AppStore get store => widget.store;

  @override
  void initState() {
    super.initState();
    _sub = widget.engine.events.listen(_onEvent);
    store.addListener(_onStore);
  }

  void _onStore() => setState(() {});

  _Line _lineFor(int index, double seconds) {
    final existing = _byIndex[index];
    if (existing != null) return existing;
    final line = _Line(index, seconds);
    _lines.add(line);
    _byIndex[index] = line;
    if (_lines.length > _maxLines) {
      _byIndex.remove(_lines.removeAt(0).index);
    }
    return line;
  }

  void _removeLine(int index) {
    final line = _byIndex.remove(index);
    if (line != null) _lines.remove(line);
  }

  void _onEvent(EngineEvent e) {
    if (!mounted) return;
    setState(() {
      switch (e) {
        case final SpeechState ev:
          _speaking = ev.speaking;
          if (ev.speaking) _ignorePartialFor = null;
        case final PartialResult ev:
          // Live-Text, solange noch gesprochen wird.
          if (ev.index == _ignorePartialFor) return;
          final existing = _byIndex[ev.index];
          if (existing != null && !existing.pending) return; // schon fertig
          final line = _lineFor(ev.index, ev.seconds);
          if (ev.text.isNotEmpty) line.text = ev.text;
          if (ev.embedding != null) {
            final m = store.peek(ev.embedding);
            line
              ..speaker = m.speaker
              ..unsure = m.unsure;
          }
        case final SegmentCancelled ev:
          final line = _byIndex[ev.index];
          if (line != null && line.pending) _removeLine(ev.index);
          _ignorePartialFor = ev.index;
        case final SegmentStarted ev:
          _lineFor(ev.index, ev.seconds);
        case final SegmentDone ev:
          final line = _byIndex[ev.index];
          if (line == null) return;
          if (ev.text.isEmpty) {
            _removeLine(ev.index);
            return;
          }
          line
            ..text = ev.text
            ..pending = false
            ..embedding = ev.embedding
            ..seconds = ev.seconds;
          final m = store.classify(ev.embedding, ev.seconds);
          line
            ..speaker = m.speaker
            ..unsure = m.unsure;
      }
    });
  }

  Future<void> _toggle() async {
    if (_listening) {
      await _mic.stop();
      widget.engine.flush();
      setState(() {
        _listening = false;
        _speaking = false;
      });
    } else {
      final ok = await _mic.start(widget.engine.acceptAudio);
      if (!ok) {
        _snack('Bitte Mikrofon-Zugriff in den Einstellungen erlauben.');
        return;
      }
      setState(() => _listening = true);
    }
  }

  void _snack(String msg) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(msg, style: const TextStyle(fontSize: 22)),
    ));
  }

  void _clear() {
    setState(() {
      _lines.clear();
      _byIndex.clear();
    });
    store.resetGuests();
  }

  void _setFont(double delta) {
    store.fontSize = (store.fontSize + delta).clamp(24.0, 96.0);
    store.changed();
  }

  Future<void> _openVoices() async {
    if (_listening) await _toggle();
    if (!mounted) return;
    await Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => VoicesScreen(engine: widget.engine, store: store),
    ));
  }

  // ---- Korrektur per Antippen ---------------------------------------------

  Future<void> _correct(_Line line) async {
    if (line.pending) return;
    final options = [...store.people, ...store.guests];
    final chosen = await showModalBottomSheet<Object>(
      context: context,
      backgroundColor: const Color(0xFF1A1A1A),
      isScrollControlled: true,
      builder: (ctx) => SafeArea(
        child: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            const Padding(
              padding: EdgeInsets.all(20),
              child: Text('Wer hat das gesagt?', style: TextStyle(fontSize: 28)),
            ),
            for (final s in options)
              ListTile(
                leading: CircleAvatar(backgroundColor: s.color, radius: 16),
                title: Text(s.name, style: const TextStyle(fontSize: 26)),
                onTap: () => Navigator.pop(ctx, s),
              ),
            ListTile(
              leading: const CircleAvatar(
                  backgroundColor: unsureColor, radius: 16),
              title: const Text('Weiß nicht', style: TextStyle(fontSize: 26)),
              onTap: () => Navigator.pop(ctx, 'unknown'),
            ),
            if (store.people.isEmpty)
              const Padding(
                padding: EdgeInsets.all(16),
                child: Text(
                  'Tipp: Unter „Stimmen“ Personen einrichten, dann stehen sie hier zur Auswahl.',
                  style: TextStyle(fontSize: 18, color: Colors.white70),
                ),
              ),
            const SizedBox(height: 12),
          ]),
        ),
      ),
    );
    if (chosen == null || !mounted) return;
    setState(() {
      if (chosen is Speaker) {
        line
          ..speaker = chosen
          ..unsure = false
          ..corrected = true;
        // Lernen nur bei Sätzen mit brauchbarem Stimmabdruck.
        if (line.seconds >= 1.0) store.correct(chosen, line.embedding);
      } else {
        line
          ..speaker = null
          ..unsure = true;
      }
    });
  }

  // ---- Einstellungen -------------------------------------------------------

  void _openSettings() {
    showModalBottomSheet(
      context: context,
      backgroundColor: const Color(0xFF1A1A1A),
      isScrollControlled: true,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) => SafeArea(
          child: SingleChildScrollView(
           child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              const Text('Sprechererkennung', style: TextStyle(fontSize: 26)),
              const SizedBox(height: 8),
              const Text(
                'Links: Namen öfter anzeigen (mehr Verwechslungen).\n'
                'Rechts: vorsichtiger (öfter „?“).',
                style: TextStyle(fontSize: 18, color: Colors.white70),
                textAlign: TextAlign.center,
              ),
              Slider(
                value: store.threshold,
                min: 0.30,
                max: 0.70,
                divisions: 8,
                label: store.threshold.toStringAsFixed(2),
                onChanged: (v) {
                  setLocal(() => store.threshold = v);
                },
                onChangeEnd: (_) => store.changed(),
              ),
              const SizedBox(height: 16),
              const Text('Pause bis zum nächsten Satz',
                  style: TextStyle(fontSize: 26)),
              const SizedBox(height: 8),
              Text(
                'Kürzer: Sprecherwechsel werden schneller getrennt, '
                'aber Sätze zerfallen öfter in Stücke.',
                style: const TextStyle(fontSize: 18, color: Colors.white70),
                textAlign: TextAlign.center,
              ),
              Slider(
                value: store.pause,
                min: 0.10,
                max: 0.60,
                divisions: 10,
                label: '${(store.pause * 1000).round()} ms',
                onChanged: (v) => setLocal(() => store.pause = v),
                onChangeEnd: (v) {
                  widget.engine.setPause(v);
                  store.changed();
                },
              ),
              const SizedBox(height: 8),
              OutlinedButton(
                onPressed: () {
                  store.resetGuests();
                  Navigator.pop(ctx);
                },
                child: const Padding(
                  padding: EdgeInsets.all(8),
                  child: Text('Gäste vergessen', style: TextStyle(fontSize: 20)),
                ),
              ),
            ]),
           ),
          ),
        ),
      ),
    );
  }

  // ---- Anzeige -------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: SafeArea(
        child: Column(children: [
          _topBar(),
          Expanded(child: _captions()),
          _bottomButton(),
        ]),
      ),
    );
  }

  Widget _topBar() {
    Widget btn(IconData icon, String label, VoidCallback onTap) => Expanded(
          child: TextButton(
            onPressed: onTap,
            style: TextButton.styleFrom(
              foregroundColor: Colors.white,
              padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 2),
            ),
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                Icon(icon, size: 34),
                Text(label, style: const TextStyle(fontSize: 14)),
              ]),
            ),
          ),
        );

    return Container(
      color: const Color(0xFF111111),
      padding: const EdgeInsets.symmetric(vertical: 2, horizontal: 4),
      child: Row(children: [
        btn(Icons.record_voice_over, 'Stimmen', _openVoices),
        btn(Icons.text_decrease, 'Kleiner', () => _setFont(-6)),
        btn(Icons.text_increase, 'Größer', () => _setFont(6)),
        btn(Icons.tune, 'Einstellen', _openSettings),
        btn(Icons.delete_outline, 'Löschen', _clear),
      ]),
    );
  }

  Widget _captions() {
    final fs = store.fontSize;
    if (_lines.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Text(
            _listening
                ? 'Ich höre zu …'
                : store.people.isEmpty
                    ? 'Auf „Start“ tippen.\n\nTipp: Unter „Stimmen“ die Familie einrichten, dann erscheinen Namen.'
                    : 'Auf „Start“ tippen.',
            style: TextStyle(fontSize: fs * 0.7, color: Colors.white54),
            textAlign: TextAlign.center,
          ),
        ),
      );
    }

    // reverse: neueste Zeile unten, Liste bleibt automatisch am Ende.
    return ListView.builder(
      reverse: true,
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
      itemCount: _lines.length,
      itemBuilder: (context, i) {
        final idx = _lines.length - 1 - i;
        final line = _lines[idx];
        final prev = idx > 0 ? _lines[idx - 1] : null;
        if (_isHidden(line)) {
          // Mehrere ausgeblendete Sätze hintereinander: nur ein Hinweis.
          if (prev != null && _isHidden(prev)) return const SizedBox.shrink();
          return _hiddenWidget(line, fs);
        }
        final sameAsPrev = prev != null &&
            !_isHidden(prev) &&
            !prev.unsure &&
            !line.unsure &&
            line.speaker != null &&
            prev.speaker == line.speaker;
        return _lineWidget(line, fs, showName: !sameAsPrev);
      },
    );
  }

  /// Sicher einer ausgeblendeten Person zugeordnet?
  bool _isHidden(_Line line) =>
      line.speaker != null && line.speaker!.hidden && !line.unsure;

  /// Kleiner grauer Hinweis statt des Textes. Antippen = Sprecher korrigieren.
  Widget _hiddenWidget(_Line line, double fs) {
    return InkWell(
      onTap: () => _correct(line),
      child: Padding(
        padding: EdgeInsets.only(top: fs * 0.3),
        child: Row(children: [
          Icon(Icons.visibility_off, size: fs * 0.4, color: Colors.white38),
          SizedBox(width: fs * 0.2),
          Flexible(
            child: Text('${line.speaker!.name} spricht',
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                    fontSize: fs * 0.4,
                    color: Colors.white38,
                    fontStyle: FontStyle.italic)),
          ),
        ]),
      ),
    );
  }

  Widget _lineWidget(_Line line, double fs, {required bool showName}) {
    final known = line.speaker != null;
    final color = !known
        ? (line.pending ? Colors.white24 : unsureColor)
        : line.unsure
            ? unsureColor
            : line.speaker!.color;
    final name = !known
        ? (line.pending ? '' : '?')
        : line.unsure
            ? '${line.speaker!.name} ?'
            : line.speaker!.name;
    // Gibt es ausgeblendete Personen, Live-Text erst zeigen, wenn klar ist,
    // wer spricht (sonst blitzt deren Text kurz auf).
    final waitForSpeaker = line.pending && !known && store.anyHidden;
    final text = line.text.isEmpty || waitForSpeaker ? '…' : line.text;

    return InkWell(
      onTap: () => _correct(line),
      child: Padding(
        padding: EdgeInsets.only(top: showName ? fs * 0.45 : fs * 0.1),
        child: IntrinsicHeight(
          child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Container(width: 8, color: color),
            const SizedBox(width: 16),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (showName && name.isNotEmpty)
                    Row(children: [
                      Flexible(
                        child: Text(name,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: fs * 0.55,
                              fontWeight: FontWeight.bold,
                              color: color,
                            )),
                      ),
                      if (line.pending) ...[
                        SizedBox(width: fs * 0.25),
                        Icon(Icons.graphic_eq, size: fs * 0.55, color: color),
                      ],
                    ]),
                  Text(
                    text,
                    style: TextStyle(
                      fontSize: fs,
                      height: 1.25,
                      // Live-Text etwas gedämpft, fertiger Text weiß.
                      color: line.pending ? Colors.white70 : Colors.white,
                    ),
                  ),
                ],
              ),
            ),
          ]),
        ),
      ),
    );
  }

  Widget _bottomButton() {
    return Padding(
      padding: const EdgeInsets.all(12),
      child: SizedBox(
        width: double.infinity,
        height: 88,
        child: FilledButton(
          onPressed: _toggle,
          style: FilledButton.styleFrom(
            backgroundColor:
                _listening ? const Color(0xFFC62828) : const Color(0xFF2E7D32),
            foregroundColor: Colors.white,
          ),
          child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
            Icon(_listening ? Icons.stop : Icons.mic, size: 44),
            const SizedBox(width: 12),
            Text(_listening ? 'Stopp' : 'Start',
                style: const TextStyle(fontSize: 36)),
            if (_listening) ...[
              const SizedBox(width: 20),
              // Leuchtet, wenn gerade jemand spricht.
              AnimatedContainer(
                duration: const Duration(milliseconds: 150),
                width: 24,
                height: 24,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: _speaking ? Colors.greenAccent : Colors.white30,
                ),
              ),
            ],
          ]),
        ),
      ),
    );
  }

  @override
  void dispose() {
    _sub?.cancel();
    store.removeListener(_onStore);
    _mic.dispose();
    super.dispose();
  }
}
