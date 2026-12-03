#!/usr/bin/env bash
# output.sh — paleta y helpers de salida compartidos por la familia de scripts.
#
# Uso (desde cualquier script del mismo directorio):
#   SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
#   # shellcheck source=output.sh
#   . "$SCRIPT_DIR/output.sh"
#
# Sin terminal interactiva (o con NO_COLOR=1) los colores quedan vacíos, así que
# los logs redirigidos a archivo o pipe salen limpios, sin secuencias ANSI.
#
# Este archivo no define `set -euo pipefail`: lo decide cada script que lo sourcea.

if [[ -t 1 && -z "${NO_COLOR:-}" ]]; then
  RED=$'\033[0;31m'
  GREEN=$'\033[0;32m'
  YELLOW=$'\033[1;33m'
  BLUE=$'\033[0;34m'
  CYAN=$'\033[0;36m'
  BOLD=$'\033[1m'
  DIM=$'\033[2m'
  RESET=$'\033[0m'
else
  RED='' GREEN='' YELLOW='' BLUE='' CYAN='' BOLD='' DIM='' RESET=''
fi

# ── Mensajes con etiqueta ────────────────────────────────────────────────────
info()    { printf '%s%s[INFO]%s  %s\n'  "$CYAN"   "$BOLD" "$RESET" "$*"; }
success() { printf '%s%s[OK]%s    %s\n'  "$GREEN"  "$BOLD" "$RESET" "$*"; }
warn()    { printf '%s%s[WARN]%s  %s\n'  "$YELLOW" "$BOLD" "$RESET" "$*" >&2; }
error()   { printf '%s%s[ERROR]%s %s\n'  "$RED"    "$BOLD" "$RESET" "$*" >&2; }

# ── Encabezado de fase ───────────────────────────────────────────────────────
step() {
  printf '\n%s%s══════════════════════════════════════%s\n' "$BLUE" "$BOLD" "$RESET"
  printf '%s%s  %s%s\n' "$BLUE" "$BOLD" "$*" "$RESET"
  printf '%s%s══════════════════════════════════════%s\n' "$BLUE" "$BOLD" "$RESET"
}

# ── Poda de backups ────────────────────────────────────────────────
# Cada corrida deja un .bak nuevo. Sin poda se acumulan para siempre, así que
# se conservan los <keep> más recientes (el timestamp va en el nombre).
# Uso: prune_backups "$ARCHIVO.bak-*" 3
prune_backups() {
  local pattern="$1" keep="${2:-3}"
  local -a files=()
  local f
  # compgen -G expande el glob sin depender de nullglob ni de word splitting.
  mapfile -t files < <(compgen -G "$pattern" || true)
  (( ${#files[@]} > keep )) || return 0
  while IFS= read -r f; do
    [[ -n "$f" ]] && rm -f "$f"
  done < <(printf '%s\n' "${files[@]}" | sort -r | tail -n +$((keep + 1)))
  return 0
}

# ── Vocabulario usado por los instaladores (compatibilidad) ──────────────────
say()  { info "$*"; }
skip() { printf '   %s- omitido:%s %s\n' "$DIM" "$RESET" "$*"; }
detail() { printf '   %s\n' "$*"; }
ok()   { printf '   %s=%s %s\n' "$GREEN" "$RESET" "$*"; }
die()  { error "$*"; exit 1; }
