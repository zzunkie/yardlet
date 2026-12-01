# Yardlet

[![CI](https://github.com/zzunkie/yardlet/actions/workflows/ci.yml/badge.svg?branch=main)](https://github.com/zzunkie/yardlet/actions/workflows/ci.yml)
[![Release](https://img.shields.io/github/v/release/zzunkie/yardlet?label=release)](https://github.com/zzunkie/yardlet/releases/latest)
[![License: MIT](https://img.shields.io/github/license/zzunkie/yardlet)](../../LICENSE)
[![macOS 15+](https://img.shields.io/badge/macOS-15%2B-000000?logo=apple&logoColor=white)](#configuration-requise)

[English](../../README.md) | [한국어](README.ko.md) | [日本語](README.ja.md) | [简体中文](README.zh-CN.md) | [繁體中文](README.zh-TW.md) | [Español](README.es.md) | [Deutsch](README.de.md) | Français | [Português](README.pt-BR.md)

> *En cas de décalage ou de mise à jour récente, le [README en anglais](../../README.md) reste la référence principale.*

Un environnement de développement agentique (ADE) et multiplexeur d’agents de code léger, non intrusif et polyvalent. Yardlet est une application macOS native qui exécute les véritables CLI d’agents que vous utilisez déjà — Codex, Claude Code, OpenCode, Antigravity CLI et d’autres — côte à côte dans une même fenêtre de projets et de tâches, chacun avec la boucle d’agent, la session connectée et l’historique qu’il possède déjà.
Par défaut, il n’ajoute aucune couche d’agent propre : aucun hook, aucun wrapper autour des commandes des agents, et rien d’écrit dans leurs fichiers de configuration. Les rares options qui vont plus loin restent désactivées tant que vous ne les activez pas (voir [Désactivé par défaut](#désactivé-par-défaut)).

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="../images/main-dark.png">
  <img alt="Une tâche Codex dans Yardlet : la conversation, accompagnée des modifications, des vérifications de pull request, de la progression et des réglages sur le côté" src="../images/main-light.png">
</picture>

Yardlet est écrit en Swift et SwiftUI ; ce n’est pas une vue web. Il consomme 53 MiB de mémoire au repos après un premier lancement et 214 MiB avec dix tâches diffusées simultanément, sans compter les CLI propres aux agents (Yardlet 0.11.10 sur un MacBook Pro M1 Pro sous macOS 15.6, novembre 2026). Il ne remplace pas les agents et ne sert pas de proxy à leurs comptes : il lance la CLI que vous utilisez déjà, avec le compte auquel vous êtes déjà connecté.

La plupart d’entre nous finiront par avoir leur propre établi d’agents. Yardlet a commencé ainsi, conçu pour travailler chaque jour avec plusieurs agents et plusieurs comptes, et il est partagé avec quiconque n’a pas encore le sien.

## Ce que fait Yardlet

- **Une seule fenêtre pour chaque agent.** Codex, Claude Code, OpenCode, Cursor Agent, Antigravity CLI, Kimi Code, Grok Build, Kiro CLI, Pi et d’autres partagent la même barre latérale, la même vue de conversation, le même éditeur de messages et les mêmes cartes d’approbation. Les commandes restent au même endroit ; les choix et les valeurs proviennent de chaque agent.
- **Les sessions restent là où l’agent les enregistre.** Codex utilise votre `CODEX_HOME` habituel et Claude Code son propre stockage, de sorte qu’une session démarrée dans Yardlet se poursuit dans l’application ou la CLI d’origine, et inversement. Yardlet ne conserve que son propre index, ses brouillons et son état de lecture.
- **Arrêtez quand vous voulez.** Par défaut, Yardlet n’écrit rien dans la configuration propre aux agents ; il leur transmet ses outils uniquement lorsqu’il les lance. Quittez-le ou supprimez-le, et chaque agent, sa connexion et ses sessions restent intacts, prêts dans l’application ou la CLI d’origine (voir [Désinstallation](#désinstallation)).
- **Plusieurs comptes.** Enregistrez plus d’un compte par fournisseur et démarrez une tâche sur celui qui dispose encore de quota ; Yardlet affiche les limites de session et hebdomadaires de chaque compte, ainsi que les jetons enregistrés dans les transcriptions locales des agents sur votre Mac, par jour, modèle, projet et tâche (voir [Consommation de jetons](../TOKEN_USAGE.md)).
- **Relire le travail.** Diffs du dernier tour, restauration et bifurcation de fichiers, onglet de pull request avec vérifications via votre propre `gh`, terminal intégré et panneau de fichiers à côté de la conversation.
  Les aperçus de fichiers locaux prennent en charge les images (y compris animées), les PDF, ainsi que les vidéos et fichiers audio supportés par macOS.
  Les vidéos et fichiers audio démarrent en pause et s’arrêtent lorsque vous quittez l’aperçu ; les vidéos s’adaptent au panneau sans agrandissement.
- **Connecteurs pour tous les agents.** Gmail, Google Calendar et Google Drive via le serveur MCP intégré de Yardlet sur votre Mac, GitHub, Slack et des dizaines de services MCP distants accessibles en une seule connexion. Un connecteur configuré une fois est proposé aux agents que vous lancez et peut être désactivé par tâche.
- **Navigateur intégré.** Un panneau Chromium que les agents peuvent piloter à l’aide d’outils de navigation pendant que vous observez.
- **Simulateurs iOS, émulateurs Android et appareils Android.** Un onglet Simulateur dans le panneau latéral affiche en direct un simulateur de votre propre Xcode, un émulateur de votre propre Android SDK ou un téléphone joignable par `adb`, et reçoit vos clics, gestes trackpad et saisies clavier sans ouvrir Simulator.app ni fenêtre d’émulateur (voir [Simulateurs](../SIMULATOR.md)).
- **Agents personnels.** Discutez avec vos agents personnels ChatGPT (dots) existants aux côtés de vos tâches de code, avec brouillons enregistrés et aperçus natifs de fichiers. Le compte reste rattaché à son runtime Codex ; aucun navigateur n’a besoin de rester ouvert (voir [Agents personnels](../PERSONAL_AGENTS.md) pour les limites actuelles).
- **Tâches planifiées** qui s’exécutent tant que Yardlet est ouvert, et outils de session permettant à une tâche d’en lire, contacter ou démarrer une autre.
- **Tâches d’un autre Mac.** Associez une seule fois Yardlet sur un autre Mac via un lien depuis Réglages › Distant, puis suivez et pilotez les tâches de ce Mac dans leur propre fenêtre (Fichier › Se connecter à un Mac…), sur le même réseau, via Tailscale ou par le relais chiffré de bout en bout. Les connexions et les sessions restent sur le Mac qui les exécute.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="../images/review-dark.png">
  <img alt="Relecture des modifications d’une tâche : le diff d’un fichier s’ouvre dans un panneau à côté de la conversation" src="../images/review-light.png">
</picture>

## Désactivé par défaut

Ces options vont au-delà de ce que Yardlet laisse habituellement intact ; chacune reste donc désactivée tant que vous ne l’activez pas, et la désactiver annule son effet.

- **Envoi immédiat dans les tâches Antigravity (expérimental)** (Réglages > Général) : un message envoyé pendant qu’une tâche Antigravity travaille lui parvient à son étape suivante. Tant que l’option est active, Yardlet ajoute un dossier de plugin sous `~/.gemini/config/plugins/` que `agy` lit dans chaque conversation, y compris hors de Yardlet ; désactiver l’option supprime ce dossier, ce que la simple suppression de Yardlet ne fait pas.
- **Maintenir les tâches actives capot fermé** (Réglages > Général) : enregistre un utilitaire exécuté en tant que root qui maintient le Mac éveillé lorsque le capot est fermé pendant l’exécution des tâches (voir [Autorisations](#autorisations)). Désactivez cette option avant de supprimer Yardlet, car macOS conserve l’élément d’arrière-plan d’une application même après sa suppression.

## Configuration requise

- macOS 15 ou version ultérieure, sur Apple silicon ou Intel. La version Intel est récente et présente ses propres limites (voir [Limites connues](#limites-connues)).
- Au moins une CLI d’agent installée et connectée, par exemple `codex` ou `claude`. Yardlet utilise la connexion propre à la CLI et ne la copie jamais depuis d’autres applications.

## Installation

Téléchargez l’image disque notariée pour
[Apple silicon (M1 ou ultérieur)](https://dl.yardlet.app/readme/arm64) ou pour un
[Mac Intel](https://dl.yardlet.app/readme/x86_64) (les versions précédentes et les sommes de contrôle se trouvent dans
[Releases](https://github.com/zzunkie/yardlet/releases)). Ouvrez-la et glissez Yardlet dans Applications. Vous pouvez aussi l’installer avec [Homebrew](https://github.com/zzunkie/homebrew-tap), qui choisit automatiquement la version adaptée à votre Mac :

```sh
brew install --cask zzunkie/tap/yardlet
```

Dans les deux cas, Yardlet se met ensuite à jour tout seul (voir [Mises à jour](#mises-à-jour)).

La branche `main` peut être en avance sur la dernière version publiée ; une fonctionnalité décrite dans ce dépôt peut donc ne pas encore figurer dans l’application que vous avez installée. **Yardlet > À propos de Yardlet** affiche la version installée, et [Releases](https://github.com/zzunkie/yardlet/releases) détaille le contenu de chaque version.

Pour compiler depuis les sources, voir [Développement](#développement).

### Mises à jour

Yardlet se met à jour avec [Sparkle](https://sparkle-project.org). Une fois par jour, il consulte `https://yardlet.app/appcast.xml` (`appcast-x86_64.xml` sur la version Intel, qui met à jour vers la version Intel) ; une version plus récente est téléchargée en arrière-plan puis installée à la fermeture de Yardlet. **Yardlet > Rechercher des mises à jour…** vérifie immédiatement et propose **Installer et relancer**. Si des tâches sont en cours, Yardlet attend qu’elles se terminent avant de quitter pour mettre à jour ; pendant ce temps, le menu Yardlet affiche **En attente de mise à jour**, et **Annuler la mise à jour** reporte l’installation à la prochaine fermeture.
Désactivez **Réglages > Général > Rechercher automatiquement les mises à jour** pour que Yardlet ne demande rien tant que vous ne lancez pas la vérification vous-même.

Une mise à jour ne s’installe que si elle est signée avec la clé de publication intégrée à Yardlet et avec le même Developer ID, et le téléchargement est vérifié à l’aide de cette clé avant d’être ouvert. Sparkle conserve ses réglages dans les préférences propres à Yardlet (clés commençant par `SU`) et télécharge les archives sous `~/Library/Caches/com.zzunkie.yardlet/org.sparkle-project.Sparkle/`. Il n’installe aucun élément d’ouverture, agent de lancement ni utilitaire système : son installateur ne s’exécute que le temps d’appliquer une mise à jour.

### Désinstallation

Quittez Yardlet et placez-le dans la Corbeille, ou exécutez `brew uninstall --cask zzunkie/tap/yardlet`. Vos agents, leurs connexions et leurs sessions ne changent pas. Si **Réglages > Général > Maintenir les tâches actives capot fermé** est activé, désactivez-le d’abord : macOS conserve l’élément d’arrière-plan d’une application après sa suppression. Il n’aura alors plus rien à exécuter, et vous pouvez aussi désactiver Yardlet dans **Réglages Système > Général > Ouverture et extensions**. Désactivez également **Envoi immédiat dans les tâches Antigravity (expérimental)** s’il est actif, ce qui supprime son dossier de plugin dans `~/.gemini/config/plugins/`.
Les mots de passe enregistrés dans Yardlet peuvent être sauvegardés au préalable via **Exporter** dans **Réglages > Mots de passe** : soit une sauvegarde chiffrée réimportable par Yardlet, soit un fichier CSV destiné à un autre gestionnaire de mots de passe (les clés d’accès ne sont pas exportées). Pour supprimer également les données propres à Yardlet :

- `~/.yardlet` (liste des tâches, brouillons, état de lecture) et `~/Library/Application Support/Yardlet` (profils du navigateur, mises à jour en attente). `brew uninstall --zap --cask zzunkie/tap/yardlet` supprime ces dossiers ainsi que les caches et préférences de Yardlet.
- `~/Library/Logs/Yardlet`, qui contient le journal de blocages décrit dans la section Confidentialité.
- `Yardlet Agents` dans votre dossier de cache utilisateur (`open "$(getconf DARWIN_USER_CACHE_DIR)"`), la copie de l’utilitaire sous lequel les agents s’exécutent.
- Dans Trousseau d’accès, les éléments dont le nom commence par `Yardlet` (connexions aux connecteurs, contrôle à distance par téléphone, coffre de mots de passe), ainsi que `Chromium Safe Storage` si vous n’utilisez pas Chromium lui-même.
- Les entrées de Yardlet dans **Réglages Système > Confidentialité et sécurité**.

## Confidentialité

Yardlet ne contient aucune télémétrie : l’application ne collecte ni n’envoie de données d’utilisation, et aucun serveur ne reçoit votre travail.
Les métadonnées des tâches, les brouillons et les caches de lecture résident sous `~/.yardlet` ; les sessions d’agent restent dans le stockage propre à chaque agent. Si vous associez un téléphone ou un autre Mac pour le contrôle à distance hors de votre réseau local, ses messages chiffrés de bout en bout transitent par le relais de Yardlet sur `relay.yardlet.app`, qui ne peut pas les lire et n’en stocke aucun ([relay/README.md](../../relay/README.md)). Le Mac joint également ce même relais via `yardlet-relay-pages.pages.dev`, souvent plus proche, et conserve celui qui répond en premier. Les identifiants des connecteurs sont conservés dans le Trousseau macOS, et les appels des connecteurs partent directement de votre Mac vers le service concerné. Ce qu’un agent lit via un connecteur est envoyé au fournisseur de cet agent sous le compte que vous avez chez lui. La vérification quotidienne des mises à jour demande l’appcast à `yardlet.app` en indiquant uniquement les versions de Yardlet et de Sparkle dans l’agent utilisateur, sans envoyer de profil système ; les mises à jour sont téléchargées depuis GitHub Releases. De leur côté, les serveurs de Yardlet comptent anonymement ce qui leur parvient de toute façon : connexions et notifications push du relais, connexions distantes et Macs enregistrés, vérifications de mises à jour par version de Yardlet et par architecture, et téléchargements via `dl.yardlet.app` par lien et architecture. Ces compteurs ne contiennent aucune adresse IP, aucun appareil, compte, salon ni message ([relay/README.md](../../relay/README.md#what-is-counted)). Les retours que vous rédigez et envoyez depuis l’application parviennent en privé par e-mail à l’équipe Yardlet, accompagnés des informations affichées dans la fenêtre (version de l’application et écran actuel, et pour un signalement de problème la version de macOS, l’agent et le code d’erreur) ainsi que l’adresse de réponse si vous en indiquez une ; le relais transmet le message sans conserver de copie ni d’adresse IP ([relay/README.md](../../relay/README.md#feedback)). Lorsque le thread principal de Yardlet reste occupé plus de 250 ms, il consigne l’horodatage et la pile d’appels (noms de fonctions uniquement) dans `~/Library/Logs/Yardlet/hangs.log`, les entrées plus anciennes étant déplacées dans `hangs.1.log` à `hangs.4.log`, pour environ 20 MB au total, sans aucun envoi externe ; `defaults write com.zzunkie.yardlet Yardlet.debug.hangLog -bool NO` désactive cette journalisation dès le lancement suivant. Voir la [politique de confidentialité](https://yardlet.app/privacy.html).

## Autorisations

Yardlet n’est pas exécuté en bac à sable. Les agents qu’il lance s’exécutent sous votre compte utilisateur, comme dans un terminal, avec leurs propres règles d’approbation et de confinement. Yardlet n’utilise les accès ci-dessous que pour la fonctionnalité indiquée, et macOS vous demande votre accord la première fois :

- **Caméra et micro :** un site que vous autorisez dans le navigateur intégré, ou un programme exécuté dans le terminal.
- **Bluetooth et USB :** les clés d’accès depuis votre téléphone ou tablette, ainsi que les clés de sécurité, dans le navigateur intégré.
- **Automatisation (Apple Events) :** un programme du terminal qui demande à contrôler une autre application.
- **Calendriers, Rappels et Contacts :** les connecteurs Apple Calendar, Rappels et Contacts, une fois activés.
- **Réseau local :** la découverte de ce Mac par votre téléphone sur le même Wi-Fi, lorsque le contrôle à distance mobile est activé.

Les agents demandent leurs accès en tant que **Yardlet Agents**. Les agents lancés par Yardlet — dont Claude Code — ainsi que les serveurs MCP locaux démarrés pour eux n’héritent pas des autorisations accordées à Yardlet : ils se présentent sous le nom Yardlet Agents, qui dispose des mêmes types d’accès que ceux listés ci-dessus pour les commandes. macOS sollicite votre autorisation la première fois qu’un agent en a besoin, par exemple pour accéder à un dossier de projet sur votre Bureau, affiche Yardlet Agents séparément de Yardlet dans **Réglages Système > Confidentialité et sécurité**, et conserve vos choix lorsqu’une CLI d’agent se met à jour. Les programmes que vous lancez dans le terminal demandent leurs accès en tant que Yardlet, comme ils le feraient dans Terminal.

Quatre utilitaires inclus dans le paquet applicatif travaillent en dehors du processus principal :

- **L’hôte navigateur** exécute le navigateur Chromium intégré (CEF) dans ses propres processus, avec ses profils sous `~/Library/Application Support/Yardlet`.
- **`yardlet-mcp`** est un petit serveur MCP stdio que Yardlet ajoute à chaque session d’agent qu’il démarre, via l’option par session de cet agent, jamais dans ses fichiers de configuration. Il relaie vers l’instance active de Yardlet, sur un socket local, les appels de l’agent aux outils de navigation, aux connecteurs et aux outils de session.
- **Yardlet Agents** lance les agents (voir ci-dessus). Il s’exécute depuis une copie placée dans votre dossier de cache utilisateur, dont il vérifie la signature, et n’exécute que ce que l’instance de Yardlet qui l’a lancé lui demande.
- **L’utilitaire de capot** ne tourne que lorsque **Réglages > Général > Maintenir les tâches actives capot fermé** est activé, ce qui n’est pas le cas par défaut. Il s’agit d’un démon launchd exécuté en tant que root, car le réglage système empêchant la mise en veille capot fermé l’exige. Il active ce réglage uniquement pendant l’exécution des tâches et le rétablit dès qu’elles se terminent, lorsque Yardlet quitte ou plante, et à chaque démarrage du Mac. Désactiver l’option désinscrit l’utilitaire.

## Limites connues

- La version Intel est nouvelle. Elle a été testée sur un seul Mac Intel, un Mac mini 2018 équipé d’un processeur graphique Intel UHD Graphics 630 sous macOS 15.8, où elle démarre, diffuse une tâche et affiche le navigateur intégré ; les autres GPU Intel (Iris, AMD Radeon) ainsi que macOS 26 sur Intel n’ont pas été testés. L’intégration continue la lance chaque nuit sur Intel macOS 15 et 26 ainsi qu’à chaque changement touchant la construction du paquet, mais ces machines ne disposent que d’un GPU virtuel sur lequel le navigateur intégré s’arrête souvent avant l’affichage. Si vous utilisez Yardlet sur un Mac Intel, merci de nous dire comment cela se passe, en particulier si le navigateur intégré se ferme ou reste blanc : ouvrez un [rapport de bug](https://github.com/zzunkie/yardlet/issues/new?template=bug_report.yml) en choisissant « Intel », ou laissez un message dans [Discussions](https://github.com/zzunkie/yardlet/discussions).
- Sur les Mac Intel, le navigateur intégré ne lit pas la vidéo H.264 ni l’audio AAC, utilisés notamment par les vidéos MP4 de nombreux sites ; la vidéo WebM (VP9, AV1) fonctionne. La version Intel utilise la compilation Chromium standard de CEF, qui n’inclut pas ces codecs ; la version Apple silicon les inclut.
- Les connecteurs, les outils de navigation et les outils de session fonctionnent avec Codex, Claude Code et les agents qui utilisent ACP (OpenCode, Antigravity CLI, Kimi Code, Grok Build, Hermes, Kiro CLI). Cursor Agent, Pi et Muse Code ne permettent pas d’ajouter un serveur MCP à une seule session ; leurs tâches s’exécutent donc sans eux.
- Les tâches planifiées ne s’exécutent que lorsque Yardlet est ouvert. Une exécution manquée pendant qu’il était fermé se lance une fois à la réouverture, dans une limite de 7 jours. Une poursuite ponctuelle attend jusqu’à 24 heures après l’horaire prévu qu’une tâche occupée se libère. Les exécutions récurrentes et manuelles ignorent les tâches occupées.
- Le navigateur intégré ne peut pas utiliser les clés d’accès enregistrées dans iCloud Keychain ([docs/BROWSER_HOST.md](../BROWSER_HOST.md)).
- Les agents personnels comportent leurs propres limites ([docs/PERSONAL_AGENTS.md](../PERSONAL_AGENTS.md)).
- Yardlet est maintenu par une seule personne, et seule la dernière version publiée reçoit des correctifs ([SECURITY.md](../../SECURITY.md)).

## Feuille de route et retours

Les travaux en cours et à venir figurent sur la [feuille de route](https://github.com/users/zzunkie/projects/1), et chaque version regroupe ses éléments dans un [jalon](https://github.com/zzunkie/yardlet/milestones).
Signalez les bugs et proposez vos idées dans les [issues](https://github.com/zzunkie/yardlet/issues/new/choose), posez vos questions dans [Discussions](https://github.com/zzunkie/yardlet/discussions), et consultez [CONTRIBUTING.md](../../CONTRIBUTING.md) pour soumettre une pull request. **Aide > Signaler un problème…**, ainsi que l’action équivalente dans les détails d’une erreur, ouvre le formulaire de rapport de bug dans votre navigateur en préremplissant les versions de Yardlet, de macOS et de la CLI d’agent, ainsi que le message d’erreur expurgé de votre dossier personnel, de votre nom d’utilisateur et des adresses e-mail. Rien n’est envoyé tant que vous ne soumettez pas le formulaire sur GitHub. **Aide > Afficher les journaux de diagnostic** ouvre les dossiers de journaux de Yardlet pour que vous puissiez choisir ce que vous souhaitez joindre.

## Licence

[MIT](../../LICENSE). Les logiciels tiers et marques inclus sont recensés dans [THIRD_PARTY_NOTICES.md](../../THIRD_PARTY_NOTICES.md). Les noms de produits et logos des agents pris en charge appartiennent à leurs propriétaires respectifs ; Yardlet n’est ni affilié à eux ni approuvé par eux.

## Développement

La compilation requiert Xcode 27.1 ou version ultérieure (Swift 6.4) ; Xcode 26 ne peut pas compiler Yardlet.

```bash
swift build --build-system native
./scripts/test-fast.sh
swift run --build-system native NativeHarnessClient
```

Le système de compilation par défaut compile aussi les shaders Metal de SwiftTerm et s’arrête si la chaîne d’outils Metal n’est pas installée ; `--build-system native` compile sans elle. `scripts/test-fast.sh` exécute tous les tests sauf les rendus, les fixtures QA et les bancs de performance, comme le fait la CI pour chaque pull request qui modifie autre chose que la documentation ;
`scripts/test-fast.sh --excluded` n’exécute que ceux-là, comme le fait la CI chaque nuit sur `main`, et `swift test --build-system native` les exécute tous. Un test de glisser-déposer parmi les tests exclus lit le type de tâche de Yardlet, que Launch Services connaît dès qu’une application Yardlet a été ouverte sur le Mac.

Pour obtenir un paquet applicatif macOS normal et enregistré pendant le développement :

```bash
./scripts/build-app.sh
open .build/Yardlet.app
```

Pour mettre à jour l’application installée depuis l’intérieur de Yardlet (par exemple depuis une tâche Yardlet travaillant sur Yardlet lui-même), compilez un paquet release et préparez-le, puis choisissez **Yardlet > Installer la mise à jour…**. Un paquet compilé sans flux ni clé Sparkle (voir [Publication des versions](#publication-des-versions)) affiche cette commande à la place de Rechercher des mises à jour… et n’effectue aucune requête de mise à jour :

```bash
./scripts/build-app.sh release && ./scripts/stage-update.sh
```

La mise en attente vérifie le paquet et le copie dans `~/Library/Application Support/Yardlet/Updates/Pending` ; elle ne touche jamais à l’application installée. Installer la mise à jour… demande confirmation, ferme Yardlet via la procédure normale de fermeture (qui avertit si des tâches tournent), puis un installateur détaché remplace le paquet une fois l’application quittée, conserve la version précédente dans `Updates/Previous` et rouvre Yardlet. Les tâches, brouillons et historiques résident en dehors du paquet. Le journal de l’installateur se trouve dans `Updates/install.log`. Installer la mise à jour… n’accepte qu’une montée de version ou une autre compilation portant le même numéro de build (`CFBundleVersion`) : une version en attente dont le numéro est inférieur à celui de l’application installée est refusée à la mise en attente, au moment de la proposition, puis de nouveau par l’installateur. Pour revenir à une version antérieure, remplacez l’application manuellement ; le paquet précédent se trouve dans `Updates/Previous`. Lorsque des tâches sont en cours, Installer la mise à jour… propose aussi **Redémarrer à la fin des tâches** : Yardlet attend qu’aucune tâche ni sous-agent n’ait tourné pendant quelques secondes, vérifie que la version en attente est toujours celle choisie, puis l’installe via la même fermeture ; le menu Yardlet indique l’attente et **Annuler la mise à jour** y met fin.

Yardlet signale automatiquement une version en attente sans que vous ayez à le demander, comme l’application Claude indique une mise à jour téléchargée : **Redémarrer pour mettre à jour** au-dessus du bouton de compte au bas de la barre latérale, et la même ligne au-dessus de Quitter dans le menu de la barre des menus, les deux ouvrant Installer la mise à jour…. Il vérifie à l’ouverture de la fenêtre, lorsque Yardlet revient au premier plan et une fois par minute, en contrôlant uniquement que la version en attente appartient bien à Yardlet, qu’elle diffère de celle installée et qu’elle n’est pas antérieure ; la signature est vérifiée au moment de l’installation. Une compilation qui se met à jour avec Sparkle n’effectue pas cette vérification.

Le script d’empaquetage utilise le moteur de build natif de SwiftPM afin de préserver la structure attendue des ressources. Sur les chaînes d’outils qui utilisent Swift Build par défaut, employez `swift test --build-system native` pour suivre le même pipeline. Définissez `YARDLET_BUILD_SYSTEM` pour remplacer le moteur utilisé par le script d’empaquetage.

Pour des modifications modestes, `./scripts/test-fast.sh` exécute tous les tests hormis les rendus sans fenêtre, les fixtures QA et les bancs de performance (environ 3 minutes après la compilation ; la suite complète demande environ 15 minutes en séquentiel). Il exécute les tests XCTest par lots de 64 au maximum, chaque lot dans un processus xctest et quatre processus en parallèle (`scripts/xctest-batches.py`), là où `swift test --parallel` lancerait un processus par test. Un test dont le processus plante échoue, et le reste de son lot est relancé dans un nouveau processus. Exécutez la suite complète avant une publication.

`scripts/test-fast.sh`, `scripts/build-app.sh`, `scripts/build-cef.sh` et le banc de performance attendent d’abord un verrou partagé par tous les checkouts du Mac, `~/Library/Caches/yardlet-heavy-build.lock`, afin que les compilations et exécutions de tests lancées simultanément passent à tour de rôle plutôt que côte à côte ; tous sauf le banc de performance s’exécutent à basse priorité tant qu’ils détiennent ce verrou (`scripts/heavy-lock.sh`). La CI n’attend pas ce verrou. Pour vous insérer dans la file avec vos propres compilations, lancez-les de la même manière :
`nice -n 10 /usr/bin/lockf -t 21600 ~/Library/Caches/yardlet-heavy-build.lock swift build --build-system native`.

`./scripts/perf-bench/run.sh --build` lance le banc de performance : des scènes fixes de l’application entière (lancement, repos, diffusion en continu, long historique Codex, longue barre latérale, onglets du navigateur) dans une copie QA hors écran, ainsi que les benchmarks de la suite de tests, comparés à l’exécution précédente sur le même Mac. Voir [docs/PERFORMANCE_BENCH.md](../PERFORMANCE_BENCH.md).

`./scripts/simulator-qa/run-check.sh` vérifie l’hôte simulateur (l’utilitaire qui affiche et pilote les simulateurs iOS) à l’aide d’un simulateur créé pour l’occasion, démarré sans fenêtre puis supprimé ensuite, y compris si la vérification échoue. Il nécessite Xcode avec un runtime de simulateur iOS et laisse les autres simulateurs intacts.
`./scripts/simulator-qa/run-panel-check.sh` vérifie l’onglet Simulateur de la même façon dans une copie QA de l’application lancée en arrière-plan, et appelle les outils de simulateur des agents via le `yardlet-mcp` de cette copie ([docs/SIMULATOR.md](../SIMULATOR.md), « Checking it »).
`./scripts/simulator-qa/run-android-check.sh` et `./scripts/simulator-qa/run-android-panel-check.sh` vérifient l’écran Android et l’onglet Simulateur avec un émulateur Android, à l’aide d’un AVD créé dans un dossier dédié puis supprimé ensuite (la vérification du panneau le connecte aussi via `adb connect`, comme un appareil sur le réseau) ; ils nécessitent le Android SDK avec une image système installée et ne touchent ni aux autres émulateurs, ni aux autres appareils, ni au serveur adb.
`./scripts/simulator-qa/run-android-install-check.sh` installe réellement le Android SDK via l’onglet dans un répertoire temporaire puis le supprime (environ 2.3 GB), et `./scripts/simulator-qa/run-android-device-check.sh <serial>` vérifie l’onglet avec un vrai téléphone connecté en USB, éveillé et déverrouillé, en y ouvrant uniquement les Réglages.

Les paquets incluent le navigateur intégré (Chromium Embedded Framework dans un processus hôte navigateur distinct). Le script utilise la distribution CEF épinglée pour l’architecture du paquet dans `~/Library/Caches/Yardlet/CEF/`, vérifie son empreinte et s’arrête en affichant la commande de téléchargement si elle manque ; `YARDLET_DOWNLOAD_CEF=1` la télécharge automatiquement. Un paquet debug peut être compilé sans lui avec `YARDLET_WITHOUT_CEF=1` ; `swift build`, `swift run` et `swift test` n’ont jamais besoin de CEF et basculent sur l’aperçu WebKit. Voir [docs/BROWSER_HOST.md](../BROWSER_HOST.md).

Les paquets embarquent aussi le serveur scrcpy qui affiche l’écran des émulateurs Android : le script télécharge la version épinglée dans `~/Library/Caches/Yardlet/scrcpy/` lors du premier build et vérifie son SHA-256 à chaque compilation ([docs/SIMULATOR.md](../SIMULATOR.md), « The screen »).

Le paquet est compilé pour l’architecture du Mac qui le construit. `YARDLET_ARCHS=x86_64` le compile pour les Mac Intel, avec la distribution CEF Intel. `YARDLET_ARCHS="arm64 x86_64"` compile un paquet universel dont chaque exécutable est assemblé avec `lipo` ; il s’agit d’un paquet debug compilé avec `YARDLET_WITHOUT_CEF=1`, car chaque distribution CEF ne cible qu’une seule architecture. La CI compile le paquet release de chaque architecture dans une image disque, le démarre sur macOS 15 sur Apple silicon et sur Intel ainsi que sur macOS 26 sur Intel, puis y ouvre le panneau navigateur avec un paquet debug de la même architecture (`.github/workflows/launch.yml`) : chaque nuit sur `main`, sur déclenchement manuel, et sur les pushs et pull requests qui modifient la construction du paquet. Sur Intel, la vérification du navigateur est uniquement informative : les Mac Intel de GitHub disposent d’un GPU virtuel sur lequel Chromium ne parvient souvent pas à démarrer le rendu.

Une API ajoutée par un SDK plus récent sans être marquée comme postérieure à macOS 15 crée un lien fort, et l’application s’arrête avant `main` sur une version de macOS 15 qui ne la possède pas. `./scripts/check-macos-symbols.sh <app> <SDK>` vérifie les imports macOS d’un paquet par rapport à un SDK plus ancien ; la CI les vérifie contre le macOS 15.0 SDK de Xcode 16.0, car ses images macOS 15 exécutent la dernière 15.x.

### Application mobile

L’application iPhone se trouve dans `Apps/iOS`, un projet Xcode qui compile la même cible de paquet `YardletRemote` que le module distant du Mac. Les instructions pour la compiler et l’exécuter, avec ou sans Mac, se trouvent dans [Apps/iOS/README.md](../../Apps/iOS/README.md).

### Captures et vidéos de démonstration

Les compilations debug embarquent une scène de démonstration destinée aux captures et vidéos publiques : projets, personnes et comptes fictifs, en anglais, avec des tâches Codex, Claude Code et OpenCode ainsi qu’une pull request dont les vérifications ont réussi (`--ui-fixture=showcase`). Avec `--ui-fixture-playback`, elle rejoue une séquence en boucle pour l’enregistrement : à côté d’une tâche Claude Code en cours, une tâche Codex est lancée sur le compte qui dispose encore de marge. `scripts/showcase/capture.sh <folder>` capture les images fixes et les vidéos en boucle en modes clair et sombre depuis une copie QA de `.build/Yardlet.app` dotée de son propre identifiant de paquet et d’un répertoire personnel temporaire, puis place cette copie dans la Corbeille. L’écran doit être déverrouillé et l’autorisation Enregistrement de l’écran accordée ; voir l’en-tête du script pour les scènes et noms de fichiers.

### Signature et notarisation

La compilation macOS résout SQLite via le SDK et se lie à `/usr/lib/libsqlite3.dylib`, ce qui maintient la validation de bibliothèques Developer ID indépendante des paquets Homebrew locaux.

`build-app.sh` signe en ad-hoc par défaut, comme auparavant. Pour signer avec une identité du trousseau (runtime renforcé, droits de chaque composant issus de `Packaging/Entitlements`, de l’intérieur vers l’extérieur via `scripts/sign-app.sh`), puis notarier :

```bash
YARDLET_SIGNING_IDENTITY="Developer ID Application: <name> (<team>)" ./scripts/build-app.sh release
./scripts/notarize.sh --dry-run   # vérifications locales uniquement ; rien n'est envoyé
./scripts/notarize.sh             # soumission, attente, agrafage : l'application, puis .build/Yardlet-<version>.dmg
```

- Une fois par Mac, enregistrez les identifiants de notarisation dans Terminal ; `notarytool` demande un mot de passe spécifique à l’application (appleid.apple.com > Connexion et sécurité) et le stocke dans le trousseau de session. Les scripts ne manipulent jamais de mot de passe :
  `xcrun notarytool store-credentials yardlet-notary --apple-id <Apple ID email> --team-id <team>`.
  Un autre nom de profil se précise avec `--keychain-profile <name>` ou `YARDLET_NOTARY_PROFILE`.
- `notarize.sh` vérifie d’abord sur chaque binaire Mach-O la signature Developer ID, l’horodatage sécurisé, le runtime renforcé et l’absence de `get-task-allow`, ainsi que l’existence du profil. Il soumet l’application sous forme d’archive zip et y agrafe le ticket, place l’application agrafée à côté d’un lien vers `/Applications` dans une image disque (`--output <file.dmg>`), signe l’image avec le certificat de l’application, la soumet et l’agrafe, puis exécute `spctl` sur les deux.
- Droits (entitlements) : `cs.allow-jit` pour les processus Renderer et GPU (comme ceux de Chrome) ; Bluetooth et USB sur l’hôte navigateur pour les clés d’accès ; Bluetooth sur l’application pour l’hôte qu’elle lance, ainsi qu’Apple Events, micro, caméra, calendriers et contacts pour les programmes exécutés dans le terminal, que macOS attribue à Yardlet ; et ces mêmes droits de confidentialité sur Yardlet Agents pour les agents qu’il démarre. Chacun possède sa chaîne d’explication dans son `Info.plist`.
- Yardlet Agents (`Contents/Helpers/Yardlet Agents.app`) est signé avec l’identifiant `<app identifier>.agents`. Il reçoit chaque programme, accompagné de ses arguments, de son environnement et de son répertoire, depuis l’instance de Yardlet qui l’a lancé, via un socket local. Yardlet ne les transmet qu’à un processus exécutant le code propre à l’utilitaire, selon son exigence désignée ; lorsqu’il est signé par une équipe, l’utilitaire ne les accepte que de l’application portant cet identifiant et signée par la même équipe. Tous les agents démarrent ainsi, quelle que soit leur propre signature, et l’utilitaire n’exécute aucun programme passé sur sa propre ligne de commande. Une compilation sans cet utilitaire démarre les agents comme processus enfants directs de Yardlet.
- L’utilitaire de capot derrière Réglages › Général › « Maintenir les tâches actives capot fermé » (`Contents/Helpers/yardlet-lid-helper`, avec son fichier de propriétés launchd dans `Contents/Library/LaunchDaemons`) est signé avec son étiquette, `<app identifier>.lid-helper`, comme identifiant. L’application et l’utilitaire ne s’acceptent mutuellement que s’ils sont signés par la même équipe, et la contrainte de lancement du fichier de propriétés (`SpawnConstraint`), dont `sign-app.sh` renseigne l’équipe, empêche launchd de démarrer tout autre exécutable en tant que root. Une compilation signée en ad-hoc n’a pas d’équipe ; elle n’embarque donc aucun fichier de propriétés et ne propose pas l’utilitaire.
- L’hôte simulateur (`Contents/Helpers/Yardlet Simulator Host.app`) ne possède aucun droit particulier et l’application n’utilise pas `disable-library-validation` : il charge à l’exécution SimulatorKit et CoreSimulator de Xcode, qui sont signés par Apple. Yardlet le démarre comme responsable de lui-même dans le système de confidentialité de macOS, si bien qu’il ne détient aucune des autorisations accordées à Yardlet ; un utilitaire situé dans Bureau, Documents ou Téléchargements (cas d’un build de développement dans ces dossiers) démarre depuis une copie placée dans le dossier temporaire afin que macOS ne demande aucun accès à ces dossiers. L’utilitaire n’appelle jamais `AXIsProcessTrusted`, ce qui l’inscrirait dans Accessibilité sous Confidentialité et sécurité. Il tourne dans un bac à sable appliqué par `sandbox-exec` au démarrage (`SimulatorHostSandbox`) : il ne lit que son propre paquet, Xcode, CoreSimulator et les runtimes de simulateur, n’écrit que dans le cache de shaders Metal, ne contacte que le port de surface de Yardlet au-delà du profil de base d’Apple, et n’a aucun accès réseau.
- Une identité Developer ID signe avec un horodatage sécurisé (serveur d’horodatage d’Apple) ; les autres identités, comme Apple Development pour des vérifications locales, signent sans horodatage sauf si `YARDLET_SIGNING_TIMESTAMP=1`. Seule une compilation Developer ID peut être notariée.
- `YARDLET_PROVISIONING_PROFILE=<path>` intègre un profil Developer ID dans l’hôte navigateur (`Yardlet Browser Host.app/Contents/embedded.provisionprofile`) avec les droits qu’il accorde. Le profil doit correspondre à l’App ID `<team>.com.zzunkie.yardlet.browser-host` ; l’application elle-même n’en a pas besoin. Les clés d’accès Touch ID restent inactives avec la compilation CEF standard, dont le groupe de trousseau ne comporte pas d’identifiant d’équipe ; `YARDLET_PATCH_CEF_WEBAUTHN_GROUP=1` lui attribue celui de l’équipe de signature (docs/BROWSER_HOST.md §7). Les publications embarquent les deux : `release.sh` exige le profil.
- Une compilation Developer ID conserve la clé de chiffrement des cookies du navigateur dans le trousseau de session plutôt que dans le trousseau simulé ; les sites ouverts dans le navigateur intégré demandent donc une nouvelle connexion une fois après le passage à cette signature.
- Une fois l’application installée signée avec Developer ID, `stage-update.sh` et Installer la mise à jour… n’acceptent qu’une compilation satisfaisant son exigence désignée (même identifiant, même équipe). Compilez les mises à jour avec la même identité.
- `sign-app.sh` signe le framework Sparkle de l’intérieur vers l’extérieur avec la même identité, le runtime renforcé et l’horodatage (ses services XPC, `Autoupdate`, `Updater.app`, puis le framework), conformément à la documentation Sparkle pour Developer ID ; la vérification de notarisation les couvre comme tout autre Mach-O.

### Publication des versions

`scripts/release.sh` prépare une version et ne publie rien :

```bash
YARDLET_SIGNING_IDENTITY="Developer ID Application: <name> (<team>)" ./scripts/release.sh \
  --appcast <yardlet-site checkout>/appcast.xml \
  --appcast-x86_64 <yardlet-site checkout>/appcast-x86_64.xml --notes notes.md
```

Il produit la version deux fois, pour Apple silicon et pour les Mac Intel. À chaque passe, il compile le paquet release de cette architecture avec sa distribution CEF, le flux Sparkle correspondant (`YARDLET_SPARKLE_FEED_URL`, par défaut `https://yardlet.app/appcast.xml`, et la même adresse avec `-x86_64` avant `.xml` pour Intel) ainsi que la clé publique, notarie l’application et son image disque avec `notarize.sh` (`Yardlet-<version>.dmg`, et `Yardlet-<version>-x86_64.dmg` pour Intel), puis exécute `generate_appcast` de Sparkle, qui signe l’image avec la clé EdDSA et écrit l’appcast de cette architecture en pointant vers le téléchargement sous la release GitHub `v<version>`. Il vérifie que chaque exécutable de chaque image correspond bien à son architecture, que l’hôte navigateur contient le profil et les groupes de trousseau Touch ID, et que la clé intégrée à l’application valide bien la signature, puis affiche les étapes de publication : le brouillon de release GitHub avec les deux images ; le workflow « Check a release's disk images » (`.github/workflows/release-check.yml`), dans lequel macOS 15 et 26 ouvrent les images du brouillon et démarrent l’application et son hôte navigateur ; la publication du brouillon une fois ce contrôle réussi ; les deux appcasts sur le site ; et les deux empreintes du cask Homebrew. Tout est écrit dans `.build/release-<version>/arm64/` et `.build/release-<version>/x86_64/`.

- Augmentez `CFBundleShortVersionString` et `CFBundleVersion` dans `Packaging/Info.plist` et faites un commit au préalable : Sparkle ordonne les mises à jour selon `CFBundleVersion`.
- Lancez d’abord le banc de performance sur ce commit ; aucun budget ne doit échouer ([docs/PERFORMANCE_BENCH.md](../PERFORMANCE_BENCH.md), « Before a release »).
- Pour la clé EdDSA, une fois par mainteneur : `.build/artifacts/sparkle/Sparkle/bin/generate_keys --account yardlet` crée la clé privée dans le trousseau de session et affiche la clé publique, que `release.sh` relit avec `generate_keys --account yardlet -p` (ou définissez `YARDLET_SPARKLE_PUBLIC_KEY` ; un autre nom de compte se définit via `YARDLET_SPARKLE_ACCOUNT`). Exportez-en une copie avec `generate_keys --account yardlet -x <file>` et conservez-la hors ligne, jamais dans le dépôt. Sans cette clé, les copies installées ne peuvent recevoir une mise à jour que via la rotation de clé Sparkle : une nouvelle clé et le même Developer ID.
- `build-app.sh` n’écrit `SUFeedURL` et `SUPublicEDKey` que lorsque `YARDLET_SPARKLE_FEED_URL` et `YARDLET_SPARKLE_PUBLIC_KEY` sont toutes deux définies ; les copies QA créées par `prepare-qa.sh` les retirent.
- `--skip-notarize` permet de tester les étapes en local avec une image qui ne doit pas être publiée, et `--ed-key-file <file>` signe avec un fichier de clé plutôt qu’avec le trousseau.

Pour la QA Touch ID, enregistrez l’App ID explicite `com.zzunkie.yardlet.browser-host` sous l’équipe de signature et créez son profil de provisionnement **Developer ID** à l’aide du certificat Developer ID Application existant. Stockez le profil téléchargé hors du checkout, par exemple sous `~/Library/Developer/Yardlet/` ; ne le committez jamais. Son équipe et son `com.apple.application-identifier` doivent correspondre à l’identité de signature et à l’hôte, sa date d’expiration doit être future et `ProvisionsAllDevices` doit valoir true. Le profil doit accorder les groupes de trousseau utilisés par la compilation CEF patchée (`<team>.com.zzunkie.webauthn` et `…webauthn-uvk`, généralement via `<team>.*`). Le portail Developer actuel ne propose pas de case Keychain Sharing distincte ; vérifiez le profil généré au lieu d’activer des capacités sans rapport. Voir la [documentation Apple sur le partage de trousseau](https://developer.apple.com/documentation/xcode/configuring-keychain-sharing).

Compilez dans un worktree distinct, puis préparez une copie QA avec les mêmes variables de signature :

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

Lorsqu’un profil est fourni, `prepare-qa.sh` conserve l’App ID d’origine de l’hôte navigateur afin que le profil reste valide ; l’application externe et les autres utilitaires emploient tout de même des identifiants QA. Lancez l’application via `qa-launch.sh` avec un dossier personnel QA distinct et la fixture de conversation. Le trousseau de cookies reste simulé, mais la QA Touch ID utilise les vrais groupes d’accès du trousseau et demande une authentification à la personne. Sur un site de test public tel que `webauthn.io`, vérifiez à la fois l’enregistrement et l’authentification avec l’authentificateur de la plateforme. Une signature valide ou la simple disponibilité d’un authentificateur ne prouve pas que l’une ou l’autre cérémonie a réussi.
Cela n’active pas les clés d’accès iCloud Keychain (docs/BROWSER_HOST.md §7).

Les chemins de runtime sont sélectionnés par session et l’index local est restauré sans démarrer d’office aucun des deux harnais.

Les métadonnées de tâches, brouillons et caches de lecture propres à Yardlet résident sous `~/.yardlet`.
Les nouvelles tâches utilisent le stockage de sessions d’origine de chaque harnais. Codex s’exécute avec le `CODEX_HOME` natif (normalement `~/.codex`), de sorte que le même identifiant de session fournisseur puisse être repris depuis Yardlet ou le client Codex d’origine. L’Account Center utilise ce même répertoire ; Yardlet ne copie ni identifiants, ni réglages, ni historique de session dans un autre répertoire.

Les tâches Codex isolées créées précédemment conservent leur portée enregistrée et continuent d’être reprises et bifurquées sous `~/.yardlet/harnesses/codex/home`. Elles ne sont ni déplacées ni rattachées silencieusement à une autre session. Les imports d’historique natif conservent leurs identifiants d’origine ; l’index de la barre latérale de Yardlet et l’état local de l’interface restent séparés du stockage du fournisseur.
Voir [stockage natif des sessions](../NATIVE_SESSION_STORAGE.md) pour savoir ce que chaque tâche enregistre et ce que Yardlet lit.

Des comptes fournisseur supplémentaires peuvent être enregistrés dans Réglages › Harness Accounts.
Choisissez un compte pour une nouvelle tâche selon son quota disponible ; les tâches enregistrées conservent l’environnement CLI sélectionné.
Voir [connexions aux fournisseurs](../PROVIDER_CONNECTIONS.md) pour les limites prises en charge.

Claude utilise l’authentification propre à la CLI officielle sélectionnée. Si `claude auth status` indique `loggedIn: false`, exécutez `claude auth login` ; le client n’importe ni les identifiants de Claude Desktop ni les jetons de fournisseur. Lorsqu’aucun runtime Claude explicite n’a été enregistré, le client privilégie la CLI exécutable la plus récente fournie avec Claude Desktop avant un binaire PATH plus ancien ; le chemin exact reste visible et sélectionnable dans la feuille de nouvelle session.
