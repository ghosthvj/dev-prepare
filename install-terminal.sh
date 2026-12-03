#!/usr/bin/env bash
# =============================================================================
#  install-terminal.sh — Automatización de customización de terminal
#  Oh My Posh + Fastfetch para Debian/Ubuntu
# =============================================================================

set -euo pipefail

# ─── Salida (paleta compartida) ───────────────────────────────────────────────
SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=output.sh
if [[ -r "$SCRIPT_DIR/output.sh" ]]; then
  . "$SCRIPT_DIR/output.sh"
else
  info()    { printf '[INFO]  %s\n' "$*"; }
  success() { printf '[OK]    %s\n' "$*"; }
  warn()    { printf '[WARN]  %s\n' "$*" >&2; }
  error()   { printf '[ERROR] %s\n' "$*" >&2; }
  step()    { printf '\n  %s\n' "$*"; }
fi

# El instalador oficial de oh-my-posh corre con sudo y guarda los temas en
# /root/.cache/oh-my-posh/themes. El prompt del usuario busca en su propio cache
# (~/.cache/oh-my-posh/themes), así que sin este paso '--config honukai' no
# encuentra el tema y oh-my-posh cae a su default en silencio.
ensure_omp_theme() {
    local theme="${OMP_THEME:-honukai}"
    local user_cache="${XDG_CACHE_HOME:-$HOME/.cache}/oh-my-posh/themes"
    local target="$user_cache/${theme}.omp.json"
    local root_cache="/root/.cache/oh-my-posh/themes/${theme}.omp.json"

    if [ -f "$target" ]; then
        success "Tema '$theme' ya disponible en $target"
        return 0
    fi

    mkdir -p "$user_cache"
    if sudo test -r "$root_cache" 2>/dev/null; then
        # El redirect lo hace el shell del usuario (el destino es su home) y es lo que
        # queremos; solo la lectura necesita sudo.
        # shellcheck disable=SC2024
        sudo cat "$root_cache" > "$target"
        success "Tema '$theme' copiado desde el cache de root a $target"
    elif curl -fsSL -o "$target" \
        "https://raw.githubusercontent.com/JanDeDobbeleer/oh-my-posh/main/themes/${theme}.omp.json"; then
        success "Tema '$theme' descargado a $target"
    else
        rm -f "$target"
        warn "No pude obtener el tema '$theme'; oh-my-posh usará su default."
    fi
}

# ─── Detectar distribución ────────────────────────────────────────────────────
detect_distro() {
    if [ -f /etc/os-release ]; then
        # shellcheck source=/dev/null
        . /etc/os-release
        DISTRO_ID="${ID,,}"   # debian, ubuntu, linuxmint, etc.
        DISTRO_LIKE="${ID_LIKE:-}"
    else
        error "No se puede detectar la distribución. Se necesita /etc/os-release."
        exit 1
    fi

    # Normalizar: tratar derivados de Ubuntu/Debian igual
    if [[ "$DISTRO_ID" == "ubuntu" || "$DISTRO_LIKE" == *"ubuntu"* ]]; then
        DISTRO_FAMILY="ubuntu"
    elif [[ "$DISTRO_ID" == "debian" || "$DISTRO_LIKE" == *"debian"* ]]; then
        DISTRO_FAMILY="debian"
    else
        warn "Distribución no reconocida explícitamente ($DISTRO_ID). Se intentará continuar como Debian."
        DISTRO_FAMILY="debian"
    fi

    info "Distribución detectada: ${BOLD}${DISTRO_ID}${RESET} (familia: ${DISTRO_FAMILY})"
}

# ─── Verificar sudo ───────────────────────────────────────────────────────────
check_sudo() {
    if ! sudo -v &>/dev/null; then
        error "Se necesitan permisos de sudo para continuar."
        exit 1
    fi
}

# ─── Instalar dependencias base ───────────────────────────────────────────────
install_dependencies() {
    step "1/5 · Instalando dependencias base"
    sudo apt update -qq
    sudo apt install -y curl unzip
    success "curl y unzip instalados."
}

# Un .bashrc inexistente se creaba con el append, sin el guard no interactivo:
# fastfetch corría en cada shell no interactivo y corrompía el canal SFTP de scp.
ensure_bashrc() {
    BASHRC="$HOME/.bashrc"
    [ -f "$BASHRC" ] && return 0
    {
        echo '# ~/.bashrc'
        echo '# gentle-env: guard no interactivo (protege ssh/scp/rsync de fastfetch)'
        echo 'case $- in'
        echo '    *i*) ;;'
        echo '      *) return;;'
        echo 'esac'
    } > "$BASHRC"
    warn "$BASHRC no existía: lo creé con el guard no interactivo."
}

# ─── Instalar Oh My Posh ──────────────────────────────────────────────────────
install_oh_my_posh() {
    step "2/5 · Instalando Oh My Posh"

    if command -v oh-my-posh &>/dev/null; then
        warn "Oh My Posh ya está instalado. Saltando instalación."
        ensure_omp_theme
    else
        info "Descargando e instalando Oh My Posh en /usr/local/bin…"
        # Descargar y validar antes de ejecutar como root: con 'curl | sudo bash'
        # un 404 o un cuerpo HTML se ejecutaba igual, con privilegios.
        OMP_INSTALLER="$(mktemp)"
        if ! curl -fsSL --retry 2 -o "$OMP_INSTALLER" https://ohmyposh.dev/install.sh; then
            rm -f "$OMP_INSTALLER"
            error "no pude descargar el instalador de Oh My Posh."
            exit 1
        fi
        if [[ ! -s "$OMP_INSTALLER" ]] || [[ "$(head -c 2 "$OMP_INSTALLER")" != "#!" ]]; then
            rm -f "$OMP_INSTALLER"
            error "el instalador de Oh My Posh descargado no es un script válido; se aborta."
            exit 1
        fi
        sudo bash "$OMP_INSTALLER" -d /usr/local/bin
        rm -f "$OMP_INSTALLER"
        success "Oh My Posh instalado correctamente."
    fi

    # Configurar Nerd Font (interactivo, el usuario elige)
    ensure_omp_theme

    info "Iniciando instalador de Nerd Fonts…"
    echo -e "${YELLOW}  → Fuente por defecto: FiraCode (override: OMP_FONT=OtroNombre)${RESET}"
    echo -e "${YELLOW}  → Lista de fuentes: oh-my-posh font list${RESET}"
    # oh-my-posh >= 2x exige el nombre de la fuente como argumento:
    # sin argumento falla con "accepts 1 arg(s), received 0".
    # Nombres válidos: 'oh-my-posh font list'. Override: OMP_FONT=<nombre>.
    # 'font install' es interactivo: sin TTY (bootstrap por pipe, CI, scp) se queda
    # esperando input y cuelga toda la cadena. Se omite salvo que se fuerce.
    if [[ -t 0 && -t 1 ]] || [[ "${OMP_FONT_INSTALL:-0}" == "1" ]]; then
        oh-my-posh font install "${OMP_FONT:-FiraCode}" || warn "Instalación de fuente cancelada o fallida. Puedes instalarla manualmente después."
    else
        warn "sin TTY: se omite la instalación de la Nerd Font (evita colgar el bootstrap)."
        warn "  Cuando quieras: oh-my-posh font install ${OMP_FONT:-FiraCode}"
        warn "  O forzalo con: OMP_FONT_INSTALL=1 ./bootstrap.sh"
    fi

    # Añadir inicialización al .bashrc si no existe ya
    BASHRC="$HOME/.bashrc"
    OMP_INIT_LINE="eval \"\$(oh-my-posh init bash --config 'honukai')\""

    ensure_bashrc
    if grep -qF "oh-my-posh init bash" "$BASHRC"; then
        warn "Oh My Posh ya está configurado en ~/.bashrc. Sin cambios."
    else
        info "Añadiendo Oh My Posh al ~/.bashrc…"
        {
            echo ""
            echo "# ── Oh My Posh ─────────────────────────────────────────────"
            echo "# Inicialización de Oh My Posh con el tema Honukai"
            echo "$OMP_INIT_LINE"
        } >> "$BASHRC"
        success "Línea de inicialización añadida al ~/.bashrc."
    fi
}

# ─── Instalar Fastfetch ────────────────────────────────────────────────────────
install_fastfetch() {
    step "3/5 · Instalando Fastfetch"

    if command -v fastfetch &>/dev/null; then
        warn "Fastfetch ya está instalado. Saltando instalación."
    else
        if [[ "$DISTRO_FAMILY" == "ubuntu" ]]; then
            info "Añadiendo PPA de Fastfetch…"
            sudo add-apt-repository -y ppa:zhangsongcui3371/fastfetch
            sudo apt update -qq
        fi
        # En Debian el paquete puede no estar en los repos: no se aborta el resto
        # del script (prompt, tema, config) por un logo que es cosmético.
        if sudo apt install -y fastfetch; then
            success "Fastfetch instalado correctamente."
        else
            warn "no pude instalar fastfetch desde apt; se configura igual el resto."
        fi
    fi
}

# ─── Logo de Fastfetch ─────────────────────────────────────────────────────────────────────
# Dibuja el fantasma pixelado de ghosthvj con medios bloques (▀ ▄ █).
# Cada píxel ocupa una celda de ancho y media de alto: el wordmark queda al doble
# del tamaño de un píxel y el logo entra en 6 líneas.
# Override del nombre del archivo: FASTFETCH_LOGO=<nombre>
install_fastfetch_logo() {
    step "4/5 · Instalando logo de Fastfetch"

    local logo_dir="${XDG_DATA_HOME:-$HOME/.local/share}/fastfetch/logos"
    local logo_name="${FASTFETCH_LOGO:-ghosthvj}"
    local logo_file="$logo_dir/$logo_name"

    local esc=$'\033'
    local reset="${esc}[0m"
    local bold="${esc}[1m"
    local nobold="${esc}[22m"
    local fg_green="${esc}[38;2;57;255;20m"      # --primary cyber
    local fg_text="${esc}[38;2;234;255;244m"      # texto casi blanco
    local fg_cursor="${esc}[38;2;0;168;255m"      # azul del cursor

    # 1 = píxel encendido, 0 = fondo. 9 columnas x 8 filas.
    local -a map=(
        "001111100"
        "011111110"
        "111111111"
        "110010011"
        "110010011"
        "111111111"
        "101111101"
        "101010101"
    )

    mkdir -p "$logo_dir"
    : > "$logo_file"

    local i x top bottom top_on bottom_on glyph line
    for ((i = 0; i < ${#map[@]}; i += 2)); do
        top="${map[i]}"
        bottom="${map[i + 1]}"
        line=""
        for ((x = 0; x < ${#top}; x++)); do
            top_on="${top:x:1}"
            bottom_on="${bottom:x:1}"
            if [[ $top_on == 1 && $bottom_on == 1 ]]; then
                glyph="█"
            elif [[ $top_on == 1 ]]; then
                glyph="▀"
            elif [[ $bottom_on == 1 ]]; then
                glyph="▄"
            else
                glyph=""
            fi
            if [[ -n $glyph ]]; then
                line+="${fg_green}${glyph}${reset}"
            else
                line+=" "
            fi
        done
        # Sin espacios a la derecha: fastfetch mide el ancho del logo por línea.
        while [[ $line == *" " ]]; do line="${line% }"; done
        printf '%s\n' "$line" >> "$logo_file"
    done

    printf '\n' >> "$logo_file"
    printf '%s\n' \
        "${bold}${fg_text}ghost${reset}${fg_green}hvj${reset}${nobold}${fg_cursor}█${reset}" \
        >> "$logo_file"

    success "Logo '$logo_name' instalado en $logo_file"
}

# ─── Configurar Fastfetch ──────────────────────────────────────────────────────
configure_fastfetch() {
    step "5/5 · Configurando Fastfetch"

    FASTFETCH_CONFIG_DIR="$HOME/.config/fastfetch"
    FASTFETCH_CONFIG="$FASTFETCH_CONFIG_DIR/config.jsonc"

    mkdir -p "$FASTFETCH_CONFIG_DIR"

    # Hacer backup si ya existe una configuración
    if [ -f "$FASTFETCH_CONFIG" ]; then
        BACKUP="${FASTFETCH_CONFIG}.bak.$(date +%Y%m%d_%H%M%S)"
        warn "Existe una configuración previa. Guardando backup en: $BACKUP"
        cp "$FASTFETCH_CONFIG" "$BACKUP"
        command -v prune_backups >/dev/null && prune_backups "${FASTFETCH_CONFIG}.bak.*" 3
    fi

    info "Escribiendo configuración personalizada…"
    cat > "$FASTFETCH_CONFIG" << 'EOF'
{
    "$schema": "https://github.com/fastfetch-cli/fastfetch/raw/dev/doc/json_schema.json",
    "logo": {
        "source": "__FASTFETCH_LOGO__",
        "padding": {
            "top": 1
        }
    },
    "display": {
        "separator": " ›  "
    },
    "modules": [
        "break",
        {
            "type": "os",
            "key": " ",
            "keyColor": "31"
        },
        {
            "type": "kernel",
            "key": " ",
            "keyColor": "32"
        },
        {
            "type": "packages",
            "key": " ",
            "keyColor": "33"
        },
        {
            "type": "shell",
            "key": " ",
            "keyColor": "34"
        },
        {
            "type": "terminal",
            "key": " ",
            "keyColor": "35"
        },
        {
            "type": "wm",
            "key": " ",
            "keyColor": "36"
        },
        "break"
    ]
}
EOF
    success "Configuración de Fastfetch aplicada en $FASTFETCH_CONFIG."

    # El logo se instala antes; acá solo se apunta la config a ese archivo.
    # Escapar los caracteres especiales de sed en el reemplazo: '/' corta el
    # comando y '&' inserta el texto matcheado, así que un FASTFETCH_LOGO con
    # esos caracteres rompía el config.
    LOGO_VALUE="${FASTFETCH_LOGO:-ghosthvj}"
    LOGO_ESCAPED="${LOGO_VALUE//\\/\\\\}"
    LOGO_ESCAPED="${LOGO_ESCAPED//\//\\/}"
    LOGO_ESCAPED="${LOGO_ESCAPED//&/\\&}"
    sed -i "s/__FASTFETCH_LOGO__/${LOGO_ESCAPED}/" "$FASTFETCH_CONFIG"
    success "Fastfetch usará el logo '${FASTFETCH_LOGO:-ghosthvj}' por defecto."

    # Añadir fastfetch al .bashrc si no existe ya
    BASHRC="$HOME/.bashrc"
    ensure_bashrc
    if grep -qxF "fastfetch" "$BASHRC" 2>/dev/null; then
        warn "fastfetch ya está en ~/.bashrc. Sin cambios."
    else
        info "Añadiendo fastfetch al ~/.bashrc…"
        {
            echo ""
            echo "# ── Fastfetch ───────────────────────────────────────────────"
            echo "# Mostrar información del sistema al abrir la terminal"
            echo "fastfetch"
        } >> "$BASHRC"
        success "fastfetch añadido al ~/.bashrc."
    fi
}

# ─── Resumen final ────────────────────────────────────────────────────────────
print_summary() {
    echo ""
    echo -e "${GREEN}${BOLD}╔══════════════════════════════════════════════╗${RESET}"
    echo -e "${GREEN}${BOLD}║   ✅  ¡Instalación completada con éxito!     ║${RESET}"
    echo -e "${GREEN}${BOLD}╚══════════════════════════════════════════════╝${RESET}"
    echo ""
    echo -e "  ${BOLD}Próximos pasos:${RESET}"
    echo -e "  ${CYAN}1.${RESET} Cambia la fuente de tu emulador de terminal a la ${BOLD}Nerd Font${RESET} instalada."
    echo -e "  ${CYAN}2.${RESET} Recarga la configuración con: ${BOLD}source ~/.bashrc${RESET}"
    echo -e "  ${CYAN}3.${RESET} (Opcional) Cambia el tema de Oh My Posh editando ~/.bashrc"
    echo -e "     → Lista de temas disponibles: ${BOLD}https://ohmyposh.dev/docs/themes${RESET}"
    echo -e "  ${CYAN}4.${RESET} (Opcional) Cambia el logo de Fastfetch:"
    echo -e "     → Logo instalado: ${BOLD}${FASTFETCH_LOGO:-ghosthvj}${RESET} (${BOLD}fastfetch --logo ${FASTFETCH_LOGO:-ghosthvj}${RESET})"
    echo -e "     → Ver logos: ${BOLD}fastfetch --list-logos${RESET}"
    echo -e "     → Editar:    ${BOLD}~/.config/fastfetch/config.jsonc${RESET}"
    echo ""
}

# ─── Punto de entrada ─────────────────────────────────────────────────────────
main() {
    echo ""
    echo -e "${BOLD}${CYAN}  Terminal Customization Setup${RESET}"
    echo -e "${CYAN}  Oh My Posh + Fastfetch · Debian/Ubuntu${RESET}"
    echo ""

    check_sudo
    detect_distro
    install_dependencies
    install_oh_my_posh
    install_fastfetch
    install_fastfetch_logo
    configure_fastfetch
    print_summary
}

main "$@"
