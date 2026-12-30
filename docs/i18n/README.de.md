# Yardlet

[![CI](https://github.com/zzunkie/yardlet/actions/workflows/ci.yml/badge.svg?branch=main)](https://github.com/zzunkie/yardlet/actions/workflows/ci.yml)
[![Release](https://img.shields.io/github/v/release/zzunkie/yardlet?label=release)](https://github.com/zzunkie/yardlet/releases/latest)
[![License: MIT](https://img.shields.io/github/license/zzunkie/yardlet)](../../LICENSE)
[![macOS 15+](https://img.shields.io/badge/macOS-15%2B-000000?logo=apple&logoColor=white)](#voraussetzungen)

[English](../../README.md) | [한국어](README.ko.md) | [日本語](README.ja.md) | [简体中文](README.zh-CN.md) | [繁體中文](README.zh-TW.md) | [Español](README.es.md) | Deutsch | [Français](README.fr.md) | [Português](README.pt-BR.md)

*Hinweis: Falls diese Übersetzung stellenweise hinter dem aktuellen Stand zurückbleibt, gilt die [englische README](../../README.md).*

**Die leichteste Desktop-App für Coding-Agents.**
Yardlet ist eine native macOS-ADE (Agentic Development Environment) und ein Coding-Agent-Multiplexer, der die echten Agent-CLIs, die du bereits nutzt (Codex, Claude Code, OpenCode, Antigravity CLI und weitere), nebeneinander in einem gemeinsamen Fenster für Projekte und Aufgaben ausführt. Jeder Agent behält seinen eigenen Loop, sein Login und seinen Sitzungsverlauf, standardmäßig ohne Hooks, ohne Wrapper um die Agent-Befehle und ohne Änderungen an ihren Einstellungen (siehe [Standardmäßig deaktiviert](#standardmäßig-deaktiviert)).

```sh
brew install --cask zzunkie/tap/yardlet
```

[Für Mac laden (Apple Silicon)](https://dl.yardlet.app/readme/arm64) · [Intel (.dmg)](https://dl.yardlet.app/readme/x86_64) · [Website (yardlet.app)](https://yardlet.app/de/) · [Releases](https://github.com/zzunkie/yardlet/releases/latest)

[![36-Sekunden-Demo von Yardlet ansehen (mit Ton)](../images/demo-cover.jpg)](https://yardlet.app/de/?demo=1)

Yardlet ist in Swift und SwiftUI geschrieben, keine Webview. Nach dem ersten Start belegt es 53 MiB Arbeitsspeicher im Leerlauf und 214 MiB bei zehn gleichzeitig streamenden Aufgaben, ohne die eigenen CLIs der Agents mitzuzählen (Yardlet 0.11.10 auf einem MacBook Pro mit M1 Pro unter macOS 15.6, November 2026). Yardlet ersetzt die Agents nicht und proxyt ihre Konten nicht: Es startet die CLI, die du bereits nutzt, mit dem Konto, bei dem du schon angemeldet bist.

Die meisten von uns haben früher oder später eine eigene Werkbank für ihre Agents. Genau so ist Yardlet entstanden, für die tägliche Arbeit mit mehreren Agents und Konten, und steht allen offen, die noch keine eigene haben.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="../images/main-dark.png">
  <img alt="Eine Codex-Aufgabe in Yardlet: die Konversation mit Änderungen, Pull-Request-Checks, Fortschritt und Einstellungen daneben" src="../images/main-light.png">
</picture>

## Funktionsumfang

- **Ein Fenster für jeden Agent.** Codex, Claude Code, OpenCode, Cursor Agent, Antigravity CLI, Kimi Code, Grok Build, Kiro CLI, Pi und weitere teilen sich dieselbe Seitenleiste, Konversationsansicht, Eingabezeile und dieselben Freigabekarten. Die Bedienelemente bleiben an ihrem Platz; Optionen und Werte kommen vom jeweiligen Agent.
- **Sitzungen bleiben beim Agent.** Codex arbeitet mit deinem regulären `CODEX_HOME` und Claude Code mit seinem eigenen Speicher. Eine in Yardlet gestartete Sitzung lässt sich also in der Original-App oder -CLI fortsetzen und umgekehrt. Yardlet speichert nur seinen eigenen Index, Entwürfe und den Lesestatus.
- **Jederzeit aufhören.** Standardmäßig schreibt Yardlet nichts in die Einstellungen der Agents; seine Tools übergibt es erst beim Start. Beendest oder löschst du Yardlet, bleiben jeder Agent, sein Login und seine Sitzungen unverändert und sofort in der Original-App oder -CLI einsatzbereit (siehe [Deinstallation](#deinstallation)).
- **Mehrere Konten.** Hinterlege mehr als ein Konto pro Anbieter und starte eine Aufgabe auf dem Konto mit freiem Kontingent. Yardlet zeigt Sitzungs- und Wochenlimits jedes Kontos sowie die Tokens aus den eigenen Transkripten der Agents auf deinem Mac, aufgeschlüsselt nach Tag, Modell, Projekt und Aufgabe (siehe [Token-Nutzung](../TOKEN_USAGE.md)).
- **Ergebnisse prüfen.** Diffs des letzten Zugs, Dateiwiederherstellung und Fork, ein Pull-Request-Tab mit Checks über dein eigenes `gh`, ein Terminal und eine Dateiansicht liegen direkt neben der Konversation. Die lokale Dateivorschau unterstützt Bilder (auch animierte), PDFs sowie Videos und Audiodateien, die macOS abspielt. Videos und Audiodateien starten pausiert und stoppen, sobald du die Vorschau verlässt; Videos passen sich ohne Vergrößerung an den Bereich an.
- **Konnektoren für alle Agents.** Gmail, Google Calendar und Google Drive laufen über den eingebauten MCP-Server von Yardlet auf deinem Mac; GitHub, Slack und Dutzende Remote-MCP-Dienste verbindest du mit einem einzigen Login. Ein einmal eingerichteter Konnektor steht allen gestarteten Agents zur Verfügung und lässt sich pro Aufgabe abschalten.
- **Integrierter Browser.** Ein Chromium-Panel, das Agents über Browser-Tools steuern, während du zuschaust.
- **iOS-Simulatoren, Android-Emulatoren und Android-Geräte.** Ein Simulator-Tab in der Seitenleiste zeigt live einen Simulator deines eigenen Xcode, einen Emulator deines eigenen Android SDK oder ein über `adb` erreichbares Smartphone. Er nimmt Klicks, Trackpad-Gesten und Tastatureingaben entgegen, ohne Simulator.app oder ein Emulator-Fenster zu öffnen (siehe [Simulatoren](../SIMULATOR.md)).
- **Persönliche Agents.** Chatte neben deinen Coding-Aufgaben mit deinen bestehenden ChatGPT-Dots, mit gespeicherten Entwürfen und nativer Dateivorschau. Das Konto bleibt bei seiner Codex-Laufzeit; ein Browser muss nicht geöffnet bleiben (aktuelle Einschränkungen siehe [Persönliche Agents](../PERSONAL_AGENTS.md)).
- **Geplante Aufgaben**, die laufen, solange Yardlet geöffnet ist, sowie Sitzungs-Tools, mit denen eine Aufgabe eine andere lesen, anschreiben oder starten kann.
- **Aufgaben auf einem anderen Mac.** Kopple Yardlet auf einem anderen Mac einmalig über einen Link unter Einstellungen › Remote. Danach verfolgst und steuerst du die Aufgaben dieses Macs in einem eigenen Fenster (Ablage › Mit Mac verbinden…), im selben Netzwerk, über Tailscale oder über das Ende-zu-Ende-verschlüsselte Relay. Logins und Sitzungen bleiben auf dem Mac, auf dem sie laufen.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="../images/review-dark.png">
  <img alt="Änderungen einer Aufgabe prüfen: Der Diff einer Datei öffnet sich in einem Bereich neben der Konversation" src="../images/review-light.png">
</picture>

## Standardmäßig deaktiviert

Diese Optionen greifen weiter ein als das, was Yardlet sonst unberührt lässt. Jede bleibt ausgeschaltet, bis du sie einschaltest, und das Ausschalten macht sie wieder rückgängig.

- **Jetzt senden in Antigravity-Aufgaben (experimentell)** (Einstellungen > Allgemein): Schickst du eine Nachricht, während eine Antigravity-Aufgabe arbeitet, erreicht sie diese beim nächsten Schritt. Solange die Option aktiv ist, legt Yardlet unter `~/.gemini/config/plugins/` einen Plugin-Ordner an, den `agy` in jeder Konversation liest, auch außerhalb von Yardlet. Das Ausschalten entfernt diesen Ordner wieder; das bloße Löschen von Yardlet tut das nicht.
- **Aufgaben bei geschlossenem Deckel weiterlaufen lassen** (Einstellungen > Allgemein): Registriert einen Hilfsprozess mit root-Rechten, der den Mac bei geschlossenem Deckel wach hält, solange Aufgaben arbeiten (siehe [Berechtigungen](#berechtigungen)). Schalte die Option aus, bevor du Yardlet entfernst, weil macOS Hintergrundobjekte einer App auch nach dem Löschen der App behält.

## Voraussetzungen

- macOS 15 oder neuer auf Apple Silicon oder Intel. Die Intel-Version ist neu und hat eigene Einschränkungen (siehe [Bekannte Einschränkungen](#bekannte-einschränkungen)).
- Mindestens eine installierte und angemeldete Agent-CLI, etwa `codex` oder `claude`. Yardlet nutzt das eigene Login der CLI und kopiert es niemals aus anderen Apps.
- Windows (Preview): Windows 11 auf einem x64-PC.
- Linux-Host (Preview): Linux auf x86_64 oder aarch64 mit glibc 2.35 oder neuer, libcurl und SQLite. Eine Desktop-App gibt es noch nicht: seine Aufgaben nutzt du in der Mac-App, der Windows-App oder der Handy-App.

## Installation

Lade das notarisierte Disk-Image für [Apple Silicon (M1 oder neuer)](https://dl.yardlet.app/readme/arm64) oder einen [Intel-Mac](https://dl.yardlet.app/readme/x86_64) herunter (ältere Versionen und Prüfsummen findest du unter [Releases](https://github.com/zzunkie/yardlet/releases)). Öffne es und ziehe Yardlet in den Ordner Programme. Alternativ installierst du es über [Homebrew](https://github.com/zzunkie/homebrew-tap), das automatisch die passende Variante für deinen Mac wählt:

```sh
brew install --cask zzunkie/tap/yardlet
```

In beiden Fällen aktualisiert sich Yardlet danach selbst (siehe [Updates](#updates)).

Der `main`-Branch kann dem letzten Release voraus sein. Eine hier beschriebene Funktion fehlt daher unter Umständen noch in deiner installierten App. **Yardlet > Über Yardlet** zeigt die installierte Version an, und [Releases](https://github.com/zzunkie/yardlet/releases) listet auf, was jede Version enthält.

Zum Bauen aus dem Quellcode siehe [Entwicklung](#entwicklung).

### Windows (Preview)

Lade `YardletApp-win-Setup.exe` unter [Releases](https://github.com/zzunkie/yardlet/releases/latest) herunter. Es installiert Yardlet ohne Administratorrechte für deinen Windows-Benutzer und hält es aktuell. `YardletApp-win-Portable.zip` auf derselben Seite läuft ohne Installation: Entpacke alles in einen eigenen Ordner und öffne dort `Yardlet.exe`. Auch diese Kopie aktualisiert sich selbst. Was die Windows-App kann und worin sie sich vom Mac unterscheidet, steht in [docs/WINDOWS_APP.md](../WINDOWS_APP.md).

### Linux-Host (Preview)

Unter Linux läuft Yardlet ohne Oberfläche, eine Desktop-App gibt es noch nicht: `yardlet host` führt die Agent-CLIs aus, die auf einem Server, einer virtuellen Maschine oder einem Rechner installiert sind, der eingeschaltet bleibt, und du arbeitest mit seinen Aufgaben in der Mac-App, der Windows-App oder der Handy-App. Der Host wird ohne root in deinem eigenen Konto installiert:

```sh
curl -fsSL https://github.com/zzunkie/yardlet/releases/latest/download/yardlet-host-install.sh | sh
yardlet host service install
yardlet host pair
```

`yardlet host service install` hält ihn als systemd-Benutzerdienst am Laufen, und `yardlet host pair` zeigt einen QR-Code und einen Link, mit denen du ein Gerät koppelst. Aktualisieren, Entfernen und die übrigen Befehle stehen in [docs/LINUX_HOST.md](../LINUX_HOST.md).

### Updates

Yardlet aktualisiert sich über [Sparkle](https://sparkle-project.org). Einmal am Tag fragt es `https://yardlet.app/appcast.xml` ab (`appcast-x86_64.xml` in der Intel-Version, die auf die Intel-Version aktualisiert). Eine neuere Version lädt im Hintergrund herunter und wird beim Beenden von Yardlet installiert. **Yardlet > Nach Updates suchen…** prüft sofort und bietet **Installieren und neu starten** an. Laufen gerade Aufgaben, fragt Yardlet, ob es warten soll, bis sie fertig sind (Restart When Tasks Finish), sofort installieren und neu starten soll (Install and Restart; Aufgaben, die weiterlaufen können, setzen nach dem Neustart fort) oder abbrechen soll; währenddessen zeigt das Yardlet-Menü **Wartet auf Update**, und **Update abbrechen** verschiebt das Update auf das nächste Beenden. Deaktivierst du **Einstellungen > Allgemein > Automatisch nach Updates suchen**, fragt Yardlet nichts ab, bis du selbst prüfst.

Ein Update wird nur installiert, wenn es mit dem in Yardlet eingebauten Release-Schlüssel und derselben Developer ID signiert ist. Der Download wird vor dem Öffnen gegen diesen Release-Schlüssel geprüft. Sparkle speichert seine Einstellungen in Yardlets eigenen Voreinstellungen (Schlüssel beginnend mit `SU`) und Downloads unter `~/Library/Caches/com.zzunkie.yardlet/org.sparkle-project.Sparkle/`. Es installiert kein Anmeldeobjekt, keinen Launch Agent und keinen System-Hilfsprozess: Sein Installer läuft nur während der Installation eines Updates.

### Deinstallation

Beende Yardlet und ziehe es in den Papierkorb, oder führe `brew uninstall --cask zzunkie/tap/yardlet` aus. Deine Agents, ihre Logins und ihre Sitzungen bleiben unverändert. Ist **Einstellungen > Allgemein > Aufgaben bei geschlossenem Deckel weiterlaufen lassen** eingeschaltet, schalte es zuerst aus, da macOS Hintergrundobjekte einer App nach dem Löschen behält. Danach läuft nichts mehr weiter, und du kannst Yardlet zusätzlich unter **Systemeinstellungen > Allgemein > Anmeldeobjekte & Erweiterungen** abschalten. Schalte auch **Jetzt senden in Antigravity-Aufgaben (experimentell)** aus, falls es aktiv ist, damit der Plugin-Ordner aus `~/.gemini/config/plugins/` verschwindet.

In Yardlet gespeicherte Passwörter kannst du vorher unter **Einstellungen > Passwörter** mit **Exportieren** sichern, als verschlüsseltes Backup für einen späteren Import in Yardlet oder als CSV-Datei für einen anderen Passwortmanager (Passkeys werden nicht exportiert). Um auch Yardlets eigene Daten zu entfernen:

- `~/.yardlet` (Aufgabenliste, Entwürfe, Lesestatus) und `~/Library/Application Support/Yardlet` (Browser-Profile, vorbereitete Updates). `brew uninstall --zap --cask zzunkie/tap/yardlet` löscht diese Ordner zusammen mit Yardlets Caches und Einstellungen.
- `~/Library/Logs/Yardlet` mit dem unter Datenschutz beschriebenen Hang-Log.
- `Yardlet Agents` in deinem Benutzer-Cache-Ordner (`open "$(getconf DARWIN_USER_CACHE_DIR)"`), die Kopie des Hilfsprogramms, unter dem die Agents laufen.
- In der Schlüsselbundverwaltung die Einträge, deren Name mit `Yardlet` beginnt (Konnektor-Logins, Smartphone-Remote, Passwort-Tresor), sowie `Chromium Safe Storage`, falls du Chromium selbst nicht nutzt.
- Yardlets Einträge unter **Systemeinstellungen > Datenschutz & Sicherheit**.

## Datenschutz

Yardlet verzichtet auf Telemetrie und Analytics: Die App erfasst und sendet keine Nutzungsdaten, und kein Server erhält deine Arbeit. Aufgaben-Metadaten, Entwürfe und Lese-Caches liegen lokal unter `~/.yardlet`; Agent-Sitzungen bleiben im jeweiligen Speicher des Agents.

Wenn du ein Smartphone oder einen anderen Mac per Fernzugriff koppelst und er sich außerhalb deines Netzwerks befindet, laufen die Ende-zu-Ende-verschlüsselten Nachrichten über das Relay von Yardlet unter `relay.yardlet.app`, das sie weder lesen noch speichern kann ([relay/README.md](../../relay/README.md)). Der Mac kontaktiert dasselbe Relay auch unter `yardlet-relay-pages.pages.dev`, das oft näher liegt, und behält die Verbindung bei, die zuerst antwortet. Konnektor-Logins liegen im macOS-Schlüsselbund, und Konnektor-Aufrufe gehen direkt von deinem Mac an den jeweiligen Dienst. Was ein Agent über einen Konnektor liest, geht unter deinem Konto an den Anbieter dieses Agents.

Die tägliche Update-Prüfung ruft den Appcast bei `yardlet.app` ab, sendet dabei nur die Versionsnummern von Yardlet und Sparkle im User-Agent und kein Systemprofil; Updates kommen von GitHub Releases. Serverseitig zählen Yardlets Server anonym nur das, was sie ohnehin erreicht: Relay-Verbindungen und Push-Benachrichtigungen, Remote-Anmeldungen und registrierte Macs, Update-Prüfungen nach Yardlet-Version und Architektur sowie Downloads über `dl.yardlet.app` nach Link und Architektur. Diese Zähler enthalten keine IP-Adressen, Geräte, Konten, Räume oder Nachrichten ([relay/README.md](../../relay/README.md#what-is-counted)). Feedback, das du in der App schreibst und absendest, geht privat per E-Mail an das Yardlet-Team, zusammen mit den Angaben aus dem Fenster (App-Version und Ansicht sowie bei Problemberichten macOS-Version, Agent und Fehlercode) und einer Antwortadresse, falls du eine angibst. Das Relay leitet es weiter, behält keine Kopie und speichert keine IP-Adresse ([relay/README.md](../../relay/README.md#feedback)).

Bleibt der Hauptthread von Yardlet länger als 250 ms blockiert, schreibt Yardlet Zeitstempel und Stacktrace (nur Funktionsnamen) nach `~/Library/Logs/Yardlet/hangs.log`, mit älteren Einträgen in `hangs.1.log` bis `hangs.4.log`, begrenzt auf insgesamt rund 20 MB und ohne Versand nach außen. Mit `defaults write com.zzunkie.yardlet Yardlet.debug.hangLog -bool NO` schaltest du das ab dem nächsten Start ab. Alle Details stehen in der [Datenschutzerklärung](https://yardlet.app/privacy.html).

## Berechtigungen

Yardlet läuft nicht in einer Sandbox. Die gestarteten Agents laufen unter deinem Benutzerkonto wie in einem Terminal, mit ihren eigenen Freigabe- und Sandbox-Einstellungen. Yardlet nutzt die folgenden Zugriffe ausschließlich für die jeweils genannte Funktion, und macOS fragt dich beim ersten Mal:

- **Kamera und Mikrofon.** Zugriff für eine Website, der du ihn im integrierten Browser erlaubst, oder für ein Programm im Terminal.
- **Bluetooth und USB.** Passkeys von deinem Smartphone oder Tablet sowie Sicherheitsschlüssel im integrierten Browser.
- **Automation (Apple Events).** Programme im Terminal, die eine andere App steuern möchten.
- **Kalender, Erinnerungen und Kontakte.** Die Konnektoren für Apple Kalender, Erinnerungen und Kontakte, sobald du sie einschaltest.
- **Lokales Netzwerk.** Damit dein Smartphone diesen Mac im selben WLAN findet, wenn Smartphone-Remote aktiv ist.

Agents fragen als **Yardlet Agents** an. Die von Yardlet gestarteten Agents (darunter Claude Code) und die lokalen MCP-Server, die Yardlet für sie startet, nutzen nicht die Berechtigungen, die du Yardlet erteilt hast: Sie fragen als Yardlet Agents an, das dieselben oben genannten Zugriffstypen für Befehle mitbringt. macOS fragt beim ersten Mal, wenn ein Agent eine Berechtigung braucht, etwa für einen Projektordner auf dem Schreibtisch. Es führt Yardlet Agents unter **Systemeinstellungen > Datenschutz & Sicherheit** getrennt von Yardlet auf und behält erteilte Freigaben bei, wenn sich die CLI eines Agents selbst aktualisiert. Programme, die du im Terminal ausführst, fragen wie in Terminal.app als Yardlet an.

Vier Hilfsprogramme im App-Bundle arbeiten außerhalb des Hauptprozesses:

- **Der Browser-Host** führt den integrierten Chromium-Browser (CEF) in eigenen Prozessen aus, mit Profilen unter `~/Library/Application Support/Yardlet`.
- **`yardlet-mcp`** ist ein kleiner stdio-MCP-Server, den Yardlet jeder gestarteten Agent-Sitzung über die sitzungsbezogene Option des jeweiligen Agents mitgibt, niemals über dessen Konfigurationsdateien. Er leitet Aufrufe an Browser-Tools, Konnektoren und Sitzungs-Tools über einen lokalen Socket an das laufende Yardlet weiter.
- **Yardlet Agents** startet die Agents (siehe oben). Es läuft aus einer Kopie in deinem Benutzer-Cache-Ordner, prüft diese gegen seine eigene Signatur und führt nur aus, was das Yardlet anfordert, das es gestartet hat.
- **Der Deckel-Hilfsprozess** läuft nur, solange **Einstellungen > Allgemein > Aufgaben bei geschlossenem Deckel weiterlaufen lassen** eingeschaltet ist, was standardmäßig nicht der Fall ist. Es handelt sich um einen Launch Daemon mit root-Rechten, weil die Systemeinstellung, die einen Mac bei geschlossenem Deckel wach hält, diese erfordert. Er schaltet die Einstellung nur ein, solange Aufgaben laufen, und setzt sie zurück, sobald sie fertig sind, wenn Yardlet beendet wird oder abstürzt sowie bei jedem Systemstart. Das Ausschalten der Option deregistriert den Hilfsprozess.

## Bekannte Einschränkungen

- Die Intel-Version ist neu. Sie wurde bisher auf einem einzigen Intel-Mac getestet, einem Mac mini (2018) mit Intel UHD Graphics 630 unter macOS 15.8, auf dem sie startet, eine Aufgabe streamt und den integrierten Browser darstellt. Andere Intel-Grafikeinheiten (Iris, AMD Radeon) sowie macOS 26 auf Intel wurden nicht getestet. Die CI startet sie jede Nacht und bei Änderungen am Bundle-Bau auf Intel mit macOS 15 und 26, aber diese Macs haben nur eine virtuelle GPU, auf der der integrierte Browser oft vor dem ersten Zeichnen abbricht. Wenn du Yardlet auf einem Intel-Mac nutzt, sag uns gern Bescheid, besonders falls sich der integrierte Browser schließt oder leer bleibt: als [Fehlerbericht](https://github.com/zzunkie/yardlet/issues/new?template=bug_report.yml) mit ausgewähltem „Intel“ oder in den [Discussions](https://github.com/zzunkie/yardlet/discussions).
- Auf Intel-Macs spielt der integrierte Browser kein H.264-Video und kein AAC-Audio ab, wie etwa MP4-Videos vieler Websites; WebM-Video (VP9, AV1) funktioniert. Die Intel-Version nutzt den regulären Chromium-Build von CEF ohne diese Codecs; die Apple-Silicon-Version bringt sie mit.
- Konnektoren, Browser-Tools und Sitzungs-Tools erreichen Codex, Claude Code sowie Agents mit ACP (OpenCode, Antigravity CLI, Kimi Code, Grok Build, Hermes, Kiro CLI). Cursor Agent, Pi und Muse Code bieten keine Möglichkeit, einen MCP-Server für eine einzelne Sitzung hinzuzufügen; ihre Aufgaben laufen deshalb ohne diese Tools.
- Geplante Aufgaben laufen nur, solange Yardlet geöffnet ist. Ein verpasster Durchlauf während der Schließzeit wird beim nächsten Öffnen einmalig nachgeholt, solange er höchstens 7 Tage zurückliegt. Eine einmalige Fortsetzung wartet bis zu 24 Stunden nach dem geplanten Zeitpunkt darauf, dass eine beschäftigte Aufgabe frei wird. Wiederkehrende und manuelle Durchläufe überspringen beschäftigte Aufgaben.
- Der integrierte Browser kann keine im iCloud-Schlüsselbund gespeicherten Passkeys verwenden ([docs/BROWSER_HOST.md](../BROWSER_HOST.md)).
- Persönliche Agents haben eigene Einschränkungen ([docs/PERSONAL_AGENTS.md](../PERSONAL_AGENTS.md)).
- Yardlet wird von einer einzigen Person gepflegt, und nur das neueste Release erhält Korrekturen ([SECURITY.md](../../SECURITY.md)).

## Roadmap und Feedback

Woran gerade gearbeitet wird und was als Nächstes ansteht, steht auf der [Roadmap](https://github.com/users/zzunkie/projects/1). Jedes Release bündelt seine Aufgaben in einem [Milestone](https://github.com/zzunkie/yardlet/milestones). Melde Fehler und Ideen in den [Issues](https://github.com/zzunkie/yardlet/issues/new/choose), stelle Fragen in den [Discussions](https://github.com/zzunkie/yardlet/discussions) und lies [CONTRIBUTING.md](../../CONTRIBUTING.md), wenn du einen Pull Request einreichen möchtest.

**Hilfe > Problem melden…** sowie derselbe Eintrag in den Details einer Fehlermeldung öffnen das Fehlerformular im Browser, vorausgefüllt mit den Versionen von Yardlet, macOS und Agent-CLI sowie der Fehlermeldung ohne deinen Benutzerordner, Benutzernamen und E-Mail-Adressen. Es wird nichts gesendet, bis du das Formular auf GitHub abschickst. **Hilfe > Diagnoseprotokolle anzeigen** öffnet Yardlets Protokollordner, damit du selbst wählst, was du anhängen möchtest.

## Lizenz

[MIT](../../LICENSE). Mitgelieferte Drittanbietersoftware und Marken sind in [THIRD_PARTY_NOTICES.md](../../THIRD_PARTY_NOTICES.md) aufgeführt. Produktnamen und Logos der unterstützten Agents gehören ihren jeweiligen Inhabern; Yardlet steht in keiner Verbindung zu ihnen und wird nicht von ihnen unterstützt.

## Entwicklung

Zum Bauen brauchst du Xcode 27.1 oder neuer (Swift 6.4); Xcode 26 kann Yardlet nicht kompilieren.

```bash
swift build --build-system native
./scripts/test-fast.sh
swift run --build-system native NativeHarnessClient
```

Das Standard-Build-System kompiliert auch die Metal-Shader von SwiftTerm und bricht ab, wenn die Metal-Toolchain fehlt; `--build-system native` baut ohne sie. `scripts/test-fast.sh` führt alle Tests außer Render-Tests, QA-Fixtures und Performance-Läufen aus, genau wie die CI bei jedem Pull Request, der mehr als Dokumentation ändert. `scripts/test-fast.sh --excluded` führt nur diese ausgeschlossenen Tests aus, wie die CI jede Nacht auf `main`, und `swift test --build-system native` startet sämtliche Tests. Ein Drop-Test unter den ausgeschlossenen Tests liest Yardlets Aufgabentyp aus, den Launch Services kennt, sobald eine Yardlet-App einmal auf dem Mac geöffnet wurde.

Für ein reguläres registriertes macOS-App-Bundle während der Entwicklung:

```bash
./scripts/build-app.sh
open .build/Yardlet.app
```

Um die installierte App aus Yardlet heraus zu aktualisieren (zum Beispiel aus einer Yardlet-Aufgabe, die an Yardlet selbst arbeitet), baue ein Release-Bundle, stelle es bereit und wähle dann **Yardlet > Update installieren…**. Ein Bundle ohne Sparkle-Feed und -Schlüssel (siehe [Releases](#releases)) zeigt diesen Menüpunkt statt „Nach Updates suchen…“ und sendet keine Update-Anfragen:

```bash
./scripts/build-app.sh release && ./scripts/stage-update.sh
```

Das Staging prüft das Bundle und kopiert es nach `~/Library/Application Support/Yardlet/Updates/Pending`; die installierte App bleibt dabei unberührt. „Update installieren…“ bittet um Bestätigung und beendet Yardlet über den normalen Beenden-Pfad (der vor laufenden Aufgaben warnt). Danach tauscht ein losgelöster Installer das Bundle aus, behält die vorherige Version in `Updates/Previous` und öffnet Yardlet erneut. Aufgaben, Entwürfe und Verlauf liegen außerhalb des Bundles; das Installer-Protokoll liegt unter `Updates/install.log`.

„Update installieren…“ aktualisiert vorwärts oder auf einen anderen Build mit derselben Build-Nummer (`CFBundleVersion`): Ein bereitgestellter Build mit niedrigerer Build-Nummer als die installierte App wird beim Staging, beim Anbieten und erneut vom Installer abgewiesen. Um zu einem früheren Build zurückzukehren, ersetze die App selbst; das vorherige Bundle liegt in `Updates/Previous`. Laufen gerade Aufgaben, bietet „Update installieren…“ zusätzlich **Neu starten, wenn Aufgaben abgeschlossen sind** an: Yardlet wartet, bis seit einigen Sekunden keine Aufgabe und kein Subagent mehr aktiv ist, prüft, ob das bereitgestellte Bundle noch das gewählte ist, und installiert über denselben Beenden-Pfad. Das Yardlet-Menü zeigt den Wartezustand an, und **Update abbrechen** beendet ihn.

Yardlet zeigt einen bereitgestellten Build von sich aus an, ähnlich wie die Claude-App ein heruntergeladenes Update: **Für Update neu starten** erscheint über der Konto-Schaltfläche am unteren Rand der Seitenleiste und als eigene Zeile über „Beenden“ im Menüleisten-Menü; beide öffnen „Update installieren…“. Die Prüfung läuft beim Öffnen des Fensters, beim Aktivieren von Yardlet und einmal pro Minute. Sie prüft nur, ob der bereitgestellte Build von Yardlet stammt, noch nicht installiert ist und nicht älter ist; die Signatur wird bei der Installation geprüft. Ein Build mit Sparkle-Updates sucht nicht danach.

Das Bundle-Skript nutzt die native Build-Engine von SwiftPM, damit das bestehende Ressourcen-Layout erhalten bleibt. Auf Toolchains, die standardmäßig Swift Build verwenden, wähle `swift test --build-system native` für dieselbe Pipeline. Mit `YARDLET_BUILD_SYSTEM` überschreibst du die Engine des Bundle-Skripts.

Für kleinere Änderungen führt `./scripts/test-fast.sh` alle Tests außer fensterlosen Renders, QA-Fixtures und Performance-Läufen aus (rund 3 Minuten nach dem Build; die gesamte Suite dauert seriell rund 15 Minuten). Es startet die XCTest-Tests in Paketen von bis zu 64 Tests, jedes Paket in einem `xctest`-Prozess und vier Prozesse gleichzeitig (`scripts/xctest-batches.py`), während `swift test --parallel` für jeden einzelnen Test einen eigenen Prozess starten würde. Stürzt der Prozess eines Tests ab, schlägt dieser Test fehl, und der Rest seines Pakets läuft in einem neuen Prozess erneut. Führe vor einem Release die gesamte Suite aus.

`scripts/test-fast.sh`, `scripts/build-app.sh`, `scripts/build-cef.sh` und der Performance-Benchmark warten zuerst auf eine Sperre, die sich alle Checkouts auf dem Mac teilen (`~/Library/Caches/yardlet-heavy-build.lock`), damit gleichzeitig gestartete Builds und Testläufe nacheinander statt nebeneinander laufen. Alle außer dem Benchmark laufen dabei mit niedriger Priorität (`scripts/heavy-lock.sh`). Die CI wartet nicht. Um eigene Builds einzureihen, starte sie genauso: `nice -n 10 /usr/bin/lockf -t 21600 ~/Library/Caches/yardlet-heavy-build.lock swift build --build-system native`.

`./scripts/perf-bench/run.sh --build` startet den Performance-Benchmark: feste Szenen der gesamten App (Start, Leerlauf, Streaming, langer Codex-Verlauf, lange Seitenleiste, Browser-Tabs) in einer QA-Kopie außerhalb des Bildschirms sowie die Benchmarks der Test-Suite, verglichen mit dem vorherigen Lauf auf demselben Mac. Siehe [docs/PERFORMANCE_BENCH.md](../PERFORMANCE_BENCH.md).

Die Simulator-QA-Skripte prüfen iOS-Simulatoren und Android-Emulatoren isoliert:

- `./scripts/simulator-qa/run-check.sh` prüft den Simulator-Host (das Hilfsprogramm, das iOS-Simulatoren anzeigt und steuert) gegen einen eigens angelegten Simulator, startet ihn ohne Fenster und löscht ihn danach wieder, auch wenn die Prüfung fehlschlägt. Dafür ist Xcode mit einer iOS-Simulator-Laufzeit nötig; andere Simulatoren bleiben unberührt.
- `./scripts/simulator-qa/run-panel-check.sh` prüft den Simulator-Tab genauso in einer im Hintergrund gestarteten QA-Kopie der App und ruft die Simulator-Tools der Agents über das `yardlet-mcp` dieser Kopie auf ([docs/SIMULATOR.md](../SIMULATOR.md), „Checking it“).
- `./scripts/simulator-qa/run-android-check.sh` und `./scripts/simulator-qa/run-android-panel-check.sh` prüfen den Android-Bildschirm und den Simulator-Tab mit einem Android-Emulator anhand eines AVD, das sie in einem eigenen Ordner anlegen und anschließend löschen (die Panel-Prüfung verbindet ihn zusätzlich per `adb connect`, wie ein Gerät im Netzwerk). Sie brauchen das Android SDK mit einem installierten System-Image und lassen andere Emulatoren, Geräte und den adb-Server unberührt.
- `./scripts/simulator-qa/run-android-install-check.sh` installiert das Android SDK testweise tatsächlich über den Tab in ein temporäres Home-Verzeichnis und entfernt es wieder (rund 2.3 GB).
- `./scripts/simulator-qa/run-android-device-check.sh <serial>` prüft den Tab mit einem echten, wachen und entsperrten Smartphone über USB und öffnet dort lediglich die Einstellungen.

Bundles enthalten den im Fenster integrierten Browser (Chromium Embedded Framework in einem separaten Browser-Host-Prozess). Das Skript nutzt die für die Architektur des Bundles festgelegte CEF-Distribution unter `~/Library/Caches/Yardlet/CEF/`, prüft deren Hash und bricht mit dem Download-Befehl ab, wenn sie fehlt; `YARDLET_DOWNLOAD_CEF=1` lädt sie stattdessen herunter. Ein Debug-Bundle lässt sich mit `YARDLET_WITHOUT_CEF=1` ohne CEF bauen; `swift build`, `swift run` und `swift test` brauchen niemals CEF und weichen auf die WebKit-Vorschau aus. Siehe [docs/BROWSER_HOST.md](../BROWSER_HOST.md).

Bundles bringen außerdem den scrcpy-Server mit, der die Bildschirme von Android-Emulatoren anzeigt: Das Skript lädt das festgelegte Release beim ersten Mal nach `~/Library/Caches/Yardlet/scrcpy/` herunter und prüft bei jedem Build dessen SHA-256 ([docs/SIMULATOR.md](../SIMULATOR.md), „The screen“).

Das Bundle entsteht für die Architektur des jeweiligen Build-Macs. `YARDLET_ARCHS=x86_64` baut es für Intel-Macs samt Intel-CEF-Build. `YARDLET_ARCHS="arm64 x86_64"` baut ein Universal-Bundle, bei dem jede ausführbare Datei mit `lipo` zusammengeführt wird; das ist ein Debug-Bundle mit `YARDLET_WITHOUT_CEF=1`, weil jeder CEF-Build nur eine Architektur enthält. Die CI baut das Release-Bundle beider Architekturen in einem Disk-Image, startet es auf Apple Silicon unter macOS 15 sowie auf Intel unter macOS 15 und macOS 26 und öffnet dort das Browser-Panel mit einem Debug-Bundle derselben Architektur (`.github/workflows/launch.yml`): jede Nacht auf `main`, manuell sowie bei Pushes und Pull Requests, die den Bundle-Bau betreffen. Auf Intel meldet die Browser-Prüfung nur Befunde, weil GitHubs Intel-Macs lediglich eine virtuelle GPU besitzen, auf der Chromium oft nicht zeichnen kann.

Fügt ein neueres SDK eine API hinzu, ohne sie als neuer als macOS 15 zu kennzeichnen, wird sie stark gelinkt; auf einer macOS-15-Version ohne diese API bricht die App dann schon vor `main` ab. `./scripts/check-macos-symbols.sh <app> <SDK>` prüft die macOS-Importe eines Bundles gegen ein älteres SDK; die CI prüft gegen das macOS-15.0-SDK von Xcode 16.0, da ihre macOS-15-Images die jeweils neueste 15.x-Version ausführen.

### App für das iPhone

Die iPhone-App liegt unter `Apps/iOS`, einem Xcode-Projekt, das dasselbe `YardletRemote`-Paket-Target baut wie der Fernzugriff auf dem Mac. Wie du sie mit oder ohne Mac baust und ausführst, steht in [Apps/iOS/README.md](../../Apps/iOS/README.md).

### Screenshots und Demovideos

Debug-Builds enthalten eine Showcase-Szene für öffentliche Screenshots und Videos: erfundene Projekte, Personen und Konten auf Englisch, mit Codex-, Claude-Code- und OpenCode-Aufgaben sowie einem Pull Request mit bestandenen Checks (`--ui-fixture=showcase`). Mit `--ui-fixture-playback` läuft eine Runde für Aufnahmen in Dauerschleife: Neben einer laufenden Claude-Code-Aufgabe startet eine Codex-Aufgabe auf dem Konto mit freiem Kontingent. `scripts/showcase/capture.sh <folder>` nimmt Standbilder und Schleifenvideos im hellen und dunklen Modus aus einer QA-Kopie von `.build/Yardlet.app` mit eigener Bundle-ID und temporärem Home-Verzeichnis auf und legt diese Kopie anschließend in den Papierkorb. Dafür müssen der Bildschirm entsperrt und die Berechtigung zur Bildschirmaufnahme erteilt sein; Szenen und Dateinamen stehen im Dateikopf des Skripts.

### Signierung und Notarisierung

Der macOS-Build löst SQLite über das SDK auf und linkt `/usr/lib/libsqlite3.dylib`, sodass die Developer-ID-Bibliotheksvalidierung unabhängig von lokalen Homebrew-Paketen bleibt.

`build-app.sh` signiert wie bisher standardmäßig ad hoc. Um mit einer Identität aus dem Schlüsselbund zu signieren (Hardened Runtime, Entitlements jedes Teils aus `Packaging/Entitlements`, von innen nach außen über `scripts/sign-app.sh`) und anschließend zu notarisieren:

```bash
YARDLET_SIGNING_IDENTITY="Developer ID Application: <name> (<team>)" ./scripts/build-app.sh release
./scripts/notarize.sh --dry-run   # local checks only; nothing is sent
./scripts/notarize.sh             # submit, wait, staple: the app, then .build/Yardlet-<version>.dmg
```

- Hinterlege die Notarisierungs-Zugangsdaten einmal pro Mac im Terminal; `notarytool` fragt nach einem anwendungsspezifischen Passwort (appleid.apple.com > Anmeldung und Sicherheit) und speichert es im Anmeldeschlüsselbund. Die Skripte verarbeiten niemals ein Passwort: `xcrun notarytool store-credentials yardlet-notary --apple-id <Apple ID email> --team-id <team>`. Ein anderer Profilname wird über `--keychain-profile <name>` oder `YARDLET_NOTARY_PROFILE` übergeben.
- `notarize.sh` prüft zuerst jede Mach-O-Datei auf Developer ID, sicheren Zeitstempel, Hardened Runtime, fehlendes `get-task-allow` sowie darauf, dass das Profil existiert. Es reicht die App als ZIP ein und heftet das Notarisierungsticket an (Stapling), legt die so versehene App neben einen Link zu `/Applications` in ein Disk-Image (`--output <file.dmg>`), signiert das Image mit dem Zertifikat der App, reicht es ein, heftet das Ticket an und prüft beides mit `spctl`.
- Entitlements: Renderer- und GPU-Hilfsprozesse erhalten `cs.allow-jit` (wie bei Chrome); der Browser-Host Bluetooth und USB für Passkeys; die App Bluetooth für den gestarteten Host sowie Apple Events, Mikrofon, Kamera, Kalender und Kontakte für Programme im Terminal, die macOS Yardlet zuordnet; Yardlet Agents dieselben Datenschutz-Entitlements für die gestarteten Agents. Jedes Entitlement hat einen passenden Nutzungshinweis in seiner `Info.plist`.
- Yardlet Agents (`Contents/Helpers/Yardlet Agents.app`) ist mit `<app identifier>.agents` als Kennung signiert. Es empfängt jedes Programm samt Argumenten, Umgebung und Ordner über einen lokalen Socket von dem Yardlet, das es gestartet hat. Yardlet übergibt diese Daten nur an einen Prozess, der den eigenen Code des Hilfsprogramms gemäß dessen Designated Requirement ausführt; ist es von einem Team signiert, akzeptiert das Hilfsprogramm sie nur von der App mit dieser Kennung vom selben Team. Jeder Agent startet so, unabhängig von seiner eigenen Signatur, und das Hilfsprogramm führt kein Programm aus, das auf seiner eigenen Befehlszeile genannt wird. Ein Build ohne das Hilfsprogramm startet Agents als direkte Kindprozesse von Yardlet.
- Der Deckel-Hilfsprozess hinter Einstellungen › Allgemein › „Aufgaben bei geschlossenem Deckel weiterlaufen lassen“ (`Contents/Helpers/yardlet-lid-helper` mit seiner launchd-Property-List in `Contents/Library/LaunchDaemons`) ist mit seinem Label `<app identifier>.lid-helper` als Kennung signiert. App und Hilfsprozess akzeptieren einander nur, wenn beide vom selben Team signiert sind. Die Startbeschränkung (`SpawnConstraint`) der Property-List, deren Team `sign-app.sh` einträgt, verhindert, dass launchd eine andere ausführbare Datei als root startet. Ein ad hoc signierter Build hat kein Team, enthält keine Property-List und bietet den Hilfsprozess nicht an.
- Der Simulator-Host (`Contents/Helpers/Yardlet Simulator Host.app`) besitzt keine Entitlements und die App kein `disable-library-validation`: Er lädt zur Laufzeit Apples signierte Frameworks SimulatorKit und CoreSimulator aus Xcode. Yardlet startet ihn im Datenschutzsystem von macOS als eigenständig verantwortlich, sodass er keine der Yardlet erteilten Berechtigungen übernimmt. Liegt das Hilfsprogramm innerhalb von Schreibtisch, Dokumente oder Downloads (etwa bei einem Entwicklungs-Build dort), startet es aus einer Kopie im temporären Ordner, damit macOS keinen Ordnerzugriff abfragt. Es ruft niemals `AXIsProcessTrusted` auf, was es unter Datenschutz & Sicherheit in den Bedienungshilfen auflisten würde. Beim Start schränkt `sandbox-exec` es per Sandbox (`SimulatorHostSandbox`) ein: Es liest nur sein eigenes Bundle, Xcode, CoreSimulator und die Simulator-Laufzeiten, schreibt nur in den Metal-Shader-Cache, erreicht über Apples Basisprofil hinaus nur Yardlets Surface-Port und hat keinen Netzwerkzugriff.
- Eine Developer-ID-Identität signiert mit sicherem Zeitstempel (Apples Zeitstempelserver); andere Identitäten wie Apple Development für lokale Prüfungen signieren ohne Zeitstempel, sofern nicht `YARDLET_SIGNING_TIMESTAMP=1` gesetzt ist. Nur ein Developer-ID-Build lässt sich notarisieren.
- `YARDLET_PROVISIONING_PROFILE=<path>` bettet ein Developer-ID-Profil samt den darin gewährten Entitlements in den Browser-Host (`Yardlet Browser Host.app/Contents/embedded.provisionprofile`) ein. Das Profil muss für die App ID `<team>.com.zzunkie.yardlet.browser-host` ausgestellt sein; die App selbst braucht keines. Touch-ID-Passkeys bleiben beim Standard-CEF-Build aus, weil dessen Schlüsselbundgruppe keine Team-ID enthält; `YARDLET_PATCH_CEF_WEBAUTHN_GROUP=1` trägt die des Signatur-Teams ein (docs/BROWSER_HOST.md §7). Releases enthalten beides: `release.sh` setzt das Profil voraus.
- Ein Developer-ID-Build speichert den Cookie-Schlüssel des Browsers im Anmeldeschlüsselbund statt im Mock-Schlüsselbund. Websites im integrierten Browser verlangen nach dem Wechsel deshalb einmalig eine neue Anmeldung.
- Sobald die installierte App mit einer Developer ID signiert ist, akzeptieren `stage-update.sh` und „Update installieren…“ nur noch Builds, die deren Designated Requirement erfüllen (gleiche Kennung, gleiches Team). Baue Updates mit derselben Identität.
- `sign-app.sh` signiert das Sparkle-Framework von innen nach außen mit derselben Identität, Hardened Runtime und Zeitstempel (XPC-Dienste, `Autoupdate`, `Updater.app`, dann das Framework), wie von Sparkle für Developer ID dokumentiert; die Notarisierungsprüfung deckt sie wie jede andere Mach-O-Datei ab.

### Releases

`scripts/release.sh` bereitet ein Release vor, ohne etwas zu veröffentlichen:

```bash
YARDLET_SIGNING_IDENTITY="Developer ID Application: <name> (<team>)" ./scripts/release.sh \
  --appcast <yardlet-site checkout>/appcast.xml \
  --appcast-x86_64 <yardlet-site checkout>/appcast-x86_64.xml --notes notes.md
```

Es erstellt das Release zweimal, für Apple Silicon und für Intel-Macs. In jedem Durchlauf baut es das Release-Bundle dieser Architektur mit dem passenden CEF-Build, dem zugehörigen Sparkle-Feed (`YARDLET_SPARKLE_FEED_URL`, standardmäßig `https://yardlet.app/appcast.xml` sowie derselben Adresse mit `-x86_64` vor `.xml` für Intel) und dem öffentlichen Schlüssel. Danach notarisiert es App und Disk-Image mit `notarize.sh` (`Yardlet-<version>.dmg` sowie `Yardlet-<version>-x86_64.dmg` für Intel) und führt Sparkles `generate_appcast` aus, das das Image mit dem EdDSA-Schlüssel signiert und den Appcast dieser Architektur mit dem Download unter dem GitHub-Release `v<version>` schreibt.

Anschließend prüft es, ob jede ausführbare Datei in jedem Image zur jeweiligen Architektur gehört, ob der Browser-Host das Profil und die Schlüsselbundgruppen für Touch ID enthält und ob der in der App eingebaute Schlüssel die Signatur akzeptiert. Zum Schluss gibt es die Veröffentlichungsschritte aus: das GitHub-Release mit beiden Images als Entwurf, den Workflow „Check a release's disk images“ (`.github/workflows/release-check.yml`), in dem macOS 15 und 26 die Images des Entwurfs öffnen und App samt Browser-Host starten, das Veröffentlichen des Entwurfs nach bestandener Prüfung, beide Appcasts auf der Website sowie die beiden Hashes des Homebrew-Casks. Alles landet in `.build/release-<version>/arm64/` und `.build/release-<version>/x86_64/`.

- Erhöhe zuerst `CFBundleShortVersionString` und `CFBundleVersion` in `Packaging/Info.plist` und committe die Änderung: Sparkle sortiert Updates nach `CFBundleVersion`.
- Führe zuerst den Performance-Benchmark auf diesem Commit aus; kein Budget darf fehlschlagen ([docs/PERFORMANCE_BENCH.md](../PERFORMANCE_BENCH.md), „Before a release“).
- EdDSA-Schlüssel, einmal pro Maintainer: `.build/artifacts/sparkle/Sparkle/bin/generate_keys --account yardlet` legt den privaten Schlüssel im Anmeldeschlüsselbund an und gibt den öffentlichen Schlüssel aus, den `release.sh` mit `generate_keys --account yardlet -p` wieder ausliest (alternativ `YARDLET_SPARKLE_PUBLIC_KEY` setzen; ein anderer Kontoname kommt in `YARDLET_SPARKLE_ACCOUNT`). Exportiere eine Kopie mit `generate_keys --account yardlet -x <file>` und bewahre sie offline auf, niemals im Repository. Ohne diesen Schlüssel nehmen installierte Kopien ein Update nur über Sparkles Schlüsselrotation an: ein neuer Schlüssel mit derselben Developer ID.
- `build-app.sh` schreibt `SUFeedURL` und `SUPublicEDKey` nur dann, wenn sowohl `YARDLET_SPARKLE_FEED_URL` als auch `YARDLET_SPARKLE_PUBLIC_KEY` gesetzt sind; QA-Kopien aus `prepare-qa.sh` lassen sie weg.
- `--skip-notarize` probiert die Schritte lokal mit einem Image aus, das nicht veröffentlicht werden darf; `--ed-key-file <file>` signiert mit einer Schlüsseldatei statt dem Schlüsselbund.

Registriere für die Touch-ID-QA die explizite App ID `com.zzunkie.yardlet.browser-host` im Signatur-Team und erstelle das zugehörige **Developer-ID**-Provisioning-Profil mit dem vorhandenen Developer-ID-Application-Zertifikat. Speichere das heruntergeladene Profil außerhalb des Checkouts, etwa unter `~/Library/Developer/Yardlet/`, und committe es niemals. Team und `com.apple.application-identifier` müssen zur Signatur-Identität und zum Host passen, das Ablaufdatum muss in der Zukunft liegen und `ProvisionsAllDevices` muss `true` sein. Das Profil muss die Schlüsselbundgruppen gewähren, die der gepatchte CEF-Build nutzt (`<team>.com.zzunkie.webauthn` und `…webauthn-uvk`, meist über `<team>.*`). Das aktuelle Developer-Portal hat kein eigenes Kontrollkästchen für Keychain Sharing; prüfe das erzeugte Profil, statt unbeteiligte Capabilities zu aktivieren. Siehe Apples [Dokumentation zu Keychain Sharing](https://developer.apple.com/documentation/xcode/configuring-keychain-sharing).

Baue in einem separaten Worktree und bereite danach eine QA-Kopie mit denselben Signatur-Variablen vor:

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

Wenn ein Profil angegeben ist, behält `prepare-qa.sh` die ursprüngliche App ID des Browser-Hosts bei, damit das Profil gültig bleibt; die äußere App und die übrigen Hilfsprogramme verwenden weiterhin QA-Kennungen. Starte über `qa-launch.sh` mit einem separaten QA-Home-Verzeichnis und der Konversations-Fixture. Der Cookie-Schlüsselbund bleibt gemockt, aber die Touch-ID-QA nutzt die echten Schlüsselbund-Zugriffsgruppen und verlangt eine Authentifizierung vor dem Gerät. Bestätige auf einer öffentlichen Testseite wie `webauthn.io` sowohl die Registrierung als auch die Authentifizierung mit dem Plattform-Authentifikator. Eine gültige Signatur oder ein verfügbarer Authentifikator allein beweist noch nicht, dass beide Vorgänge funktionieren. iCloud-Schlüsselbund-Passkeys werden dadurch nicht aktiviert (docs/BROWSER_HOST.md §7).

Laufzeitpfade werden pro Sitzung gewählt, und der lokale Index wird wiederhergestellt, ohne eines der beiden Harnesses vorab zu starten.

Yardlet-eigene Aufgaben-Metadaten, Entwürfe und Lese-Caches liegen unter `~/.yardlet`. Neue Aufgaben nutzen den ursprünglichen Sitzungsspeicher jedes Harnesses. Codex läuft gegen das native `CODEX_HOME` (üblicherweise `~/.codex`), sodass sich dieselbe Anbieter-Sitzungs-ID in Yardlet oder im ursprünglichen Codex-Client fortsetzen lässt. Das Account Center verwendet dasselbe Verzeichnis; Yardlet kopiert weder Zugangsdaten noch Einstellungen oder Sitzungsverlauf in ein anderes Verzeichnis.

Zuvor angelegte isolierte Codex-Aufgaben behalten ihren gespeicherten Scope und werden weiterhin unter `~/.yardlet/harnesses/codex/home` fortgesetzt und geforkt. Sie werden nicht verschoben oder stillschweigend an eine andere Sitzung gebunden. Importe nativer Verläufe behalten ihre ursprünglichen IDs; Yardlets Seitenleisten-Index und der lokale UI-Zustand bleiben vom Anbieterspeicher getrennt. Siehe [nativer Sitzungsspeicher](../NATIVE_SESSION_STORAGE.md) dazu, was jede Aufgabe speichert und was Yardlet liest.

Zusätzliche Anbieterkonten registrierst du unter Einstellungen › Harness Accounts. Wähle für eine neue Aufgabe ein Konto nach verfügbarem Kontingent aus; gespeicherte Aufgaben behalten ihre gewählte CLI-Umgebung bei. Siehe [Anbieterverbindungen](../PROVIDER_CONNECTIONS.md) zu den unterstützten Grenzen.

Claude nutzt die eigene Authentifizierung der gewählten offiziellen CLI. Meldet `claude auth status` `loggedIn: false`, führe `claude auth login` aus; der Client importiert weder Zugangsdaten von Claude Desktop noch Anbieter-Tokens. Wenn keine explizite Claude-Laufzeit gespeichert wurde, bevorzugt der Client die neueste ausführbare CLI im Bundle von Claude Desktop gegenüber einer älteren Binary im `PATH`; der genaue Pfad bleibt im Dialog für neue Sitzungen sichtbar und auswählbar.
