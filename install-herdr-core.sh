#!/usr/bin/env bash
# herdr-core (hc): terminales y agentes que sobreviven a la sesión, con arranque en el boot.
#
# Qué hace, en orden:
#   1. instala (o deja estar) el binario `hc` con el instalador oficial, bajado a un temporal
#      y validado antes de ejecutarse: nunca `curl | sh`
#   2. arranca el core si no está corriendo (`hc server start` es idempotente)
#   3. deja la unidad de usuario `herdr-core.service`, que lo arranca en cada boot/login
#   4. pide lingering, que es lo que mantiene viva la unidad sin sesión abierta
#
# Uso:  ./install-herdr-core.sh                    -> instala si falta y deja el arranque listo
#       ./install-herdr-core.sh --update           -> fuerza la actualización a la última release
#       ./install-herdr-core.sh --version 0.1.23   -> fija una versión (prevalece sobre HC_VERSION)
#       ./install-herdr-core.sh --no-service       -> sin unidad systemd (arranque manual)
#       ./install-herdr-core.sh --dry-run          -> muestra el plan, sin tocar nada
#
# Corre como TU usuario, nunca con sudo: con sudo el HOME sería /root y el core quedaría
# instalado en otro lado. El lingering es lo único que puede necesitar root.
#
# Este script NUNCA detiene ni reinicia un core que ya corre: hacerlo mataría las terminales
# vivas (agentes incluidos) que hay adentro.
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=output.sh
if [[ -r "$SCRIPT_DIR/output.sh" ]]; then
  . "$SCRIPT_DIR/output.sh"
else
  info() { printf '[INFO]  %s\n' "$*"; }
  success() { printf '[OK]    %s\n' "$*"; }
  warn() { printf '[WARN]  %s\n' "$*" >&2; }
  step() { printf '\n  %s\n' "$*"; }
  say() { info "$*"; }
  detail() { printf '   %s\n' "$*"; }
  ok() { printf '   = %s\n' "$*"; }
  skip() { printf '   - omitido: %s\n' "$*"; }
  die() { printf '[ERROR] %s\n' "$*" >&2; exit 1; }
fi

# ----------------------------------------------------------------------------
# Argumentos
# ----------------------------------------------------------------------------
DRY_RUN=0
FORCE_UPDATE=0
WITH_SERVICE=1
PIN_VERSION="${HC_VERSION:-}"

usage() {
  # Imprime el bloque de comentarios de cabecera (línea 2 en adelante) hasta la
  # primera línea que no sea comentario: no hay rangos fijos que queden cortos.
  awk 'NR > 1 { if ($0 !~ /^#/) exit; sub(/^# ?/, ""); print }' "$0"
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --dry-run)   DRY_RUN=1 ;;
    --update)    FORCE_UPDATE=1 ;;
    --no-service) WITH_SERVICE=0 ;;
    --version)
      shift
      [[ $# -gt 0 ]] || die "--version necesita un valor (por ejemplo 0.1.23)"
      PIN_VERSION="$1" ;;
    --version=*) PIN_VERSION="${1#*=}" ;;
    -h|--help) usage; exit 0 ;;
    *) die "Opción desconocida: $1 (usá --help)" ;;
  esac
  shift
done

if [[ -n "$PIN_VERSION" ]]; then
  FORCE_UPDATE=1
  [[ "$PIN_VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || die "versión inválida: '$PIN_VERSION'"
fi

# ----------------------------------------------------------------------------
# Rutas y entorno
# ----------------------------------------------------------------------------
RELEASES_URL="${HERDR_RELEASES_URL:-https://releases.herdr.dev}"
BIN_DIR="${HC_INSTALL_DIR:-$HOME/.local/bin}"
UNIT_DIR="${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user"
UNIT="$UNIT_DIR/herdr-core.service"

# Los binarios de usuario no están en el PATH de un shell recién abierto; el bootstrap ya
# los agrega, pero este script tiene que funcionar solo también.
export PATH="$BIN_DIR:$HOME/.local/bin:$HOME/.npm-global/bin:$HOME/.bun/bin:/usr/local/bin:$PATH"

have() { command -v "$1" >/dev/null 2>&1; }

run() {
  if [[ $DRY_RUN -eq 1 ]]; then
    printf '   %s[dry-run]%s %s\n' "${DIM:-}" "${RESET:-}" "$*"
  else
    "$@"
  fi
}

# ----------------------------------------------------------------------------
# Preflight — fallar temprano y claro
# ----------------------------------------------------------------------------
preflight() {
  [[ $EUID -ne 0 ]] || die "corré como tu usuario, no con sudo: el core va en \$HOME, no en /root"

  have curl || die "falta curl: sudo apt-get install -y curl"
  have tar  || die "falta tar: sudo apt-get install -y tar"

  if [[ $WITH_SERVICE -eq 1 ]]; then
    if ! have systemctl || ! systemctl --user show-environment >/dev/null 2>&1; then
      warn "no hay systemd de usuario en esta sesión: sigo sin unidad de arranque"
      detail "para dejarla igual: abrí una sesión de login (o 'systemctl --user' desde una) y volvé a correrlo"
      WITH_SERVICE=0
    fi
  fi

  case ":$PATH:" in
    *":$BIN_DIR:"*) ;;
    *) warn "$BIN_DIR no está en tu PATH: agregalo para usar 'hc' desde cualquier shell" ;;
  esac
}

# ----------------------------------------------------------------------------
# 1. Binario
# ----------------------------------------------------------------------------
core_version() {
  local out
  out="$(hc --version 2>/dev/null | head -n1 || true)"
  [[ "$out" =~ ^hc\ [0-9]+\.[0-9]+\.[0-9]+ ]] && printf '%s' "$out" || printf ''
}

# Baja el instalador oficial a un temporal, lo valida y recién ahí lo ejecuta.
# La integridad del binario la verifica el propio instalador (manifest + sha256);
# lo que se valida acá es que el script sea el que esperamos y que sea sh válido.
install_core() {
  local tmp
  tmp="$(mktemp)"
  # shellcheck disable=SC2064
  trap "rm -f '$tmp'" RETURN

  say "bajando $RELEASES_URL/core/install.sh"
  run curl -fsSL "$RELEASES_URL/core/install.sh" -o "$tmp"

  if [[ $DRY_RUN -eq 0 ]]; then
    [[ -s "$tmp" ]] || die "el instalador de herdr-core vino vacío"
    head -n1 "$tmp" | grep -q '^#!' || die "el instalador no parece un script (#! ausente)"
    grep -q 'releases.herdr.dev\|HERDR_RELEASES_URL' "$tmp" \
      || die "el instalador no menciona el servidor de releases: no es el que esperaba"
    grep -q 'sha256' "$tmp" || die "el instalador no verifica checksums: no es el que esperaba"
    sh -n "$tmp" || die "el instalador tiene un error de sintaxis sh"
  fi

  info "ejecutando el instalador oficial (instala en $BIN_DIR)"
  if [[ $DRY_RUN -eq 1 ]]; then
    printf '   %s[dry-run]%s HC_VERSION=%s HERDR_RELEASES_URL=%s sh %s\n' \
      "${DIM:-}" "${RESET:-}" "${PIN_VERSION:-<latest>}" "$RELEASES_URL" "$tmp"
  else
    HC_VERSION="$PIN_VERSION" HERDR_RELEASES_URL="$RELEASES_URL" sh "$tmp"
    hash -r
  fi
}

step_binary() {
  local cur
  cur="$(core_version)"
  if [[ -n "$cur" && $FORCE_UPDATE -eq 0 ]]; then
    ok "$cur ya instalado ($(command -v hc || echo "$BIN_DIR/hc")); no se actualiza solo"
    detail "para actualizar: $0 --update"
    return 0
  fi
  if [[ -n "$cur" ]]; then
    info "$cur → actualizando a ${PIN_VERSION:-la última release}"
  else
    info "herdr-core no está instalado: lo instalo (sin sudo, en $BIN_DIR)"
  fi

  install_core
  [[ $DRY_RUN -eq 1 ]] && return 0

  cur="$(core_version)"
  [[ -n "$cur" ]] || die "el instalador terminó pero 'hc --version' no responde; revisá $BIN_DIR"
  ok "$cur disponible en $(command -v hc || echo "$BIN_DIR/hc")"
}

# ----------------------------------------------------------------------------
# 2. Core vivo
# ----------------------------------------------------------------------------
step_start_core() {
  if [[ $DRY_RUN -eq 1 ]]; then
    run hc server start
    return 0
  fi

  local out
  # En Linux, 'hc server status' arranca un core detenido; si ya hay uno, es sólo una lectura.
  if out="$(hc server status --json 2>/dev/null)"; then
    ok "core vivo ($(printf '%s' "$out" | grep -o '"version":"[^"]*"' | head -n1 | cut -d: -f2 | tr -d '"'))"
    return 0
  fi
  info "no hay core corriendo: 'hc server start'"
  run hc server start
  out="$(hc server status --json 2>/dev/null)" || die "'hc server start' no dejó un core que responda"
  ok "core arrancado"
  # El JSON no se imprime entero a propósito: incluye pids y nombres de holder.
  detail "hc server status --json para el detalle"
}

# ----------------------------------------------------------------------------
# 3. Unidad de usuario
# ----------------------------------------------------------------------------
unit_path_expr() {
  local p="$1"
  if [[ "$p" == "$HOME"/* ]]; then printf '%%h/%s' "${p#"$HOME"/}"; else printf '%s' "$p"; fi
}

desired_unit() {
  local hc_bin path_env
  hc_bin="$(unit_path_expr "$(command -v hc || echo "$BIN_DIR/hc")")"
  path_env="$(unit_path_expr "$BIN_DIR"):$(unit_path_expr "$HOME/.npm-global/bin"):$(unit_path_expr "$HOME/.bun/bin"):/usr/local/bin:/usr/bin:/bin"
  cat <<EOF
[Unit]
Description=herdr-core (hc): terminales y agentes que sobreviven a la sesión
Documentation=https://herdr.dev/core/
# Nada lo requiere: ovis, si está, se ordena después con un drop-in sobre su propia unidad
# (install-ovis.sh). Acá sólo se garantiza que en cada boot haya un core.

[Service]
Type=oneshot
RemainAfterExit=yes
# 'hc server start' es idempotente: con el core ya vivo no hace nada, así que reiniciar la
# unidad es seguro y no mata terminales.
ExecStart=$hc_bin server start
TimeoutStartSec=90
# El core es un proceso desprendido: se lo deja fuera del kill del cgroup para que
# 'systemctl --user stop herdr-core' no se lleve puestas las terminales del usuario.
# Para bajar el core hay un camino explícito: 'hc server stop'.
KillMode=process
Environment=PATH=$path_env

[Install]
WantedBy=default.target
EOF
}

step_service() {
  if [[ $WITH_SERVICE -eq 0 ]]; then
    skip "unidad de arranque (--no-service o sin systemd de usuario)"
    return 0
  fi

  local tmp changed=0
  tmp="$(mktemp)"
  # shellcheck disable=SC2064
  trap "rm -f '$tmp'" RETURN
  desired_unit > "$tmp"

  if [[ -f "$UNIT" ]] && cmp -s "$tmp" "$UNIT"; then
    ok "$UNIT ya está al día"
  else
    changed=1
    run mkdir -p "$UNIT_DIR"
    if [[ $DRY_RUN -eq 1 ]]; then
      printf '   %s[dry-run]%s escribir %s\n' "${DIM:-}" "${RESET:-}" "$UNIT"
    else
      if [[ -f "$UNIT" ]]; then
        cp -f "$UNIT" "$UNIT.bak-$(date +%Y%m%dT%H%M%S)"
        prune_backups "$UNIT.bak-*" 3 2>/dev/null || true
      fi
      install -m 0644 "$tmp" "$UNIT"
      ok "unidad escrita en $UNIT"
    fi
  fi
  rm -f "$tmp"

  if [[ $changed -eq 1 ]]; then
    run systemctl --user daemon-reload
  fi
  run systemctl --user enable --now herdr-core.service
  [[ $DRY_RUN -eq 1 ]] && return 0

  systemctl --user is-enabled herdr-core.service >/dev/null 2>&1 \
    || die "herdr-core.service no quedó habilitada"
  systemctl --user is-active herdr-core.service >/dev/null 2>&1 \
    || die "herdr-core.service no quedó activa (systemctl --user status herdr-core)"
  ok "herdr-core.service habilitada y activa"
}

# ----------------------------------------------------------------------------
# 4. Lingering — el core sobrevive al cierre de sesión y al reboot
# ----------------------------------------------------------------------------
linger_state() {
  loginctl show-user "$(id -un)" -p Linger 2>/dev/null | cut -d= -f2 || true
}

step_linger() {
  local state
  state="$(linger_state)"
  if [[ "$state" == "yes" ]]; then
    ok "lingering ya activo para $(id -un)"
    return 0
  fi

  info "pidiendo lingering para $(id -un) (las unidades de usuario siguen sin sesión abierta)"
  # Sin sudo primero: si hay agente polkit funciona; si no, 'sudo -n' evita el pkttyagent.
  if [[ $DRY_RUN -eq 1 ]]; then
    printf '   %s[dry-run]%s loginctl enable-linger %s\n' "${DIM:-}" "${RESET:-}" "$(id -un)"
    return 0
  fi
  loginctl enable-linger "$(id -un)" 2>/dev/null \
    || sudo -n loginctl enable-linger "$(id -un)" 2>/dev/null \
    || true

  state="$(linger_state)"
  if [[ "$state" == "yes" ]]; then
    success "lingering activo"
  else
    warn "no pude activar lingering (Trampa 3 del runbook: falta polkitd o la sesión no tiene pkttyagent)"
    detail "a mano: sudo loginctl enable-linger $(id -un)"
    detail "  o:    sudo apt-get install -y polkitd && loginctl enable-linger $(id -un)"
    detail "sin lingering, la unidad vive mientras exista una sesión abierta"
  fi
}

# ----------------------------------------------------------------------------
# Verificación
# ----------------------------------------------------------------------------
verify() {
  [[ $DRY_RUN -eq 1 ]] && { info "verificación omitida en dry-run"; return 0; }

  local out
  out="$(hc server status --json 2>/dev/null)" || die "hc server status no responde"
  printf '%s' "$out" | grep -q '"version":"[0-9]' || die "el status del core no reporta versión"
  printf '%s' "$out" | grep -q '"keeps_running_after_logout":true' \
    || warn "el core no reporta keeps_running_after_logout: revisá el lingering"

  if [[ $WITH_SERVICE -eq 1 ]]; then
    systemctl --user is-enabled herdr-core.service >/dev/null 2>&1 || die "herdr-core.service no está habilitada"
    systemctl --user is-active  herdr-core.service >/dev/null 2>&1 || die "herdr-core.service no está activa"
  fi
  success "herdr-core $(core_version | cut -d' ' -f2) vivo"
  if [[ $WITH_SERVICE -eq 1 ]]; then
    if [[ "$(linger_state)" == "yes" ]]; then
      success "arranca solo después de un reboot (herdr-core.service + lingering)"
    else
      warn "herdr-core.service queda habilitada, pero sin lingering sólo arranca con una sesión abierta"
      detail "completalo con: sudo loginctl enable-linger $(id -un)"
    fi
  fi
}

# ----------------------------------------------------------------------------
# Main
# ----------------------------------------------------------------------------
preflight
step "herdr-core (hc)"
step_binary
step_start_core
step_service
step_linger
verify
