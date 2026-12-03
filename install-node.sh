#!/usr/bin/env bash
# Instalación de Node.js + pnpm en Debian usando los binarios oficiales de nodejs.org
# Uso:  sudo ./install-node.sh            -> última versión LTS
#       sudo ./install-node.sh current    -> última versión "Current"
#       sudo ./install-node.sh 22         -> última 22.x
#       sudo ./install-node.sh 24.22.1    -> versión exacta
# Variable opcional: PNPM_VERSION=10.4.0 sudo -E ./install-node.sh
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=output.sh
if [[ -r "$SCRIPT_DIR/output.sh" ]]; then
  . "$SCRIPT_DIR/output.sh"
else
  say()  { printf '>> %s\n' "$*"; }
  warn() { printf 'Aviso: %s\n' "$*" >&2; }
  die()  { printf 'Error: %s\n' "$*" >&2; exit 1; }
fi


if [[ $EUID -ne 0 ]]; then
  echo "Ejecuta el script con sudo: sudo $0 [lts|current|mayor|versión]" >&2
  exit 1
fi

TARGET_USER="${SUDO_USER:-root}"
TARGET_HOME="$(getent passwd "$TARGET_USER" | cut -d: -f6)"
BASE="https://nodejs.org/dist"
INSTALL_DIR="/usr/local/lib/nodejs"

# --- Prerrequisitos ---
say "Instalando dependencias..."
apt-get update
apt-get install -y wget tar xz-utils jq ca-certificates

# --- Arquitectura ---
case "$(dpkg --print-architecture)" in
  amd64) ARCH="x64" ;;
  arm64) ARCH="arm64" ;;
  armhf) ARCH="armv7l" ;;
  *) die "Arquitectura no soportada: $(dpkg --print-architecture)" ;;
esac

# --- Resolver versión ---
REQ="${1:-lts}"
INDEX="$(wget -qO- "$BASE/index.json")"
case "$REQ" in
  lts)     VERSION="$(jq -r '[.[] | select(.lts != false)][0].version' <<<"$INDEX")" ;;
  current) VERSION="$(jq -r '.[0].version' <<<"$INDEX")" ;;
  *.*.*)   VERSION="v${REQ#v}" ;;
  *)       VERSION="$(jq -r --arg p "v${REQ#v}." '[.[] | select(.version | startswith($p))][0].version' <<<"$INDEX")" ;;
esac
if [[ -z "$VERSION" || "$VERSION" == "null" ]]; then
  die "No se encontró la versión '$REQ'."
fi
FILE="node-${VERSION}-linux-${ARCH}.tar.xz"
say "Instalando Node.js ${VERSION} (${ARCH})"

# --- Descarga y verificación SHA256 ---
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
wget -q --show-progress -O "$TMP/$FILE" "$BASE/$VERSION/$FILE"
wget -qO "$TMP/SHASUMS256.txt" "$BASE/$VERSION/SHASUMS256.txt"
(cd "$TMP" && grep " ${FILE}\$" SHASUMS256.txt | sha256sum -c -) \
  || { die "el checksum no coincide."; }

# --- Instalación en /usr/local/lib/nodejs/<versión> ---
mkdir -p "$INSTALL_DIR"
rm -rf "${INSTALL_DIR:?}/node-${VERSION}"
tar -C "$INSTALL_DIR" -xJf "$TMP/$FILE" --no-same-owner
ln -sfn "$INSTALL_DIR/node-${VERSION}-linux-${ARCH}" "$INSTALL_DIR/current"

# Enlaces en /usr/local/bin (funcionan también en sudo, cron, etc.)
for bin in node npm npx; do
  ln -sf "$INSTALL_DIR/current/bin/$bin" "/usr/local/bin/$bin"
done

# --- pnpm (instalación global con npm) ---
PNPM_PKG="pnpm@${PNPM_VERSION:-latest}"
say "Instalando ${PNPM_PKG}..."
/usr/local/bin/npm install -g "$PNPM_PKG"
ln -sf "$INSTALL_DIR/current/bin/pnpm" /usr/local/bin/pnpm
ln -sf "$INSTALL_DIR/current/bin/pnpx" /usr/local/bin/pnpx 2>/dev/null || true

# Limpiar versiones antiguas de Node: se conservan las 2 más recientes.
# Antes se borraba todo lo que no fuera la versión recién instalada, así que
# re-correr con otra versión eliminaba el toolchain anterior sin aviso.
mapfile -t NODE_VIEJOS < <(find "$INSTALL_DIR" -mindepth 1 -maxdepth 1 -type d -name 'node-*' \
  -printf '%T@ %p\n' | sort -rn | awk 'NR>2 {print $2}')
if (( ${#NODE_VIEJOS[@]} > 0 )); then
  for d in "${NODE_VIEJOS[@]}"; do
    say "eliminando versión antigua: $(basename "$d")"
    rm -rf "$d"
  done
fi

# --- Entorno de pnpm para el usuario (binarios globales) ---
PROFILE="$TARGET_HOME/.profile"
if ! grep -q 'PNPM_HOME=' "$PROFILE" 2>/dev/null; then
  cat >> "$PROFILE" <<'EOF'

# pnpm
export PNPM_HOME="$HOME/.local/share/pnpm"
case ":$PATH:" in
  *":$PNPM_HOME:"*) ;;
  *) export PATH="$PNPM_HOME:$PATH" ;;
esac
EOF
  # Solo el dueño: 'user:user' asume un grupo homónimo que no siempre existe.
  chown "$TARGET_USER" "$PROFILE"
fi

# --- Verificación ---
say "Verificando instalación..."
echo "node: $(node -v)"
echo "npm:  $(npm -v)"
echo "pnpm: $(pnpm -v)"

cat <<EOF

Listo. Para cargar el entorno de pnpm en esta terminal ejecuta:
  source ~/.profile
(o cierra sesión y vuelve a entrar).
EOF
