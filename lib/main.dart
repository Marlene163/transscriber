import 'package:flutter/material.dart';

import 'engine.dart';
import 'models.dart';
import 'screens/captions_screen.dart';
import 'speakers.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const OpaApp());
}

class OpaApp extends StatelessWidget {
  const OpaApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Opa-Untertitel',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        brightness: Brightness.dark,
        scaffoldBackgroundColor: Colors.black,
        colorScheme: const ColorScheme.dark(
          primary: Color(0xFFFFD54F),
          surface: Color(0xFF1A1A1A),
        ),
        useMaterial3: true,
      ),
      home: const StartScreen(),
    );
  }
}

enum _Phase { checking, needsDownload, downloading, loading, ready, error }

/// Prüft Modelle, lädt sie ggf. herunter und startet die Engine.
class StartScreen extends StatefulWidget {
  const StartScreen({super.key});

  @override
  State<StartScreen> createState() => _StartScreenState();
}

class _StartScreenState extends State<StartScreen> {
  _Phase _phase = _Phase.checking;
  String _status = '';
  double? _progress;
  late ModelPaths _paths;
  final _store = AppStore();
  Engine? _engine;

  @override
  void initState() {
    super.initState();
    _check();
  }

  Future<void> _check() async {
    _paths = await getModelPaths();
    await _store.load();
    if (_paths.complete) {
      await _startEngine();
    } else {
      setState(() => _phase = _Phase.needsDownload);
    }
  }

  Future<void> _download() async {
    setState(() {
      _phase = _Phase.downloading;
      _status = 'Starte Download …';
      _progress = 0;
    });
    try {
      await downloadModels(_paths, (status, fraction) {
        if (!mounted) return;
        setState(() {
          _status = status;
          _progress = fraction;
        });
      });
      await _startEngine();
    } catch (e) {
      setState(() {
        _phase = _Phase.error;
        _status = 'Fehler beim Herunterladen:\n$e';
      });
    }
  }

  Future<void> _startEngine() async {
    setState(() {
      _phase = _Phase.loading;
      _status = 'Lade Spracherkennung …';
    });
    try {
      final engine = Engine();
      await engine.init(_paths);
      engine.setPause(_store.pause);
      _engine = engine;
      if (!mounted) return;
      setState(() => _phase = _Phase.ready);
      Navigator.of(context).pushReplacement(MaterialPageRoute(
        builder: (_) => CaptionsScreen(engine: engine, store: _store),
      ));
    } catch (e) {
      setState(() {
        _phase = _Phase.error;
        _status = 'Fehler beim Starten:\n$e';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    const big = TextStyle(fontSize: 26, height: 1.3);
    Widget body;
    switch (_phase) {
      case _Phase.checking:
      case _Phase.ready:
        body = const CircularProgressIndicator();
      case _Phase.loading:
        body = Column(mainAxisSize: MainAxisSize.min, children: [
          const CircularProgressIndicator(),
          const SizedBox(height: 24),
          Text(_status, style: big, textAlign: TextAlign.center),
        ]);
      case _Phase.needsDownload:
        final mb = (totalModelBytes / 1e6).round();
        body = Column(mainAxisSize: MainAxisSize.min, children: [
          const Text('Einmalige Einrichtung', style: TextStyle(fontSize: 34)),
          const SizedBox(height: 20),
          Text(
            'Die App braucht Sprachmodelle (ca. $mb MB).\n'
            'Danach funktioniert alles ohne Internet.\n\n'
            'Bitte WLAN verwenden. Es werden ca. 2 GB freier Speicher benötigt.',
            style: big,
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: 32),
          FilledButton.icon(
            onPressed: _download,
            icon: const Icon(Icons.download, size: 32),
            label: const Padding(
              padding: EdgeInsets.all(12),
              child: Text('Herunterladen', style: TextStyle(fontSize: 26)),
            ),
          ),
        ]);
      case _Phase.downloading:
        body = Column(mainAxisSize: MainAxisSize.min, children: [
          Text(_status, style: big, textAlign: TextAlign.center),
          const SizedBox(height: 24),
          SizedBox(
            width: 400,
            child: LinearProgressIndicator(value: _progress, minHeight: 14),
          ),
          if (_progress != null) ...[
            const SizedBox(height: 12),
            Text('${(_progress! * 100).toStringAsFixed(0)} %', style: big),
          ],
        ]);
      case _Phase.error:
        body = Column(mainAxisSize: MainAxisSize.min, children: [
          const Icon(Icons.error_outline, size: 64, color: Colors.redAccent),
          const SizedBox(height: 16),
          Text(_status, style: big, textAlign: TextAlign.center),
          const SizedBox(height: 24),
          FilledButton(
            onPressed: () => _paths.complete ? _startEngine() : _download(),
            child: const Padding(
              padding: EdgeInsets.all(12),
              child: Text('Nochmal versuchen', style: TextStyle(fontSize: 24)),
            ),
          ),
        ]);
    }
    return Scaffold(
      body: SafeArea(
        child: Center(
          child: Padding(padding: const EdgeInsets.all(32), child: body),
        ),
      ),
    );
  }

  @override
  void dispose() {
    if (_phase != _Phase.ready) _engine?.dispose();
    super.dispose();
  }
}
