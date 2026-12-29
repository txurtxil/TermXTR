# TermXTR

Terminal SSH/SFTP para Android (Flutter). v2.105.0.

## Funciones
- Gestion de hosts SSH (password o clave PEM), credenciales cifradas en el
  dispositivo, identidad propia y known_hosts con verificacion de huella
- Terminal SSH interactiva multi-sesion (xterm) con sesiones persistentes
  via tmux y auto-reconexion, historial global con buscador (Ctrl-R),
  keybar configurable, grabadora de sesiones y vault de portapapeles
- Snippets por host, pack de snippets PowerShell para hosts Windows,
  multi-exec y tuneles SSH
- Explorador SFTP: navegacion, subidas/descargas, favoritos, pool de
  conexiones y editor de texto integrado (busqueda, ajuste de linea,
  undo/redo, guardar en remoto)
- Mapa de red y monitor de sistemas por SSH (discos, carga, servicios),
  escaner LAN con alta de host en un toque
- Backup cifrado portable (.xtrbak, AES-256-GCM con passphrase) de hosts,
  snippets e historial, con importacion que fusiona sin borrar nada local
- Bloqueo biometrico opcional al arrancar y al volver de segundo plano

## Build
Requisitos: Flutter 3.44.3 (Dart 3.12.2), OpenJDK 21, Android SDK
(platforms 34-37, NDK 28.2.13676358).

    flutter pub get
    flutter analyze
    flutter build apk --release

El APK release se firma con la clave debug por diseno.

## Changelog
Ver [CHANGELOG.md](CHANGELOG.md).
