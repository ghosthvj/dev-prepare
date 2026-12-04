#!/usr/bin/env bash
# tests/guards.sh — fija lo que no se puede romper en install-herdr-core.sh e install-ovis.sh.
#
# Cubre las dos mitades del "fail closed" de ovis (el guard de la unidad), que el env
# conserve lo que ya había, la validación de --route, que un fallo de escritura no se
# reporte como éxito y el cableado del bootstrap.
#
# Uso:  bash tests/guards.sh        (no toca systemd, ni el core, ni ovis)
set -uo pipefail

REPO="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
OVIS="$REPO/install-ovis.sh"
HERDR_CORE="$REPO/install-herdr-core.sh"
BOOTSTRAP="$REPO/bootstrap.sh"

pass=0
fail=0
check() { # check <descripción> <esperado: 0|1> <comando...>
  local desc="$1" want="$2"; shift 2
  local got=0
  "$@" >/dev/null 2>&1 || got=$?
  if [[ "$want" == "any" || "$got" == "$want" ]]; then
    printf '  ok   %s\n' "$desc"; pass=$((pass + 1))
  else
    printf '  FAIL %s (exit %s, esperaba %s)\n' "$desc" "$got" "$want"; fail=$((fail + 1))
  fi
}

eq() { # eq <descripción> <esperado> <obtenido>
  if [[ "$2" == "$3" ]]; then
    printf '  ok   %s\n' "$1"; pass=$((pass + 1))
  else
    printf '  FAIL %s (esperaba "%s", obtuve "%s")\n' "$1" "$2" "$3"; fail=$((fail + 1))
  fi
}

assert_contains() { # assert_contains <descripción> <archivo> <texto>
  if grep -qF -- "$3" "$2"; then
    printf '  ok   %s\n' "$1"; pass=$((pass + 1))
  else
    printf '  FAIL %s (falta "%s")\n' "$1" "$3"; fail=$((fail + 1))
  fi
}

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

# ---------------------------------------------------------------------------
# Helpers mínimos para reusar las funciones de install-ovis.sh sin correr el main
# ---------------------------------------------------------------------------
ok()     { :; }
warn()   { :; }
info()   { :; }
detail() { :; }
die()    { printf '%s\n' "$*" >&2; exit 1; }
have()   { command -v "$1" >/dev/null 2>&1; }
# lo leen las funciones de install-ovis.sh que se evalúan acá abajo
# shellcheck disable=SC2034
FORCE_HOST=""
# lo leen las funciones de install-ovis.sh que se evalúan acá abajo
# shellcheck disable=SC2034
DRY_RUN=0

fn() { sed -n "/^$2() {/,/^}/p" "$1"; }

eval "$(fn "$REPO/install-ovis.sh" env_upsert)"
eval "$(fn "$REPO/install-ovis.sh" env_get)"
eval "$(fn "$REPO/install-ovis.sh" env_has)"
eval "$(fn "$REPO/install-ovis.sh" gen_token)"
eval "$(fn "$REPO/install-ovis.sh" ensure_env_file)"
eval "$(fn "$REPO/install-ovis.sh" ensure_env_values)"
eval "$(fn "$REPO/install-ovis.sh" unit_path_expr)"
eval "$(fn "$REPO/install-ovis.sh" desired_plugin_unit)"
eval "$(fn "$REPO/install-ovis.sh" write_file_if_changed)"

# ---------------------------------------------------------------------------
# S1 — fail closed: ninguna variante del guard deja servir sin token a la LAN
# ---------------------------------------------------------------------------
printf '\nS1 fail closed (guard de la unidad)\n'

mkdir -p "$TMP/cfg"
desired_plugin_unit "$TMP/cfg" > "$TMP/plugin.service"
GUARD="$TMP/plugin-guard.sh"
python3 - "$TMP/plugin.service" "$GUARD" <<'PY'
import sys, pathlib
line = [l for l in pathlib.Path(sys.argv[1]).read_text().splitlines() if l.startswith('ExecStartPre=/bin/sh -c')][0]
pathlib.Path(sys.argv[2]).write_text(line.split("-c '", 1)[1].rsplit("'", 1)[0].replace('$$', '$'))
PY

check "plugin: loopback sin token arranca"        0 env -i HOST=127.0.0.1 /bin/sh "$GUARD"
check "plugin: 0.0.0.0 sin token se niega"        1 env -i HOST=0.0.0.0 /bin/sh "$GUARD"
check "plugin: 0.0.0.0 con token arranca"         0 env -i HOST=0.0.0.0 OVIS_TOKEN=x /bin/sh "$GUARD"
check "plugin: 0.0.0.0 con token vacío se niega"  1 env -i HOST=0.0.0.0 OVIS_TOKEN= /bin/sh "$GUARD"
check "plugin: token legacy aceptado"             0 env -i HOST=0.0.0.0 HERDR_WEB_TOKEN=x /bin/sh "$GUARD"

# Variante del instalador: el guard vive en el drop-in y lee ~/.config/ovis/env.
python3 - "$OVIS" "$TMP/installer-guard.sh" <<'PY'
import sys, pathlib
s = pathlib.Path(sys.argv[1]).read_text()
line = [l for l in s.splitlines() if l.startswith('ExecStartPre=') and '.config/ovis/env' in l][0]
pathlib.Path(sys.argv[2]).write_text(line.split("-c '", 1)[1].rsplit("'", 1)[0].replace('$$', '$'))
PY
GUARD_I="$TMP/installer-guard.sh"
FAKE_HOME="$TMP/fakehome"
mkdir -p "$FAKE_HOME/.config/ovis"
check "instalador: sin env file se niega"      1 env -i HOME="$FAKE_HOME" /bin/sh "$GUARD_I"
printf 'HOST=127.0.0.1\n' > "$FAKE_HOME/.config/ovis/env"
check "instalador: loopback sin token arranca" 0 env -i HOME="$FAKE_HOME" /bin/sh "$GUARD_I"
printf 'HOST=192.168.1.9\n' > "$FAKE_HOME/.config/ovis/env"
check "instalador: LAN sin token se niega"     1 env -i HOME="$FAKE_HOME" /bin/sh "$GUARD_I"
printf 'HOST=192.168.1.9\nOVIS_TOKEN=\n' > "$FAKE_HOME/.config/ovis/env"
check "instalador: LAN con token vacío se niega" 1 env -i HOME="$FAKE_HOME" /bin/sh "$GUARD_I"
printf 'HOST=192.168.1.9\nOVIS_TOKEN=abc\n' > "$FAKE_HOME/.config/ovis/env"
check "instalador: LAN con token arranca"      0 env -i HOME="$FAKE_HOME" /bin/sh "$GUARD_I"

# ---------------------------------------------------------------------------
# S2 — el env conserva lo que ya había y queda en 0600
# ---------------------------------------------------------------------------
printf '\nS2 env de ovis (preservación y permisos)\n'

ENVF="$TMP/env2"
mkdir -p "$TMP"
printf 'HOST=0.0.0.0\n# comentario\nEXTRA=keep\nHERDR_WEB_TOKEN=t0k\n' > "$ENVF"
ensure_env_file "$ENVF" >/dev/null
ensure_env_values "$ENVF" >/dev/null
env_upsert "$ENVF" OVIS_RUNTIME herdr-core
env_upsert "$ENVF" OVIS_RUNTIME herdr-core   # idempotente: no duplica
eq "env en 0600"                     600                "$(stat -c%a "$ENVF")"
eq "HOST existente se respeta"       0.0.0.0            "$(env_get "$ENVF" HOST)"
eq "claves ajenas sobreviven"        keep               "$(env_get "$ENVF" EXTRA)"
eq "sin claves duplicadas"           1                  "$(grep -c '^OVIS_RUNTIME=' "$ENVF")"
eq "no genera token si ya hay uno"   ""                 "$(env_get "$ENVF" OVIS_TOKEN)"

# Equipo nuevo: sin env previo, ovis tiene que quedar en todas las IPs y con token.
ENVF3="$TMP/env4"
ensure_env_file "$ENVF3" >/dev/null
ensure_env_values "$ENVF3" >/dev/null
eq "env nuevo: HOST=0.0.0.0 (todas las IPs)"  0.0.0.0  "$(env_get "$ENVF3" HOST)"
eq "env nuevo: PORT=7317"                     7317     "$(env_get "$ENVF3" PORT)"
if [[ "$(env_get "$ENVF3" OVIS_TOKEN)" =~ ^[0-9a-f]{64}$ ]]; then
  printf '  ok   %s\n' "env nuevo: token obligatorio generado"; pass=$((pass + 1))
else
  printf '  FAIL %s\n' "env nuevo sin token con HOST abierto"; fail=$((fail + 1))
fi

# --host mueve un HOST ya escrito; sin --host no se toca.
FORCE_HOST="127.0.0.1"
ensure_env_values "$ENVF3" >/dev/null
eq "--host 127.0.0.1 pisa el HOST"            127.0.0.1 "$(env_get "$ENVF3" HOST)"
# shellcheck disable=SC2034  # lo consume ensure_env_values
FORCE_HOST=""
ensure_env_values "$ENVF3" >/dev/null
eq "sin --host no se toca el HOST existente"  127.0.0.1 "$(env_get "$ENVF3" HOST)"

ENVF2="$TMP/env3"
printf 'HOST=192.168.1.9\n' > "$ENVF2"
ensure_env_values "$ENVF2" >/dev/null
TOK="$(env_get "$ENVF2" OVIS_TOKEN)"
if [[ "$TOK" =~ ^[0-9a-f]{64}$ ]]; then
  printf '  ok   %s\n' "LAN sin token: genera OVIS_TOKEN de 64 hex"; pass=$((pass + 1))
else
  printf '  FAIL %s\n' "no generó token válido para LAN"; fail=$((fail + 1))
fi

# ---------------------------------------------------------------------------
# S3 — --route se valida (bogus, vacío, OVIS_ROUTE inválido)
# ---------------------------------------------------------------------------
printf '\nS3 validación de --route\n'
check "--route bogus corta"      1 bash "$OVIS" --route bogus --dry-run
check "--route= vacío corta"     1 bash "$OVIS" --route= --dry-run
check "OVIS_ROUTE inválido corta" 1 env OVIS_ROUTE=bogus bash "$OVIS" --dry-run
check "--host vacío corta"       1 bash "$OVIS" --host= --dry-run
check "--host sin valor corta"   1 bash "$OVIS" --host --dry-run
assert_contains "ruta plugin sin 'herdr' tiene guard" "$OVIS" 'have herdr || die'
assert_contains "config-dir no muere sin mensaje"     "$OVIS" 'plugin_config_dir || true'

# ---------------------------------------------------------------------------
# S4 — un fallo de escritura no se reporta como éxito
# ---------------------------------------------------------------------------
printf '\nS4 fallo de escritura\n'
RO="$TMP/ro"
mkdir -p "$RO"
chmod 500 "$RO"
out="$(printf 'x\n' | write_file_if_changed "$RO/f" "prueba" 0644 2>&1)"
rc=$?
chmod 700 "$RO"
if [[ $rc -ne 0 && ! -f "$RO/f" && "$out" != *"escrito"* ]]; then
  printf '  ok   %s\n' "escritura imposible: exit $rc, sin mensaje de éxito"; pass=$((pass+1))
else
  printf '  FAIL %s\n' "escritura imposible reportó éxito (exit $rc)"; fail=$((fail+1))
fi
# y el camino feliz sigue funcionando
printf 'x\n' | write_file_if_changed "$TMP/ok.txt" "prueba" 0644 >/dev/null
if [[ -f "$TMP/ok.txt" ]]; then
  printf '  ok   %s\n' "camino feliz escribe"; pass=$((pass + 1))
else
  printf '  FAIL %s\n' "no escribió"; fail=$((fail + 1))
fi

# ---------------------------------------------------------------------------
# S5 — cableado del bootstrap y ayuda completa
# ---------------------------------------------------------------------------
printf '\nS5 bootstrap\n'
check "--help responde"                 0 bash "$BOOTSTRAP" --help
assert_contains "--help menciona --skip-ovis"   <(bash "$BOOTSTRAP" --help) "--skip-ovis"
assert_contains "--help completa la última frase" <(bash "$BOOTSTRAP" --help) "son idempotentes, no reinstalan"
check "--only herdr"                    0 bash "$BOOTSTRAP" --only herdr --dry-run
check "--only ovis"                     0 bash "$BOOTSTRAP" --only ovis --dry-run
check "--only 9"                        0 bash "$BOOTSTRAP" --only 9 --dry-run
check "--only 10"                       0 bash "$BOOTSTRAP" --only 10 --dry-run
check "--only 11 corta"                 1 bash "$BOOTSTRAP" --only 11 --dry-run
assert_contains "install-herdr-core.sh tiene ayuda" "$HERDR_CORE" "NUNCA detiene ni reinicia"
check "install-herdr-core.sh --help"    0 bash "$HERDR_CORE" --help

# S6 — execute the public installers without touching the actual services.
printf '\nS6 correcciones de revisión\n'
mkdir -p "$TMP/bin" "$TMP/home/.config/ovis" "$TMP/home/.config/systemd/user"
: > "$TMP/home/.config/systemd/user/ovis.service"
export CALLS="$TMP/calls" LISTENERS="$TMP/listeners" RUNTIME="$TMP/runtime"
printf 'herdr-core\n' > "$RUNTIME"
cat > "$TMP/bin/hc" <<'EOF'
#!/bin/sh
printf '%s\n' "$*" >> "$CALLS"
case "$1" in --version) echo 'hc 0.1.23';; *) echo '{"version":"0.1.23"}';; esac
EOF
cat > "$TMP/bin/systemctl" <<'EOF'
#!/bin/sh
printf '%s\n' "$*" >> "$CALLS"
if [ "$2" = restart ]; then
  printf 'LISTEN 0 128 127.0.0.1:7317 0.0.0.0:*\n' > "$LISTENERS"
  printf 'herdr-core\n' > "$RUNTIME"
fi
EOF
cat > "$TMP/bin/curl" <<'EOF'
#!/bin/sh
if [ "$1" = -fsSL ]; then
  printf '#!/bin/sh\n# OVIS_RUNTIME\n' > "$4"
else
  printf '{"runtime":"%s","terminal_attach":true,"required":true}\n' "$(cat "$RUNTIME")"
fi
EOF
cat > "$TMP/bin/ss" <<'EOF'
#!/bin/sh
cat "$LISTENERS"
EOF
printf '#!/bin/sh\necho Linger=yes\n' > "$TMP/bin/loginctl"
chmod +x "$TMP/bin/"*
fixture() { env HOME="$TMP/home" XDG_CONFIG_HOME="$TMP/home/.config" PATH="$TMP/bin:$PATH" "$@"; }
: > "$CALLS"
check "dry-run con HC_VERSION" 0 fixture env HC_VERSION=0.1.22 bash "$HERDR_CORE" --dry-run --no-service
fixture env HC_VERSION=0.1.22 bash "$HERDR_CORE" --dry-run --no-service > "$TMP/core-out" 2> "$TMP/core-err"
assert_contains "HC_VERSION llega al instalador" "$TMP/core-out" 'HC_VERSION=0.1.22 '
eq "dry-run no llama a server" '' "$(grep '^server ' "$CALLS")"
fixture env HC_VERSION=0.1.22 bash "$HERDR_CORE" --dry-run --no-service --version 0.1.23 > "$TMP/core-out"
assert_contains "--version prevalece sobre HC_VERSION" "$TMP/core-out" 'HC_VERSION=0.1.23 '

printf 'HOST=0.0.0.0\nPORT=7317\nOVIS_TOKEN=fixture\n' > "$TMP/home/.config/ovis/env"
printf 'LISTEN 0 128 0.0.0.0:7317 0.0.0.0:*\n' > "$LISTENERS"
: > "$CALLS"
check "restringir Ovis activo a loopback" 0 fixture bash "$OVIS" --route instalador --host 127.0.0.1
assert_contains "el cambio reinicia Ovis" "$CALLS" '--user restart ovis.service'
assert_contains "la escucha efectiva queda en loopback" "$LISTENERS" '127.0.0.1:7317'
printf 'LISTEN 0 128 0.0.0.0:7317 0.0.0.0:*\n' > "$LISTENERS"
check "rechaza una escucha externa residual pese al health" 1 fixture bash "$OVIS" --route instalador --no-service --host 127.0.0.1

printf 'HOST=127.0.0.1\nPORT=7317\nOVIS_RUNTIME=herdr\n' > "$TMP/home/.config/ovis/env"
printf 'LISTEN 0 128 127.0.0.1:7317 0.0.0.0:*\n' > "$LISTENERS"
printf 'herdr\n' > "$RUNTIME"
: > "$CALLS"
check "reparar runtime de Ovis activo sin --host" 0 fixture bash "$OVIS" --route instalador
assert_contains "reparar runtime reinicia Ovis" "$CALLS" '--user restart ovis.service'

# TV-001 / TV-002: hostnames use the resolved socket and dry-run needs no ss.
cat > "$TMP/bin/getent" <<'EOF'
#!/bin/sh
[ "$*" = 'ahosts -- ovis.test' ] || exit 2
printf '192.0.2.10 STREAM ovis.test\n192.0.2.10 DGRAM\n'
EOF
chmod +x "$TMP/bin/getent"
printf 'LISTEN 0 128 192.0.2.10:7317 0.0.0.0:*\n' > "$LISTENERS"
check "hostname válido coincide con su IP de escucha" 0 \
  fixture bash "$OVIS" --route instalador --no-service --host ovis.test
printf 'LISTEN 0 128 0.0.0.0:7317 0.0.0.0:*\n' > "$LISTENERS"
check "hostname no acepta una escucha wildcard" 1 \
  fixture bash "$OVIS" --route instalador --no-service --host ovis.test
without_ss() (
  # The child Bash imports and invokes this function.
  # shellcheck disable=SC2317
  command() {
    if [[ "$*" == '-v ss' ]]; then return 1; fi
    builtin command "$@"
  }
  export -f command
  fixture bash "$OVIS" --route instalador --no-service "$@"
)
: > "$CALLS"
check "dry-run de Ovis sin ss" 0 without_ss --dry-run
eq "dry-run de Ovis no consulta el core" '' "$(grep '^server ' "$CALLS")"
check "instalación real sin ss corta" 1 without_ss
: > "$CALLS"
printf 'LISTEN 0 128 192.0.2.10:7317 0.0.0.0:*\n' > "$LISTENERS"
check "instalación de Ovis comprueba el core" 0 \
  fixture bash "$OVIS" --route instalador --no-service --host ovis.test
eq "preflight real conserva la consulta al core" 'server status --json' "$(grep '^server ' "$CALLS")"

printf 'HOST=ovis.test\nPORT=7317\nOVIS_TOKEN=\nHERDR_WEB_TOKEN=\n' > "$TMP/home/.config/ovis/env"
check "Ovis repara los tokens vacíos en un host de red" 0 \
  fixture bash "$OVIS" --route instalador --no-service
check "el archivo reparado tiene un token no vacío" 0 \
  grep -qE '^OVIS_TOKEN=[[:xdigit:]]{64}$' "$TMP/home/.config/ovis/env"

printf 'HOST=ovis.test\nPORT=7317\nOVIS_TOKEN=fixture-modern\nOVIS_TOKEN=\nHERDR_WEB_TOKEN=\n' \
  > "$TMP/home/.config/ovis/env"
check "Ovis repara una asignación vacía duplicada" 0 \
  fixture bash "$OVIS" --route instalador --no-service
eq "Ovis conserva el token existente como valor efectivo" fixture-modern \
  "$(env_get "$TMP/home/.config/ovis/env" OVIS_TOKEN)"

env_dir="$TMP/home/.config/ovis"
f="$env_dir/env"
printf 'HOST=ovis.test\nPORT=7317\nOVIS_TOKEN=fixture-retain\nOVIS_TOKEN=\nEXTRA=keep\n' > "$f"
chmod 600 "$f"
chmod 500 "$env_dir"
check "Ovis repara un env escribible en un directorio no escribible" 0 \
  fixture bash "$OVIS" --route instalador --no-service
chmod 700 "$env_dir"
eq "Ovis conserva el token sin escribir en el directorio" fixture-retain "$(env_get "$f" OVIS_TOKEN)"
eq "Ovis conserva las claves ajenas" keep "$(env_get "$f" EXTRA)"
eq "Ovis conserva los permisos del env reparado" 600 "$(stat -c%a "$f")"

# El paso 8 se ejecuta con npm, sudo y el script de dotfiles simulados.
export HF_BIN="$TMP/bin" HF_CALLS="$TMP/hf-calls"
cat > "$HF_BIN/npm" <<'EOF'
#!/bin/sh
case "$*" in
  'config get prefix') printf '%s\n' "$HOME/.npm-global" ;;
  'install -g hyperframes')
    printf '%s\n' "$*" >> "$HF_CALLS"
    printf '#!/bin/sh\necho 1.0.0\n' > "$HF_BIN/hyperframes"
    chmod +x "$HF_BIN/hyperframes" ;;
  *) exit 99 ;;
esac
EOF
cat > "$HF_BIN/sudo" <<'EOF'
#!/bin/sh
case "$*" in
  '-n true') ;;
  'apt-get install -y ffmpeg')
    printf '%s\n' "$*" >> "$HF_CALLS"
    printf '#!/bin/sh\nexit 0\n' > "$HF_BIN/ffmpeg"
    chmod +x "$HF_BIN/ffmpeg" ;;
  *) exit 99 ;;
esac
EOF
cat > "$HF_BIN/bash" <<'EOF'
#!/bin/sh
printf 'dotfiles\n' >> "$HF_CALLS"
EOF
chmod +x "$HF_BIN/npm" "$HF_BIN/sudo" "$HF_BIN/bash"
hyperframes_step() (
  # The child Bash imports and invokes this function.
  # shellcheck disable=SC2317
  command() {
    case "$*" in
      '-v hyperframes'|'-v ffmpeg') [[ -x "$HF_BIN/$2" ]] ;;
      *) builtin command "$@" ;;
    esac
  }
  export -f command
  fixture /bin/bash "$BOOTSTRAP" --only 8 "$@"
)
: > "$HF_CALLS"
check "paso 8: dry-run de HyperFrames no ejecuta instaladores" 0 hyperframes_step --dry-run
eq "paso 8: dry-run no modifica el entorno" '' "$(<"$HF_CALLS")"
check "paso 8: instala HyperFrames antes de configurar el shell" 0 hyperframes_step
eq "paso 8: instala FFmpeg y el CLI en orden" $'apt-get install -y ffmpeg\ninstall -g hyperframes\ndotfiles' "$(<"$HF_CALLS")"
: > "$HF_CALLS"
check "paso 8: conserva HyperFrames y FFmpeg ya instalados" 0 hyperframes_step
eq "paso 8: la repetición sólo configura el shell" dotfiles "$(<"$HF_CALLS")"

custom_prefix_login() (
  export HOME="$TMP/custom-home" PREFIX="$TMP/custom-home/tools"
  export PATH="$TMP/custom-bin:$PATH"
  mkdir -p "$PREFIX" "$TMP/custom-bin"
  cp "$HF_BIN/sudo" "$HF_BIN/ffmpeg" "$TMP/custom-bin/"
  cat > "$TMP/custom-bin/npm" <<'EOF'
#!/bin/sh
case "$*" in
  'config get prefix') printf '%s\n' "$PREFIX" ;;
  'install -g hyperframes')
    mkdir -p "$PREFIX/bin"
    printf '#!/bin/sh\necho fixture-hf\n' > "$PREFIX/bin/hyperframes"
    chmod +x "$PREFIX/bin/hyperframes" ;;
  *) exit 99 ;;
esac
EOF
  cat > "$TMP/custom-bin/bash" <<'EOF'
#!/bin/sh
if [ "$1" = -lc ]; then
  exec /bin/bash --noprofile --norc -c '. "$HOME/.profile"; eval "$1"' -- "$2"
fi
exec /bin/bash "$@"
EOF
  chmod +x "$TMP/custom-bin/npm" "$TMP/custom-bin/bash"
  # The child Bash imports and invokes this function.
  # shellcheck disable=SC2317
  command() {
    if [[ "$*" == '-v hyperframes' && ":$PATH:" != *":$PREFIX/bin:"* ]]; then return 1; fi
    builtin command "$@"
  }
  export -f command
  /bin/bash "$BOOTSTRAP" --only 8 >/dev/null || return 1
  [[ "$(/bin/bash --noprofile --norc -c '. "$HOME/.profile"; hyperframes --version')" == fixture-hf ]]
)
check "paso 8: el login encuentra HyperFrames con un prefix personalizado" 0 custom_prefix_login

printf '\n%d ok, %d fallas\n' "$pass" "$fail"
[[ "$fail" -eq 0 ]]
