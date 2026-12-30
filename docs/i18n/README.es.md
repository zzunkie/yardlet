# Yardlet

[![CI](https://github.com/zzunkie/yardlet/actions/workflows/ci.yml/badge.svg?branch=main)](https://github.com/zzunkie/yardlet/actions/workflows/ci.yml)
[![Release](https://img.shields.io/github/v/release/zzunkie/yardlet?label=release)](https://github.com/zzunkie/yardlet/releases/latest)
[![License: MIT](https://img.shields.io/github/license/zzunkie/yardlet)](../../LICENSE)
[![macOS 15+](https://img.shields.io/badge/macOS-15%2B-000000?logo=apple&logoColor=white)](#requisitos)

[English](../../README.md) | [한국어](README.ko.md) | [日本語](README.ja.md) | [简体中文](README.zh-CN.md) | [繁體中文](README.zh-TW.md) | Español | [Deutsch](README.de.md) | [Français](README.fr.md) | [Português](README.pt-BR.md)

> Esta es una traducción al español. Si algún detalle queda desactualizado, el [README en inglés](../../README.md) es la fuente principal de referencia.

**La app de escritorio más ligera para agentes de código.**
Yardlet es un entorno de desarrollo agéntico (ADE) y multiplexor de agentes nativo para macOS que ejecuta las CLI reales que ya usas (Codex, Claude Code, OpenCode, Antigravity CLI y otros) en paralelo en una sola ventana de proyectos y tareas. Cada agente conserva su bucle, su inicio de sesión y su historial de sesiones, por defecto sin hooks, sin wrappers alrededor de sus comandos y sin escribir nada en su configuración (consulta [Desactivado por defecto](#desactivado-por-defecto)).

```sh
brew install --cask zzunkie/tap/yardlet
```

[Descargar para Mac (Apple Silicon)](https://dl.yardlet.app/readme/arm64) · [Intel (.dmg)](https://dl.yardlet.app/readme/x86_64) · [Sitio web (yardlet.app)](https://yardlet.app/es/) · [Versiones](https://github.com/zzunkie/yardlet/releases/latest)

[![Ver demo de 36 s de Yardlet (con audio)](../images/demo-cover.jpg)](https://yardlet.app/es/?demo=1)

Yardlet está escrito en Swift y SwiftUI; no es una vista web. Consume 53 MiB de memoria en reposo tras el primer arranque y 214 MiB con diez tareas en streaming a la vez, sin contar las CLI de los agentes (Yardlet 0.11.10 en un MacBook Pro con M1 Pro y macOS 15.6, noviembre de 2026). No sustituye a los agentes ni hace de proxy con sus cuentas: inicia la CLI que ya usas, con la cuenta en la que ya iniciaste sesión.

La mayoría acabaremos montando nuestro propio banco de trabajo para agentes. Yardlet empezó así, pensado para trabajar a diario con varios agentes y cuentas, y se comparte para cualquiera que aún no tenga uno.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="../images/main-dark.png">
  <img alt="Una tarea de Codex en Yardlet: la conversación, con los cambios, las comprobaciones del pull request, el progreso y los ajustes al lado" src="../images/main-light.png">
</picture>

## Qué hace

- **Una ventana para cada agente.** Codex, Claude Code, OpenCode, Cursor Agent, Antigravity CLI, Kimi Code, Grok Build, Kiro CLI, Pi y otros comparten la misma barra lateral, vista de conversación, editor de mensajes y tarjetas de aprobación. Los controles siguen en el mismo sitio; las opciones y los valores vienen de cada agente.
- **Las sesiones se quedan donde las guarda el agente.** Codex se ejecuta sobre tu `CODEX_HOME` habitual y Claude Code sobre su propio almacenamiento, así que una sesión iniciada en Yardlet se puede reanudar en la app o CLI original, y viceversa. Yardlet solo conserva su propio índice, borradores y estado de lectura.
- **Déjalo cuando quieras.** Por defecto, Yardlet no escribe nada en la configuración de los agentes; les entrega sus herramientas al iniciarlos. Ciérralo o elimínalo y cada agente, su inicio de sesión y sus sesiones seguirán intactos, listos en la app o CLI original (consulta [Desinstalación](#desinstalación)).
- **Varias cuentas.** Registra más de una cuenta por proveedor e inicia una tarea en la que todavía tenga cuota disponible. Yardlet muestra los límites de sesión y semanales de cada cuenta, además de los tokens registrados por las transcripciones de cada agente en tu Mac, por día, modelo, proyecto y tarea (consulta [Uso de tokens](../TOKEN_USAGE.md)).
- **Revisa el trabajo.** Diffs del último turno, restauración de archivos y bifurcación, una pestaña de pull request con comprobaciones mediante tu propio `gh`, una terminal y un panel de archivos junto a la conversación. Las vistas previas de archivos locales incluyen imágenes (también animadas), archivos PDF y videos y audio compatibles con macOS. Los videos y el audio empiezan en pausa y se detienen al salir de la vista previa; los videos se ajustan al panel sin ampliarse.
- **Conectores para todos los agentes.** Gmail, Google Calendar y Google Drive a través del servidor MCP integrado de Yardlet en tu Mac, además de GitHub, Slack y decenas de servicios MCP remotos que se conectan con un solo inicio de sesión. Un conector configurado una vez queda disponible para los agentes que ejecutes y puede desactivarse por tarea.
- **Navegador integrado.** Un panel de Chromium que los agentes pueden manejar con herramientas de navegador mientras observas.
- **Simuladores de iOS, emuladores de Android y dispositivos Android.** Una pestaña Simulator en el panel lateral muestra en vivo un simulador de tu propio Xcode, un emulador de tu propio Android SDK o un teléfono al que llegue su `adb`, y recibe tus clics, gestos del trackpad y pulsaciones de teclado sin abrir Simulator.app ni una ventana de emulador (consulta [Simuladores](../SIMULATOR.md)).
- **Agentes personales.** Chatea con tus dots existentes de ChatGPT junto a las tareas de programación, con borradores guardados y vistas previas nativas de archivos. La cuenta sigue en su entorno de ejecución de Codex y no hace falta mantener ningún navegador abierto (consulta [Agentes personales](../PERSONAL_AGENTS.md) para conocer los límites actuales).
- **Tareas programadas** que se ejecutan mientras Yardlet está abierto, y herramientas de sesión que permiten que una tarea lea, envíe mensajes o inicie otra.
- **Tareas de otro Mac.** Vincula Yardlet en otro Mac una sola vez mediante un enlace desde Ajustes › Remoto y, a partir de ahí, sigue y controla las tareas de ese Mac en una ventana propia (Archivo › Conectar a un Mac…), en la misma red, a través de Tailscale o mediante el relé cifrado de extremo a extremo. Los inicios de sesión y las sesiones se quedan en el Mac que los ejecuta.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="../images/review-dark.png">
  <img alt="Revisión de los cambios de una tarea: el diff de un archivo se abre en un panel junto a la conversación" src="../images/review-light.png">
</picture>

## Desactivado por defecto

Estas opciones van más allá de lo que Yardlet normalmente deja intacto, así que están desactivadas hasta que las actives, y desactivarlas revierte el cambio.

- **Enviar ahora en tareas de Antigravity (experimental)** (Ajustes > General): un mensaje enviado mientras una tarea de Antigravity está en curso le llega en su siguiente paso. Mientras está activado, Yardlet añade una carpeta de plugin en `~/.gemini/config/plugins/` que `agy` lee en todas las conversaciones, incluso fuera de Yardlet. Desactivarlo elimina la carpeta, algo que borrar solo Yardlet no hace.
- **Mantener las tareas activas con la tapa cerrada** (Ajustes > General): registra un proceso auxiliar que se ejecuta como root y mantiene el Mac despierto con la tapa cerrada mientras haya tareas trabajando (consulta [Permisos](#permisos)). Desactívalo antes de eliminar Yardlet, porque macOS conserva el elemento en segundo plano de una app incluso después de borrarla.

## Requisitos

- macOS 15 o posterior, en Apple Silicon o Intel. La versión para Intel es reciente y tiene limitaciones propias (consulta [Limitaciones conocidas](#limitaciones-conocidas)).
- Al menos una CLI de agente instalada y con sesión iniciada, por ejemplo `codex` o `claude`. Yardlet usa el inicio de sesión propio de la CLI y nunca lo copia de otras apps.
- Windows (Preview): Windows 11 en un PC x64.
- Host de Linux (Preview): Linux en x86_64 o aarch64 con glibc 2.35 o posterior, libcurl y SQLite. Todavía no tiene app de escritorio: sus tareas se usan desde la app de Mac, la de Windows o la del teléfono.

## Instalación

Descarga la imagen de disco notarizada para [Apple Silicon (M1 o posterior)](https://dl.yardlet.app/readme/arm64) o para un [Mac con Intel](https://dl.yardlet.app/readme/x86_64) (las versiones anteriores y las sumas de verificación están en [Lanzamientos](https://github.com/zzunkie/yardlet/releases)). Ábrela y arrastra Yardlet a Aplicaciones. También puedes instalarlo con [Homebrew](https://github.com/zzunkie/homebrew-tap), que elige la versión correspondiente para tu Mac:

```sh
brew install --cask zzunkie/tap/yardlet
```

De una forma u otra, Yardlet se actualiza automáticamente después (consulta [Actualizaciones](#actualizaciones)).

La rama `main` puede ir por delante del último lanzamiento, así que una función descrita en este repositorio puede no estar todavía en la app que instalaste. **Yardlet > Acerca de Yardlet** muestra la versión instalada, y [Lanzamientos](https://github.com/zzunkie/yardlet/releases) detalla qué incluye cada versión.

Para compilar desde el código fuente, consulta [Desarrollo](#desarrollo).

### Windows (Preview)

Descarga `YardletApp-win-Setup.exe` desde [Releases](https://github.com/zzunkie/yardlet/releases/latest). Instala Yardlet para tu usuario de Windows sin permisos de administrador y lo mantiene actualizado. `YardletApp-win-Portable.zip`, en la misma página, no necesita instalación: extráelo entero en una carpeta tuya y abre ahí `Yardlet.exe`. También se actualiza solo. Qué hace la app de Windows y en qué se diferencia de la de Mac está en [docs/WINDOWS_APP.md](../WINDOWS_APP.md).

### Host de Linux (Preview)

En Linux, Yardlet se ejecuta sin interfaz y todavía no tiene app de escritorio: `yardlet host` ejecuta los CLI de agentes instalados en un servidor, una máquina virtual o un equipo que queda encendido, y tú trabajas con sus tareas desde la app de Mac, la de Windows o la del teléfono. Se instala en tu propia cuenta, sin root:

```sh
curl -fsSL https://github.com/zzunkie/yardlet/releases/latest/download/yardlet-host-install.sh | sh
yardlet host service install
yardlet host pair
```

`yardlet host service install` lo mantiene en marcha como servicio de usuario de systemd, y `yardlet host pair` muestra un código QR y un enlace para emparejar un dispositivo. Cómo actualizarlo, quitarlo y los demás comandos están en [docs/LINUX_HOST.md](../LINUX_HOST.md).

### Actualizaciones

Yardlet se actualiza con [Sparkle](https://sparkle-project.org). Una vez al día consulta `https://yardlet.app/appcast.xml` (`appcast-x86_64.xml` en la versión para Intel, que actualiza a la versión para Intel). Si hay una versión más reciente, la descarga en segundo plano y la instala al cerrar Yardlet. **Yardlet > Buscar actualizaciones…** comprueba al momento y ofrece **Instalar y reiniciar**. Si hay tareas en curso, Yardlet pregunta si esperar a que terminen (Restart When Tasks Finish), instalar y reiniciar ahora (Install and Restart; las tareas que pueden continuar siguen tras el reinicio) o cancelar; mientras tanto, el menú Yardlet muestra **Esperando para actualizar**, y **Cancelar actualización** deja la actualización para el próximo cierre. Si desactivas **Ajustes > General > Buscar actualizaciones automáticamente**, Yardlet no hará ninguna solicitud hasta que lo compruebes tú.

Una actualización solo se instala si está firmada con la clave de lanzamiento integrada en Yardlet y con el mismo Developer ID, y la descarga se verifica contra la clave de lanzamiento antes de abrirse. Sparkle guarda sus ajustes en las preferencias de Yardlet (claves que empiezan por `SU`) y sus descargas en `~/Library/Caches/com.zzunkie.yardlet/org.sparkle-project.Sparkle/`. No instala ningún ítem de inicio de sesión, launch agent ni proceso auxiliar del sistema: su instalador solo se ejecuta mientras aplica una actualización.

### Desinstalación

Cierra Yardlet y muévelo a la Papelera, o ejecuta `brew uninstall --cask zzunkie/tap/yardlet`. Tus agentes, sus inicios de sesión y sus sesiones no cambian.

Si **Ajustes > General > Mantener las tareas activas con la tapa cerrada** está activado, desactívalo primero: macOS conserva el elemento en segundo plano de una app después de eliminarla. Así no queda nada por ejecutar, y también puedes desactivar Yardlet en **Ajustes del Sistema > General > Ítems de inicio de sesión y extensiones**. Desactiva también **Enviar ahora en tareas de Antigravity (experimental)** si está activado, para eliminar su carpeta de plugin de `~/.gemini/config/plugins/`.

Si quieres conservar las contraseñas guardadas en Yardlet, expórtalas antes con **Exportar** en **Ajustes > Contraseñas**: puedes generar una copia de seguridad cifrada que Yardlet puede volver a importar, o un archivo CSV para otro gestor de contraseñas (las passkeys no se exportan). Para eliminar también los datos propios de Yardlet:

- `~/.yardlet` (lista de tareas, borradores, estado de lectura) y `~/Library/Application Support/Yardlet` (perfiles del navegador, actualizaciones preparadas). `brew uninstall --zap --cask zzunkie/tap/yardlet` elimina estas carpetas junto con las cachés y preferencias de Yardlet.
- `~/Library/Logs/Yardlet`, que contiene el registro de bloqueos descrito en Privacidad.
- `Yardlet Agents` en tu carpeta de caché de usuario (`open "$(getconf DARWIN_USER_CACHE_DIR)"`), la copia del proceso auxiliar bajo el cual se ejecutan los agentes.
- En Acceso a Llaveros, los elementos cuyo nombre empieza por `Yardlet` (inicios de sesión de conectores, acceso remoto del teléfono, bóveda de contraseñas), y `Chromium Safe Storage` si no usas Chromium directamente.
- Las entradas de Yardlet en **Ajustes del Sistema > Privacidad y seguridad**.

## Privacidad

Yardlet no incluye analítica: la app no recopila ni envía datos de uso, y ningún servidor recibe tu trabajo. Los metadatos de tareas, borradores y cachés de lectura se guardan en `~/.yardlet`; las sesiones de los agentes se quedan en el almacenamiento propio de cada agente.

Si vinculas un teléfono u otro Mac con el acceso remoto y está fuera de tu red, sus mensajes cifrados de extremo a extremo pasan por el relé de Yardlet en `relay.yardlet.app`, que no puede leerlos ni guarda ninguno ([relay/README.md](../../relay/README.md)). El Mac también intenta alcanzar el mismo relé en `yardlet-relay-pages.pages.dev`, que suele estar más cerca, y se queda con el primero que responda. Los inicios de sesión de los conectores se guardan en el Llavero de macOS, y las llamadas de los conectores salen directamente desde tu Mac hacia el servicio. Lo que un agente lee mediante un conector se envía al proveedor de ese agente bajo tu cuenta con dicho proveedor.

La comprobación diaria de actualizaciones solicita el appcast a `yardlet.app` con las versiones de Yardlet y Sparkle en su user agent y no envía ningún perfil del sistema; las actualizaciones se descargan desde GitHub Releases. Por su parte, los servidores de Yardlet cuentan de forma anónima lo que ya les llega de todos modos: conexiones y envíos por relé, inicios de sesión remotos y Mac registrados, comprobaciones de actualización por versión de Yardlet y arquitectura, y descargas a través de `dl.yardlet.app` por enlace y arquitectura. Estos conteos no almacenan ninguna dirección IP, dispositivo, cuenta, sala ni mensaje ([relay/README.md](../../relay/README.md#what-is-counted)). Los comentarios que escribes y envías desde la app llegan en privado por correo electrónico al equipo de Yardlet, junto con lo que la ventana indica que incluirá (la versión de la app y la pantalla y, en un informe de problema, la versión de macOS, el agente y el código de error) y la dirección de respuesta si proporcionas una; el relé los reenvía, no guarda copia y no almacena ninguna dirección IP ([relay/README.md](../../relay/README.md#feedback)).

Cuando el hilo principal de Yardlet permanece ocupado más de 250 ms, escribe la hora y la pila (solo nombres de funciones) en `~/Library/Logs/Yardlet/hangs.log`, con entradas anteriores en `hangs.1.log` a `hangs.4.log`, limitado a unos 20 MB en total y sin enviarse a ninguna parte. `defaults write com.zzunkie.yardlet Yardlet.debug.hangLog -bool NO` lo desactiva a partir del siguiente inicio. Consulta la [política de privacidad](https://yardlet.app/privacy.html).

## Permisos

Yardlet no se ejecuta en sandbox. Los agentes que inicia se ejecutan con tu usuario, igual que en una terminal, bajo sus propios ajustes de aprobación y sandbox. Yardlet utiliza los permisos siguientes solo para la función indicada, y macOS te pedirá confirmación la primera vez:

- **Cámara y micrófono.** Un sitio que autorices en el navegador integrado o un programa en la terminal.
- **Bluetooth y USB.** Passkeys desde tu teléfono o tableta, y llaves de seguridad, en el navegador integrado.
- **Automatización (Apple Events).** Un programa en la terminal que pida controlar otra aplicación.
- **Calendarios, Recordatorios y Contactos.** Los conectores de Calendario, Recordatorios y Contactos de Apple, cuando los actives.
- **Red local.** Que tu teléfono encuentre este Mac en la misma red Wi-Fi cuando el acceso remoto del teléfono esté activado.

Los agentes solicitan permisos como **Yardlet Agents**. Los agentes que inicia Yardlet (entre ellos Claude Code) y los servidores MCP locales que inicia para ellos no usan los permisos que concediste a Yardlet: los piden como Yardlet Agents, que cuenta con los mismos tipos de acceso enumerados arriba para comandos. macOS pregunta la primera vez que un agente necesita un permiso, como una carpeta de proyecto en el Escritorio, muestra Yardlet Agents separado de Yardlet en **Ajustes del Sistema > Privacidad y seguridad**, y conserva lo que autorizaste cuando la CLI de un agente se actualiza. Los programas que ejecutas en la terminal piden permisos como Yardlet, igual que en Terminal.

Cuatro procesos auxiliares dentro del paquete de la aplicación realizan tareas fuera del proceso principal:

- **El host del navegador** ejecuta el navegador Chromium (CEF) integrado en sus propios procesos, con sus perfiles en `~/Library/Application Support/Yardlet`.
- **`yardlet-mcp`** es un pequeño servidor MCP por stdio que Yardlet añade a cada sesión de agente que inicia, mediante la opción por sesión de ese agente y nunca tocando sus archivos de configuración. Reenvía las llamadas del agente a las herramientas de navegador, conectores y herramientas de sesión al Yardlet en ejecución por un socket local.
- **Yardlet Agents** inicia los agentes (véase más arriba). Se ejecuta desde una copia en tu carpeta de caché de usuario, que verifica contra su propia firma, y solo ejecuta lo que le solicita la instancia de Yardlet que lo inició.
- **El auxiliar de tapa** solo se ejecuta mientras **Ajustes > General > Mantener las tareas activas con la tapa cerrada** está activado (por defecto está desactivado). Es un launch daemon que se ejecuta como root, porque el ajuste del sistema que mantiene despierto un Mac con la tapa cerrada lo exige. Activa ese ajuste solo mientras haya tareas trabajando y lo devuelve a su estado anterior al terminar, cuando Yardlet se cierra o falla, y cada vez que arranca el Mac. Desactivar la opción da de baja el auxiliar.

## Limitaciones conocidas

- La versión para Intel es reciente. Se ha probado en un solo Mac con Intel, un Mac mini de 2018 con Intel UHD Graphics 630 en macOS 15.8, donde arranca, ejecuta una tarea en streaming y dibuja el navegador integrado; otras gráficas Intel (Iris, AMD Radeon) y macOS 26 en Intel aún no se han probado. CI la inicia en macOS 15 y 26 sobre Intel cada noche y cuando un cambio toca cómo se arma el paquete, pero esos Mac solo tienen una GPU virtual en la que el navegador integrado suele detenerse antes de dibujar. Si usas Yardlet en un Mac con Intel, cuéntanos cómo te va, sobre todo si el navegador integrado se cierra o se queda en blanco: abre un [informe de error](https://github.com/zzunkie/yardlet/issues/new?template=bug_report.yml) eligiendo "Intel", o deja una nota en [Discussions](https://github.com/zzunkie/yardlet/discussions).
- En Mac con Intel, el navegador integrado no reproduce video H.264 ni audio AAC, como muchos videos MP4 en sitios web; los videos WebM (VP9, AV1) sí se reproducen. La versión para Intel usa la compilación propia de Chromium de CEF, que omite esos códecs; la versión para Apple Silicon sí los incluye.
- Los conectores, las herramientas de navegador y las herramientas de sesión llegan a Codex, Claude Code y los agentes que usan ACP (OpenCode, Antigravity CLI, Kimi Code, Grok Build, Hermes, Kiro CLI). Cursor Agent, Pi y Muse Code no tienen forma de añadir un servidor MCP a una sola sesión, así que sus tareas se ejecutan sin ellos.
- Las tareas programadas solo se ejecutan mientras Yardlet está abierto. Si se pierde una ejecución mientras estaba cerrado, se ejecuta una vez al volver a abrirlo, dentro de un plazo de 7 días. Una continuación única espera a que una tarea ocupada quede libre, hasta 24 horas después de su hora programada. Las ejecuciones repetitivas y manuales omiten las tareas ocupadas.
- El navegador integrado no puede usar passkeys guardadas en el Llavero de iCloud ([docs/BROWSER_HOST.md](../BROWSER_HOST.md)).
- Los agentes personales tienen limitaciones propias ([docs/PERSONAL_AGENTS.md](../PERSONAL_AGENTS.md)).
- Yardlet lo mantiene una sola persona y solo el último lanzamiento recibe correcciones ([SECURITY.md](../../SECURITY.md)).

## Hoja de ruta y comentarios

Lo que está en marcha y lo que viene después figura en la [hoja de ruta](https://github.com/users/zzunkie/projects/1), y cada lanzamiento agrupa su trabajo en un [hito](https://github.com/zzunkie/yardlet/milestones). Reporta errores e ideas en [issues](https://github.com/zzunkie/yardlet/issues/new/choose), haz preguntas en [Discussions](https://github.com/zzunkie/yardlet/discussions) y consulta [CONTRIBUTING.md](../../CONTRIBUTING.md) para enviar un pull request.

**Ayuda > Informar de un problema…**, y la misma opción en los detalles de un error, abre el formulario de informe de error en tu navegador con las versiones de Yardlet, macOS y la CLI del agente ya rellenadas, junto con el mensaje de error sin tu carpeta personal, nombre de usuario ni direcciones de correo. No se manda nada hasta que envías el formulario en GitHub. **Ayuda > Mostrar registros de diagnóstico** abre las carpetas de registros de Yardlet para que elijas qué adjuntar.

## Licencia

[MIT](../../LICENSE). El software de terceros y las marcas incluidos se enumeran en [THIRD_PARTY_NOTICES.md](../../THIRD_PARTY_NOTICES.md). Los nombres de producto y logotipos de los agentes compatibles pertenecen a sus respectivos propietarios; Yardlet no está afiliado ni respaldado por ellos.

## Desarrollo

Para compilar se necesita Xcode 27.1 o posterior (Swift 6.4); Xcode 26 no puede compilar Yardlet.

```bash
swift build --build-system native
./scripts/test-fast.sh
swift run --build-system native NativeHarnessClient
```

El sistema de compilación predeterminado también compila los shaders de Metal de SwiftTerm y se detiene si el toolchain de Metal no está instalado; `--build-system native` compila sin él. `scripts/test-fast.sh` ejecuta todas las pruebas salvo renderizados, fixtures de QA y pruebas de rendimiento, igual que CI en cada pull request que modifica algo más que documentación; `scripts/test-fast.sh --excluded` ejecuta solo esas, como hace CI cada noche en `main`, y `swift test --build-system native` las ejecuta todas. Una prueba de arrastrar y soltar entre las excluidas lee el tipo de tarea de Yardlet, que Launch Services reconoce una vez que se ha abierto una app de Yardlet en el Mac.

Para crear un paquete de aplicación macOS registrado normal durante el desarrollo:

```bash
./scripts/build-app.sh
open .build/Yardlet.app
```

Para actualizar la app instalada desde dentro de Yardlet (por ejemplo, desde una tarea de Yardlet que trabaja en el propio Yardlet), compila un paquete release, prepáralo y selecciona **Yardlet > Instalar actualización…**. Un paquete compilado sin el feed ni la clave de Sparkle (consulta [Lanzamientos](#lanzamientos)) muestra esta opción en lugar de Buscar actualizaciones… y no realiza ninguna solicitud de actualización:

```bash
./scripts/build-app.sh release && ./scripts/stage-update.sh
```

La preparación verifica el paquete y lo copia en `~/Library/Application Support/Yardlet/Updates/Pending`; nunca toca la app instalada. Instalar actualización… pide confirmación, cierra Yardlet mediante el cierre normal (que avisa si hay tareas en ejecución) y un instalador desacoplado intercambia el paquete cuando la app ha salido, guarda el anterior en `Updates/Previous` y vuelve a abrir Yardlet. Las tareas, los borradores y el historial se guardan fuera del paquete. El registro del instalador está en `Updates/install.log`.

Instalar actualización… avanza de versión o instala otra compilación con el mismo número de compilación (`CFBundleVersion`): una compilación preparada con un número menor que el de la app instalada se rechaza al prepararla, al ofrecerla y de nuevo en el instalador. Para volver a una compilación anterior, sustituye la app manualmente; el paquete previo está en `Updates/Previous`. Mientras hay tareas en ejecución, Instalar actualización… también ofrece **Reiniciar al finalizar las tareas**: Yardlet espera hasta que ninguna tarea ni subagente haya estado ejecutándose durante unos segundos, comprueba que la compilación preparada sigue siendo la elegida e instala con el mismo cierre; el menú Yardlet muestra la espera y **Cancelar actualización** la detiene.

Yardlet muestra una compilación preparada sin que se le pregunte, igual que la app de Claude muestra una actualización descargada: **Reiniciar para actualizar** encima del botón de cuenta al pie de la barra lateral, y la misma línea encima de Salir en el menú de la barra de menús; ambas abren Instalar actualización…. Comprueba al abrir la ventana, cuando Yardlet pasa a primer plano y una vez por minuto, y solo verifica que la compilación preparada pertenezca a Yardlet, no sea la instalada y no sea una compilación anterior; la firma se verifica al instalar. Una compilación que se actualiza con Sparkle no hace esta comprobación.

El script del paquete usa el motor de compilación nativo de SwiftPM para conservar su distribución establecida de recursos. En toolchains cuyo valor predeterminado es Swift Build, usa `swift test --build-system native` para el mismo pipeline. Define `YARDLET_BUILD_SYSTEM` para sobrescribir el motor usado por el script del paquete.

Para cambios pequeños, `./scripts/test-fast.sh` ejecuta todas las pruebas salvo los renderizados sin ventana, los fixtures de QA y las pruebas de rendimiento (unos 3 minutos tras la compilación; la suite completa tarda unos 15 minutos en serie). Ejecuta las pruebas de XCTest en lotes de hasta 64, cada lote en un proceso `xctest` y cuatro procesos a la vez (`scripts/xctest-batches.py`), mientras que `swift test --parallel` iniciaría un proceso por cada prueba. Una prueba cuyo proceso falle de forma abrupta se marca como fallida, y el resto de su lote vuelve a ejecutarse en un proceso nuevo. Ejecuta la suite completa antes de un lanzamiento.

`scripts/test-fast.sh`, `scripts/build-app.sh`, `scripts/build-cef.sh` y el banco de pruebas de rendimiento esperan primero un bloqueo compartido por todos los checkouts en el Mac, `~/Library/Caches/yardlet-heavy-build.lock`, para que las compilaciones y pruebas iniciadas a la vez se turnen en lugar de ejecutarse en paralelo, y todas salvo el banco de rendimiento se ejecutan con prioridad baja mientras lo retienen (`scripts/heavy-lock.sh`). CI no espera. Para turnarte con ellos, ejecuta tu propia compilación del mismo modo: `nice -n 10 /usr/bin/lockf -t 21600 ~/Library/Caches/yardlet-heavy-build.lock swift build --build-system native`.

`./scripts/perf-bench/run.sh --build` ejecuta el banco de rendimiento: escenas fijas de toda la app (arranque, reposo, streaming, un historial largo de Codex, una barra lateral larga, pestañas del navegador) en una copia de QA fuera de pantalla, y los benchmarks de la suite de pruebas, comparados con la ejecución anterior en el mismo Mac. Consulta [docs/PERFORMANCE_BENCH.md](../PERFORMANCE_BENCH.md).

`./scripts/simulator-qa/run-check.sh` comprueba el host del simulador (el auxiliar que muestra y controla los simuladores de iOS) frente a un simulador que crea para esa ejecución, arranca sin ventana y elimina al terminar, también si la comprobación falla. Requiere Xcode con un runtime de simulador de iOS y deja intactos los demás simuladores.
`./scripts/simulator-qa/run-panel-check.sh` comprueba la pestaña Simulator del mismo modo en una copia de QA de la app iniciada en segundo plano, y llama a las herramientas de simulador de los agentes a través del `yardlet-mcp` de esa copia ([docs/SIMULATOR.md](../SIMULATOR.md), "Checking it").
`./scripts/simulator-qa/run-android-check.sh` y `./scripts/simulator-qa/run-android-panel-check.sh` comprueban la pantalla de Android y la pestaña Simulator con un emulador de Android, usando un AVD que crean en una carpeta propia y eliminan al terminar (la comprobación del panel también lo conecta mediante `adb connect`, como dispositivo en red); requieren el Android SDK con una imagen de sistema instalada y dejan intactos los demás emuladores, dispositivos y el servidor de `adb`.
`./scripts/simulator-qa/run-android-install-check.sh` instala de verdad el Android SDK a través de la pestaña en un directorio home temporal y lo elimina después (alrededor de 2.3 GB). `./scripts/simulator-qa/run-android-device-check.sh <serial>` comprueba la pestaña con un teléfono real conectado por USB que esté despierto y desbloqueado, y abre únicamente Ajustes en él.

Los paquetes incluyen el navegador integrado en la ventana (Chromium Embedded Framework en un proceso separado de host de navegador). El script usa la distribución de CEF fijada para la arquitectura del paquete en `~/Library/Caches/Yardlet/CEF/`, verifica su hash y, si falta, se detiene e imprime el comando de descarga; `YARDLET_DOWNLOAD_CEF=1` la descarga automáticamente. Se puede compilar un paquete debug sin ella usando `YARDLET_WITHOUT_CEF=1`; `swift build`, `swift run` y `swift test` nunca necesitan CEF y recurren a la vista previa de WebKit. Consulta [docs/BROWSER_HOST.md](../BROWSER_HOST.md).

Los paquetes también incluyen el servidor `scrcpy` que muestra las pantallas de los emuladores de Android: el script descarga la versión fijada en `~/Library/Caches/Yardlet/scrcpy/` la primera vez y comprueba su SHA-256 en cada compilación ([docs/SIMULATOR.md](../SIMULATOR.md), "The screen").

El paquete se compila para el Mac que lo genera. `YARDLET_ARCHS=x86_64` lo compila para Mac con Intel, con la compilación Intel de CEF. `YARDLET_ARCHS="arm64 x86_64"` compila un paquete universal, con cada ejecutable unido mediante `lipo`; es un paquete debug compilado con `YARDLET_WITHOUT_CEF=1`, ya que cada compilación de CEF tiene una sola arquitectura. CI compila el paquete release de cada arquitectura en una imagen de disco, lo inicia en macOS 15 en Apple Silicon y en Intel y en macOS 26 en Intel, y abre allí el panel del navegador con un paquete debug de la misma arquitectura (`.github/workflows/launch.yml`): cada noche en `main`, de forma manual y en pushes y pull requests que modifiquen cómo se arma el paquete. En Intel la comprobación del navegador solo informa: los Mac Intel de GitHub tienen una GPU virtual en la que Chromium a menudo no puede empezar a dibujar.

Una API añadida por un SDK más reciente sin marcarla como posterior a macOS 15 se enlaza de forma fuerte, y la app se detiene antes de `main` en una versión de macOS 15 que no la tenga. `./scripts/check-macos-symbols.sh <app> <SDK>` verifica los símbolos importados de macOS por un paquete contra un SDK anterior; CI los comprueba contra el SDK de macOS 15.0 de Xcode 16.0, ya que sus imágenes de macOS 15 ejecutan la última versión 15.x.

### Aplicación para teléfono

La app para iPhone está en `Apps/iOS`, un proyecto de Xcode que compila el mismo target de paquete `YardletRemote` que el acceso remoto del Mac. Cómo compilarla y ejecutarla, con o sin un Mac, está en [Apps/iOS/README.md](../../Apps/iOS/README.md).

### Capturas de pantalla y videos de demostración

Las compilaciones debug incluyen una escena de demostración para capturas y videos públicos: proyectos, personas y cuentas ficticios, en inglés, con tareas de Codex, Claude Code y OpenCode y un pull request cuyas comprobaciones pasaron (`--ui-fixture=showcase`). Con `--ui-fixture-playback` reproduce un ciclo una y otra vez para grabar: junto a una tarea de Claude Code en ejecución, se inicia una tarea de Codex en la cuenta con margen disponible. `scripts/showcase/capture.sh <folder>` toma las capturas fijas y los videos en bucle en modo claro y oscuro desde una copia de QA de `.build/Yardlet.app` con su propio identificador de paquete y carpeta personal temporal, y luego mueve esa copia a la Papelera. Necesita la pantalla desbloqueada y el permiso de Grabación de pantalla; consulta la cabecera del script para ver las escenas y los nombres de archivo.

### Firma y notarización

La compilación de macOS resuelve SQLite a través del SDK y enlaza `/usr/lib/libsqlite3.dylib` para mantener la validación de bibliotecas de Developer ID independiente de los paquetes locales de Homebrew.

`build-app.sh` firma de forma ad-hoc por defecto, como antes. Para firmar con una identidad del llavero (hardened runtime, los entitlements de cada componente desde `Packaging/Entitlements`, de dentro hacia fuera mediante `scripts/sign-app.sh`) y luego notarizar:

```bash
YARDLET_SIGNING_IDENTITY="Developer ID Application: <name> (<team>)" ./scripts/build-app.sh release
./scripts/notarize.sh --dry-run   # local checks only; nothing is sent
./scripts/notarize.sh             # submit, wait, staple: the app, then .build/Yardlet-<version>.dmg
```

- Una vez por Mac, guarda las credenciales de notarización en Terminal; `notarytool` pide una contraseña específica de la app (`appleid.apple.com` > Inicio de sesión y seguridad) y la guarda en el llavero de inicio de sesión. Los scripts nunca manipulan contraseñas:
  `xcrun notarytool store-credentials yardlet-notary --apple-id <Apple ID email> --team-id <team>`.
  Otro nombre de perfil se pasa con `--keychain-profile <name>` o `YARDLET_NOTARY_PROFILE`.
- `notarize.sh` verifica primero que cada binario Mach-O tenga Developer ID, una marca de tiempo segura, hardened runtime y ausencia de `get-task-allow`, y que el perfil exista. Envía la app como zip y le adjunta el ticket (staple), coloca la app con ticket junto a un enlace a `/Applications` en una imagen de disco (`--output <file.dmg>`), firma la imagen con el certificado de la app, la envía y le adjunta el ticket, y ejecuta `spctl` sobre ambos.
- Entitlements: los auxiliares Renderer y GPU usan `cs.allow-jit` (como los de Chrome); el host del navegador usa Bluetooth y USB para passkeys; la app usa Bluetooth para el host que lanza, y Apple Events, micrófono, cámara, calendarios y contactos para programas en la terminal, que macOS atribuye a Yardlet; Yardlet Agents usa los mismos entitlements de privacidad para los agentes que inicia. Cada uno incluye su cadena de uso en su `Info.plist`.
- Yardlet Agents (`Contents/Helpers/Yardlet Agents.app`) se firma con `<app identifier>.agents` como identificador. Recibe cada programa, con sus argumentos, entorno y carpeta, desde la instancia de Yardlet que lo inició a través de un socket local. Yardlet solo se los entrega a un proceso que ejecute el código propio del auxiliar, según su requisito designado; cuando está firmado por un equipo, el auxiliar solo los acepta de la app con ese identificador firmada por el mismo equipo. Todos los agentes se inician de esta manera, cualquiera que sea su propia firma, y el auxiliar no ejecuta ningún programa indicado en su propia línea de comandos. Una compilación sin el auxiliar inicia los agentes como procesos hijos directos de Yardlet.
- El auxiliar de tapa detrás de Ajustes › General › "Mantener las tareas activas con la tapa cerrada" (`Contents/Helpers/yardlet-lid-helper`, con su lista de propiedades de `launchd` en `Contents/Library/LaunchDaemons`) se firma con su etiqueta, `<app identifier>.lid-helper`, como identificador. La app y el auxiliar solo se aceptan mutuamente cuando están firmados por el mismo equipo, y la restricción de lanzamiento de la lista de propiedades (`SpawnConstraint`), cuyo equipo rellena `sign-app.sh`, impide que `launchd` inicie otro ejecutable como root. Una compilación firmada de forma ad-hoc no tiene equipo, así que no incluye lista de propiedades ni ofrece el auxiliar.
- El host del simulador (`Contents/Helpers/Yardlet Simulator Host.app`) no tiene entitlements y la app no usa `disable-library-validation`: abre SimulatorKit y CoreSimulator de Xcode en tiempo de ejecución, firmados por Apple. Yardlet lo inicia como responsable de sí mismo en el sistema de privacidad de macOS, de modo que no hereda ninguno de los permisos concedidos a Yardlet; un auxiliar ubicado dentro de Escritorio, Documentos o Descargas (una compilación de desarrollo allí) se inicia desde una copia en la carpeta temporal para que macOS no pida acceso a carpetas. El auxiliar nunca llama a `AXIsProcessTrusted`, lo que lo listaría bajo Accesibilidad en Privacidad y seguridad. Se ejecuta en un sandbox que `sandbox-exec` aplica al iniciarse (`SimulatorHostSandbox`): solo lee su propio paquete, Xcode, CoreSimulator y los runtimes del simulador, solo escribe en la caché de shaders de Metal, solo alcanza el puerto de superficie de Yardlet más allá del perfil base de Apple y no tiene acceso a la red.
- Una identidad Developer ID firma con una marca de tiempo segura (el servidor de marcas de tiempo de Apple); otras identidades, como Apple Development para pruebas locales, firman sin ella salvo que `YARDLET_SIGNING_TIMESTAMP=1`. Solo una compilación Developer ID puede notarizarse.
- `YARDLET_PROVISIONING_PROFILE=<path>` incrusta un perfil de aprovisionamiento Developer ID en el host del navegador (`Yardlet Browser Host.app/Contents/embedded.provisionprofile`) con los entitlements que concede. El perfil debe corresponder al App ID `<team>.com.zzunkie.yardlet.browser-host`; la app principal no necesita ninguno. Las passkeys con Touch ID permanecen desactivadas con la compilación estándar de CEF, cuyo grupo de llavero no tiene ID de equipo; `YARDLET_PATCH_CEF_WEBAUTHN_GROUP=1` le asigna el del equipo firmante (docs/BROWSER_HOST.md §7). Los lanzamientos incluyen ambos: `release.sh` exige el perfil.
- Una compilación Developer ID guarda la clave de cookies del navegador en el llavero de inicio de sesión en lugar del llavero simulado, así que en los sitios del navegador integrado habrá que volver a iniciar sesión una vez tras el cambio.
- Una vez que la app instalada está firmada con Developer ID, `stage-update.sh` e Instalar actualización… solo aceptan una compilación que cumpla su requisito designado (mismo identificador, mismo equipo). Compila las actualizaciones con la misma identidad.
- `sign-app.sh` firma el framework de Sparkle de dentro hacia fuera con la misma identidad, hardened runtime y marca de tiempo (sus servicios XPC, `Autoupdate`, `Updater.app` y luego el framework), tal como documenta Sparkle para Developer ID; la comprobación de notarización los cubre igual que a cualquier otro Mach-O.

### Lanzamientos

`scripts/release.sh` prepara un lanzamiento y no publica nada:

```bash
YARDLET_SIGNING_IDENTITY="Developer ID Application: <name> (<team>)" ./scripts/release.sh \
  --appcast <yardlet-site checkout>/appcast.xml \
  --appcast-x86_64 <yardlet-site checkout>/appcast-x86_64.xml --notes notes.md
```

Genera el lanzamiento dos veces, para Apple Silicon y para Mac con Intel. En cada pasada compila el paquete release de esa arquitectura con su compilación de CEF, el feed de Sparkle correspondiente (`YARDLET_SPARKLE_FEED_URL`, por defecto `https://yardlet.app/appcast.xml`, y la misma dirección con `-x86_64` antes de `.xml` para Intel) y la clave pública, notariza la app y su imagen de disco con `notarize.sh` (`Yardlet-<version>.dmg`, y `Yardlet-<version>-x86_64.dmg` para Intel) y ejecuta `generate_appcast` de Sparkle, que firma la imagen con la clave EdDSA y escribe el appcast de esa arquitectura con la descarga apuntando al lanzamiento de GitHub `v<version>`.

Después verifica que cada ejecutable en cada imagen corresponda a su arquitectura, que el host del navegador contenga el perfil y los grupos de llavero de Touch ID, y que la clave integrada en la app acepte la firma. Por último imprime los pasos de publicación: el lanzamiento de GitHub con ambas imágenes como borrador; el flujo de trabajo "Check a release's disk images" (`.github/workflows/release-check.yml`), en el que macOS 15 y 26 abren las imágenes del borrador e inician la app y su host de navegador; publicar el borrador una vez que pase; ambos appcasts en el sitio; y los dos hashes del cask de Homebrew. Todo queda en `.build/release-<version>/arm64/` y `.build/release-<version>/x86_64/`.

- Incrementa `CFBundleShortVersionString` y `CFBundleVersion` en `Packaging/Info.plist` y haz commit primero: Sparkle ordena las actualizaciones por `CFBundleVersion`.
- Ejecuta antes el banco de rendimiento sobre ese commit; ningún presupuesto puede fallar ([docs/PERFORMANCE_BENCH.md](../PERFORMANCE_BENCH.md), "Before a release").
- La clave EdDSA, una vez por mantenedor: `.build/artifacts/sparkle/Sparkle/bin/generate_keys --account yardlet` genera la clave privada en el llavero de inicio de sesión e imprime la clave pública, que `release.sh` vuelve a leer con `generate_keys --account yardlet -p` (o define `YARDLET_SPARKLE_PUBLIC_KEY`; otro nombre de cuenta va en `YARDLET_SPARKLE_ACCOUNT`). Exporta una copia con `generate_keys --account yardlet -x <file>` y guárdala sin conexión, nunca en el repositorio. Sin esa clave, las copias instaladas solo aceptan una actualización mediante la rotación de claves de Sparkle: una nueva clave y el mismo Developer ID.
- `build-app.sh` escribe `SUFeedURL` y `SUPublicEDKey` solo cuando tanto `YARDLET_SPARKLE_FEED_URL` como `YARDLET_SPARKLE_PUBLIC_KEY` están definidos; las copias de QA creadas por `prepare-qa.sh` los omiten.
- `--skip-notarize` prueba los pasos en local y genera una imagen que no debe publicarse, y `--ed-key-file <file>` firma con un archivo de clave en lugar del llavero.

Para QA de Touch ID, registra el App ID explícito `com.zzunkie.yardlet.browser-host` bajo el equipo firmante y crea su perfil de aprovisionamiento **Developer ID** usando el certificado Developer ID Application existente. Guarda el perfil descargado fuera del checkout, por ejemplo en `~/Library/Developer/Yardlet/`; nunca hagas commit de él. Su equipo y `com.apple.application-identifier` deben coincidir con la identidad de firma y el host, su vencimiento debe estar en el futuro y `ProvisionsAllDevices` debe ser verdadero. El perfil debe conceder los grupos de llavero usados por la compilación parcheada de CEF (`<team>.com.zzunkie.webauthn` y `…webauthn-uvk`, normalmente mediante `<team>.*`). El portal de desarrolladores actual no tiene una casilla separada de Keychain Sharing; verifica el perfil generado en lugar de habilitar capacidades no relacionadas. Consulta la [documentación de Apple sobre uso compartido del llavero](https://developer.apple.com/documentation/xcode/configuring-keychain-sharing).

Compila en un worktree separado y luego prepara una copia de QA con las mismas variables de firma:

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

Cuando se suministra un perfil, `prepare-qa.sh` conserva el App ID original del host del navegador para que el perfil siga siendo válido; la app principal y los auxiliares siguen usando identificadores de QA. Inicia mediante `qa-launch.sh` con un directorio home de QA separado y el fixture de conversación. El llavero de cookies sigue simulado, pero el QA de Touch ID usa los grupos reales de acceso al llavero y requiere que la persona se autentique. En un sitio público de pruebas como `webauthn.io`, confirma tanto el registro como la autenticación con el autenticador de plataforma. Una firma válida o un autenticador disponible por sí solos no demuestran que ninguna de las dos ceremonias haya tenido éxito.
Esto no habilita las passkeys del Llavero de iCloud (docs/BROWSER_HOST.md §7).

Las rutas de ejecución se seleccionan por sesión y el índice local se restaura sin iniciar de forma anticipada ninguno de los dos entornos de agente.

Los metadatos de tareas propios de Yardlet, los borradores y las cachés de lectura se guardan en `~/.yardlet`. Las nuevas tareas usan el almacenamiento de sesiones original de cada agente. Codex se ejecuta contra el `CODEX_HOME` nativo (normalmente `~/.codex`), así que el mismo ID de sesión del proveedor puede reanudarse desde Yardlet o desde el cliente original de Codex. El Centro de Cuentas usa ese mismo directorio; Yardlet no copia credenciales, ajustes ni historial de sesiones a otro directorio.

Las tareas aisladas de Codex creadas previamente conservan su ámbito guardado y siguen reanudándose y bifurcándose bajo `~/.yardlet/harnesses/codex/home`. No se mueven ni se reasignan silenciosamente a otra sesión. Las importaciones de historial nativo conservan sus ID originales; el índice de la barra lateral de Yardlet y el estado local de la interfaz se mantienen separados del almacenamiento del proveedor. Consulta [almacenamiento nativo de sesiones](../NATIVE_SESSION_STORAGE.md) para ver qué guarda cada tarea y qué lee Yardlet.

Se pueden registrar cuentas adicionales de proveedores en Ajustes › Cuentas de harness. Elige una cuenta para una nueva tarea según su cuota disponible; las tareas guardadas conservan el entorno CLI seleccionado. Consulta [conexiones con proveedores](../PROVIDER_CONNECTIONS.md) para ver los límites admitidos.

Claude usa la autenticación propia de la CLI oficial seleccionada. Si `claude auth status` informa `loggedIn: false`, ejecuta `claude auth login`; el cliente no importa credenciales de Claude Desktop ni tokens de proveedor. Cuando no se ha guardado ningún entorno de ejecución explícito de Claude, el cliente prefiere la CLI ejecutable más reciente incluida con Claude Desktop antes que un binario más antiguo en `PATH`; la ruta exacta sigue visible y seleccionable en el panel de nueva sesión.
