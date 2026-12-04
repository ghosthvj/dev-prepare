#!/usr/bin/env bash
# bootstrap.sh — arma un entorno de desarrollo completo desde cero, en orden.
#
# Orquesta, verificando dependencias antes de cada paso:
#   install-node.sh → install-go.sh → install-tooling.sh → install-terminal.sh
#   → npm i -g gentle-pi → gentle-shell upgrade --channel main → gentle-shell setup
#   → install-dev-env.sh → HyperFrames + FFmpeg → install-shell-env.sh
#   → install-herdr-core.sh → install-ovis.sh
#
# Uso:  ./bootstrap.sh                          -> menú interactivo (o todos, si no hay TTY)
#       ./bootstrap.sh --all                    -> todos los pasos, sin menú
#       ./bootstrap.sh --only 4                 -> un solo paso (número o nombre)
#       ./bootstrap.sh --dry-run                -> muestra el plan, sin ejecutar nada
#       ./bootstrap.sh --channel main|release   -> canal de gentle-shell (default: main)
#       ./bootstrap.sh --skip-terminal|--skip-browsers|--skip-setup
#       ./bootstrap.sh --skip-herdr|--skip-ovis -> sin herdr-core / sin ovis
#
# Correr como TU usuario (no con sudo): los pasos que necesitan root lo piden solos.
# No actualiza node/go/gentle-pi/herdr-core si ya están; tooling, terminal, MCPs, ovis y
# entorno de shell sí se re-ejecutan en cada corrida (son idempotentes, no reinstalan).
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=output.sh
if [[ -r "$SCRIPT_DIR/output.sh" ]]; then
  . "$SCRIPT_DIR/output.sh"
else
  # Sin output.sh no hay paleta: definirla vacía evita 'unbound variable'
  # en run()/show_menu(), que usan $DIM/$BOLD/$CYAN bajo 'set -u'.
  BOLD=""; DIM=""; RESET=""; CYAN=""
  info() { printf '[INFO]  %s\n' "$*"; }
  success() { printf '[OK]    %s\n' "$*"; }
  warn() { printf '[WARN]  %s\n' "$*" >&2; }
  error() { printf '[ERROR] %s\n' "$*" >&2; }
  step() { printf '\n  %s\n' "$*"; }
  say() { info "$*"; }
  skip() { printf '   - omitido: %s\n' "$*"; }
  detail() { printf '   %s\n' "$*"; }
  ok() { printf '   = %s\n' "$*"; }
  die() { error "$*"; exit 1; }
fi

# ----------------------------------------------------------------------------
# Argumentos
# ----------------------------------------------------------------------------
DRY_RUN=0
SKIP_TERMINAL=0
SKIP_BROWSERS=0
SKIP_SETUP=0
SKIP_HERDR=0
SKIP_OVIS=0
CHANNEL="main"
FORCE_ALL=0
ONLY=""

usage() {
  # Imprime el bloque de comentarios de cabecera (línea 2 en adelante) hasta la
  # primera línea que no sea comentario: no hay rangos fijos que queden cortos.
  awk 'NR > 1 { if ($0 !~ /^#/) exit; sub(/^# ?/, ""); print }' "$0"
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --dry-run)        DRY_RUN=1 ;;
    --skip-terminal)  SKIP_TERMINAL=1 ;;
    --skip-browsers)  SKIP_BROWSERS=1 ;;
    --skip-setup)     SKIP_SETUP=1 ;;
    --skip-herdr)     SKIP_HERDR=1 ;;
    --skip-ovis)      SKIP_OVIS=1 ;;
    --all)            FORCE_ALL=1 ;;
    --only)
      shift
      [[ $# -gt 0 ]] || die "--only necesita un paso (1-10 o nombre)"
      ONLY="$1" ;;
    --only=*)         ONLY="${1#*=}" ;;
    --channel)
      shift
      [[ $# -gt 0 ]] || die "--channel necesita un valor: main|release"
      CHANNEL="$1" ;;
    --channel=*)      CHANNEL="${1#*=}" ;;
    -h|--help)        usage; exit 0 ;;
    *) die "Opción desconocida: $1 (usá --help)" ;;
  esac
  shift
done

case "$CHANNEL" in
  main|release) ;;
  *) die "Canal inválido: $CHANNEL (usá main o release)" ;;
esac

HOME_DIR="${HOME:?HOME no está definido}"
AGENT_HOME="$HOME_DIR/.gentle-shell/agent"
CHANNEL_HOME="$HOME_DIR/.pi/gentle-ai"

have() { command -v "$1" >/dev/null 2>&1; }

run() {
  if [[ $DRY_RUN -eq 1 ]]; then
    printf '   %s[dry-run]%s %s\n' "$DIM" "$RESET" "$*"
  else
    "$@"
  fi
}

# ¿El prefix de npm es escribible por el usuario?
# Ojo: '$prefix/lib/node_modules' puede no existir todavía en un prefix nuevo;
# en ese caso alcanza con que el directorio exista (o su padre) y sea escribible.
npm_prefix_writable() {
  local p="$1"
  [[ -n "$p" ]] || return 1
  if [[ -d "$p/lib/node_modules" ]]; then [[ -w "$p/lib/node_modules" ]]; return $?; fi
  if [[ -d "$p" ]]; then [[ -w "$p" ]]; return $?; fi
  [[ -w "$(dirname "$p")" ]]
}

# El prefix de npm debe ser escribible ANTES de cualquier 'npm i -g'.
# Ojo: en una máquina limpia npm no existe durante el preflight (Node se instala
# en el paso 1), así que esta función se vuelve a llamar después de instalar Node
# y justo antes de cada instalación global.
ensure_npm_prefix() {
  have npm || return 0
  local npm_prefix_cur
  npm_prefix_cur="$(npm config get prefix 2>/dev/null || true)"
  if npm_prefix_writable "$npm_prefix_cur"; then
    ok "npm prefix escribible: ${npm_prefix_cur:-?}"
    return 0
  fi
  info "npm prefix no escribible (${npm_prefix_cur:-?}): lo redirijo a $HOME_DIR/.npm-global"
  run npm config set prefix "$HOME_DIR/.npm-global"
  [[ $DRY_RUN -eq 1 ]] || mkdir -p "$HOME_DIR/.npm-global"
  PATH="$HOME_DIR/.npm-global/bin:$PATH"
  export PATH
}

# ----------------------------------------------------------------------------
# Preflight — fallar temprano y claro
# ----------------------------------------------------------------------------
preflight() {
  info "Preflight"

  [[ $EUID -ne 0 ]] || die "corré como tu usuario, no con sudo: 'sudo' lo usan los scripts que lo necesitan"
  have apt-get || die "este bootstrap asume Debian/Ubuntu (falta apt-get)"

  if have sudo; then
    if sudo -n true 2>/dev/null; then info "sudo disponible (sin contraseña)"
    else info "sudo disponible (te va a pedir contraseña)"; fi
  else
    die "falta sudo: lo necesitan install-node.sh, install-go.sh, install-tooling.sh e install-terminal.sh"
  fi

  # curl no lo instala ningún paso posterior: install-node.sh trae wget/tar/xz, no
  # curl. Si falta, se resuelve acá en vez de cortar la cadena con un dead-end.
  if ! have curl; then
    warn "falta curl: lo instalo ahora (lo necesitan los pasos 1, 2 y 4)"
    run sudo apt-get update -qq
    run sudo apt-get install -y curl
    [[ $DRY_RUN -eq 1 ]] || have curl \
      || die "no pude instalar curl; instalalo a mano: sudo apt-get install -y curl"
  fi

  ensure_npm_prefix

  if have node; then
    local node_v
    node_v="$(node -v | sed 's/^v//')"
    if [[ "$(printf '%s\n%s\n' "22.19.0" "$node_v" | sort -V | head -1)" == "22.19.0" ]]; then
      info "node $node_v (cumple >= 22.19.0)"
    else
      warn "node $node_v es menor que 22.19.0: gentle-pi lo requiere"
    fi
  else
    info "node ausente (se instala en el paso 1)"
  fi

  local missing=""
  local s
  for s in install-node.sh install-go.sh install-tooling.sh install-terminal.sh \
           install-dev-env.sh install-shell-env.sh \
           install-herdr-core.sh install-ovis.sh; do
    [[ -f "$SCRIPT_DIR/$s" ]] || missing="$missing $s"
  done
  [[ -z "$missing" ]] || die "faltan scripts junto a este bootstrap:$missing"

  # PATH: npm -g y ~/.local/bin pueden no estar en un shell recién abierto.
  if have npm; then
    local npm_prefix
    npm_prefix="$(npm config get prefix 2>/dev/null || true)"
    [[ -n "$npm_prefix" && -d "$npm_prefix/bin" ]] && PATH="$npm_prefix/bin:$PATH"
  fi
  PATH="$HOME_DIR/.local/bin:$PATH"
  export PATH
}

# ----------------------------------------------------------------------------
# Pasos
# ----------------------------------------------------------------------------
step1_node() {
  step "1/10 Node + pnpm"
  if have node && have npm; then
    skip "node $(node -v) ya instalado (no se actualiza solo)"
  else
    run sudo bash "$SCRIPT_DIR/install-node.sh"
    [[ $DRY_RUN -eq 1 ]] || have node || die "install-node.sh terminó pero 'node' no está en PATH"
    # Node recién instalado trae el prefix del sistema (/usr/local/lib/nodejs):
    # hay que redirigirlo acá, no en el preflight (donde npm todavía no existía).
    ensure_npm_prefix
  fi
}

step2_go() {
  step "2/10 Go"
  if have go || [[ -x /usr/local/go/bin/go ]]; then
    local go_bin
    go_bin="$(have go && command -v go || echo /usr/local/go/bin/go)"
    skip "go ya instalado ($("$go_bin" version 2>/dev/null | awk '{print $3}'))"
  else
    run sudo bash "$SCRIPT_DIR/install-go.sh"
  fi
}

step3_tooling() {
  step "3/10 Tooling base"
  if ! have go && [[ ! -x /usr/local/go/bin/go ]]; then
    die "sin Go no se puede compilar yq v4: corré primero el paso 2"
  fi
  run sudo bash "$SCRIPT_DIR/install-tooling.sh"
}

step4_terminal() {
  step "4/10 Personalización de shell (install-terminal.sh)"
  if [[ $SKIP_TERMINAL -eq 1 ]]; then
    skip "--skip-terminal"
  elif [[ -f "$HOME_DIR/.config/fastfetch/config.jsonc" ]] \
    && [[ -f "${XDG_CACHE_HOME:-$HOME_DIR/.cache}/oh-my-posh/themes/honukai.omp.json" ]] \
    && have oh-my-posh && have fastfetch; then
    # No basta con que los binarios existan: install-terminal.sh también ESCRIBE
    # ~/.config/fastfetch/config.jsonc. Si falta la config, hay que correrlo.
    skip "oh-my-posh, fastfetch, su config y el tema ya presentes (no se reconfiguran)"
  else
    warn "install-terminal.sh usa sudo por dentro y 'oh-my-posh font install' es interactivo"
    # Importante: se corre COMO USUARIO, no con sudo. Con sudo, $HOME sería /root
    # y la config de fastfetch terminaría en /root/.config/fastfetch (inútil).
    run bash "$SCRIPT_DIR/install-terminal.sh"
  fi
}

step5_gentlepi() {
  step "5/10 gentle-pi (canal $CHANNEL)"
  ensure_npm_prefix
  if have gentle-shell; then
    skip "gentle-shell ya instalado"
  else
    run npm i -g gentle-pi
    if [[ $DRY_RUN -eq 0 ]] && ! have gentle-shell; then
      die "'npm i -g gentle-pi' no dejó 'gentle-shell' en PATH.
       Revisá: 'npm config get prefix' (debe ser escribible) y que su bin/ esté en PATH.
       Si el error fue EACCES, el prefix apunta al Node del sistema: configurá
       'npm config set prefix ~/.npm-global' y volvé a correr el bootstrap."
    fi
  fi

  # Canal: npm publica solo 'latest' (release). El canal main NO es un dist-tag:
  # se obtiene reemplazando la instalación con 'gentle-shell upgrade --channel main'.
  local cur_ver
  cur_ver="$(gentle-shell --version 2>/dev/null | head -n1 || true)"
  case "$CHANNEL" in
    main)
      if [[ "$cur_ver" == *-main.* ]]; then
        ok "ya en canal main ($cur_ver)"
      else
        info "pasando a canal main (actual: ${cur_ver:-desconocido})..."
        run gentle-shell upgrade --channel main
        if [[ $DRY_RUN -eq 0 ]]; then
          local new_ver
          new_ver="$(gentle-shell --version 2>/dev/null | head -n1 || true)"
          if [[ "$new_ver" == *-main.* ]]; then
            success "canal main activo ($new_ver)"
          else
            warn "quedó en '$new_ver': 'gentle-shell upgrade --channel main' no aplicó el canal"
          fi
        fi
      fi ;;
    release)
      if [[ "$cur_ver" == *-main.* ]]; then
        info "volviendo a release (actual: $cur_ver)..."
        run gentle-shell upgrade --channel release
        [[ $DRY_RUN -eq 1 ]] || success "canal release ($(gentle-shell --version 2>/dev/null | head -n1 || true))"
      else
        ok "ya en canal release (${cur_ver:-desconocido})"
      fi ;;
  esac
}

step6_provision() {
  step "6/10 Provisioning de gentle-shell"
  if [[ $SKIP_SETUP -eq 1 ]]; then
    skip "--skip-setup"
  elif ! have gentle-shell; then
    warn "sin 'gentle-shell' en PATH: no puedo provisionar; los pasos 7 y 8 van a fallar"
  else
    if [[ -f "$AGENT_HOME/settings.json" ]]; then
      info "ya provisionado ($AGENT_HOME/settings.json existe); re-ejecuto el setup, que es reentrante"
    fi
    if [[ $DRY_RUN -eq 1 ]]; then
      printf '   %s[dry-run]%s gentle-shell setup\n' "$DIM" "$RESET"
    else
      gentle-shell setup || die "'gentle-shell setup' falló: revisá su salida (¿red, npm prefix, permisos?)"
    fi
  fi

  if [[ $DRY_RUN -eq 0 ]]; then
    [[ -d "$AGENT_HOME" ]] || die "no existe $AGENT_HOME: el provisioning no completó (¿corriste 'gentle-shell' una vez?)"
    if [[ -r "$CHANNEL_HOME/channel.json" ]]; then
      ok "canal main materializado ($CHANNEL_HOME/channel.json)"
    else
      warn "falta $CHANNEL_HOME/channel.json: el wrapper de gentle-ai no va a resolver hasta que exista"
    fi
  fi
}

step7_mcp() {
  step "7/10 MCPs y Playwright"
  # Este chequeo va ANTES de instalar codegraph: si gentle-shell no está, install-dev-env.sh
  # escribiría la config en ~/.pi/agent/mcp.json (ruta que gentle-shell no lee) y el paso
  # abortaba habiendo dejado codegraph instalado a medias.
  if ! have gentle-shell && [[ ! -d "$HOME_DIR/.gentle-shell" ]]; then
    die "install-dev-env.sh escribiría la config en ~/.pi/agent/mcp.json (ruta que gentle-shell no lee). Resolvé el paso 6."
  fi
  # codegraph NO lo provee gentle-pi: si falta, install-dev-env.sh omite ese server.
  if have codegraph; then
    ok "codegraph            ya instalado"
  else
    ensure_npm_prefix
    info "instalando @colbymchenry/codegraph..."
    run npm i -g @colbymchenry/codegraph
    if [[ $DRY_RUN -eq 0 ]] && ! have codegraph; then
      warn "codegraph no quedó en PATH: install-dev-env.sh va a omitir ese MCP"
    fi
  fi
  if [[ $SKIP_BROWSERS -eq 1 ]]; then
    run bash "$SCRIPT_DIR/install-dev-env.sh" --skip-browsers
  else
    run bash "$SCRIPT_DIR/install-dev-env.sh"
  fi
}

step8_shellenv() {
  step "8/10 HyperFrames, entorno de shell y Gentle AI"
  if ! have hyperframes; then
    [[ $DRY_RUN -eq 1 ]] || have npm || die "falta npm para instalar HyperFrames: corré primero el paso 1"
  fi
  if ! have ffmpeg; then
    run sudo apt-get install -y ffmpeg
    [[ $DRY_RUN -eq 1 ]] || have ffmpeg || die "apt terminó pero 'ffmpeg' no está en PATH"
  fi
  if have hyperframes; then
    ok "hyperframes ya instalado"
  else
    ensure_npm_prefix
    run npm install -g hyperframes
    if [[ $DRY_RUN -eq 0 ]]; then
      local npm_prefix
      npm_prefix="$(npm config get prefix)"
      export PATH="$npm_prefix/bin:$PATH"
      have hyperframes || die "npm terminó pero 'hyperframes' no está en PATH"
    fi
  fi
  if [[ ! -f "$AGENT_HOME/settings.json" ]]; then
    warn "sin $AGENT_HOME/settings.json los invariantes de imágenes se omiten"
  fi
  run bash "$SCRIPT_DIR/install-shell-env.sh"
}

step9_herdr_core() {
  step "9/10 herdr-core (hc): terminales que sobreviven, con arranque en el boot"
  if [[ $SKIP_HERDR -eq 1 ]]; then
    skip "--skip-herdr"
    return 0
  fi
  # install-herdr-core.sh NO actualiza un hc que ya está (un update desalinea el protocolo
  # que ovis espera): para forzarlo, ./install-herdr-core.sh --update
  run bash "$SCRIPT_DIR/install-herdr-core.sh"
}

step10_ovis() {
  step "10/10 Ovis (web y teléfono) apuntando a herdr-core, con arranque en el boot"
  if [[ $SKIP_OVIS -eq 1 ]]; then
    skip "--skip-ovis"
    return 0
  fi
  # ovis nunca arranca el core: si el paso 9 se salteó y no hay core, el script corta acá.
  run bash "$SCRIPT_DIR/install-ovis.sh"
}

summary() {
  cat <<EOF

$(success "Bootstrap terminado.")

Pendiente de tu lado (una sola vez):
  · Cerrar sesión y volver a entrar, o 'newgrp docker': el grupo docker recién
    aplica a procesos nuevos.
  · Abrir 'gentle-shell' y hacer /login del proveedor: el provisioning no
    incluye credenciales. En el primer arranque baja el build del canal $CHANNEL.
  · Dentro de la sesión: /gentle:doctor y /gentle:status para validar.
  · Si Pi ya estaba abierto: /reload para que levante los MCPs nuevos.

Comprobaciones rápidas:
  bash -lc 'command -v gentle-ai yq uv gentle-shell'
  ~/.local/bin/gentle-ai --version
  gentle-shell mcp list
  ~/.local/bin/hc server status
  curl -s http://127.0.0.1:7317/api/health
EOF
}

# ----------------------------------------------------------------------------
# Selección de pasos
# ----------------------------------------------------------------------------
STEP_NAMES=(
  "Node + pnpm"
  "Go"
  "Tooling base (apt, uv, yq v4, docker)"
  "Personalización de terminal (Oh My Posh + Fastfetch)"
  "gentle-pi + canal $CHANNEL"
  "Provisioning de gentle-shell"
  "MCPs + Playwright"
  "HyperFrames, entorno de shell y Gentle AI (wrapper, dotfiles, settings)"
  "herdr-core (hc) + arranque en el boot"
  "Ovis sobre herdr-core + arranque en el boot"
)

run_step() {
  case "$1" in
    1) step1_node ;;
    2) step2_go ;;
    3) step3_tooling ;;
    4) step4_terminal ;;
    5) step5_gentlepi ;;
    6) step6_provision ;;
    7) step7_mcp ;;
    8) step8_shellenv ;;
    9) step9_herdr_core ;;
    10) step10_ovis ;;
    *) die "Paso inválido: $1 (usá 1-10)" ;;
  esac
}

# Acepta número o palabra clave (node, go, tooling, terminal, gentlepi, provision, mcp, shellenv).
resolve_only() {
  local sel="$1"
  case "$sel" in
    [1-9]) printf '%s' "$sel"; return 0 ;;
    10)    printf '%s' "$sel"; return 0 ;;
    node|nodejs)          printf '1' ;;
    go|golang)            printf '2' ;;
    tooling|tools)        printf '3' ;;
    terminal|shell|prompt) printf '4' ;;
    gentlepi|gentle-pi|canal) printf '5' ;;
    provision|setup)      printf '6' ;;
    mcp|mcps|playwright)  printf '7' ;;
    shellenv|env|wrapper) printf '8' ;;
    herdr|herdr-core|hc)  printf '9' ;;
    ovis|web|phone)       printf '10' ;;
    *) return 1 ;;
  esac
}

run_all() {
  step1_node
  step2_go
  step3_tooling
  step4_terminal
  step5_gentlepi
  step6_provision
  step7_mcp
  step8_shellenv
  step9_herdr_core
  step10_ovis
  summary
}

show_menu() {
  local choice
  while true; do
    printf '\n%s%s  Bootstrap del entorno — elegí un paso%s\n' "$BOLD" "$CYAN" "$RESET"
    printf '%s  %s\n' "$DIM" "$(printf '─%.0s' {1..44})$RESET"
    printf '  %s1)%s Todos los pasos, en orden\n' "$BOLD" "$RESET"
    local i
    for i in 1 2 3 4 5 6 7 8 9 10; do
      printf '  %s%d)%s %s\n' "$BOLD" "$((i + 1))" "$RESET" "${STEP_NAMES[$((i - 1))]}"
    done
    printf '  %s0)%s Salir\n' "$BOLD" "$RESET"
    [[ $DRY_RUN -eq 1 ]] && printf '  %s(modo dry-run: no se ejecuta nada)%s\n' "$DIM" "$RESET"
    printf '\n  Opción: '

    if ! read -r choice; then
      printf '\n'
      return 0
    fi
    choice="${choice//[[:space:]]/}"

    case "$choice" in
      1) run_all; return 0 ;;
      0|q|salir) info "nada que hacer."; return 0 ;;
      [2-9]|1[01]) run_step "$((choice - 1))"; return 0 ;;
      *) warn "opción inválida: '$choice' (1-11 o 0)" ;;
    esac
  done
}

# ----------------------------------------------------------------------------
# Main
# ----------------------------------------------------------------------------
preflight

if [[ -n "$ONLY" ]]; then
  if resolved="$(resolve_only "$ONLY")"; then
    run_step "$resolved"
    summary
  else
    die "paso desconocido: '$ONLY' (usá 1-10 o node|go|tooling|terminal|gentlepi|provision|mcp|shellenv|herdr|ovis)"
  fi
elif [[ $FORCE_ALL -eq 1 ]] || [[ ! -t 0 ]] || [[ ! -t 1 ]]; then
  run_all
else
  show_menu
fi
