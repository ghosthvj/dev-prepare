#!/usr/bin/env bash
# Ovis: cliente web y de teléfono de herdr, apuntado al core (`OVIS_RUNTIME=herdr-core`)
# y con arranque en el boot a través de systemd de usuario.
#
# Dos rutas, según lo que haya en el equipo:
#   plugin     — hay `herdr` (el TUI): el plugin `devswha.ovis` sirve ovis, y una unidad de
#                usuario lo saca del ciclo de vida del TUI (si el TUI lo arrancó, ovis muere
#                cuando el TUI se cierra, cuando el core se reinicia debajo y también en el boot).
#   instalador — no hay `herdr`: el instalador oficial de ovis deja el binario y su
#                `ovis.service`, y nosotros sólo forzamos el runtime y el arranque ordenado.
#
# En las dos rutas se fuerza `OVIS_RUNTIME=herdr-core`: en un equipo que tiene `herdr` además
# de `hc`, el instalador y el plugin eligen el TUI si nadie lo dice, y entonces ovis sirve
# otras terminales (las del TUI), no las del core.
#
# Uso:  ./install-ovis.sh              -> instala o repara, dejando el arranque en el boot
#       ./install-ovis.sh --no-service -> sin unidad systemd (arranque manual)
#       ./install-ovis.sh --route instalador -> fuerza una ruta (plugin|instalador)
#       ./install-ovis.sh --host 0.0.0.0     -> en qué dirección escucha (default: 0.0.0.0)
#       ./install-ovis.sh --host 127.0.0.1   -> sólo loopback
#       ./install-ovis.sh --dry-run    -> muestra el plan, sin tocar nada
#
# Corre como TU usuario, nunca con sudo. No imprime el token: sólo dice dónde está.
# Nunca toca `herdr server stop` ni el core de herdr-core.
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
WITH_SERVICE=1
FORCE_ROUTE="${OVIS_ROUTE:-}"
FORCE_HOST="${OVIS_HOST:-}"
OVIS_ENV_CHANGED=0

usage() {
  # Imprime el bloque de comentarios de cabecera (línea 2 en adelante) hasta la
  # primera línea que no sea comentario: no hay rangos fijos que queden cortos.
  awk 'NR > 1 { if ($0 !~ /^#/) exit; sub(/^# ?/, ""); print }' "$0"
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --dry-run)    DRY_RUN=1 ;;
    --no-service) WITH_SERVICE=0 ;;
    --route)
      shift
      [[ $# -gt 0 && -n "$1" && "$1" != -* ]] || die "--route necesita un valor: plugin|instalador"
      FORCE_ROUTE="$1" ;;
    --host)
      shift
      [[ $# -gt 0 && -n "$1" && "$1" != -* ]] || die "--host necesita una dirección (0.0.0.0, ::, 127.0.0.1, una IP)"
      FORCE_HOST="$1" ;;
    --host=*)
      FORCE_HOST="${1#*=}"
      [[ -n "$FORCE_HOST" ]] || die "--host necesita una dirección (0.0.0.0, ::, 127.0.0.1, una IP)" ;;
    --route=*)
      FORCE_ROUTE="${1#*=}"
      [[ -n "$FORCE_ROUTE" ]] || die "--route necesita un valor: plugin|instalador" ;;
    -h|--help) usage; exit 0 ;;
    *) die "Opción desconocida: $1 (usá --help)" ;;
  esac
  shift
done

# ----------------------------------------------------------------------------
# Rutas y entorno
# ----------------------------------------------------------------------------
OVIS_INSTALLER_URL="${OVIS_INSTALLER_URL:-https://ovis.sh/install.sh}"
UNIT_DIR="${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user"
UNIT="$UNIT_DIR/ovis.service"
DROPIN_DIR="$UNIT_DIR/ovis.service.d"
DROPIN="$DROPIN_DIR/10-herdr-core.conf"
PLUGIN_ID="devswha.ovis"
OVIS_RUN="$HOME/.local/bin/ovis-run"

export PATH="$HOME/.local/bin:$HOME/.npm-global/bin:$HOME/.bun/bin:/usr/local/bin:$PATH"

have() { command -v "$1" >/dev/null 2>&1; }

run() {
  if [[ $DRY_RUN -eq 1 ]]; then
    printf '   %s[dry-run]%s %s\n' "${DIM:-}" "${RESET:-}" "$*"
  else
    "$@"
  fi
}

# ----------------------------------------------------------------------------
# Helpers de archivos env (KEY=value)
# ----------------------------------------------------------------------------
# env_upsert ARCHIVO CLAVE VALOR — reemplaza la clave o la agrega al final, sin
# reescribir el archivo de cero (conserva dueño y permisos).
env_upsert() {
  local f="$1" k="$2" v="$3" tmp
  tmp="$(mktemp)"
  awk -v k="$k" -v v="$v" '
    $0 ~ "^" k "=" { if (!done) { print k "=" v; done = 1 } ; next }
    { print }
    END { if (!done) print k "=" v }
  ' "$f" > "$tmp"
  cat "$tmp" > "$f"
  rm -f "$tmp"
}

env_get() {
  sed -n "s/^$2=//p" "$1" 2>/dev/null | tail -n1
}

env_has() {
  grep -qE "^$2=" "$1" 2>/dev/null
}

# Crea el env con permisos 0600 antes de escribir nada adentro: puede llevar el token.
ensure_env_file() {
  local f="$1"
  if [[ -f "$f" ]]; then
    chmod 600 "$f"
    return 0
  fi
  mkdir -p "$(dirname "$f")"
  ( umask 077 && : > "$f" )
  ok "env creado en $f (0600)"
}

gen_token() {
  if have openssl; then
    openssl rand -hex 32
  else
    head -c 32 /dev/urandom | od -An -tx1 | tr -d ' \n'
  fi
}

ensure_runtime() {
  local hc_bin
  hc_bin="$(command -v hc)"
  if [[ "$(env_get "$1" OVIS_RUNTIME)" != herdr-core || "$(env_get "$1" OVIS_HC_BIN)" != "$hc_bin" ]]; then
    env_upsert "$1" OVIS_RUNTIME herdr-core
    env_upsert "$1" OVIS_HC_BIN "$hc_bin"
    OVIS_ENV_CHANGED=1
  fi
}

# Garantiza HOST, PORT y la coherencia token/HOST.
# Default: 0.0.0.0, o sea todas las interfaces, porque ovis se usa desde el teléfono y
# desde otras máquinas, no sólo desde esta. Un HOST ya elegido no se cambia solo: para
# moverlo hay que pasarlo explícito con --host.
# La contracara es obligatoria: con HOST no-loopback, sin token ovis sirve acceso total.
ensure_env_values() {
  local f="$1" changed=0 host offsets offset

  if [[ -n "$FORCE_HOST" ]]; then
    host="$(env_get "$f" HOST)"
    if [[ "$host" != "$FORCE_HOST" ]]; then
      env_upsert "$f" HOST "$FORCE_HOST"
      changed=1
      ok "HOST=$FORCE_HOST (--host)"
    fi
  elif ! env_has "$f" HOST; then
    env_upsert "$f" HOST 0.0.0.0
    changed=1
    ok "HOST=0.0.0.0 (todas las interfaces del equipo)"
  fi
  if ! env_has "$f" PORT; then
    env_upsert "$f" PORT 7317
    changed=1
    ok "PORT=7317"
  fi

  host="$(env_get "$f" HOST)"
  case "$host" in
    ''|127.0.0.1|localhost|::1) ;;
    *)
      if [[ -z "$(env_get "$f" OVIS_TOKEN)" && -z "$(env_get "$f" HERDR_WEB_TOKEN)" ]]; then
        if grep -qE '^(OVIS_TOKEN|HERDR_WEB_TOKEN)=.+' "$f"; then
          # Las asignaciones vacías duplicadas no deben provocar una rotación.
          if [[ -w "$(dirname "$(readlink -f -- "$f")")" ]]; then
            sed --follow-symlinks -i -E '/^(OVIS_TOKEN|HERDR_WEB_TOKEN)=$/d' "$f"
          else
            # Sin permiso para renombrar: comentar sólo las líneas vacías, sin truncar.
            offsets="$(grep -bE '^(OVIS_TOKEN|HERDR_WEB_TOKEN)=$' "$f" | cut -d: -f1)" \
              || die "no pude localizar las asignaciones vacías de token"
            while IFS= read -r offset; do
              printf '#' | dd of="$f" bs=1 seek="$offset" conv=notrunc status=none \
                || die "no pude comentar la asignación vacía de token"
            done <<< "$offsets"
          fi
        else
          env_upsert "$f" OVIS_TOKEN "$(gen_token)"
          warn "HOST=$host sin token: generé OVIS_TOKEN en $f (con HOST abierto el token es obligatorio)"
          detail "sin token, ovis sirve acceso total (via: \"open\") y sólo imprime un warning"
        fi
        changed=1
      fi ;;
  esac

  if [[ $changed -eq 1 ]]; then
    OVIS_ENV_CHANGED=1
  else
    ok "el env de ovis ya tenía HOST/PORT/token coherentes"
  fi
}

# ----------------------------------------------------------------------------
# Preflight
# ----------------------------------------------------------------------------
preflight() {
  [[ $EUID -ne 0 ]] || die "corré como tu usuario, no con sudo: ovis y su unidad van en \$HOME"

  have curl || die "falta curl: sudo apt-get install -y curl"
  if [[ $DRY_RUN -eq 0 ]]; then
    have ss || die "falta ss para verificar la escucha de Ovis: sudo apt-get install -y iproute2"
  fi

  have hc || die "falta herdr-core (hc): corré primero ./install-herdr-core.sh"
  # En Linux, consultar el estado puede arrancar un core detenido.
  if [[ $DRY_RUN -eq 0 ]]; then
    hc server status --json >/dev/null 2>&1 \
      || die "el core de herdr-core no responde: corré ./install-herdr-core.sh"
  fi

  if [[ $WITH_SERVICE -eq 1 ]]; then
    if ! have systemctl || ! systemctl --user show-environment >/dev/null 2>&1; then
      warn "no hay systemd de usuario en esta sesión: sigo sin unidad de arranque"
      WITH_SERVICE=0
    fi
  fi
}

# ----------------------------------------------------------------------------
# Bun (sólo lo necesita la ruta del plugin)
# ----------------------------------------------------------------------------
bun_bin() {
  if have bun; then command -v bun; return 0; fi
  [[ -x "$HOME/.bun/bin/bun" ]] && { printf '%s' "$HOME/.bun/bin/bun"; return 0; }
  return 1
}

ensure_bun() {
  local bin tmp
  if bin="$(bun_bin)"; then
    ok "bun $("$bin" --version 2>/dev/null)"
    return 0
  fi

  info "bun no está: el plugin de ovis lo necesita (ovis corre server/managed.ts con bun)"
  tmp="$(mktemp)"
  # shellcheck disable=SC2064
  trap "rm -f '$tmp'" RETURN
  run curl -fsSL https://bun.sh/install -o "$tmp"
  if [[ $DRY_RUN -eq 0 ]]; then
    [[ -s "$tmp" ]] || die "el instalador de bun vino vacío"
    head -n1 "$tmp" | grep -q '^#!' || die "el instalador de bun no parece un script"
    bash -n "$tmp" || die "el instalador de bun tiene un error de sintaxis"
    bash "$tmp"
    hash -r
  fi
  rm -f "$tmp"
  [[ $DRY_RUN -eq 1 ]] && return 0
  bin="$(bun_bin)" || die "bun no quedó disponible; instalalo a mano: curl -fsSL https://bun.sh/install | bash"
  ok "bun $("$bin" --version 2>/dev/null)"
}

# ----------------------------------------------------------------------------
# Ruta plugin (hay `herdr`)
# ----------------------------------------------------------------------------
plugin_installed() {
  herdr plugin list --json 2>/dev/null | grep -q "\"$PLUGIN_ID\""
}

plugin_config_dir() {
  herdr plugin config-dir "$PLUGIN_ID" 2>/dev/null | head -n1
}

desired_ovis_run() {
  cat <<'EOF'
#!/usr/bin/env bash
# Launcher for the systemd user unit ovis.service.
#
# Ovis updates itself by unpacking a new release under
# ~/.config/ovis/updates/<install-id>/release-* and repointing current.json at it,
# so the unit must not hardcode a release path. This resolves the pointer and
# execs the same entry the herdr plugin spawns (server/managed.ts, cwd = release root).
#
# Pointers are tried newest first and the first one that actually resolves wins: a
# half-applied update leaves a pointer to a release directory that is not there yet, and
# that must not keep ovis down while an older, complete release is still on disk.
set -euo pipefail

root="${OVIS_HOME:-$HOME/.config/ovis}"
currents="$(ls -1t "$root"/updates/*/current.json 2>/dev/null || true)"

if [ -z "$currents" ]; then
  echo "ovis-run: no updates/*/current.json under $root" >&2
  exit 1
fi

release=""
used=""
for cur in $currents; do
  candidate="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["directory"])' "$cur" 2>/dev/null || true)"
  if [ -n "$candidate" ] && [ -f "$candidate/server/managed.ts" ]; then
    release="$candidate"
    used="$cur"
    break
  fi
done

if [ -z "$release" ]; then
  echo "ovis-run: none of the pointers under $root/updates resolves to a usable release" >&2
  exit 1
fi

if [ -n "${OVIS_RUN_VERBOSE:-}" ]; then
  echo "ovis-run: $used -> $release" >&2
fi

cd "$release"
exec "${OVIS_BUN:-$HOME/.bun/bin/bun}" server/managed.ts
EOF
}

desired_plugin_unit() {
  local env_file
  env_file="$(unit_path_expr "$1/env")"
  cat <<EOF
[Unit]
Description=Ovis (herdr-core runtime; cliente web y de teléfono de herdr)
# ovis sólo lee el socket de herdr-core, nunca lo arranca: quien garantiza el core es
# herdr-core.service, y el drop-in ordena esta unidad después (ver más abajo).
After=default.target

[Service]
Type=simple
# Fail closed: sin este archivo no hay HOST/PORT/token y la unidad no debe abrir un
# listener sin autenticar. El path va SIN prefijo '-': si falta, la unidad falla y el
# puerto no se abre, en vez de arrancar a ciegas.
EnvironmentFile=$env_file
Environment=PATH=%h/.local/bin:/usr/local/bin:/usr/bin:/bin
# Segunda mitad del fail-closed: con HOST no-loopback y sin token, ovis sirve acceso total
# por via:"open" con un warning. ('\$\$' es el escape de systemd para un '\$' literal, así el
# token nunca aparece en la línea de comandos del proceso.)
ExecStartPre=/bin/sh -c 'if [ -n "\$\$HOST" ] && [ "\$\$HOST" != "127.0.0.1" ] && [ "\$\$HOST" != "localhost" ] && [ "\$\$HOST" != "::1" ] && [ -z "\$\$OVIS_TOKEN" ] && [ -z "\$\$HERDR_WEB_TOKEN" ]; then echo "ovis.service: HOST=\$\$HOST sin OVIS_TOKEN; me niego a servir sin autenticar" >&2; exit 1; fi'
ExecStart=%h/.local/bin/ovis-run
Restart=on-failure
RestartSec=3
# ovis tiene su propio supervisor más el sidecar PTY en Rust: bajar el grupo entero.
KillMode=mixed
TimeoutStopSec=15

[Install]
WantedBy=default.target
EOF
}

route_plugin() {
  info "ruta plugin: el plugin $PLUGIN_ID sirve ovis y la unidad lo saca del ciclo de vida del TUI"
  have herdr || die "ruta plugin pedida (--route plugin) pero 'herdr' no está en el PATH"

  ensure_bun

  local cfg
  if plugin_installed; then
    ok "plugin $PLUGIN_ID ya instalado"
  else
    info "instalando el plugin $PLUGIN_ID (clona el repo de ovis y baja el server de la release)"
    run herdr plugin install "devswha/ovis" --yes
    [[ $DRY_RUN -eq 1 ]] || plugin_installed || die "el plugin no quedó instalado (¿'herdr plugin list'?)"
  fi
  cfg="$(plugin_config_dir || true)"
  [[ -n "$cfg" ]] || die "no pude resolver 'herdr plugin config-dir $PLUGIN_ID' (¿el plugin está instalado?)"
  # Se fija acá y no después del dry-run: la unidad y la verificación lo necesitan.
  ENV_FILE="$cfg/env"
  [[ $DRY_RUN -eq 1 ]] && return 0
  ensure_env_file "$cfg/env"

  # El runtime se fuerza en el env del plugin, NO en el shell: el plugin no hereda el
  # entorno del shell que lanzó al TUI.
  ensure_runtime "$cfg/env"
  chmod 600 "$cfg/env"
  ok "OVIS_RUNTIME=herdr-core y OVIS_HC_BIN=$(command -v hc) en $cfg/env (0600)"
  ensure_env_values "$cfg/env"
}

# ----------------------------------------------------------------------------
# Ruta instalador (no hay `herdr`)
# ----------------------------------------------------------------------------
route_installer() {
  info "ruta instalador: instalo ovis-server con el instalador oficial, forzando el runtime herdr-core"

  local tmp
  # El instalador deja su env acá; se fija antes del dry-run porque la unidad y la
  # verificación lo necesitan.
  ENV_FILE="$HOME/.config/ovis/env"

  local tmp
  tmp="$(mktemp)"
  # shellcheck disable=SC2064
  trap "rm -f '$tmp'" RETURN
  say "bajando $OVIS_INSTALLER_URL"
  run curl -fsSL "$OVIS_INSTALLER_URL" -o "$tmp"
  if [[ $DRY_RUN -eq 0 ]]; then
    [[ -s "$tmp" ]] || die "el instalador de ovis vino vacío"
    head -n1 "$tmp" | grep -q '^#!' || die "el instalador de ovis no parece un script"
    grep -q 'OVIS_RUNTIME' "$tmp" || die "el instalador no conoce OVIS_RUNTIME: no es el que esperaba"
    sh -n "$tmp" || die "el instalador de ovis tiene un error de sintaxis sh"
  fi

  # stdin desde /dev/null: sin tty no pregunta por la estrella de GitHub ni espera nada.
  if [[ $DRY_RUN -eq 1 ]]; then
    printf '   %s[dry-run]%s OVIS_RUNTIME=herdr-core OVIS_HC_BIN=%s sh %s\n' \
      "${DIM:-}" "${RESET:-}" "$(command -v hc)" "$tmp"
  else
    # El instalador también puede escribir estas claves: detectar el cambio antes.
    if [[ -f "$ENV_FILE" ]] && [[ "$(env_get "$ENV_FILE" OVIS_RUNTIME)" != herdr-core \
      || "$(env_get "$ENV_FILE" OVIS_HC_BIN)" != "$(command -v hc)" ]]; then
      OVIS_ENV_CHANGED=1
    fi
    OVIS_RUNTIME=herdr-core OVIS_HC_BIN="$(command -v hc)" sh "$tmp" </dev/null
  fi
  rm -f "$tmp"
  [[ $DRY_RUN -eq 1 ]] && return 0

  ensure_env_file "$ENV_FILE"
  ensure_runtime "$ENV_FILE"
  chmod 600 "$ENV_FILE"
  ok "OVIS_RUNTIME=herdr-core y OVIS_HC_BIN=$(command -v hc) en $ENV_FILE (0600)"
  ensure_env_values "$ENV_FILE"
}

# ----------------------------------------------------------------------------
# Unidad + drop-in
# ----------------------------------------------------------------------------
unit_path_expr() {
  local p="$1"
  if [[ "$p" == "$HOME"/* ]]; then printf '%%h/%s' "${p#"$HOME"/}"; else printf '%s' "$p"; fi
}

write_file_if_changed() {
  local path="$1" label="$2" now
  now="$(mktemp)"
  cat > "$now"
  if [[ -f "$path" ]] && cmp -s "$now" "$path"; then
    rm -f "$now"
    ok "$label ya está al día"
    return 0
  fi
  if [[ $DRY_RUN -eq 1 ]]; then
    printf '   %s[dry-run]%s escribir %s\n' "${DIM:-}" "${RESET:-}" "$path"
    rm -f "$now"
    return 0
  fi
  mkdir -p "$(dirname "$path")"
  if [[ -f "$path" ]]; then
    cp -f "$path" "$path.bak-$(date +%Y%m%dT%H%M%S)"
    prune_backups "$path.bak-*" 3 2>/dev/null || true
  fi
  # Sin subshell alrededor de esta función (se llama con '< <(...)'): si 'install'
  # falla, el script corta acá en vez de imprimir un éxito falso.
  install -m "$3" "$now" "$path" || { rm -f "$now"; die "no pude escribir $path"; }
  rm -f "$now"
  ok "$label escrito en $path"
  return 0
}

write_dropin() {
  local route="$1"
  if [[ $WITH_SERVICE -eq 0 ]]; then
    skip "drop-in de orden (--no-service)"
    return 0
  fi

  local body
  body="$(cat <<EOF
[Unit]
# ovis nunca arranca el core: la unidad de herdr-core lo hace, y esta la espera.
Wants=herdr-core.service
After=herdr-core.service
EOF
)"

  if [[ "$route" == "instalador" ]]; then
    # La unidad del instalador no inyecta ~/.config/ovis/env, así que el guard lee el archivo.
    body="$body
$(cat <<'EOF'

[Service]
# Fail closed: con HOST no-loopback y sin token, ovis sirve acceso total por via:"open".
ExecStartPre=/bin/sh -c 'f="$$HOME/.config/ovis/env"; [ -f "$$f" ] || { echo "ovis.service: falta $$f (HOST/PORT/token)"; exit 1; }; h=$$(sed -n "s/^HOST=//p" "$$f" | tail -n 1); case "$$h" in ""|127.0.0.1|localhost|::1) exit 0 ;; esac; grep -qE "^(OVIS_TOKEN|HERDR_WEB_TOKEN)=.+" "$$f" || { echo "ovis.service: HOST=$$h sin token en $$f; me niego a servir sin autenticar"; exit 1; }'
EOF
)"
  fi

  write_file_if_changed "$DROPIN" "drop-in" 0644 < <(printf '%s\n' "$body")
}

step_service() {
  local route="$1"

  if [[ $WITH_SERVICE -eq 0 ]]; then
    skip "unidad de arranque (--no-service o sin systemd de usuario)"
    return 0
  fi

  if [[ "$route" == "plugin" ]]; then
    write_file_if_changed "$OVIS_RUN" "launcher ovis-run" 0755 < <(desired_ovis_run)
    write_file_if_changed "$UNIT" "ovis.service" 0644 < <(desired_plugin_unit "$(dirname "$ENV_FILE")")

    # Si el TUI ya levantó ovis por su cuenta, el servicio no puede reclamar el checkout.
    local pid_file="$HOME/.local/state/herdr/plugins/$PLUGIN_ID/server.pid" pid
    pid="$(cat "$pid_file" 2>/dev/null || true)"
    if [[ -n "$pid" ]] && kill -0 "$pid" 2>/dev/null; then
      info "ovis está corriendo bajo el TUI (pid $pid): lo bajo para que lo tome la unidad"
      run herdr plugin action invoke "$PLUGIN_ID.stop"
      [[ $DRY_RUN -eq 1 ]] || sleep 2
    fi
  else
    [[ -f "$UNIT" ]] || die "el instalador de ovis no dejó $UNIT (¿systemd de usuario caído?)"
  fi

  write_dropin "$route"

  run systemctl --user daemon-reload
  if [[ $DRY_RUN -eq 0 ]] && [[ $OVIS_ENV_CHANGED -eq 1 || -n "$FORCE_HOST" ]] \
    && systemctl --user is-active --quiet ovis.service; then
    run systemctl --user restart ovis.service
  fi
  run systemctl --user enable --now ovis.service
  [[ $DRY_RUN -eq 1 ]] && return 0

  systemctl --user is-enabled ovis.service >/dev/null 2>&1 || die "ovis.service no quedó habilitada"
  ok "ovis.service habilitada"
}

# ----------------------------------------------------------------------------
# Lingering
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
    warn "no pude activar lingering (falta polkitd, o la sesión no tiene pkttyagent)"
    detail "a mano: sudo loginctl enable-linger $(id -un)"
    detail "sin lingering la unidad vive mientras exista una sesión abierta"
  fi
}

# ----------------------------------------------------------------------------
# Verificación
# ----------------------------------------------------------------------------
# Direcciones IPv4 globales del equipo: las que no son loopback ni link-local.
local_ips() {
  if have ip; then
    ip -o -4 addr show scope global 2>/dev/null | awk '{print $4}' | cut -d/ -f1
  elif have hostname; then
    hostname -I 2>/dev/null | tr ' ' '\n' | grep -v '^$'
  fi
}

wait_health() {
  local url="$1"
  for _ in $(seq 1 30); do
    if curl -fsS --max-time 2 "$url" 2>/dev/null; then
      return 0
    fi
    sleep 1
  done
  return 1
}

verify() {
  local env_file="$1" port host body url probe expected listeners
  [[ $DRY_RUN -eq 1 ]] && { info "verificación omitida en dry-run"; return 0; }

  port="$(env_get "$env_file" PORT)"
  host="$(env_get "$env_file" HOST)"
  port="${port:-7317}"
  host="${host:-127.0.0.1}"
  probe="$host"
  case "$host" in
    0.0.0.0) probe=127.0.0.1 ;;
    ::) probe='[::1]' ;;
    *:*) probe="[$host]" ;;
  esac
  url="http://$probe:$port/api/health"

  body="$(wait_health "$url" || true)"
  [[ -n "$body" ]] || die "nada responde en $url: systemctl --user status ovis / journalctl --user -u ovis"

  printf '%s' "$body" | grep -q '"runtime":"herdr-core"' \
    || die "el runtime no es herdr-core (revisá OVIS_RUNTIME en $env_file)"
  printf '%s' "$body" | grep -q '"terminal_attach":true' \
    || warn "terminal_attach=false: ovis espeja las terminales en vez de adjuntarlas (log del server)"

  local loopback=1 auth="no"
  case "$host" in
    ''|127.0.0.1|localhost|::1) ;;
    *)
      loopback=0
      auth="sí"
      printf '%s' "$body" | grep -q '"required":true' \
        || die "HOST=$host y la auth no está requerida: el puerto está abierto sin token" ;;
  esac

  # El health también responde en loopback si el proceso sigue en modo wildcard.
  listeners="$(ss -H -ltn "sport = :$port")" || die "no pude inspeccionar la escucha de Ovis"
  expected="$host:$port"
  [[ "$host" != *:* ]] || expected="[$host]:$port"
  if [[ "$host" != localhost && "$host" != *:* && ! "$host" =~ ^[0-9.]+$ ]]; then
    expected="$(getent ahosts -- "$host" | awk -v port="$port" '
      $1 == "0.0.0.0" || $1 == "::" { next }
      $1 ~ /:/ { print "[" $1 "]:" port; next }
      { print $1 ":" port }
    ')" || die "no pude resolver HOST=$host para verificar la escucha"
  fi
  if ! awk -v expected="$expected" -v host="$host" -v port="$port" '
    BEGIN { split(expected, endpoints, "\n"); for (i in endpoints) allowed[endpoints[i]] = 1 }
    NF && ($4 in allowed) { found = 1; next }
    host == "localhost" && ($4 == "127.0.0.1:" port || $4 == "[::1]:" port) { found = 1; next }
    host == "::" && $4 == "*:" port { found = 1; next }
    NF { unexpected = 1 }
    END { exit !(found && !unexpected) }
  ' <<< "$listeners"; then
    die "la escucha efectiva en el puerto $port no coincide con HOST=$host"
  fi

  if [[ $WITH_SERVICE -eq 1 ]]; then
    systemctl --user is-active ovis.service >/dev/null 2>&1 || die "ovis.service quedó inactiva"
  fi

  if [[ "$loopback" -eq 1 ]]; then
    success "ovis sirve herdr-core en http://$probe:$port (sólo loopback)"
  elif [[ "$host" != 0.0.0.0 && "$host" != :: ]]; then
    success "ovis sirve herdr-core en http://$probe:$port (auth requerida: $auth)"
  else
    # Lo que importa: que se llegue por las IP del equipo, no sólo por loopback.
    local ip reach=0 total=0
    for ip in $(local_ips | sort -u); do
      total=$((total + 1))
      if curl -fsS --max-time 3 "http://$ip:$port/api/health" >/dev/null 2>&1; then
        reach=$((reach + 1))
        ok "responde por http://$ip:$port"
      else
        warn "no responde por http://$ip:$port (firewall: sudo ufw allow $port/tcp)"
      fi
    done
    if [[ "$total" -eq 0 ]]; then
      warn "este equipo no tiene IPv4 global: verifiqué sólo loopback"
    elif [[ "$reach" -eq 0 ]]; then
      warn "ninguna IP del equipo respondió: revisá 'sudo ufw status' y que HOST=$host"
    else
      success "ovis sirve herdr-core por $reach de $total IP(s) del equipo, puerto $port (auth requerida: $auth)"
    fi
  fi

  if [[ $WITH_SERVICE -eq 1 ]]; then
    if [[ "$(linger_state)" == "yes" ]]; then
      success "arranca solo después de un reboot (ovis.service + lingering)"
    else
      warn "ovis.service queda habilitada, pero sin lingering sólo arranca con una sesión abierta"
      detail "completalo con: sudo loginctl enable-linger $(id -un)"
    fi
  fi
}

# ----------------------------------------------------------------------------
# Main
# ----------------------------------------------------------------------------
preflight
step "Ovis sobre herdr-core"

ENV_FILE=""
case "$FORCE_ROUTE" in
  plugin|instalador) ROUTE="$FORCE_ROUTE" ;;
  "")
    if have herdr; then ROUTE=plugin; else ROUTE=instalador; fi ;;
  *) die "--route inválido: '$FORCE_ROUTE' (usá plugin o instalador)" ;;
esac

if [[ "$ROUTE" == "plugin" ]]; then
  route_plugin
else
  route_installer
fi

step_service "$ROUTE"
step_linger
verify "$ENV_FILE"
