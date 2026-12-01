# Yardlet

[![CI](https://github.com/zzunkie/yardlet/actions/workflows/ci.yml/badge.svg?branch=main)](https://github.com/zzunkie/yardlet/actions/workflows/ci.yml)
[![Release](https://img.shields.io/github/v/release/zzunkie/yardlet?label=release)](https://github.com/zzunkie/yardlet/releases/latest)
[![License: MIT](https://img.shields.io/github/license/zzunkie/yardlet)](../../LICENSE)
[![macOS 15+](https://img.shields.io/badge/macOS-15%2B-000000?logo=apple&logoColor=white)](#voraussetzungen)

[English](../../README.md) | [한국어](README.ko.md) | [日本語](README.ja.md) | [简体中文](README.zh-CN.md) | [繁體中文](README.zh-TW.md) | [Español](README.es.md) | Deutsch | [Français](README.fr.md) | [Português](README.pt-BR.md)

*Hinweis: Falls diese Übersetzung an einzelnen Stellen hinter dem aktuellen Stand zurückbleibt, ist die [englische README](../../README.md) maßgeblich.*

Eine schlanke, unaufdringliche und vielseitige Agentic Development Environment (ADE) sowie ein Multiplexer für Coding-Agenten. Yardlet ist eine native macOS-App, die die echten Agenten-CLIs ausführt, die du bereits verwendest – Codex, Claude Code, OpenCode, Antigravity CLI und weitere –, nebeneinander in einem gemeinsamen Fenster für Projekte und Aufgaben, jeweils mit der eigenen Agentenschleife, Anmeldung und Sitzungshistorie. Standardmäßig fügt Yardlet keine eigene Agentenschicht hinzu: keine Hooks, keine Wrapper um die Agentenbefehle und keine Änderungen in den Einstellungen der Agenten. Die wenigen Optionen, die darüber hinausgehen, bleiben ausgeschaltet, bis du sie aktivierst (siehe [Standardmäßig deaktiviert](#standardmäßig-deaktiviert)).

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="../images/main-dark.png">
  <img alt="Eine Codex-Aufgabe in Yardlet: die Konversation mit Änderungen, Pull-Request-Prüfungen, Fortschritt und Einstellungen daneben" src="../images/main-light.png">
</picture>

Yardlet ist in Swift und SwiftUI geschrieben und keine Webansicht. Nach dem ersten Start belegt es im Leerlauf 53 MiB Arbeitsspeicher und 214 MiB bei zehn gleichzeitig streamenden Aufgaben, ohne die eigenen CLIs der Agenten mitzuzählen (Yardlet 0.11.10 auf einem MacBook Pro mit M1 Pro und macOS 15.6, November 2026). Es ersetzt die Agenten nicht und leitet deren Konten nicht über einen Proxy: Es startet die CLI, die du bereits nutzt, mit dem Konto, bei dem du bereits angemeldet bist.

Die meisten von uns werden früher oder später eine eigene Werkbank für Agenten haben. Yardlet ist genau als solche entstanden, gebaut für die tägliche Arbeit mit mehreren Agenten und Konten, und steht allen offen, die noch keine eigene haben.

## Funktionsumfang

- **Ein Fenster für jeden Agenten.** Codex, Claude Code, OpenCode, Cursor Agent, Antigravity CLI, Kimi Code, Grok Build, Kiro CLI, Pi und weitere teilen sich dieselbe Seitenleiste, Konversationsansicht, Eingabezeile und Freigabekarten. Die Bedienelemente bleiben am selben Platz; die Optionen und Werte stammen vom jeweiligen Agenten.
- **Sitzungen bleiben dort, wo der Agent sie speichert.** Codex arbeitet mit deinem regulären `CODEX_HOME` und Claude Code mit seinem eigenen Speicher, sodass eine in Yardlet gestartete Sitzung in der Original-App oder -CLI fortgesetzt werden kann und umgekehrt. Yardlet speichert nur seinen eigenen Index, Entwürfe und den Lesestatus.
- **Jederzeit beendbar.** Standardmäßig schreibt Yardlet nichts in die eigene Konfiguration der Agenten; es übergibt ihnen seine Werkzeuge erst beim Start. Beendest oder entfernst du Yardlet, bleiben jeder Agent, seine Anmeldung und seine Sitzungen unverändert und sofort in der Original-App oder -CLI einsatzbereit (siehe [Deinstallation](#deinstallation)).
- **Mehrere Konten.** Hinterlege mehrere Konten pro Anbieter und starte eine Aufgabe auf dem Konto mit verbleibendem Kontingent; Yardlet zeigt die Sitzungs- und Wochenlimits jedes Kontos sowie die Token, die in den eigenen Transkripten der Agenten auf deinem Mac verzeichnet sind, aufgeschlüsselt nach Tag, Modell, Projekt und Aufgabe (siehe [Token-Nutzung](../TOKEN_USAGE.md)).
- **Ergebnisse prüfen.** Diffs des letzten Durchlaufs, Wiederherstellung und Abzweigung von Dateien, ein Pull-Request-Tab mit Prüfungen über dein eigenes `gh`, ein Terminal und ein Dateibereich neben der Konversation. Die lokale Dateivorschau unterstützt Bilder (einschließlich Animationen), PDFs sowie von macOS unterstützte Videos und Audiodateien. Videos und Audiodateien starten pausiert und stoppen, sobald du die Vorschau verlässt; Videos passen sich ohne Vergrößerung in den Bereich ein.
- **Konnektoren für jeden Agenten.** Gmail, Google Kalender und Google Drive über Yardlets integrierten MCP-Server auf deinem Mac sowie GitHub, Slack und Dutzende entfernte MCP-Dienste, die sich mit einer einzigen Anmeldung verbinden lassen. Ein einmal eingerichteter Konnektor steht allen gestarteten Agenten zur Verfügung und lässt sich pro Aufgabe abschalten.
- **Integrierter Browser.** Ein Chromium-Bereich, den die Agenten über Browser-Werkzeuge steuern können, während du zuschaust.
- **iOS-Simulatoren, Android-Emulatoren und Android-Geräte.** Ein Simulator-Tab in der Seitenleiste zeigt einen Simulator deines eigenen Xcode, einen Emulator deines eigenen Android SDK oder ein über `adb` erreichbares Smartphone live an und nimmt Klicks, Trackpad-Gesten und Tastatureingaben entgegen, ohne Simulator.app oder ein Emulator-Fenster öffnen zu müssen (siehe [Simulatoren](../SIMULATOR.md)).
- **Persönliche Agenten.** Chatte neben deinen Coding-Aufgaben mit deinen vorhandenen ChatGPT-Dots, mit gespeicherten Entwürfen und nativer Dateivorschau. Das Konto bleibt bei seiner Codex-Laufzeit; es muss kein Browser geöffnet bleiben (aktuelle Einschränkungen siehe [Persönliche Agenten](../PERSONAL_AGENTS.md)).
- **Geplante Aufgaben**, die ausgeführt werden, solange Yardlet geöffnet ist, sowie Sitzungswerkzeuge, mit denen eine Aufgabe eine andere lesen, anschreiben oder starten kann.
- **Aufgaben auf einem anderen Mac.** Kopple Yardlet auf einem anderen Mac einmalig über einen Link unter Einstellungen › Remote und verfolge sowie steuere die Aufgaben dieses Macs in einem eigenen Fenster (Ablage › Mit Mac verbinden…) – im selben Netzwerk, über Tailscale oder über das Ende-zu-Ende-verschlüsselte Relay. Anmeldungen und Sitzungen bleiben auf dem Mac, auf dem sie laufen.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="../images/review-dark.png">
  <img alt="Änderungen einer Aufgabe prüfen: Der Diff einer Datei öffnet sich in einem Bereich neben der Konversation" src="../images/review-light.png">
</picture>

## Standardmäßig deaktiviert

Diese Optionen greifen über das hinaus, was Yardlet sonst unberührt lässt. Jede bleibt daher deaktiviert, bis du sie einschaltest, und das Ausschalten macht sie wieder rückgängig.

- **Jetzt senden in Antigravity-Aufgaben (experimentell)** (Einstellungen > Allgemein): Eine Nachricht, die gesendet wird, während eine Antigravity-Aufgabe arbeitet, erreicht sie im nächsten Schritt. Solange die Option aktiv ist, legt Yardlet unter `~/.gemini/config/plugins/` einen Plugin-Ordner an, den `agy` in jeder Konversation liest, auch außerhalb von Yardlet; das Ausschalten entfernt den Ordner wieder, was das bloße Löschen von Yardlet nicht tut.
- **Aufgaben bei geschlossenem Deckel weiterlaufen lassen** (Einstellungen > Allgemein): Registriert einen Hilfsprozess, der als root läuft und den Mac bei geschlossenem Deckel wach hält, solange Aufgaben aktiv sind (siehe [Berechtigungen](#berechtigungen)). Schalte die Option vor dem Entfernen von Yardlet aus, da macOS Hintergrundobjekte einer App auch nach dem Löschen der App behält.

## Voraussetzungen

- macOS 15 oder neuer auf Apple Silicon oder Intel. Die Intel-Version ist neu und bringt eigene Einschränkungen mit (siehe [Bekannte Einschränkungen](#bekannte-einschränkungen)).
- Mindestens eine installierte und angemeldete Agenten-CLI, zum Beispiel `codex` oder `claude`. Yardlet nutzt die eigene Anmeldung der CLI und kopiert sie niemals aus anderen Apps.

## Installation

Lade das notarisierte Disk-Image für [Apple Silicon (M1 oder neuer)](https://dl.yardlet.app/readme/arm64) oder einen [Intel-Mac](https://dl.yardlet.app/readme/x86_64) herunter (ältere Versionen und Prüfsummen findest du unter [Releases](https://github.com/zzunkie/yardlet/releases)). Öffne es und ziehe Yardlet in den Ordner Programme. Oder installiere es über [Homebrew](https://github.com/zzunkie/homebrew-tap), das automatisch die passende Variante für deinen Mac wählt:

```sh
brew install --cask zzunkie/tap/yardlet
```

In beiden Fällen aktualisiert sich Yardlet danach selbst (siehe [Updates](#updates)).

Der `main`-Branch kann dem letzten Release voraus sein, sodass eine in diesem Repository beschriebene Funktion in deiner installierten App möglicherweise noch nicht enthalten ist. **Yardlet > Über Yardlet** zeigt die installierte Version an, und [Releases](https://github.com/zzunkie/yardlet/releases) listet auf, was jede Version enthält.

Zum Bauen aus dem Quellcode siehe [Entwicklung](#entwicklung).

### Updates

Yardlet aktualisiert sich über [Sparkle](https://sparkle-project.org). Einmal am Tag liest es `https://yardlet.app/appcast.xml` (`appcast-x86_64.xml` in der Intel-Version, die auf die Intel-Version aktualisiert); eine neuere Version wird im Hintergrund heruntergeladen und beim Beenden von Yardlet installiert. **Yardlet > Nach Updates suchen…** prüft sofort und bietet **Installieren und neu starten** an. Laufen gerade Aufgaben, wartet Yardlet vor dem Beenden auf deren Abschluss; währenddessen zeigt das Yardlet-Menü **Wartet auf Update** an, und **Update abbrechen** verschiebt das Update auf das nächste Beenden. Deaktivierst du **Einstellungen > Allgemein > Automatisch nach Updates suchen**, fragt Yardlet nichts ab, bis du selbst prüfst.

Ein Update wird nur installiert, wenn es mit dem in Yardlet eingebauten Release-Schlüssel und derselben Developer ID signiert ist, und der Download wird vor dem Öffnen gegen den Release-Schlüssel geprüft. Sparkle speichert seine Einstellungen in Yardlets eigenen Voreinstellungen (Schlüssel beginnend mit `SU`) und Downloads unter `~/Library/Caches/com.zzunkie.yardlet/org.sparkle-project.Sparkle/`. Es installiert kein Anmeldeobjekt, keinen Launch Agent und keinen System-Hilfsprozess: Sein Installer läuft nur, solange ein Update eingespielt wird.

### Deinstallation

Beende Yardlet und bewege es in den Papierkorb oder führe `brew uninstall --cask zzunkie/tap/yardlet` aus. Deine Agenten, ihre Anmeldungen und ihre Sitzungen bleiben unverändert. Falls **Einstellungen > Allgemein > Aufgaben bei geschlossenem Deckel weiterlaufen lassen** eingeschaltet ist, schalte es zuerst aus: macOS behält ein Hintergrundobjekt auch nach dem Löschen der App. Danach gibt es nichts mehr auszuführen, und du kannst Yardlet zusätzlich unter **Systemeinstellungen > Allgemein > Anmeldeobjekte & Erweiterungen** deaktivieren. Schalte auch **Jetzt senden in Antigravity-Aufgaben (experimentell)** aus, falls es aktiv ist, damit der Plugin-Ordner aus `~/.gemini/config/plugins/` entfernt wird. In Yardlet gespeicherte Passwörter kannst du zuvor unter **Einstellungen > Passwörter** mit **Exportieren** sichern – als verschlüsseltes Backup, das Yardlet wieder importieren kann, oder als CSV-Datei für einen anderen Passwortmanager (Passkeys bleiben zurück). Um auch Yardlets eigene Daten zu entfernen:

- `~/.yardlet` (Aufgabenliste, Entwürfe, Lesestatus) und `~/Library/Application Support/Yardlet` (Browser-Profile, bereitgestellte Updates). `brew uninstall --zap --cask zzunkie/tap/yardlet` entfernt diese zusammen mit Yardlets Caches und Einstellungen.
- `~/Library/Logs/Yardlet`, das das unter Datenschutz beschriebene Hang-Protokoll enthält.
- `Yardlet Agents` in deinem Benutzer-Cache-Ordner (`open "$(getconf DARWIN_USER_CACHE_DIR)"`), die Kopie des Hilfsprogramms, unter dem die Agenten laufen.
- In der Schlüsselbundverwaltung die Einträge, deren Name mit `Yardlet` beginnt (Konnektor-Anmeldungen, Smartphone-Fernzugriff, Passworttresor), sowie `Chromium Safe Storage`, falls du Chromium selbst nicht nutzt.
- Yardlets Einträge unter **Systemeinstellungen > Datenschutz & Sicherheit**.

## Datenschutz

Yardlet enthält keine Analytik: Die App sammelt und sendet keine Nutzungsdaten, und kein Server erhält deine Arbeit. Aufgaben-Metadaten, Entwürfe und Lese-Caches liegen unter `~/.yardlet`; Agentensitzungen bleiben im jeweiligen Speicher des Agenten. Wenn du ein Smartphone oder einen anderen Mac per Fernzugriff koppelst und dieser sich außerhalb deines Netzwerks befindet, laufen dessen Ende-zu-Ende-verschlüsselte Nachrichten über Yardlets Relay unter `relay.yardlet.app`, das sie weder lesen kann noch speichert ([relay/README.md](../../relay/README.md)). Der Mac kontaktiert dasselbe Relay auch unter `yardlet-relay-pages.pages.dev`, das oft näher liegt, und behält die Verbindung bei, die zuerst antwortet. Konnektor-Anmeldungen werden im macOS-Schlüsselbund gespeichert, und Konnektor-Aufrufe gehen direkt von deinem Mac an den jeweiligen Dienst. Was ein Agent über einen Konnektor liest, wird unter deinem Konto an den Anbieter dieses Agenten gesendet. Die tägliche Update-Prüfung fragt den Appcast bei `yardlet.app` ab, sendet dabei nur die Versionen von Yardlet und Sparkle im User-Agent und übermittelt kein Systemprofil; Updates werden von GitHub Releases heruntergeladen. Serverseitig zählen Yardlets Server anonym nur das, was sie ohnehin erreicht: Relay-Verbindungen und Push-Benachrichtigungen, Remote-Anmeldungen und registrierte Macs, Update-Prüfungen nach Yardlet-Version und Architektur sowie Downloads über `dl.yardlet.app` nach Link und Architektur. Die Zähler enthalten keine IP-Adressen, Geräte, Konten, Räume oder Nachrichten ([relay/README.md](../../relay/README.md#what-is-counted)). Feedback, das du in der App schreibst und absendest, geht privat per E-Mail an das Yardlet-Team, zusammen mit den Angaben, die das Fenster anzeigt (App-Version und Ansicht sowie bei Problemberichten macOS-Version, Agent und Fehlercode) und einer Antwortadresse, falls du eine angibst; das Relay leitet es weiter, behält keine Kopie und speichert keine IP-Adresse ([relay/README.md](../../relay/README.md#feedback)). Bleibt der Hauptthread von Yardlet länger als 250 ms ausgelastet, schreibt Yardlet Zeitstempel und Stacktrace (nur Funktionsnamen) nach `~/Library/Logs/Yardlet/hangs.log`, mit älteren Einträgen in `hangs.1.log` bis `hangs.4.log`, begrenzt auf insgesamt rund 20 MB und ohne Versand nach außen; `defaults write com.zzunkie.yardlet Yardlet.debug.hangLog -bool NO` schaltet dies ab dem nächsten Start ab. Siehe die [Datenschutzerklärung](https://yardlet.app/privacy.html).

## Berechtigungen

Yardlet läuft nicht in einer Sandbox. Die gestarteten Agenten laufen unter deinem Benutzerkonto wie in einem Terminal, mit ihren eigenen Freigabe- und Sandbox-Einstellungen. Yardlet nutzt die folgenden Zugriffe ausschließlich für die jeweils genannte Funktion, und macOS fragt dich beim ersten Mal:

- **Kamera und Mikrofon:** eine Website, der du dies im integrierten Browser erlaubst, oder ein Programm im Terminal.
- **Bluetooth und USB:** Passkeys von deinem Smartphone oder Tablet sowie Sicherheitsschlüssel im integrierten Browser.
- **Automation (Apple Events):** ein Programm im Terminal, das eine andere App steuern möchte.
- **Kalender, Erinnerungen und Kontakte:** die Konnektoren für Apple Kalender, Erinnerungen und Kontakte, sobald du sie aktivierst.
- **Lokales Netzwerk:** damit dein Smartphone diesen Mac im selben WLAN findet, wenn der Smartphone-Fernzugriff aktiv ist.

Agenten fragen als **Yardlet Agents** an. Die von Yardlet gestarteten Agenten – darunter Claude Code – und die lokalen MCP-Server, die Yardlet für sie startet, nutzen nicht die Berechtigungen, die du Yardlet erteilt hast: Sie fragen als Yardlet Agents an, das dieselben oben genannten Zugriffstypen für Befehle mitbringt. macOS fragt beim ersten Mal, wenn ein Agent eine Berechtigung benötigt, etwa für einen Projektordner auf dem Schreibtisch, führt Yardlet Agents unter **Systemeinstellungen > Datenschutz & Sicherheit** getrennt von Yardlet auf und behält erteilte Freigaben bei, wenn sich die CLI eines Agenten selbst aktualisiert. Programme, die du im Terminal ausführst, fragen wie in Terminal.app als Yardlet an.

Vier Hilfsprogramme im App-Bundle übernehmen Aufgaben außerhalb des Hauptprozesses:

- **Der Browser-Host** führt den integrierten Chromium-Browser (CEF) in eigenen Prozessen aus, mit Profilen unter `~/Library/Application Support/Yardlet`.
- **`yardlet-mcp`** ist ein kleiner stdio-MCP-Server, den Yardlet jeder gestarteten Agentensitzung über die sitzungsbezogene Option des jeweiligen Agenten mitgibt, niemals über dessen Konfigurationsdateien. Er leitet Aufrufe des Agenten an Browser-Werkzeuge, Konnektoren und Sitzungswerkzeuge über einen lokalen Socket an das laufende Yardlet weiter.
- **Yardlet Agents** startet die Agenten (siehe oben). Es läuft aus einer Kopie in deinem Benutzer-Cache-Ordner, prüft diese gegen seine eigene Signatur und führt nur aus, was das Yardlet anfordert, das es gestartet hat.
- **Der Deckel-Hilfsprozess** läuft nur, solange **Einstellungen > Allgemein > Aufgaben bei geschlossenem Deckel weiterlaufen lassen** eingeschaltet ist, was standardmäßig nicht der Fall ist. Es handelt sich um einen Launch Daemon mit root-Rechten, da die Systemeinstellung, die einen Mac bei geschlossenem Deckel wach hält, diese erfordert. Er aktiviert die Einstellung nur, solange Aufgaben laufen, und setzt sie zurück, sobald sie beendet sind, wenn Yardlet beendet wird oder abstürzt sowie bei jedem Systemstart. Das Ausschalten der Option deregistriert den Hilfsprozess.

## Bekannte Einschränkungen

- Die Intel-Version ist neu. Sie wurde auf einem einzigen Intel-Mac getestet, einem Mac mini (2018) mit Intel UHD Graphics 630 unter macOS 15.8, auf dem sie startet, eine Aufgabe streamt und den integrierten Browser darstellt; andere Intel-Grafikeinheiten (Iris, AMD Radeon) sowie macOS 26 auf Intel wurden nicht getestet. Die CI startet sie jede Nacht sowie bei Änderungen am Bundle-Bau auf Intel mit macOS 15 und 26, aber diese Macs besitzen nur eine virtuelle GPU, auf der der integrierte Browser häufig vor dem ersten Zeichnen abbricht. Wenn du Yardlet auf einem Intel-Mac nutzt, gib uns gern Rückmeldung, besonders falls sich der integrierte Browser schließt oder leer bleibt: als [Fehlerbericht](https://github.com/zzunkie/yardlet/issues/new?template=bug_report.yml) mit ausgewähltem "Intel" oder als Beitrag in den [Discussions](https://github.com/zzunkie/yardlet/discussions).
- Auf Intel-Macs spielt der integrierte Browser kein H.264-Video und kein AAC-Audio ab, wie etwa MP4-Videos vieler Websites; WebM-Video (VP9, AV1) funktioniert. Die Intel-Version verwendet den regulären Chromium-Build von CEF, der diese Codecs nicht enthält; die Apple-Silicon-Version bringt sie mit.
- Konnektoren, Browser-Werkzeuge und Sitzungswerkzeuge erreichen Codex, Claude Code sowie Agenten, die ACP nutzen (OpenCode, Antigravity CLI, Kimi Code, Grok Build, Hermes, Kiro CLI). Cursor Agent, Pi und Muse Code bieten keine Möglichkeit, einen MCP-Server für eine einzelne Sitzung hinzuzufügen, sodass ihre Aufgaben ohne diese Werkzeuge laufen.
- Geplante Aufgaben laufen nur, solange Yardlet geöffnet ist. Ein verpasster Durchlauf während der Schließzeit wird beim nächsten Öffnen einmalig nachgeholt, sofern er höchstens 7 Tage zurückliegt. Eine einmalige Fortsetzung wartet bis zu 24 Stunden nach dem geplanten Zeitpunkt darauf, dass eine beschäftigte Aufgabe frei wird. Wiederkehrende und manuelle Durchläufe überspringen beschäftigte Aufgaben.
- Der integrierte Browser kann keine im iCloud-Schlüsselbund gespeicherten Passkeys verwenden ([docs/BROWSER_HOST.md](../BROWSER_HOST.md)).
- Persönliche Agenten haben eigene Einschränkungen ([docs/PERSONAL_AGENTS.md](../PERSONAL_AGENTS.md)).
- Yardlet wird von einer einzigen Person gepflegt, und nur das neueste Release erhält Korrekturen ([SECURITY.md](../../SECURITY.md)).

## Roadmap und Feedback

Woran gerade gearbeitet wird und was als Nächstes ansteht, steht auf der [Roadmap](https://github.com/users/zzunkie/projects/1), und jedes Release bündelt seine Aufgaben in einem [Milestone](https://github.com/zzunkie/yardlet/milestones). Melde Fehler und Ideen in den [Issues](https://github.com/zzunkie/yardlet/issues/new/choose), stelle Fragen in den [Discussions](https://github.com/zzunkie/yardlet/discussions) und lies [CONTRIBUTING.md](../../CONTRIBUTING.md), wenn du einen Pull Request einreichen möchtest. **Hilfe > Problem melden…** sowie derselbe Eintrag in den Details einer Fehlermeldung öffnen das Fehlerformular in deinem Browser, bereits vorausgefüllt mit den Versionen von Yardlet, macOS und Agenten-CLI sowie der Fehlermeldung ohne deinen Benutzerordner, Benutzernamen und E-Mail-Adressen. Es wird nichts gesendet, bis du das Formular auf GitHub abschickst. **Hilfe > Diagnoseprotokolle anzeigen** öffnet Yardlets Protokollordner, damit du auswählen kannst, was du anhängen möchtest.

## Lizenz

[MIT](../../LICENSE). Mitgelieferte Drittanbietersoftware und Marken sind in [THIRD_PARTY_NOTICES.md](../../THIRD_PARTY_NOTICES.md) aufgeführt. Produktnamen und Logos der unterstützten Agenten gehören ihren jeweiligen Eigentümern; Yardlet steht mit ihnen in keiner Verbindung und wird nicht von ihnen unterstützt.

## Entwicklung

Zum Bauen wird Xcode 27.1 oder neuer (Swift 6.4) benötigt; Xcode 26 kann Yardlet nicht kompilieren.

```bash
swift build --build-system native
./scripts/test-fast.sh
swift run --build-system native NativeHarnessClient
```

Das Standard-Build-System kompiliert auch die Metal-Shader von SwiftTerm und bricht ab, wenn die Metal-Toolchain nicht installiert ist; `--build-system native` baut ohne sie. `scripts/test-fast.sh` führt alle Tests außer Render-Tests, QA-Fixtures und Performance-Läufen aus, genau wie die CI bei jedem Pull Request, der mehr als Dokumentation ändert; `scripts/test-fast.sh --excluded` führt ausschließlich diese aus, wie die CI jede Nacht auf `main`, und `swift test --build-system native` führt sämtliche Tests aus. Ein Drop-Test unter den ausgeschlossenen Tests liest Yardlets Aufgabentyp aus, den Launch Services kennt, sobald eine Yardlet-App einmal auf dem Mac geöffnet wurde.

Für ein reguläres registriertes macOS-App-Bundle während der Entwicklung:

```bash
./scripts/build-app.sh
open .build/Yardlet.app
```

Um die installierte App aus Yardlet heraus zu aktualisieren (zum Beispiel aus einer Yardlet-Aufgabe, die an Yardlet selbst arbeitet), baue ein Release-Bundle, stelle es bereit und wähle dann **Yardlet > Update installieren…**. Ein Bundle, das ohne Sparkle-Feed und -Schlüssel gebaut wurde (siehe [Releases](#releases)), zeigt diesen Menüpunkt anstelle von „Nach Updates suchen…“ und stellt keine Update-Anfragen:

```bash
./scripts/build-app.sh release && ./scripts/stage-update.sh
```

Das Staging überprüft das Bundle und kopiert es nach `~/Library/Application Support/Yardlet/Updates/Pending`; die installierte App wird dabei nie angetastet. „Update installieren…“ bittet um Bestätigung, beendet Yardlet über den normalen Beenden-Pfad (der vor laufenden Aufgaben warnt), und ein losgelöster Installer tauscht das Bundle nach dem Beenden der App aus, behält die vorherige Version in `Updates/Previous` und öffnet Yardlet erneut. Aufgaben, Entwürfe und Verlauf liegen außerhalb des Bundles. Das Installer-Protokoll liegt unter `Updates/install.log`. „Update installieren…“ aktualisiert vorwärts oder auf einen anderen Build mit derselben Build-Nummer (`CFBundleVersion`): Ein bereitgestellter Build mit niedrigerer Build-Nummer als die installierte App wird beim Staging, beim Anbieten und erneut vom Installer abgewiesen. Um zu einem früheren Build zurückzukehren, ersetze die App selbst; das vorherige Bundle liegt in `Updates/Previous`. Solange Aufgaben laufen, bietet „Update installieren…“ zusätzlich **Neu starten, wenn Aufgaben abgeschlossen sind** an: Yardlet wartet, bis seit einigen Sekunden keine Aufgabe und kein Subagent mehr aktiv ist, prüft, ob das bereitgestellte Bundle noch das gewählte ist, und installiert über denselben Beenden-Pfad; das Yardlet-Menü zeigt den Wartezustand an, und **Update abbrechen** beendet ihn.

Yardlet weist unaufgefordert auf einen bereitgestellten Build hin, ähnlich wie die Claude-App ein heruntergeladenes Update anzeigt: **Für Update neu starten** über der Konto-Schaltfläche am unteren Rand der Seitenleiste sowie dieselbe Zeile über „Beenden“ im Menüleisten-Menü – beide öffnen „Update installieren…“. Die Prüfung erfolgt beim Öffnen des Fensters, beim Aktivieren von Yardlet und einmal pro Minute; dabei wird nur geprüft, ob der bereitgestellte Build von Yardlet stammt, nicht bereits installiert ist und kein älterer Build ist; die Signatur wird bei der Installation geprüft. Ein Build, das sich über Sparkle aktualisiert, sucht nicht danach.

Das Bundle-Skript verwendet die native Build-Engine von SwiftPM, um das etablierte Ressourcen-Layout beizubehalten. Auf Toolchains, die standardmäßig Swift Build verwenden, nutze `swift test --build-system native` für dieselbe Pipeline. Setze `YARDLET_BUILD_SYSTEM`, um die vom Bundle-Skript verwendete Engine zu überschreiben.

Für kleinere Änderungen führt `./scripts/test-fast.sh` alle Tests außer fensterlosen Renders, QA-Fixtures und Performance-Läufen aus (rund 3 Minuten nach dem Build; die gesamte Suite dauert seriell rund 15 Minuten). Es führt die XCTest-Tests in Paketen von bis zu 64 Tests aus, jedes Paket in einem xctest-Prozess und vier Prozesse gleichzeitig (`scripts/xctest-batches.py`), wohingegen `swift test --parallel` für jeden Test einen eigenen Prozess starten würde. Stürzt der Prozess eines Tests ab, schlägt dieser Test fehl, und der Rest seines Pakets läuft erneut in einem neuen Prozess. Führe vor einem Release die gesamte Suite aus.

`scripts/test-fast.sh`, `scripts/build-app.sh`, `scripts/build-cef.sh` und der Performance-Benchmark warten zunächst auf eine Sperre, die sich alle Checkouts auf dem Mac teilen (`~/Library/Caches/yardlet-heavy-build.lock`), sodass gleichzeitig gestartete Builds und Testläufe nacheinander statt nebeneinander laufen; alle außer dem Benchmark laufen dabei mit niedriger Priorität (`scripts/heavy-lock.sh`). Die CI wartet nicht. Um dich mit eigenen Builds einzureihen, starte sie auf dieselbe Weise: `nice -n 10 /usr/bin/lockf -t 21600 ~/Library/Caches/yardlet-heavy-build.lock swift build --build-system native`.

`./scripts/perf-bench/run.sh --build` startet den Performance-Benchmark: feste Szenen der gesamten App (Start, Leerlauf, Streaming, langer Codex-Verlauf, lange Seitenleiste, Browser-Tabs) in einer QA-Kopie außerhalb des Bildschirms sowie die Benchmarks der Test-Suite, verglichen mit dem vorherigen Lauf auf demselben Mac. Siehe [docs/PERFORMANCE_BENCH.md](../PERFORMANCE_BENCH.md).

`./scripts/simulator-qa/run-check.sh` prüft den Simulator-Host (den Hilfsprozess, der iOS-Simulatoren anzeigt und steuert) gegen einen eigens dafür angelegten Simulator, startet ihn ohne Fenster und löscht ihn anschließend wieder – auch wenn die Prüfung fehlschlägt. Dafür ist Xcode mit einer iOS-Simulator-Laufzeit nötig; andere Simulatoren bleiben unberührt. `./scripts/simulator-qa/run-panel-check.sh` prüft den Simulator-Tab auf dieselbe Weise in einer im Hintergrund gestarteten QA-Kopie der App und ruft die Simulator-Werkzeuge der Agenten über das `yardlet-mcp` dieser Kopie auf ([docs/SIMULATOR.md](../SIMULATOR.md), „Checking it“). `./scripts/simulator-qa/run-android-check.sh` und `./scripts/simulator-qa/run-android-panel-check.sh` prüfen den Android-Bildschirm und den Simulator-Tab mit einem Android-Emulator anhand eines AVD, das sie in einem eigenen Ordner anlegen und anschließend wieder löschen (die Panel-Prüfung verbindet ihn zusätzlich per `adb connect`, wie ein Gerät im Netzwerk); sie benötigen das Android SDK mit einem installierten System-Image und lassen andere Emulatoren, Geräte und den adb-Server unberührt. `./scripts/simulator-qa/run-android-install-check.sh` installiert das Android SDK testweise tatsächlich über den Tab in ein temporäres Home-Verzeichnis und entfernt es wieder (rund 2.3 GB), und `./scripts/simulator-qa/run-android-device-check.sh <serial>` prüft den Tab mit einem echten, wachen und entsperrten Smartphone über USB, wobei dort lediglich die Einstellungen geöffnet werden.

Bundles enthalten den im Fenster integrierten Browser (Chromium Embedded Framework in einem separaten Browser-Host-Prozess). Das Skript nutzt die für die Architektur des Bundles festgelegte CEF-Distribution unter `~/Library/Caches/Yardlet/CEF/`, prüft deren Hash und bricht mit dem Download-Befehl ab, wenn sie fehlt; `YARDLET_DOWNLOAD_CEF=1` lädt sie stattdessen herunter. Ein Debug-Bundle lässt sich mit `YARDLET_WITHOUT_CEF=1` ohne CEF bauen; `swift build`, `swift run` und `swift test` benötigen niemals CEF und weichen auf die WebKit-Vorschau aus. Siehe [docs/BROWSER_HOST.md](../BROWSER_HOST.md).

Bundles enthalten außerdem den scrcpy-Server, der die Bildschirme von Android-Emulatoren anzeigt: Das Skript lädt das festgelegte Release beim ersten Mal nach `~/Library/Caches/Yardlet/scrcpy/` herunter und prüft bei jedem Build dessen SHA-256 ([docs/SIMULATOR.md](../SIMULATOR.md), „The screen“).

Das Bundle wird für die Architektur des Macs gebaut, auf dem es entsteht. `YARDLET_ARCHS=x86_64` baut es für Intel-Macs samt Intel-CEF-Build. `YARDLET_ARCHS="arm64 x86_64"` baut ein Universal-Bundle, bei dem jede ausführbare Datei mit `lipo` zusammengeführt wird; dies ist ein Debug-Bundle mit `YARDLET_WITHOUT_CEF=1`, da jeder CEF-Build nur eine Architektur enthält. Die CI baut das Release-Bundle beider Architekturen in einem Disk-Image, startet es auf Apple Silicon unter macOS 15 sowie auf Intel unter macOS 15 und macOS 26 und öffnet dort den Browser-Bereich mit einem Debug-Bundle derselben Architektur (`.github/workflows/launch.yml`): jede Nacht auf `main`, manuell sowie bei Pushes und Pull Requests, die den Bau des Bundles betreffen. Auf Intel meldet die Browser-Prüfung nur Befunde: GitHubs Intel-Macs verfügen über eine virtuelle GPU, auf der Chromium häufig nicht mit dem Zeichnen beginnen kann.

Eine API, die ein neueres SDK ergänzt, ohne sie als neuer als macOS 15 zu markieren, wird stark gelinkt, sodass die App auf einer macOS-15-Version ohne diese API bereits vor `main` abbricht. `./scripts/check-macos-symbols.sh <app> <SDK>` prüft die macOS-Importe eines Bundles gegen ein älteres SDK; die CI prüft sie gegen das macOS-15.0-SDK von Xcode 16.0, da ihre macOS-15-Images die jeweils neueste 15.x-Version ausführen.

### App für das iPhone

Die iPhone-App liegt unter `Apps/iOS`, einem Xcode-Projekt, das dasselbe `YardletRemote`-Paket-Target baut wie der Fernzugriff auf dem Mac. Wie man sie mit oder ohne Mac baut und ausführt, steht in [Apps/iOS/README.md](../../Apps/iOS/README.md).

### Screenshots und Demovideos

Debug-Builds enthalten eine Showcase-Szene für öffentliche Screenshots und Videos: erfundene Projekte, Personen und Konten auf Englisch, mit Codex-, Claude-Code- und OpenCode-Aufgaben sowie einem Pull Request, dessen Prüfungen bestanden haben (`--ui-fixture=showcase`). Mit `--ui-fixture-playback` spielt sie für Aufnahmen eine Runde in Dauerschleife ab: Neben einer laufenden Claude-Code-Aufgabe wird eine Codex-Aufgabe auf dem Konto mit freiem Kontingent gestartet. `scripts/showcase/capture.sh <folder>` nimmt die Standbilder und Schleifenvideos im hellen und dunklen Modus aus einer QA-Kopie von `.build/Yardlet.app` mit eigener Bundle-ID und temporärem Home-Verzeichnis auf und legt diese Kopie anschließend in den Papierkorb. Dafür müssen der Bildschirm entsperrt und die Berechtigung zur Bildschirmaufnahme erteilt sein; die Szenen und Dateinamen stehen im Dateikopf des Skripts.

### Signierung und Notarisierung

Der macOS-Build löst SQLite über das SDK auf und linkt `/usr/lib/libsqlite3.dylib`, sodass die Developer-ID-Bibliotheksvalidierung unabhängig von lokalen Homebrew-Paketen bleibt.

`build-app.sh` signiert wie bisher standardmäßig ad hoc. Um mit einer Identität aus dem Schlüsselbund zu signieren (Hardened Runtime, Entitlements jedes Teils aus `Packaging/Entitlements`, von innen nach außen über `scripts/sign-app.sh`) und anschließend zu notarisieren:

```bash
YARDLET_SIGNING_IDENTITY="Developer ID Application: <name> (<team>)" ./scripts/build-app.sh release
./scripts/notarize.sh --dry-run   # local checks only; nothing is sent
./scripts/notarize.sh             # submit, wait, staple: the app, then .build/Yardlet-<version>.dmg
```

- Hinterlege die Notarisierungs-Zugangsdaten einmal pro Mac im Terminal; notarytool fragt nach einem anwendungsspezifischen Passwort (appleid.apple.com > Anmeldung und Sicherheit) und speichert es im Anmeldeschlüsselbund. Die Skripte verarbeiten niemals ein Passwort: `xcrun notarytool store-credentials yardlet-notary --apple-id <Apple ID email> --team-id <team>`. Ein anderer Profilname wird über `--keychain-profile <name>` oder `YARDLET_NOTARY_PROFILE` übergeben.
- `notarize.sh` prüft zunächst jede Mach-O-Datei auf Developer ID, sicheren Zeitstempel, Hardened Runtime, das Fehlen von `get-task-allow` sowie darauf, dass das Profil existiert. Es reicht die App als ZIP ein und heftet das Notarisierungsticket an (Stapling), legt die so versehene App neben einen Link zu /Applications in ein Disk-Image (`--output <file.dmg>`), signiert das Image mit dem Zertifikat der App, reicht es ein, heftet das Ticket an und prüft beides mit `spctl`.
- Entitlements: die Renderer- und GPU-Hilfsprozesse erhalten `cs.allow-jit` (wie bei Chrome); der Browser-Host Bluetooth und USB für Passkeys; die App Bluetooth für den von ihr gestarteten Host sowie Apple Events, Mikrofon, Kamera, Kalender und Kontakte für Programme im Terminal, die macOS Yardlet zuordnet; Yardlet Agents dieselben Datenschutz-Entitlements für die von ihm gestarteten Agenten. Jedes Entitlement hat einen entsprechenden Nutzungshinweis in seiner `Info.plist`.
- Yardlet Agents (`Contents/Helpers/Yardlet Agents.app`) ist mit `<app identifier>.agents` als Kennung signiert. Es empfängt jedes Programm samt Argumenten, Umgebung und Ordner über einen lokalen Socket von dem Yardlet, das es gestartet hat. Yardlet übergibt diese Daten nur an einen Prozess, der den eigenen Code des Hilfsprogramms entsprechend dessen Designated Requirement ausführt; ist es von einem Team signiert, akzeptiert das Hilfsprogramm sie nur von der App mit dieser Kennung, die vom selben Team signiert ist. Jeder Agent startet auf diese Weise, unabhängig von seiner eigenen Signatur, und das Hilfsprogramm führt kein Programm aus, das auf seiner eigenen Befehlszeile genannt wird. Ein Build ohne das Hilfsprogramm startet Agenten als direkte Kindprozesse von Yardlet.
- Der Deckel-Hilfsprozess hinter Einstellungen › Allgemein › „Aufgaben bei geschlossenem Deckel weiterlaufen lassen“ (`Contents/Helpers/yardlet-lid-helper` mit seiner launchd-Property-List in `Contents/Library/LaunchDaemons`) ist mit seinem Label `<app identifier>.lid-helper` als Kennung signiert. App und Hilfsprozess akzeptieren einander nur, wenn beide vom selben Team signiert sind, und die Startbeschränkung (`SpawnConstraint`) der Property-List, deren Team `sign-app.sh` einträgt, erlaubt launchd, keine andere ausführbare Datei als root zu starten. Ein ad hoc signierter Build hat kein Team, enthält daher keine Property-List und bietet den Hilfsprozess nicht an.
- Der Simulator-Host (`Contents/Helpers/Yardlet Simulator Host.app`) besitzt keine Entitlements und die App kein `disable-library-validation`: Er öffnet zur Laufzeit Xcodes SimulatorKit und CoreSimulator, die von Apple signiert sind. Yardlet startet ihn im Datenschutzsystem von macOS als eigenverantwortlich, sodass er keine der Yardlet erteilten Berechtigungen übernimmt; ein Hilfsprogramm innerhalb von Schreibtisch, Dokumente oder Downloads (ein dortiger Entwicklungs-Build) startet aus einer Kopie im temporären Ordner, sodass macOS keinen Ordnerzugriff abfragt. Der Hilfsprozess ruft niemals `AXIsProcessTrusted` auf, was ihn unter Datenschutz & Sicherheit in den Bedienungshilfen auflisten würde. Er läuft in einer Sandbox, die `sandbox-exec` beim Start anwendet (`SimulatorHostSandbox`): Er liest nur sein eigenes Bundle, Xcode, CoreSimulator und die Simulator-Laufzeiten, schreibt nur in den Shader-Cache von Metal, erreicht über Apples Basisprofil hinaus lediglich Yardlets Surface-Port und hat keinen Netzwerkzugriff.
- Eine Developer-ID-Identität signiert mit einem sicheren Zeitstempel (Apples Zeitstempelserver); andere Identitäten, wie Apple Development für lokale Prüfungen, signieren ohne Zeitstempel, sofern nicht `YARDLET_SIGNING_TIMESTAMP=1` gesetzt ist. Nur ein Developer-ID-Build kann notarisiert werden.
- `YARDLET_PROVISIONING_PROFILE=<path>` bettet ein Developer-ID-Profil samt den darin gewährten Entitlements in den Browser-Host (`Yardlet Browser Host.app/Contents/embedded.provisionprofile`) ein. Das Profil muss für die App ID `<team>.com.zzunkie.yardlet.browser-host` ausgestellt sein; die App selbst benötigt keines. Touch-ID-Passkeys bleiben mit dem Standard-CEF-Build ausgeschaltet, da dessen Schlüsselbundgruppe keine Team-ID enthält; `YARDLET_PATCH_CEF_WEBAUTHN_GROUP=1` trägt die des Signatur-Teams ein (docs/BROWSER_HOST.md §7). Releases enthalten beides: `release.sh` setzt das Profil voraus.
- Ein Developer-ID-Build speichert den Cookie-Schlüssel des Browsers im Anmeldeschlüsselbund statt im Mock-Schlüsselbund, sodass Websites im integrierten Browser nach dem Wechsel einmalig erneut angemeldet werden müssen.
- Sobald die installierte App mit einer Developer ID signiert ist, akzeptieren `stage-update.sh` und „Update installieren…“ nur noch Builds, die deren Designated Requirement erfüllen (gleiche Kennung, gleiches Team). Baue Updates mit derselben Identität.
- `sign-app.sh` signiert das Sparkle-Framework von innen nach außen mit derselben Identität, Hardened Runtime und Zeitstempel (seine XPC-Dienste, `Autoupdate`, `Updater.app`, dann das Framework), wie von Sparkle für Developer ID dokumentiert; die Notarisierungsprüfung erfasst sie wie jede andere Mach-O-Datei.

### Releases

`scripts/release.sh` bereitet ein Release vor und veröffentlicht nichts:

```bash
YARDLET_SIGNING_IDENTITY="Developer ID Application: <name> (<team>)" ./scripts/release.sh \
  --appcast <yardlet-site checkout>/appcast.xml \
  --appcast-x86_64 <yardlet-site checkout>/appcast-x86_64.xml --notes notes.md
```

Es erstellt das Release zweimal, für Apple Silicon und für Intel-Macs. Jedes Mal baut es das Release-Bundle dieser Architektur mit dem passenden CEF-Build, dem zugehörigen Sparkle-Feed (`YARDLET_SPARKLE_FEED_URL`, standardmäßig `https://yardlet.app/appcast.xml` sowie derselben Adresse mit `-x86_64` vor `.xml` für Intel) und dem öffentlichen Schlüssel, notarisiert App und Disk-Image mit `notarize.sh` (`Yardlet-<version>.dmg` sowie `Yardlet-<version>-x86_64.dmg` für Intel) und führt Sparkles `generate_appcast` aus, das das Image mit dem EdDSA-Schlüssel signiert und den Appcast dieser Architektur mit dem Download unter dem GitHub-Release `v<version>` schreibt. Es prüft, ob jede ausführbare Datei in jedem Image zur jeweiligen Architektur gehört, ob der Browser-Host das Profil und die Schlüsselbundgruppen für Touch ID enthält und ob der in der App eingebaute Schlüssel die Signatur akzeptiert, und gibt anschließend die Veröffentlichungsschritte aus: das GitHub-Release mit beiden Images als Entwurf; den Workflow „Check a release's disk images“ (`.github/workflows/release-check.yml`), in dem macOS 15 und 26 die Images des Entwurfs öffnen und die App sowie ihren Browser-Host starten; das Veröffentlichen des Entwurfs nach bestandener Prüfung; beide Appcasts auf der Website; sowie die beiden Hashes des Homebrew-Casks. Alles landet in `.build/release-<version>/arm64/` und `.build/release-<version>/x86_64/`.

- Erhöhe zuerst `CFBundleShortVersionString` und `CFBundleVersion` in `Packaging/Info.plist` und committe die Änderung: Sparkle sortiert Updates nach `CFBundleVersion`.
- Führe zuerst den Performance-Benchmark auf diesem Commit aus; kein Budget darf fehlschlagen ([docs/PERFORMANCE_BENCH.md](../PERFORMANCE_BENCH.md), „Before a release“).
- Der EdDSA-Schlüssel, einmal pro Maintainer: `.build/artifacts/sparkle/Sparkle/bin/generate_keys --account yardlet` legt den privaten Schlüssel im Anmeldeschlüsselbund an und gibt den öffentlichen Schlüssel aus, den `release.sh` mit `generate_keys --account yardlet -p` wieder ausliest (oder setze `YARDLET_SPARKLE_PUBLIC_KEY`; ein anderer Kontoname kommt in `YARDLET_SPARKLE_ACCOUNT`). Exportiere eine Kopie mit `generate_keys --account yardlet -x <file>` und bewahre sie offline auf, niemals im Repository. Ohne diesen Schlüssel nehmen installierte Kopien ein Update nur über Sparkles Schlüsselrotation an: ein neuer Schlüssel und dieselbe Developer ID.
- `build-app.sh` schreibt `SUFeedURL` und `SUPublicEDKey` nur dann, wenn sowohl `YARDLET_SPARKLE_FEED_URL` als auch `YARDLET_SPARKLE_PUBLIC_KEY` gesetzt sind; von `prepare-qa.sh` erstellte QA-Kopien lassen sie weg.
- `--skip-notarize` probiert die Schritte lokal mit einem Image aus, das nicht veröffentlicht werden darf, und `--ed-key-file <file>` signiert mit einer Schlüsseldatei statt dem Schlüsselbund.

Registriere für die Touch-ID-QA die explizite App ID `com.zzunkie.yardlet.browser-host` im Signatur-Team und erstelle das zugehörige **Developer-ID**-Provisioning-Profil mit dem vorhandenen Developer-ID-Application-Zertifikat. Speichere das heruntergeladene Profil außerhalb des Checkouts, zum Beispiel unter `~/Library/Developer/Yardlet/`, und committe es niemals. Team und `com.apple.application-identifier` müssen zur Signatur-Identität und zum Host passen, das Ablaufdatum muss in der Zukunft liegen und `ProvisionsAllDevices` muss wahr sein. Das Profil muss die Schlüsselbundgruppen gewähren, die der gepatchte CEF-Build nutzt (`<team>.com.zzunkie.webauthn` und `…webauthn-uvk`, üblicherweise über `<team>.*`). Das aktuelle Developer-Portal hat kein separates Kontrollkästchen für Keychain Sharing; prüfe stattdessen das erzeugte Profil, anstatt unbeteiligte Capabilities zu aktivieren. Siehe Apples [Dokumentation zu Keychain Sharing](https://developer.apple.com/documentation/xcode/configuring-keychain-sharing).

Baue in einem separaten Worktree und bereite anschließend eine QA-Kopie mit denselben Signatur-Variablen vor:

```bash
export YARDLET_SIGNING_IDENTITY="Developer ID Application: <name> (<team>)"
export YARDLET_PROVISIONING_PROFILE="$HOME/Library/Developer/Yardlet/Yardlet_Browser_Host_Developer_ID.provisionprofile"
export YARDLET_PATCH_CEF_WEBAUTHN_GROUP=1
nice -n 10 ./scripts/build-app.sh debug
nice -n 10 ./scripts/browser-host-qa/prepare-qa.sh .build/Yardlet.app \
  .build/browser-host-qa/YardletPasskeyQA.app com.zzunkie.yardletqa.passkey
./scripts/browser-host-qa/qa-launch.sh .build/browser-host-qa/YardletPasskeyQA.app \
  "$PWD/.build/browser-host-qa/qa-home" "$PWD/.build/browser-host-qa/app.log" -- \
  --ui-fixture=conversation --ui-fixture-surface=browser --ui-fixture-browser-ignore-occlusion
```

Wenn ein Profil angegeben ist, behält `prepare-qa.sh` die ursprüngliche App ID des Browser-Hosts bei, damit das Profil gültig bleibt; die äußere App und Hilfsprogramme verwenden weiterhin QA-Kennungen. Starte über `qa-launch.sh` mit einem separaten QA-Home-Verzeichnis und der Konversations-Fixture. Der Cookie-Schlüsselbund bleibt gemockt, aber die Touch-ID-QA nutzt die echten Schlüsselbund-Zugriffsgruppen und erfordert eine Authentifizierung durch die Person. Bestätige auf einer öffentlichen Testseite wie `webauthn.io` sowohl die Registrierung als auch die Authentifizierung mit dem Plattform-Authentifikator. Eine gültige Signatur oder ein verfügbarer Authentifikator allein belegt nicht, dass eine der beiden Zeremonien erfolgreich war. Dies aktiviert keine iCloud-Schlüsselbund-Passkeys (docs/BROWSER_HOST.md §7).

Laufzeitpfade werden pro Sitzung gewählt und der lokale Index wird wiederhergestellt, ohne einen der beiden Harnesses vorab zu starten.

Yardlet-eigene Aufgaben-Metadaten, Entwürfe und Lese-Caches liegen unter `~/.yardlet`. Neue Aufgaben nutzen den ursprünglichen Sitzungsspeicher jedes Harnesses. Codex läuft gegen das native `CODEX_HOME` (üblicherweise `~/.codex`), sodass dieselbe Anbieter-Sitzungs-ID aus Yardlet oder aus dem ursprünglichen Codex-Client heraus fortgesetzt werden kann. Das Account Center verwendet dasselbe Verzeichnis; Yardlet kopiert weder Zugangsdaten noch Einstellungen oder Sitzungsverlauf in ein anderes Verzeichnis.

Zuvor angelegte isolierte Codex-Aufgaben behalten ihren gespeicherten Geltungsbereich und werden weiterhin unter `~/.yardlet/harnesses/codex/home` fortgesetzt und abgezweigt. Sie werden nicht verschoben oder stillschweigend an eine andere Sitzung gebunden. Importe nativer Verläufe behalten ihre ursprünglichen IDs; Yardlets Seitenleisten-Index und der lokale UI-Zustand bleiben vom Anbieterspeicher getrennt. Siehe [nativer Sitzungsspeicher](../NATIVE_SESSION_STORAGE.md) dazu, was jede Aufgabe speichert und was Yardlet liest.

Zusätzliche Anbieterkonten lassen sich unter Einstellungen › Harness Accounts registrieren. Wähle für eine neue Aufgabe ein Konto nach verfügbarem Kontingent aus; gespeicherte Aufgaben behalten ihre gewählte CLI-Umgebung bei. Siehe [Anbieterverbindungen](../PROVIDER_CONNECTIONS.md) für die unterstützten Grenzen.

Claude nutzt die eigene Authentifizierung der gewählten offiziellen CLI. Meldet `claude auth status` `loggedIn: false`, führe `claude auth login` aus; der Client importiert weder Zugangsdaten von Claude Desktop noch Anbieter-Tokens. Wenn keine explizite Claude-Laufzeit gespeichert wurde, bevorzugt der Client die neueste ausführbare CLI im Bundle von Claude Desktop gegenüber einer älteren Binary im `PATH`; der genaue Pfad bleibt im Dialog für neue Sitzungen sichtbar und auswählbar.
