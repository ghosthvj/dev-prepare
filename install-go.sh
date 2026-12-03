#!/usr/bin/env bash
# Instalación de Go en Debian (basado en shape.host/resources/como-instalar-go-en-debian-12)
# Uso:  sudo ./install-go.sh            -> instala la última versión estable
#       sudo ./install-go.sh 1.22.5     -> instala una versión concreta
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
  echo "Ejecuta el script con sudo: sudo $0 [versión]" >&2
  exit 1
fi

# Usuario real que configurará su entorno (GOPATH, ~/.profile)
TARGET_USER="${SUDO_USER:-root}"
TARGET_HOME="$(getent passwd "$TARGET_USER" | cut -d: -f6)"

# --- Prerrequisitos ---
say "Actualizando índices e instalando dependencias..."
# Sin 'apt-get upgrade': un upgrade completo y desatendido arrastra kernel y libc,
# deja el sistema pidiendo reinicio y puede cortar la sesión en curso. Alcanza con
# los índices al día y los paquetes que este script necesita.
apt-get update
apt-get install -y wget tar ca-certificates

# --- Arquitectura ---
case "$(dpkg --print-architecture)" in
  amd64) ARCH="amd64" ;;
  arm64) ARCH="arm64" ;;
  armhf) ARCH="armv6l" ;;
  i386)  ARCH="386" ;;
  *) die "Arquitectura no soportada: $(dpkg --print-architecture)" ;;
esac

# --- Versión (argumento o la última estable) ---
if [[ -n "${1:-}" ]]; then
  VERSION="go${1#go}"
else
  # sed en lugar de head: 'head -n1' cierra el pipe antes de tiempo y, con
  # pipefail, el SIGPIPE de wget aborta el script.
  VERSION="$(wget -qO- 'https://go.dev/VERSION?m=text' | sed -n '1p')"
fi
FILE="${VERSION}.linux-${ARCH}.tar.gz"
URL="https://go.dev/dl/${FILE}"
say "Instalando ${VERSION} (${ARCH})"

# --- Descarga y verificación ---
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
wget -q --show-progress -O "$TMP/$FILE" "$URL"

EXPECTED="$(wget -qO- "https://go.dev/dl/?mode=json&include=all" \
  | grep -A8 "\"filename\": \"${FILE}\"" | grep '"sha256"' | sed -n '1p' | cut -d'"' -f4 || true)"
if [[ -n "$EXPECTED" ]]; then
  echo "${EXPECTED}  $TMP/$FILE" | sha256sum -c - >/dev/null \
    && say "Checksum SHA256 verificado." \
    || die "el checksum no coincide."
else
  # Antes se instalaba sin verificar y solo se avisaba: un tarball truncado o
  # alterado pasaba igual. Ahora falla, salvo que se pida explícitamente.
  if [[ "${GO_ALLOW_UNVERIFIED:-0}" == "1" ]]; then
    warn "sin checksum verificable: se instala igual por GO_ALLOW_UNVERIFIED=1"
  else
    die "no pude obtener el SHA256 de ${FILE}; reintentá o forzá con GO_ALLOW_UNVERIFIED=1"
  fi
fi

# --- Instalación en /usr/local ---
# Se extrae primero en un directorio temporal y recién después se reemplaza:
# si el tar falla, el Go que ya estaba instalado sigue intacto (antes se hacía
# rm -rf /usr/local/go antes de extraer, así que un fallo dejaba sin Go).
GO_STAGE="/usr/local/go.stage.$$"
rm -rf "$GO_STAGE"
mkdir -p "$GO_STAGE"
if ! tar -C "$GO_STAGE" --strip-components=1 -xzf "$TMP/$FILE"; then
  rm -rf "$GO_STAGE"
  die "no pude extraer $FILE; el Go anterior quedó intacto en /usr/local/go"
fi
if [[ -e /usr/local/go ]]; then
  mv /usr/local/go "/usr/local/go.old.$$"
fi
mv "$GO_STAGE" /usr/local/go
rm -rf "/usr/local/go.old.$$"

# --- PATH global (/etc/profile.d/go.sh) ---
cat > /etc/profile.d/go.sh <<'EOF'
# Guarda contra duplicados: sin ella, cada 'source' de este archivo agrega otra
# entrada al PATH de la sesión.
case ":$PATH:" in
  *:/usr/local/go/bin:*) ;;
  *) export PATH="$PATH:/usr/local/go/bin" ;;
esac
EOF
chmod +x /etc/profile.d/go.sh

# --- Espacio de trabajo y variables del usuario ---
sudo -u "$TARGET_USER" mkdir -p "$TARGET_HOME"/go/{bin,pkg,src}

PROFILE="$TARGET_HOME/.profile"
if ! grep -q 'GOPATH=' "$PROFILE" 2>/dev/null; then
  cat >> "$PROFILE" <<'EOF'

# Go
export GOPATH=$HOME/go
export GOBIN=$GOPATH/bin
export PATH=$PATH:$GOBIN
EOF
  # Solo el dueño: 'user:user' asume un grupo homónimo que no siempre existe.
  chown "$TARGET_USER" "$PROFILE"
fi

# --- Verificación ---
say "Verificando instalación..."
/usr/local/go/bin/go version

cat <<EOF

Listo. Para usar Go en esta terminal ejecuta:
  source /etc/profile.d/go.sh && source ~/.profile
(o cierra sesión y vuelve a entrar).
EOF
