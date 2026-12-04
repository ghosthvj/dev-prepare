# dev-prepare

Scripts de preparación de una máquina Debian/Ubuntu para desarrollo: Node, Go,
tooling base, personalización de terminal, MCPs, entorno de shell, herdr-core y Ovis.

Se corren **como tu usuario**, nunca con `sudo`: cada paso pide root solo cuando
lo necesita.

## Uso

```bash
./bootstrap.sh                  # menú interactivo (o todos, si no hay TTY)
./bootstrap.sh --all            # todos los pasos, sin menú
./bootstrap.sh --only 4         # un solo paso (número o nombre)
./bootstrap.sh --dry-run        # muestra el plan, sin ejecutar nada
./bootstrap.sh --channel main|release
./bootstrap.sh --skip-terminal --skip-browsers --skip-setup
./bootstrap.sh --skip-herdr --skip-ovis
```

## Pasos

| # | Script | Qué hace |
|---|---|---|
| 1 | `install-node.sh` | Node desde los binarios oficiales en `/usr/local/lib/nodejs` + pnpm |
| 2 | `install-go.sh` | Go en `/usr/local/go` y `/etc/profile.d/go.sh` |
| 3 | `install-tooling.sh` | apt (build-essential, shellcheck, sqlite3, jq, yq), `uv`, `yq` v4 |
| 4 | `install-terminal.sh` | Oh My Posh + tema, Nerd Font y Fastfetch (logo `ghosthvj`) |
| 5 | — | `npm i -g gentle-pi` y canal (main/release) |
| 6 | — | `gentle-shell setup` |
| 7 | `install-dev-env.sh` | MCPs (`mcp.json`) + browsers de Playwright |
| 8 | — / `install-shell-env.sh` | CLI de HyperFrames (npm) y FFmpeg (apt) si faltan; bloques de `.bashrc`/`.profile` y wrapper `gentle-ai` |
| 9 | `install-herdr-core.sh` | `hc` (herdr-core) + unidad de usuario + lingering |
| 10 | `install-ovis.sh` | Ovis apuntando a herdr-core + unidad de usuario |

Los tests viven en `tests/`: `bash tests/guards.sh` fija el fail-closed de las unidades de
ovis, que el `env` conserve sus claves, la validación de `--route`, que un fallo de
escritura no se reporte como éxito y el cableado del bootstrap. No toca systemd, ni el
core, ni ovis.

`output.sh` es la paleta y los helpers compartidos (`info`, `warn`, `die`,
`prune_backups`, …); no se ejecuta solo.

Ovis escucha en todas las IPs del equipo y exige token; `./install-ovis.sh --host 127.0.0.1`
lo deja sólo loopback. Los pasos 9 y 10 tienen su propio detalle en
[`docs/herdr-core-ovis.md`](docs/herdr-core-ovis.md): orden, arranque en el boot y las
trampas de Ovis (runtime, token, lingering).

Si ya corriste el bootstrap, usá `./bootstrap.sh --only 8` para sumar HyperFrames sin
repetir los demás pasos. El paso conserva el CLI y FFmpeg si ya están en `PATH`.
En una nueva shell, comprobá la instalación con `hyperframes --version`.

## Variables de entorno

| Variable | Efecto |
|---|---|
| `OMP_FONT` | Fuente de Nerd Font (default `FiraCode`) |
| `OMP_FONT_INSTALL=1` | Fuerza el instalador interactivo de la fuente (sin TTY se omite) |
| `FASTFETCH_LOGO` | Nombre del logo de Fastfetch a instalar (default `ghosthvj`) |
| `GO_ALLOW_UNVERIFIED=1` | Instala Go aunque no se pueda verificar el SHA256 |
| `PLAYWRIGHT_OUTPUT_DIR` | Dónde dejan los snapshots (default `~/.cache/playwright-mcp`) |
| `SKIP_BROWSERS` / `SKIP_TERMINAL` / `SKIP_SETUP` | Equivalentes a los flags |
| `HC_INSTALL_DIR` / `HC_VERSION` | Dónde y qué versión de `herdr-core` instalar |
| `OVIS_INSTALLER_URL` | Otro instalador de ovis (default `https://ovis.sh/install.sh`) |
| `OVIS_HOST` | Dirección donde escucha ovis (default `0.0.0.0`, todas las IPs; `127.0.0.1` = loopback) |

## Requisitos

Debian o Ubuntu con `apt-get`, `sudo` y `curl`. Si falta `curl`, el preflight lo
instala.

## Notas

- Los pasos son idempotentes: los dotfiles se manejan por bloques con marcadores y
  cada backup se poda a los 3 más recientes.
- Los instaladores remotos se descargan a un temporal, se validan y recién después
  se ejecutan; nunca `curl | sudo bash`.
- `~/.npmrc` guarda el prefix de npm; este repo no toca credenciales.
- `herdr-core` y Ovis no se actualizan solos desde acá: `./install-herdr-core.sh --update`
  y volver a correr `./install-ovis.sh` cuando quieras moverlos de versión.
