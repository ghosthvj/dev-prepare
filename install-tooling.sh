#!/usr/bin/env bash
# Instalación del tooling base para desarrollo sobre Debian.
# Cubre: cadena de compilación (módulos nativos de Node), linter de bash,
# cliente de SQLite, yq (YAML, v3 de Debian + v4 de mikefarah vía Go),
# uv (Python) y alta del usuario en el grupo docker.
#
# Uso:  sudo ./install-tooling.sh                      -> instala lo que falte
#       sudo ./install-tooling.sh --dry-run            -> muestra qué haría, sin tocar nada
#       sudo ./install-tooling.sh --skip-docker-group  -> sin tocar el grupo docker
#
# Idempotente: correrlo dos veces no hace nada la segunda vez.
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=output.sh
if [[ -r "$SCRIPT_DIR/output.sh" ]]; then
  . "$SCRIPT_DIR/output.sh"
else
  say()  { printf '>> %s\n' "$*"; }
  warn() { printf 'Aviso: %s\n' "$*" >&2; }
  ok()   { printf '   = %s\n' "$*"; }
  skip() { printf '   - omitido: %s\n' "$*"; }
  die()  { printf 'Error: %s\n' "$*" >&2; exit 1; }
fi




# ----------------------------------------------------------------------------
# Argumentos
# ----------------------------------------------------------------------------
DRY_RUN=0
SKIP_DOCKER_GROUP=0

while [[ $# -gt 0 ]]; do
  case "$1" in
    --dry-run)           DRY_RUN=1 ;;
    --skip-docker-group) SKIP_DOCKER_GROUP=1 ;;
    -h|--help)
      sed -n '2,10p' "$0" | sed 's/^# \{0,1\}//'
      exit 0 ;;
    *) echo "Opción desconocida: $1 (usá --help)" >&2; exit 1 ;;
  esac
  shift
done

# ----------------------------------------------------------------------------
# Privilegios y usuario destino
# ----------------------------------------------------------------------------
if [[ $DRY_RUN -eq 0 && $EUID -ne 0 ]]; then
  echo "Ejecuta el script con sudo: sudo $0 [--dry-run] [--skip-docker-group]" >&2
  exit 1
fi

TARGET_USER="${SUDO_USER:-${USER:-root}}"
TARGET_HOME="$(getent passwd "$TARGET_USER" | cut -d: -f6)"
[[ -n "$TARGET_HOME" ]] || { echo "No pude resolver el home de $TARGET_USER" >&2; exit 1; }


run() {
  if [[ $DRY_RUN -eq 1 ]]; then
    printf '   [dry-run] %s\n' "$*"
  else
    "$@"
  fi
}

# jq va explícito: el 'yq' de Debian es el wrapper de kislyuk y lo necesita para
# funcionar. Antes solo llegaba de rebote por install-node.sh, así que correr este
# script aislado dejaba /usr/bin/yq roto.
APT_PKGS=(build-essential libssl-dev pkg-config shellcheck sqlite3 jq yq)

say "Usuario destino: $TARGET_USER ($TARGET_HOME)"

# ----------------------------------------------------------------------------
# 1) Paquetes de apt (solo los que falten)
# ----------------------------------------------------------------------------
say "Revisando paquetes..."
MISSING=()
for pkg in "${APT_PKGS[@]}"; do
  if dpkg -s "$pkg" >/dev/null 2>&1; then
    printf '   = %-18s ya instalado\n' "$pkg"
  else
    printf '   + %-18s falta\n' "$pkg"
    MISSING+=("$pkg")
  fi
done

if [[ ${#MISSING[@]} -eq 0 ]]; then
  say "Nada que instalar por apt."
else
  say "Instalando: ${MISSING[*]}"
  run apt-get update
  run apt-get install -y "${MISSING[@]}"
fi

# ----------------------------------------------------------------------------
# 2) uv (instalación por usuario, sin tocar el python del sistema)
# ----------------------------------------------------------------------------
say "Revisando uv..."
UV_BIN="$TARGET_HOME/.local/bin/uv"
if [[ -x "$UV_BIN" ]]; then
  printf '   = %-18s ya instalado (%s)\n' uv "$UV_BIN"
elif command -v uv >/dev/null 2>&1; then
  printf '   = %-18s ya instalado (%s)\n' uv "$(command -v uv)"
else
  say "Instalando uv para $TARGET_USER..."
  command -v curl >/dev/null || die "falta curl para descargar uv"
  # Se descarga a un archivo y se valida antes de ejecutarlo: 'curl | sh' corría
  # cualquier cosa que devolviera el servidor (un 404 en HTML incluido).
  UV_INSTALLER="$(mktemp)"
  if ! curl -fsSL --retry 2 -o "$UV_INSTALLER" https://astral.sh/uv/install.sh; then
    rm -f "$UV_INSTALLER"
    die "no pude descargar el instalador de uv"
  fi
  if [[ ! -s "$UV_INSTALLER" ]] || [[ "$(head -c 2 "$UV_INSTALLER")" != "#!" ]]; then
    rm -f "$UV_INSTALLER"
    die "el instalador de uv descargado no es un script válido (¿página de error?)"
  fi
  chmod 644 "$UV_INSTALLER"   # lo lee el usuario destino, no root
  run sudo -u "$TARGET_USER" -H sh "$UV_INSTALLER"
  rm -f "$UV_INSTALLER"
fi

# ----------------------------------------------------------------------------
# 3) yq v4 (mikefarah) compilado con Go, en ~/.local/bin para que gane en el PATH
#    Ojo: el 'yq' de Debian es kislyuk v3 (envuelve jq). Son CLIs distintas.
# ----------------------------------------------------------------------------
say "Revisando yq v4 (mikefarah)..."
YQ4_BIN="$TARGET_HOME/.local/bin/yq"
GO_BIN="$(command -v go 2>/dev/null || true)"
if [[ -z "$GO_BIN" && -x /usr/local/go/bin/go ]]; then
  GO_BIN=/usr/local/go/bin/go
fi

if [[ -x "$YQ4_BIN" ]] && "$YQ4_BIN" --version 2>/dev/null | grep -q 'version v4'; then
  printf '   = %-18s ya instalado (%s)\n' "yq v4" "$("$YQ4_BIN" --version)"
elif [[ -z "$GO_BIN" || ! -x "$GO_BIN" ]]; then
  warn "no encontré go (ver install-go.sh): se omite yq v4"
else
  say "Compilando yq v4 con $("$GO_BIN" version | awk '{print $3}')..."
  run sudo -u "$TARGET_USER" -H env \
    "GOBIN=$TARGET_HOME/.local/bin" \
    "GOPATH=$TARGET_HOME/go" \
    "$GO_BIN" install github.com/mikefarah/yq/v4@latest
fi

# ----------------------------------------------------------------------------
# 4) Grupo docker (evita el "permission denied" del socket)
# ----------------------------------------------------------------------------
say "Revisando grupo docker..."
if [[ $SKIP_DOCKER_GROUP -eq 1 ]]; then
  say "   omitido (--skip-docker-group)"
elif id -nG "$TARGET_USER" 2>/dev/null | tr ' ' '\n' | grep -qx docker; then
  printf '   = %-18s %s ya pertenece a docker\n' docker "$TARGET_USER"
  warn "si 'docker info' te sigue fallando, esa terminal es anterior al alta: cerrá sesión o usá 'newgrp docker'"
elif ! getent group docker >/dev/null 2>&1; then
  say "docker no está instalado; se omite el grupo (nada que configurar)"
else
  say "Agregando $TARGET_USER al grupo docker..."
  run usermod -aG docker "$TARGET_USER"
fi

# ----------------------------------------------------------------------------
# 4) Verificación
# ----------------------------------------------------------------------------
if [[ $DRY_RUN -eq 1 ]]; then
  say "Verificación: omitida (--dry-run)"
else
  say "Verificando instalación..."
  for pkg in "${APT_PKGS[@]}"; do
    dpkg -s "$pkg" >/dev/null 2>&1 || die "no quedó instalado: $pkg"
  done

  echo "   gcc:        $(gcc -dumpfullversion 2>/dev/null || echo '?')"
  echo "   make:       $(make --version 2>/dev/null | head -n1)"
  echo "   pkg-config: $(pkg-config --version 2>/dev/null || echo '?')"
  echo "   shellcheck: $(shellcheck --version 2>/dev/null | awk '/version:/{print $2}')"
  echo "   sqlite3:    $(sqlite3 --version 2>/dev/null | awk '{print $1}')"
  echo "   yq v3:      $(/usr/bin/yq --version 2>/dev/null)  (/usr/bin/yq, Debian)"
  if [[ -x "$YQ4_BIN" ]] && "$YQ4_BIN" --version 2>/dev/null | grep -q 'version v4'; then
    echo "   yq v4:      $("$YQ4_BIN" --version)  ($YQ4_BIN, gana en PATH)"
  else
    warn "yq v4 no quedó disponible en $YQ4_BIN"
  fi
  if [[ -x "$UV_BIN" ]]; then
    echo "   uv:         $("$UV_BIN" --version 2>/dev/null)"
  elif command -v uv >/dev/null 2>&1; then
    echo "   uv:         $(uv --version 2>/dev/null)"
  else
    warn "uv no quedó disponible en $UV_BIN ni en PATH"
  fi

  if [[ $SKIP_DOCKER_GROUP -eq 0 ]] && getent group docker >/dev/null 2>&1 \
     && ! id -nG "$TARGET_USER" | tr ' ' '\n' | grep -qx docker; then
    warn "$TARGET_USER no quedó en el grupo docker"
  fi

  # Acceso real al daemon: sudo -u rehace los grupos desde /etc/group, así que
  # esto verifica el estado del sistema aunque la terminal actual tenga credenciales viejas.
  if command -v docker >/dev/null 2>&1; then
    if DOCKER_VER=$(sudo -u "$TARGET_USER" -H docker info --format '{{.ServerVersion}}' 2>/dev/null); then
      echo "   docker:     accesible (server $DOCKER_VER)"
    else
      warn "docker no accesible como $TARGET_USER (¿daemon apagado o grupo sin aplicar?)"
    fi
  fi

  echo
  say "Linteando los instaladores propios (ahora que hay shellcheck)..."
  for script in "$TARGET_HOME"/install-*.sh; do
    [[ -f "$script" ]] || continue
    if shellcheck -S warning "$script"; then
      printf '   ok  %s\n' "$(basename "$script")"
    else
      printf '   !!  %s (revisar arriba)\n' "$(basename "$script")"
    fi
  done
fi

# ----------------------------------------------------------------------------
# Cierre
# ----------------------------------------------------------------------------
cat <<EOF

Listo. Pendiente de tu lado:
  · El grupo docker recién aplica al volver a entrar (o 'newgrp docker' en esta terminal).
  · uv instala binarios en $TARGET_HOME/.local/bin: asegurate de que esté en el PATH
    (el instalador de uv agrega el export a tu profile si hace falta).
  · 'yq' ahora resuelve a la v4 (mikefarah) porque ~/.local/bin va antes que /usr/bin.
    La v3 (kislyuk, envuelve jq) sigue en /usr/bin/yq si la necesitás.
EOF
