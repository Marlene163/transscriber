# Opa-Untertitel (Prototyp)

Android-App, die Gespräche live in großer Schrift anzeigt und dazuschreibt, wer spricht.
Alles läuft **offline auf dem Tablet**. Nach dem einmaligen Modell-Download braucht die App kein Internet mehr, und es wird nichts gespeichert außer den Stimmabdrücken.

## Technik

| Teil | Lösung |
|---|---|
| App | Flutter (Android) |
| Sprachpausen / Satzgrenzen | Silero VAD |
| Spracherkennung | NVIDIA Parakeet TDT 0.6B v3 (int8), 25 europäische Sprachen inkl. Deutsch, mit Satzzeichen |
| Sprechererkennung | WeSpeaker ResNet34 (Stimmabdrücke, Kosinus-Ähnlichkeit) |
| Laufzeit | sherpa-onnx |

Die Modelle (~515 MB) lädt die App beim ersten Start von den GitHub-Releases von sherpa-onnx.

**Zum Plan geändert:** Statt Whisper nutze ich Parakeet v3. Es ist auf Tablet-CPUs deutlich schneller und erkennt Deutsch gut.

## APK bauen, ohne Android Studio (empfohlen)

1. Neues Repository auf GitHub anlegen (privat geht auch).
2. Diesen Ordner hochladen, am einfachsten per Git:
   ```bash
   cd opa_untertitel
   git init && git add . && git commit -m "Prototyp"
   git branch -M main
   git remote add origin https://github.com/DEIN-NAME/opa-untertitel.git
   git push -u origin main
   ```
   Wichtig: Der versteckte Ordner `.github/` muss mit hochgeladen werden.
3. Auf GitHub den Tab **Actions** öffnen. Der Build „APK bauen“ startet automatisch und dauert etwa 10 Minuten.
4. Wenn er grün ist: den Lauf anklicken und unten unter **Artifacts** `opa-untertitel-apk` herunterladen. Das ist eine ZIP-Datei, darin liegt `app-arm64-v8a-release.apk`.

Schlägt der Build fehl, schick mir den roten Log-Abschnitt. Der Schritt `flutter analyze` zeigt Fehler im Code mit genauer Zeile an.

## Alternativ lokal bauen

Voraussetzung: Flutter SDK und Android SDK (Android Studio), Java 17.

```bash
cd opa_untertitel
flutter create --org de.familie --project-name opa_untertitel --platforms android .
flutter pub get
flutter build apk --release --split-per-abi --target-platform android-arm64
# Tablet per USB (USB-Debugging an):
flutter install
```

`flutter create .` ergänzt nur die fehlenden Android-Dateien. Vorhandene Dateien (Code, Manifest, MainActivity) bleiben unverändert.

## Auf dem Tablet installieren

1. APK aufs Tablet kopieren (USB, Google Drive, E-Mail …).
2. Antippen. Android fragt, ob Installationen aus dieser Quelle erlaubt sind: einmal erlauben.
3. App öffnen, „Herunterladen“ tippen (WLAN!), Mikrofon erlauben.

**Anforderungen:** Android 7 oder neuer, 64-Bit (fast alle Tablets ab ~2017), mindestens 4 GB RAM empfohlen, ca. 2 GB frei während der Einrichtung.

## Bedienung

- **Start/Stopp:** großer Knopf unten. Der Punkt oben leuchtet grün, wenn gerade jemand spricht.
- **Stimmen:** Jede Person liest einmal den Beispieltext vor (10–25 s). Am besten auf dem Tablet, dort wo es später liegt.
- **Größer/Kleiner:** Schriftgröße, wird gespeichert.
- **Satz antippen:** Sprecher korrigieren. Die App lernt diese Stimme dann etwas dazu.
- **Einstellen:** Regler für die Sprechererkennung. Weiter rechts zeigt sie öfter „?“, macht dafür weniger falsche Namen.
- **Unbekannte Stimmen** werden automatisch „Gast 1“, „Gast 2“ … (nur bis „Löschen“).

Anzeige-Logik:
- **Farbiger Name:** sicher erkannt
- **„Name ?“ in Grau:** Vermutung
- **„?“:** zu kurz oder unklar (z. B. „Ja“, „Hm“)

## Test-Checkliste für die Familie

1. Alle Personen einrichten.
2. 10 Minuten normal am Tisch reden.
3. Notieren: Wie oft steht ein **falscher** Name da? Wie oft **„?“**?
4. Wenn oft falsche Namen kommen: Regler nach rechts. Wenn zu oft „?“ kommt: nach links.
5. Verwechselt die App zwei Personen dauerhaft: bei beiden „Weitere Stimmprobe“ (Mikrofon-Symbol unter Stimmen) aufnehmen.

## Dateien

```
lib/main.dart                    Start, Modell-Download, Engine laden
lib/models.dart                  Modell-URLs, Download + Entpacken
lib/engine.dart                  Hintergrund-Isolates: VAD → Text + Stimmabdruck
lib/speakers.dart                Personen, Zuordnung, Speichern
lib/mic.dart                     Mikrofon → 16 kHz Float32
lib/screens/captions_screen.dart Untertitel-Ansicht
lib/screens/voices_screen.dart   Stimmen einrichten
.github/workflows/build-apk.yml  Automatischer APK-Build
```
