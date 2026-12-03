#!/usr/bin/env bash
# Reproduce el entorno de desarrollo con MCPs (codegraph + context7 + playwright)
# sobre gentle-shell / gentle-pi.
#
# Uso:  ./install-dev-env.sh                       -> configura MCPs + instala browsers
#       ./install-dev-env.sh --dry-run             -> muestra qué haría, sin tocar nada
#       ./install-dev-env.sh --skip-browsers       -> solo configura MCPs
#       ./install-dev-env.sh --with-system-chromium-> además instala chromium del sistema (apt)
#
# Variables opcionales:
#   MCP_CONFIG=$HOME/.gentle-shell/agent/mcp.json   archivo de config a escribir
#   PLAYWRIGHT_OUTPUT_DIR=$HOME/.cache/playwright-mcp   donde van snapshots/screenshots
#   PLAYWRIGHT_BROWSERS_PATH=~/.cache/ms-playwright cache de browsers (la lee playwright)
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
SKIP_BROWSERS=0
WITH_SYSTEM_CHROMIUM=0

while [[ $# -gt 0 ]]; do
  case "$1" in
    --dry-run)             DRY_RUN=1 ;;
    --skip-browsers)       SKIP_BROWSERS=1 ;;
    --with-system-chromium) WITH_SYSTEM_CHROMIUM=1 ;;
    -h|--help)
      sed -n '2,13p' "$0" | sed 's/^# \{0,1\}//'
      exit 0 ;;
    *) echo "Opción desconocida: $1 (usá --help)" >&2; exit 1 ;;
  esac
  shift
done

# ----------------------------------------------------------------------------
# Rutas y valores canónicos
# ----------------------------------------------------------------------------
# gentle-shell define PI_CODING_AGENT_DIR y deriva su home de $HOME/.gentle-shell/agent.
# Su mcp.json REEMPLAZA el set completo (no mergea con ~/.pi/agent/mcp.json).
if [[ -n "${MCP_CONFIG:-}" ]]; then
  :
elif [[ -n "${PI_CODING_AGENT_DIR:-}" ]]; then
  MCP_CONFIG="$PI_CODING_AGENT_DIR/mcp.json"
elif command -v gentle-shell >/dev/null || [[ -d "$HOME/.gentle-shell" ]]; then
  MCP_CONFIG="$HOME/.gentle-shell/agent/mcp.json"
else
  MCP_CONFIG="$HOME/.pi/agent/mcp.json"
fi
PLAYWRIGHT_OUTPUT_DIR="${PLAYWRIGHT_OUTPUT_DIR:-$HOME/.cache/playwright-mcp}"


run() {
  if [[ $DRY_RUN -eq 1 ]]; then
    printf '   [dry-run] %s\n' "$*"
  else
    "$@"
  fi
}

# ----------------------------------------------------------------------------
# Prerrequisitos (no se instalan: usá install-node.sh para eso)
# ----------------------------------------------------------------------------
say "Verificando prerrequisitos..."
command -v node >/dev/null || die "falta node (ver install-node.sh)"
command -v npm  >/dev/null || die "falta npm (ver install-node.sh)"
command -v npx  >/dev/null || die "falta npx (ver install-node.sh)"
say "   node $(node -v) · npm $(npm -v)"

if ! command -v gentle-shell >/dev/null; then
  warn "no encontré 'gentle-shell' en PATH: la config se escribe igual, pero no podré verificarla."
fi
if ! command -v codegraph >/dev/null; then
  warn "no encontré 'codegraph' en PATH: se omite ese server del config."
fi

# ----------------------------------------------------------------------------
# 1) Configuración de MCPs (merge idempotente, con backup)
# ----------------------------------------------------------------------------
say "Configurando MCPs en $MCP_CONFIG"

mkdir -p "$(dirname "$MCP_CONFIG")"

if command -v codegraph >/dev/null; then WITH_CODEGRAPH=1; else WITH_CODEGRAPH=0; fi

MCP_JSON_PATH="$MCP_CONFIG" \
PLAYWRIGHT_OUTPUT_DIR="$PLAYWRIGHT_OUTPUT_DIR" \
DRY_RUN="$DRY_RUN" \
WITH_CODEGRAPH="$WITH_CODEGRAPH" \
node <<'NODE'
const fs = require('fs');
const file = process.env.MCP_JSON_PATH;
const outDir = process.env.PLAYWRIGHT_OUTPUT_DIR;
const dryRun = process.env.DRY_RUN === '1';
const withCodegraph = process.env.WITH_CODEGRAPH === '1';

const desired = {
  context7: {
    command: 'npx',
    args: ['-y', '@upstash/context7-mcp'],
    description: 'Up-to-date library, framework, SDK, API and CLI documentation with code examples.',
  },
  playwright: {
    command: 'npx',
    args: ['-y', '@playwright/mcp@latest', '--browser=chromium', `--output-dir=${outDir}`],
    description: 'Browser automation: navigate pages, take screenshots, inspect console/DOM for UI verification.',
  },
};
if (withCodegraph) {
  desired.codegraph = {
    command: 'codegraph',
    args: ['serve', '--mcp'],
    description: 'CodeGraph index: symbol search and source/call-path exploration for this workspace.',
  };
}

let current = { mcpServers: {} };
let existed = false;
if (fs.existsSync(file)) {
  existed = true;
  const raw = fs.readFileSync(file, 'utf8').trim();
  if (raw !== '') {
    let parsed;
    try {
      parsed = JSON.parse(raw);
    } catch (e) {
      console.error(`Error: ${file} no es JSON válido (${e.message}). No lo toco.`);
      process.exit(1);
    }
    if (typeof parsed !== 'object' || parsed === null || Array.isArray(parsed)) {
      console.error(`Error: ${file} no contiene un objeto JSON. No lo toco.`);
      process.exit(1);
    }
    current = parsed;
  }
}
if (typeof current.mcpServers !== 'object' || current.mcpServers === null || Array.isArray(current.mcpServers)) {
  console.error(`Error: "mcpServers" en ${file} no es un objeto. No lo toco.`);
  process.exit(1);
}

const same = (a, b) => JSON.stringify(a) === JSON.stringify(b);
const next = { ...current, mcpServers: { ...current.mcpServers } };
const report = [];

for (const [name, entry] of Object.entries(desired)) {
  const prev = next.mcpServers[name];
  if (!prev) {
    next.mcpServers[name] = entry;
    report.push(`+ ${name} (agregado)`);
  } else if (same(prev, entry)) {
    report.push(`= ${name} (sin cambios)`);
  } else {
    next.mcpServers[name] = entry;
    report.push(`~ ${name} (actualizado a los args canónicos)`);
  }
}

// Servidores ajenos que ya existían: solo se informan, nunca se tocan.
const foreign = Object.keys(next.mcpServers).filter((n) => !(n in desired));
if (foreign.length) report.push(`! preservados tal cual: ${foreign.join(', ')}`);

const serialized = `${JSON.stringify(next, null, 2)}\n`;
const changed = serialized !== (existed ? fs.readFileSync(file, 'utf8') : '');

for (const line of report) console.log(`   ${line}`);

if (!changed) {
  console.log('   archivo ya estaba al día');
  process.exit(0);
}
if (dryRun) {
  console.log('   [dry-run] escribiría el archivo con este contenido:');
  console.log(serialized.replace(/^/gm, '      '));
  process.exit(0);
}

const stamp = new Date().toISOString().replace(/[-:]/g, '').replace(/\..*/, '');
const backup = `${file}.bak-${stamp}`;
if (existed) fs.copyFileSync(file, backup);
fs.writeFileSync(`${file}.tmp`, serialized);
fs.renameSync(`${file}.tmp`, file);
console.log(`   escrito. backup: ${existed ? backup : '(no había archivo previo)'}`);
NODE
  command -v prune_backups >/dev/null && prune_backups "${MCP_CONFIG}.bak-*" 3

if [[ $DRY_RUN -eq 0 ]]; then
  node -e "const c=require(process.argv[1]);console.log('>> verify: servers =',Object.keys(c.mcpServers).join(', '))" "$MCP_CONFIG"
fi

# ----------------------------------------------------------------------------
# 2) Browsers de Playwright (mismo build que espera @playwright/mcp)
# ----------------------------------------------------------------------------
if [[ $SKIP_BROWSERS -eq 1 ]]; then
  say "Browsers: omitidos (--skip-browsers)"
else
  say "Resolviendo playwright-core que espera @playwright/mcp@latest..."
  # Si la consulta a npm falla (sin red, registry caído) no se aborta: el mcp.json
  # ya se escribió y romper acá dejaba la corrida a medias.
  PW_CORE_VERSION="$(
    MCP_PKG='@playwright/mcp@latest' node -e "
      const { execSync } = require('child_process');
      const raw = execSync('npm view ' + process.env.MCP_PKG + ' dependencies --json', { encoding: 'utf8' });
      const parsed = JSON.parse(raw);
      // npm view devuelve un array de objetos cuando hay varias versiones que cumplen el rango
      const deps = Array.isArray(parsed) ? (parsed[0] || {}) : parsed;
      process.stdout.write(deps['playwright-core'] || '');
    " 2>/dev/null || true
  )"
  if [[ -z "$PW_CORE_VERSION" ]]; then
    warn "no pude resolver la versión de playwright-core (¿red/registry?)."
    warn "  Instalá los browsers a mano: npx -y playwright-core@latest install chromium"
    SKIP_BROWSERS=1
  fi
fi

if [[ $SKIP_BROWSERS -eq 0 ]]; then
  say "   playwright-core $PW_CORE_VERSION (fijado por el MCP)"

  # playwright es idempotente: si el build ya está, no descarga nada.
  say "Instalando browsers (chromium + headless shell)..."
  run npx -y "playwright-core@${PW_CORE_VERSION}" install chromium
fi

# ----------------------------------------------------------------------------
# 3) Chromium del sistema (opcional; el MCP usa el bundleado por defecto)
# ----------------------------------------------------------------------------
if command -v chromium >/dev/null; then
  say "Chromium del sistema: $(command -v chromium) (fallback disponible)"
elif [[ $WITH_SYSTEM_CHROMIUM -eq 1 ]]; then
  say "Instalando chromium del sistema vía apt..."
  if [[ $EUID -eq 0 ]]; then
    run apt-get update -qq
    run apt-get install -y chromium
  elif command -v sudo >/dev/null; then
    run sudo apt-get update -qq
    run sudo apt-get install -y chromium
  else
    warn "no soy root y no hay sudo: saltando chromium del sistema"
  fi
else
  warn "no hay chromium del sistema; el MCP usa el bundleado (suficiente). Usá --with-system-chromium si lo querés como fallback."
fi

# ----------------------------------------------------------------------------
# 4) Verificación
# ----------------------------------------------------------------------------
if [[ $DRY_RUN -eq 1 ]]; then
  say "Verificación: omitida (--dry-run)"
else
  say "Verificando conexiones MCP..."
  # 'gentle-shell mcp list' lee SIEMPRE $HOME/.gentle-shell/agent/mcp.json;
  # si escribimos otro archivo (MCP_CONFIG a medida), verificar sería mentir.
  GS_CONFIG="$HOME/.gentle-shell/agent/mcp.json"
  if [[ "$MCP_CONFIG" != "$GS_CONFIG" ]]; then
    warn "verificación omitida: 'gentle-shell mcp list' lee $GS_CONFIG, no $MCP_CONFIG"
  elif ! command -v gentle-shell >/dev/null; then
    warn "sin CLI para verificar; abrí Pi y mirá /mcp"
  elif timeout 300 gentle-shell mcp list 2>&1 | grep -v '^  tools:'; then
    :
  else
    warn "'gentle-shell mcp list' falló; revisá la config a mano"
  fi
fi

cat <<EOF

Listo. Recordá:
  · Los MCPs se cargan al arrancar la sesión: usá /reload si Pi ya está abierto.
  · Snapshots de Playwright van a: $PLAYWRIGHT_OUTPUT_DIR
  · Config de MCPs (fuente única en este runtime): $MCP_CONFIG
EOF
