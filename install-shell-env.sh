#!/usr/bin/env bash
# Configuración del entorno de shell y de Gentle AI / Gentle Shell (nivel usuario).
# Reproduce las personalizaciones hechas a mano en esta máquina:
#   1. Wrapper ~/.local/bin/gentle-ai (resuelve el build del canal `main`)
#   2. Bloque gestionado en ~/.bashrc (PATH, alias, prompt, fastfetch, secrets)
#   3. Bloque gestionado en ~/.profile (Go, pnpm)
#   4. Bloque gestionado en ~/.bashrc y ~/.profile (HyperFrames: cache y PATH)
#   5. Invariantes de ~/.gentle-shell/agent/settings.json (imágenes inline)
#
# Uso:  ./install-shell-env.sh              -> aplica lo que falte
#       ./install-shell-env.sh --dry-run    -> muestra qué haría, sin tocar nada
#
# Idempotente: todo se escribe entre marcadores o por comparación de contenido.
# Las líneas equivalentes que ya existan sueltas se consolidan dentro del bloque
# (con backup), en vez de duplicarse.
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
while [[ $# -gt 0 ]]; do
  case "$1" in
    --dry-run) DRY_RUN=1 ;;
    -h|--help)
      sed -n '2,15p' "$0" | sed 's/^# \{0,1\}//'
      exit 0 ;;
    *) echo "Opción desconocida: $1 (usá --help)" >&2; exit 1 ;;
  esac
  shift
done

HOME_DIR="${HOME:?HOME no está definido}"
AGENT_DIR="$HOME_DIR/.gentle-shell/agent"
BASHRC="$HOME_DIR/.bashrc"
PROFILE="$HOME_DIR/.profile"
SETTINGS="$AGENT_DIR/settings.json"
WRAPPER="$HOME_DIR/.local/bin/gentle-ai"
MARK_BEGIN='# >>> gentle-env >>>'
MARK_END='# <<< gentle-env <<<'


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

# ----------------------------------------------------------------------------
# 1) Wrapper ~/.local/bin/gentle-ai
# ----------------------------------------------------------------------------
say "Revisando wrapper de gentle-ai..."
if [[ $DRY_RUN -eq 1 ]]; then
  [[ -d "$HOME_DIR/.local/bin" ]] || printf '   [dry-run] crearía %s\n' "$HOME_DIR/.local/bin"
else
  mkdir -p "$HOME_DIR/.local/bin"
fi

WRAPPER_BODY="$(cat <<'WRAPPER_EOF'
#!/usr/bin/env bash
# gentle-ai — thin wrapper that runs the Gentle AI build of the `main` channel.
#
# Why this exists: gentle-pi installs its own pinned `gentle-ai` inside the npm
# package (`.gentle-ai/v<version>/`) and never puts it on PATH, while the main
# channel unpacks its build under a per-commit directory that changes on every
# resync. A fixed path would rot; this resolves the current one on each run.
#
# Resolution order:
#   1. <channel home>/channel.json     -> main/gentle-ai/<gentleAiCommit>/gentle-ai
#   2. <channel home>/dev-binary.json  -> a registered override, if the channel
#      build is absent (a local dev build, for instance)
#   3. the binary pinned inside the npm package (<pkg>/.gentle-ai/v<version>/):
#      release installs have no channel state at all, so it is their only binary.
#
# `GENTLE_AI_CHANNEL_HOME` overrides the channel state root (default ~/.pi/gentle-ai).
# Note: this execs the binary with YOUR environment, so its state lives in
# ~/.gentle-ai. In-session, gentle-pi additionally exports GENTLE_AI_PI_CONFIG_DIR
# and GENTLE_PI_CONFIG_HOME; export those yourself if you want identical config.
set -euo pipefail



channel_home="${GENTLE_AI_CHANNEL_HOME:-$HOME/.pi/gentle-ai}"

die() {
	printf 'gentle-ai: %s\n' "$1" >&2
	exit 1
}

resolved=""

# 1. The main channel build named by its manifest.
if [[ -r "$channel_home/channel.json" ]]; then
	commit="$(jq -r '.gentleAiCommit // empty' "$channel_home/channel.json" 2>/dev/null || true)"
	if [[ -n "$commit" ]]; then
		candidate="$channel_home/main/gentle-ai/$commit/gentle-ai"
		[[ -x "$candidate" ]] && resolved="$candidate"
	fi
fi

# 2. A registered override, only when the channel build is missing.
if [[ -z "$resolved" && -r "$channel_home/dev-binary.json" ]]; then
	candidate="$(jq -r '.path // empty' "$channel_home/dev-binary.json" 2>/dev/null || true)"
	if [[ -n "$candidate" && -x "$candidate" ]]; then
		resolved="$candidate"
		printf 'gentle-ai: main channel build not found, using registered override: %s\n' "$candidate" >&2
	fi
fi

# 3. The binary pinned inside the npm package (release installs have no channel state).
if [[ -z "$resolved" ]]; then
	pkg_root=""
	if command -v gentle-shell >/dev/null 2>&1; then
		real_path="$(readlink -f "$(command -v gentle-shell)" 2>/dev/null || true)"
		[[ -n "$real_path" ]] && pkg_root="$(cd -- "$(dirname "$real_path")/.." && pwd)"
	fi
	if [[ -z "$pkg_root" ]] && command -v npm >/dev/null 2>&1; then
		npm_root="$(npm root -g 2>/dev/null || true)"
		[[ -n "$npm_root" && -d "$npm_root/gentle-pi" ]] && pkg_root="$npm_root/gentle-pi"
	fi
	if [[ -n "$pkg_root" && -d "$pkg_root/.gentle-ai" ]]; then
		candidate="$(ls -1d "$pkg_root"/.gentle-ai/v*/gentle-ai 2>/dev/null | sort -V | tail -n1)"
		[[ -n "$candidate" && -x "$candidate" ]] && resolved="$candidate"
	fi
fi

[[ -n "$resolved" ]] || die "no gentle-ai binary found (channel: $channel_home; package: ${pkg_root:-not found}). Run 'gentle-shell' once, or set GENTLE_AI_CHANNEL_HOME."

exec "$resolved" "$@"
WRAPPER_EOF
)"

WRAPPER_BODY="$WRAPPER_BODY" WRAPPER_FILE="$WRAPPER" DRY_RUN="$DRY_RUN" node <<'NODE'
const fs = require('fs');
const file = process.env.WRAPPER_FILE;
const body = process.env.WRAPPER_BODY;
const dryRun = process.env.DRY_RUN === '1';
const want = body.endsWith('\n') ? body : `${body}\n`;
const have = fs.existsSync(file) ? fs.readFileSync(file, 'utf8') : null;

if (have === want) { console.log('   = wrapper ya al día'); process.exit(0); }
if (dryRun) {
  console.log(`   [dry-run] escribiría ${file} (${have === null ? 'nuevo' : 'reemplazo'})`);
  process.exit(0);
}
if (have !== null) {
  const stamp = new Date().toISOString().replace(/[-:]/g, '').replace(/\..*/, '');
  const bak = `${file}.bak-${stamp}`;
  fs.copyFileSync(file, bak);
  console.log(`   ~ wrapper actualizado (backup: ${bak})`);
} else {
  console.log('   + wrapper creado');
}
fs.writeFileSync(file, want);
fs.chmodSync(file, 0o755);
NODE

# ----------------------------------------------------------------------------
# 2) Bloque gestionado en ~/.bashrc
# ----------------------------------------------------------------------------
say "Revisando $BASHRC..."
if [[ ! -f "$BASHRC" ]]; then
  if [[ $DRY_RUN -eq 1 ]]; then
    printf '   [dry-run] crearía %s vacío\n' "$BASHRC"
  else
    : > "$BASHRC"
    warn "$BASHRC no existía, lo creé vacío"
  fi
fi

# Guard no interactivo: sin él, ssh/scp/rsync reciben la salida de fastfetch y
# el canal SFTP se corrompe (ver incidente documentado de /root/.bashrc).
# Detección específica del guard: un 'case $- in' cualquiera no sirve como prueba.
if grep -qE '^\s*\*i\*\)\s*;;' "$BASHRC" 2>/dev/null; then
  printf '   = guard no interactivo ya presente\n'
elif [[ $DRY_RUN -eq 1 ]]; then
  printf '   [dry-run] insertaría el guard no interactivo al inicio de %s\n' "$BASHRC"
else
  GUARD_TMP="$(mktemp)"
  {
    printf '%s\n' \
      '# gentle-env: guard no interactivo (protege ssh/scp/rsync de fastfetch)' \
      'case $- in' \
      '    *i*) ;;' \
      '      *) return;;' \
      'esac' \
      ''
    cat "$BASHRC"
  } > "$GUARD_TMP"
  # Escritura atómica: con 'cat > $BASHRC' directo, una interrupción a mitad
  # deja el .bashrc truncado a cero. Se escribe al lado y se renombra.
  cp -p "$BASHRC" "$BASHRC.gentle-tmp"
  cat "$GUARD_TMP" > "$BASHRC.gentle-tmp"
  mv -f "$BASHRC.gentle-tmp" "$BASHRC"
  rm -f "$GUARD_TMP"
  printf '   + guard insertado\n'
fi

read -r -d '' BASHRC_BODY <<'BASHRC_EOF' || true
# PATH: ~/.local/bin gana sobre /usr/bin (yq v4, uv); ~/.npm-global/bin expone
# los binarios instalados con npm -g (gentle-shell entre ellos); ~/go/bin es
# donde 'go install' deja engram y otras herramientas.
case ":$PATH:" in
  *":$HOME/.local/bin:"*) ;;
  *) export PATH="$HOME/.local/bin:$PATH" ;;
esac
case ":$PATH:" in
  *":$HOME/.npm-global/bin:"*) ;;
  *) export PATH="$HOME/.npm-global/bin:$PATH" ;;
esac
if [ -d "$HOME/go/bin" ]; then
  case ":$PATH:" in
    *":$HOME/go/bin:"*) ;;
    *) export PATH="$HOME/go/bin:$PATH" ;;
  esac
fi

alias gs='gentle-shell'

# Secretos locales (no versionados)
if [ -f "$HOME/.engram-secrets" ]; then
    source "$HOME/.engram-secrets"
fi

# prompt y banner, solo si están instalados
command -v oh-my-posh >/dev/null 2>&1 && eval "$(oh-my-posh init bash --config 'honukai')"
command -v fastfetch  >/dev/null 2>&1 && fastfetch
BASHRC_EOF

BASHRC_FILE="$BASHRC" BEGIN="$MARK_BEGIN" END="$MARK_END" BODY="$BASHRC_BODY" DRY_RUN="$DRY_RUN" node <<'NODE'
const fs = require('fs');
const file = process.env.BASHRC_FILE;
const begin = process.env.BEGIN;
const end = process.env.END;
const body = process.env.BODY;
const dryRun = process.env.DRY_RUN === '1';

// Líneas sueltas equivalentes al bloque gestionado: se consolidan, no se duplican.
const dedupe = [
  /^export PATH="\$HOME\/\.local\/bin:\$PATH"\s*$/,
  /^export PATH="\$HOME\/\.npm-global\/bin:\$PATH"\s*$/,
  /^alias gs='gentle-shell'\s*$/,
  /^eval "\$\(oh-my-posh init bash .*\)"\s*$/,
  /^fastfetch\s*$/,
  /^# ── (Oh My Posh|Fastfetch)/,
  /^# Inicialización de Oh My Posh con el tema Honukai\s*$/,
  /^# Mostrar información del sistema al abrir la terminal\s*$/,
];
const engramIf = /^if \[ -f "\$HOME\/\.engram-secrets" \]; then\s*$/;

const current = fs.existsSync(file) ? fs.readFileSync(file, 'utf8') : '';
const existed = fs.existsSync(file);
const lines = current.split('\n');
const kept = [];
let inside = false;
let found = false;
let dropped = 0;

for (let i = 0; i < lines.length; i++) {
  const line = lines[i];
  if (line.trim() === begin) { inside = true; found = true; continue; }
  if (line.trim() === end) { inside = false; continue; }
  if (inside) continue;

  // Bloques if/fi de 3 líneas: solo se consolidan si el 'fi' está cerca.
  if (engramIf.test(line)) {
    let close = -1;
    for (let j = i + 1; j < Math.min(i + 6, lines.length); j++) {
      if (/^fi\s*$/.test(lines[j])) { close = j; break; }
    }
    if (close !== -1) { dropped += close - i + 1; i = close; continue; }
  }

  if (dedupe.some((re) => re.test(line))) { dropped += 1; continue; }
  // sin líneas en blanco consecutivas al consolidar
  if (line.trim() === '' && kept.length && kept[kept.length - 1].trim() === '') continue;
  kept.push(line);
}
while (kept.length && kept[kept.length - 1].trim() === '') kept.pop();

const block = `${begin}\n${body.trimEnd()}\n${end}`;
const next = `${kept.length ? `${kept.join('\n')}\n\n` : ''}${block}\n`;

if (next === current) { console.log('   = bloque de .bashrc al día'); process.exit(0); }
if (dryRun) {
  console.log(`   [dry-run] ${found ? 'reemplazaría' : 'agregaría'} el bloque gestionado` +
              (dropped ? ` (consolidando ${dropped} líneas sueltas)` : ''));
  process.exit(0);
}

const stamp = new Date().toISOString().replace(/[-:]/g, '').replace(/\..*/, '');
const bak = existed ? `${file}.bak-${stamp}` : null;
if (bak) fs.copyFileSync(file, bak);
fs.writeFileSync(`${file}.tmp`, next);
fs.renameSync(`${file}.tmp`, file);
const detail = [];
if (dropped) detail.push(`consolidé ${dropped} líneas sueltas`);
detail.push(bak ? `backup: ${bak}` : 'sin backup: no había archivo');
console.log(`   ${found ? '~ bloque de .bashrc actualizado' : '+ bloque agregado a .bashrc'} (${detail.join('; ')})`);
NODE

# ----------------------------------------------------------------------------
# 3) Bloque gestionado en ~/.profile (Go, pnpm) — sin duplicar lo que ya puso
#    install-go.sh / install-node.sh
# ----------------------------------------------------------------------------
say "Revisando $PROFILE..."
if [[ ! -f "$PROFILE" ]]; then
  if [[ $DRY_RUN -eq 1 ]]; then
    printf '   [dry-run] crearía %s con el source de .bashrc\n' "$PROFILE"
  else
    # Un .profile vacío deja los logins sin PATH ni alias: sembramos el source.
    cat > "$PROFILE" <<'PROFILE_HEAD'
# ~/.profile (install-shell-env.sh)
# Los logins de bash cargan .bashrc para tener PATH, alias y prompt.
if [ -n "$BASH_VERSION" ] && [ -f "$HOME/.bashrc" ]; then
    . "$HOME/.bashrc"
fi
PROFILE_HEAD
    warn "$PROFILE no existía, lo creé con el source de .bashrc"
  fi
fi

MISSING_PROFILE=""
# Detección por marcador propio, no por contenido genérico: el .profile del
# esqueleto de Debian ya trae PATH="$HOME/.local/bin", GOPATH y PNPM_HOME, así
# que un grep por esos nombres daba falso positivo y el bloque nunca se escribía.
# Los comentarios de abajo son los que agrega ESTE script (ver PROFILE_* abajo).
grep -qF '# PATH de usuario (install-shell-env.sh)' "$PROFILE" 2>/dev/null || MISSING_PROFILE="${MISSING_PROFILE}path "
grep -qF '# Go (install-shell-env.sh)'             "$PROFILE" 2>/dev/null || MISSING_PROFILE="${MISSING_PROFILE}go "
grep -qF '# pnpm (install-shell-env.sh)'           "$PROFILE" 2>/dev/null || MISSING_PROFILE="${MISSING_PROFILE}pnpm "

if [[ -z "$MISSING_PROFILE" ]]; then
  printf '   = PATH, Go y pnpm ya configurados\n'
elif [[ $DRY_RUN -eq 1 ]]; then
  printf '   [dry-run] agregaría configuración de: %s\n' "$MISSING_PROFILE"
else
  {
    if [[ "$MISSING_PROFILE" == *path* ]]; then
      cat <<'PROFILE_PATH'

# PATH de usuario (install-shell-env.sh)
# Va en .profile y no solo en .bashrc: los shells de login no interactivos
# (ssh 'comando', cron) nunca llegan al bloque de .bashrc por el guard.
for d in "$HOME/.local/bin" "$HOME/.npm-global/bin"; do
  case ":$PATH:" in
    *":$d:"*) ;;
    *) [ -d "$d" ] && PATH="$d:$PATH" ;;
  esac
done
export PATH
PROFILE_PATH
    fi
    if [[ "$MISSING_PROFILE" == *go* ]]; then
      cat <<'PROFILE_GO'

# Go (install-shell-env.sh)
export GOPATH=$HOME/go
export GOBIN=$GOPATH/bin
case ":$PATH:" in
  *":$GOBIN:"*) ;;
  *) export PATH="$PATH:$GOBIN" ;;
esac
PROFILE_GO
    fi
    if [[ "$MISSING_PROFILE" == *pnpm* ]]; then
      cat <<'PROFILE_PNPM'

# pnpm (install-shell-env.sh)
export PNPM_HOME="$HOME/.local/share/pnpm"
case ":$PATH:" in
  *":$PNPM_HOME:"*) ;;
  *) export PATH="$PNPM_HOME:$PATH" ;;
esac
PROFILE_PNPM
    fi
  } >> "$PROFILE"
  printf '   + agregado a .profile: %s\n' "$MISSING_PROFILE"
fi

# ----------------------------------------------------------------------------
# 4) Bloque gestionado en ~/.bashrc y ~/.profile (HyperFrames)
#    Dos defectos reales que resuelve:
#    · /tmp suele ser tmpfs (en RAM): la cache de frames vive ahí por defecto, así
#      que un render largo o en 4K puede llenar memoria y fallar. Se redirige a
#      disco. OJO: HYPERFRAMES_CACHE_DIR mueve la cache de *Chrome* (y fuerza una
#      segunda descarga de ~260 MB); la de frames es EXTRACT_CACHE_DIR.
#    · ~/.bashrc corta en shells no interactivos (guard `case $- in *i*)`), así
#      que el PATH del bloque 2 nunca llega a cron ni a agentes: `hyperframes`
#      queda en `command not found` aunque la sesión interactiva lo vea.
#    Este bloque no instala nada: si el CLI no está, es configuración inerte.
# ----------------------------------------------------------------------------
say "Revisando bloque de HyperFrames en .bashrc/.profile..."
HF_MARK_BEGIN='# >>> hyperframes-global >>>'
HF_MARK_END='# <<< hyperframes-global <<<'

# Cuerpo común, sin valores propios de esta máquina.
HF_BODY_BASHRC="$(cat <<'HF_BODY'
# HyperFrames: cache de frames fuera de /tmp (en muchas máquinas /tmp es tmpfs,
# en RAM) y el bin global visible también en shells de login no interactivos.
if [ -d "$HOME/.cache" ]; then
    export HYPERFRAMES_EXTRACT_CACHE_DIR="$HOME/.cache/hyperframes/frames"
fi
HF_BODY
)"

# .profile lleva además el PATH de login.
HF_BODY_PROFILE="$(cat <<'HF_BODY'
# HyperFrames: cache de frames fuera de /tmp (en muchas máquinas /tmp es tmpfs,
# en RAM) y el bin global visible también en shells de login no interactivos.
if [ -d "$HOME/.cache" ]; then
    export HYPERFRAMES_EXTRACT_CACHE_DIR="$HOME/.cache/hyperframes/frames"
fi
# .bashrc corta en shells no interactivos (guard del inicio): el PATH de login
# se completa acá para que cron, scripts y agentes encuentren `hyperframes`.
case ":$PATH:" in
  *":$HOME/.npm-global/bin:"*) ;;
  *) export PATH="$HOME/.npm-global/bin:$PATH" ;;
esac
# Si npm usa un prefijo personalizado, no hace falta cambiar esa configuración.
if ! command -v hyperframes >/dev/null 2>&1 && command -v npm >/dev/null 2>&1; then
    if hf_npm_prefix="$(npm config get prefix 2>/dev/null)" && [ -n "$hf_npm_prefix" ] &&
       [ -x "$hf_npm_prefix/bin/hyperframes" ]; then
        export PATH="$hf_npm_prefix/bin:$PATH"
    fi
    unset hf_npm_prefix
fi
HF_BODY
)"

HF_BASHRC_FILE="$BASHRC" HF_PROFILE_FILE="$PROFILE" \
HF_BEGIN="$HF_MARK_BEGIN" HF_END="$HF_MARK_END" \
HF_BODY_BASHRC="$HF_BODY_BASHRC" HF_BODY_PROFILE="$HF_BODY_PROFILE" \
DRY_RUN="$DRY_RUN" node <<'NODE'
const fs = require('fs');
const dryRun = process.env.DRY_RUN === '1';
const begin = process.env.HF_BEGIN;
const end = process.env.HF_END;
const targets = [
  { file: process.env.HF_BASHRC_FILE, body: process.env.HF_BODY_BASHRC },
  { file: process.env.HF_PROFILE_FILE, body: process.env.HF_BODY_PROFILE },
];

function pairsOf(lines) {
  const pairs = [];
  let open = -1;
  for (let i = 0; i < lines.length; i += 1) {
    const t = lines[i].trim();
    if (t === begin) {
      if (open !== -1) {
        throw new Error(`marcador ${begin} repetido sin cerrar (línea ${open + 1})`);
      }
      open = i;
    } else if (t === end) {
      if (open === -1) {
        throw new Error(`marcador ${end} sin apertura (línea ${i + 1})`);
      }
      pairs.push([open, i]);
      open = -1;
    }
  }
  if (open !== -1) {
    throw new Error(`marcador ${begin} sin cerrar (línea ${open + 1})`);
  }
  return pairs;
}

const hadBlock = [];
for (const { file, body } of targets) {
  const label = file.split('/').pop();
  if (!fs.existsSync(file)) {
    console.log(`   - omitido: ${label} no existe`);
    continue;
  }
  const current = fs.readFileSync(file, 'utf8');
  const lines = current.split('\n');
  const block = `${begin}\n${body.trimEnd()}\n${end}`.split('\n');

  let pairs;
  try {
    pairs = pairsOf(lines);
  } catch (e) {
    console.error(`Error en ${label}: ${e.message}. No lo toco.`);
    process.exit(1);
  }

  // Se descarta todo bloque previo (incluye duplicados pegados a mano) y se
  // inserta el canónico en la posición del primero: el resto del archivo queda
  // intacto, línea por línea.
  const out = [];
  let inserted = false;
  for (let i = 0; i < lines.length; i += 1) {
    const pair = pairs.find(([from]) => from === i);
    if (pair) {
      if (!inserted) {
        out.push(...block);
        inserted = true;
      }
      i = pair[1];
      continue;
    }
    out.push(lines[i]);
  }
  if (!inserted) {
    if (out.length && out[out.length - 1] !== '') out.push('');
    out.push(...block);
  }
  // Sin colapsar líneas en blanco finales: lo que está fuera del bloque se
  // preserva byte a byte, incluido el EOF del archivo.
  const joined = out.join('\n');
  const next = joined.endsWith('\n') ? joined : `${joined}\n`;

  if (next === current) {
    console.log(`   = bloque de ${label} al día`);
    continue;
  }
  hadBlock.push({ file, label, next, found: pairs.length > 0 });
}

// Dos fases: primero se valida y se calcula todo (arriba), después se escribe.
// Con marcadores rotos en cualquiera de los dos archivos no se modifica ninguno.
for (const { file, label, next, found } of hadBlock) {
  if (dryRun) {
    console.log(`   [dry-run] ${found ? 'reemplazaría' : 'agregaría'} el bloque en ${label}`);
    continue;
  }
  const stamp = new Date().toISOString().replace(/[-:]/g, '').replace(/\..*/, '');
  fs.copyFileSync(file, `${file}.bak-${stamp}`);
  fs.writeFileSync(`${file}.tmp`, next);
  fs.renameSync(`${file}.tmp`, file);
  console.log(`   ${found ? '~' : '+'} bloque de ${label} ${found ? 'actualizado' : 'agregado'} (backup: ${label}.bak-${stamp})`);
}
NODE

# ----------------------------------------------------------------------------
# 5) Invariantes de settings.json (imágenes inline de Gentle Shell)
#    Regla: NO debe quedar un override de protocolo. Un valor truthy equivocado
#    (p.ej. "iterm2") falla en silencio: no hay placeholder ni warning.
# ----------------------------------------------------------------------------
say "Revisando $SETTINGS..."
if [[ ! -f "$SETTINGS" ]]; then
  warn "$SETTINGS no existe (¿gentle-shell instalado?). Se omite."
else
  SETTINGS_FILE="$SETTINGS" DRY_RUN="$DRY_RUN" \
  DEF_PROVIDER="${PI_DEFAULT_PROVIDER:-nan}" \
  DEF_MODEL="${PI_DEFAULT_MODEL:-deepseek-v4-flash}" \
  DEF_THINKING="${PI_DEFAULT_THINKING:-high}" \
  node <<'NODE'
const fs = require('fs');
const file = process.env.SETTINGS_FILE;
const dryRun = process.env.DRY_RUN === '1';
let s;
try {
  s = JSON.parse(fs.readFileSync(file, 'utf8'));
} catch (e) {
  console.error(`Error: ${file} no es JSON válido (${e.message}). No lo toco.`);
  process.exit(1);
}
const report = [];
let changed = false;

// (a) Sin override de protocolo: la autodetección de capacidades debe operar.
if (s.terminal && Object.prototype.hasOwnProperty.call(s.terminal, 'images')) {
  const prev = s.terminal.images;
  delete s.terminal.images;
  report.push(`- terminal.images (era ${JSON.stringify(prev)}) -> autodetección`);
  changed = true;
}

// (b) Defaults de imágenes, sin pisar elecciones existentes.
const img = (s.images && typeof s.images === 'object') ? s.images : {};
for (const [k, v] of Object.entries({ autoResize: true, blockImages: false })) {
  if (!(k in img)) { img[k] = v; report.push(`+ images.${k} = ${JSON.stringify(v)}`); changed = true; }
}
s.images = img;

// (c) Defaults de modelo, solo si faltan.
const defaults = {
  defaultProvider: process.env.DEF_PROVIDER,
  defaultModel: process.env.DEF_MODEL,
  defaultThinkingLevel: process.env.DEF_THINKING,
};
for (const [k, v] of Object.entries(defaults)) {
  if (s[k] === undefined) { s[k] = v; report.push(`+ ${k} = ${JSON.stringify(v)}`); changed = true; }
}

if (!changed) { console.log('   = settings ya cumplen los invariantes'); process.exit(0); }
for (const line of report) console.log(`   ${line}`);
if (dryRun) { console.log(`   [dry-run] escribiría ${file}`); process.exit(0); }

const stamp = new Date().toISOString().replace(/[-:]/g, '').replace(/\..*/, '');
fs.copyFileSync(file, `${file}.bak-${stamp}`);
fs.writeFileSync(`${file}.tmp`, `${JSON.stringify(s, null, 2)}\n`);
fs.renameSync(`${file}.tmp`, file);
console.log(`   escrito (backup: ${file}.bak-${stamp})`);
NODE
fi

# ----------------------------------------------------------------------------
# 6) Prefix de npm del usuario (~/.npmrc)
#    Sin esto 'npm i -g' escribe en el Node del sistema (/usr/local/lib/nodejs),
#    que el usuario no puede tocar -> EACCES. Es la config que faltaba en una
#    máquina limpia y que acá estaba puesta a mano.
# ----------------------------------------------------------------------------
say "Revisando prefix de npm..."
if ! command -v npm >/dev/null 2>&1; then
  warn "npm no está en PATH (¿install-node.sh pendiente?). Se omite."
else
  NPM_PREFIX_ACTUAL="$(npm config get prefix 2>/dev/null || true)"
  if npm_prefix_writable "$NPM_PREFIX_ACTUAL"; then
    printf '   = prefix escribible: %s\n' "$NPM_PREFIX_ACTUAL"
  else
    say "   prefix no escribible ($NPM_PREFIX_ACTUAL) -> $HOME_DIR/.npm-global"
    if [[ $DRY_RUN -eq 1 ]]; then
      printf '   [dry-run] npm config set prefix %s\n' "$HOME_DIR/.npm-global"
    else
      npm config set prefix "$HOME_DIR/.npm-global"
      mkdir -p "$HOME_DIR/.npm-global"
      printf '   + prefix configurado en ~/.npmrc\n'
    fi
  fi
fi

# ----------------------------------------------------------------------------
# 7) Verificación
# ----------------------------------------------------------------------------
if [[ $DRY_RUN -eq 1 ]]; then
  say "Verificación: omitida (--dry-run)"
else
  say "Verificando..."

  if [[ -x "$WRAPPER" ]]; then
    echo "   gentle-ai:   wrapper ejecutable ($WRAPPER)"
  else
    warn "el wrapper no quedó ejecutable"
  fi

  CHANNEL_HOME="$HOME_DIR/.pi/gentle-ai"
  if [[ -r "$CHANNEL_HOME/channel.json" ]]; then
    commit="$(jq -r '.gentleAiCommit // empty' "$CHANNEL_HOME/channel.json" 2>/dev/null || true)"
    if [[ -n "$commit" && -x "$CHANNEL_HOME/main/gentle-ai/$commit/gentle-ai" ]]; then
      echo "   canal main:  build ${commit:0:12} presente"
    else
      warn "channel.json apunta a un build ausente (¿corriste gentle-pi alguna vez?)"
    fi
  else
    warn "sin $CHANNEL_HOME/channel.json: el wrapper no resolverá hasta que gentle-pi corra"
  fi

  echo "   PATH login:  $(bash -lc 'echo "$PATH"' 2>/dev/null | tr ':' '\n' | grep -cE 'local/bin|npm-global/bin|go/bin') rutas relevantes"
  if [[ -d "$HOME_DIR/go/bin" ]] && ! bash -lc 'echo "$PATH"' 2>/dev/null | tr ':' '\n' | grep -qx "$HOME_DIR/go/bin"; then
    warn "$HOME_DIR/go/bin tiene binarios pero no está en el PATH de login (¿.profile sin el bloque Go?)"
  fi
  command -v npm >/dev/null 2>&1 && echo "   npm prefix:  $(npm config get prefix 2>/dev/null)"
  if bash -lc 'command -v yq >/dev/null 2>&1' 2>/dev/null; then
    echo "   yq:          $(bash -lc 'yq --version 2>/dev/null | head -1' 2>/dev/null)"
  else
    warn "yq no resuelve en shell de login"
  fi

  grep -qE '^\s*\*i\*\)\s*;;' "$BASHRC" 2>/dev/null && echo "   guard:       presente en .bashrc" \
    || warn "falta el guard no interactivo"
  grep -q "$MARK_BEGIN" "$BASHRC" 2>/dev/null && echo "   .bashrc:     bloque gestionado presente" \
    || warn "falta el bloque en .bashrc"

  if grep -q "$HF_MARK_BEGIN" "$BASHRC" 2>/dev/null && grep -q "$HF_MARK_BEGIN" "$PROFILE" 2>/dev/null; then
    echo "   hyperframes: bloque presente en .bashrc y .profile"
  else
    warn "falta el bloque de HyperFrames en .bashrc/.profile"
  fi
  if bash -lc 'command -v hyperframes >/dev/null 2>&1' 2>/dev/null; then
    echo "   hyperframes: $(bash -lc 'hyperframes --version 2>/dev/null | head -1') · cache $(bash -lc 'echo "$HYPERFRAMES_EXTRACT_CACHE_DIR"' 2>/dev/null)"
  else
    warn "hyperframes no resuelve en shell de login (¿'npm i -g hyperframes'?) — sólo queda la config de shell"
  fi

  if [[ -f "$SETTINGS" ]]; then
    if node -e 'const s=require(process.argv[1]);process.exit(s.terminal&&Object.prototype.hasOwnProperty.call(s.terminal,"images")?1:0)' "$SETTINGS"; then
      echo "   imágenes:    sin override de protocolo (autodetección activa)"
    else
      warn "todavía hay un terminal.images en $SETTINGS"
    fi
  fi
fi

# Poda de backups: el wrapper y los dotfiles dejan un .bak por corrida.
if command -v prune_backups >/dev/null; then
  prune_backups "$WRAPPER.bak-*" 3
  prune_backups "$BASHRC.bak-*" 3
  prune_backups "$PROFILE.bak-*" 3
fi

cat <<EOF

Listo. Recordá:
  · Los cambios en .bashrc/.profile aplican en terminales nuevas (o 'source ~/.bashrc').
  · En Gentle Shell, '/reload' alcanza para que se re-evalúe la capacidad de imágenes.
  · Este script NO instala paquetes: en una máquina nueva corré antes
    install-node.sh, install-go.sh, install-tooling.sh e install-dev-env.sh.
EOF
