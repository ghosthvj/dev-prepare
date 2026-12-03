# dev-prepare

Scripts de preparación de una máquina Debian/Ubuntu para desarrollo: Node, Go,
tooling base, personalización de terminal, MCPs y entorno de shell.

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
| 8 | `install-shell-env.sh` | Bloque gestionado en `.bashrc`/`.profile`, wrapper `gentle-ai` |

`output.sh` es la paleta y los helpers compartidos (`info`, `warn`, `die`,
`prune_backups`, …); no se ejecuta solo.

## Variables de entorno

| Variable | Efecto |
|---|---|
| `OMP_FONT` | Fuente de Nerd Font (default `FiraCode`) |
| `OMP_FONT_INSTALL=1` | Fuerza el instalador interactivo de la fuente (sin TTY se omite) |
| `FASTFETCH_LOGO` | Nombre del logo de Fastfetch a instalar (default `ghosthvj`) |
| `GO_ALLOW_UNVERIFIED=1` | Instala Go aunque no se pueda verificar el SHA256 |
| `PLAYWRIGHT_OUTPUT_DIR` | Dónde dejan los snapshots (default `~/.cache/playwright-mcp`) |
| `SKIP_BROWSERS` / `SKIP_TERMINAL` / `SKIP_SETUP` | Equivalentes a los flags |

## Requisitos

Debian o Ubuntu con `apt-get`, `sudo` y `curl`. Si falta `curl`, el preflight lo
instala.

## Notas

- Los pasos son idempotentes: los dotfiles se manejan por bloques con marcadores y
  cada backup se poda a los 3 más recientes.
- Los instaladores remotos se descargan a un temporal, se validan y recién después
  se ejecutan; nunca `curl | sudo bash`.
- `~/.npmrc` guarda el prefix de npm; este repo no toca credenciales.
