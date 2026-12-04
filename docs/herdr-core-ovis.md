# herdr-core + Ovis

Dos piezas, un objetivo: terminales (y agentes) que siguen vivos aunque cierres la
sesión, y un cliente web/teléfono que los mire, todo arrancando solo después de un
reboot.

- **herdr-core (`hc`)** — el core de terminales. No dibuja nada: se usa desde el shell
  (`hc run`, `hc ls`, `hc attach`) o desde una app que hable su API.
- **Ovis** — cliente web y de teléfono. Escucha en `0.0.0.0:7317`, o sea **todas las IP
  del equipo** (`--host 127.0.0.1` lo deja sólo loopback), y **lee** el socket de
  herdr-core: hay dos backends de herdr (`herdr` = TUI, `herdr-core` = lo que usa la app)
  y ovis sirve **uno solo** por instancia. Acá se fuerza `OVIS_RUNTIME=herdr-core`, así
  que ovis muestra las terminales del core y no las del TUI.

```
install-herdr-core.sh   →  hc + herdr-core.service (systemd de usuario) + lingering
install-ovis.sh         →  ovis sobre herdr-core + ovis.service (systemd de usuario)
```

## Orden y por qué

Va primero herdr-core y después Ovis. El instalador de ovis decide qué instalar mirando
el equipo: si ve `hc` y no ve `herdr` elige herdr-core, si ve `herdr` elige el plugin del
TUI. Como acá se fuerza `OVIS_RUNTIME=herdr-core` en el `env`, la detección da igual, pero
el core tiene que estar vivo: ovis nunca lo arranca.

## Quién arranca qué después de un reboot

| Unidad | Arranca | Depende de |
| --- | --- | --- |
| `herdr-core.service` | `hc server start` (idempotente) | nada |
| `ovis.service` | el server de ovis | `herdr-core.service`, vía drop-in |

- **Lingering** (`loginctl enable-linger $USER`) es lo que mantiene las unidades de
  usuario vivas sin sesión abierta. Sin lingering sobreviven mientras haya una sesión.
- El drop-in `~/.config/systemd/user/ovis.service.d/10-herdr-core.conf` agrega
  `Wants=`/`After=herdr-core.service`, así que ovis espera al core. Va como drop-in y no
  dentro de la unidad para sobrevivir a que el instalador de ovis reescriba su
  `ovis.service` en la próxima actualización.

## Trampas (probadas)

1. **Escuchar en todas las IPs obliga a token.** Ovis gatea los datos por `OVIS_TOKEN`:
   sin token, con `HOST` no-loopback, sirve **acceso total** (`via: "open"`) y sólo imprime
   un warning. Cuando `HOST` no es loopback, el instalador genera un token si no hay
   uno con valor. Si una asignación vacía oculta un token existente, conserva ese token.
   Si el directorio no permite reemplazar el archivo pero el `env` es escribible, el
   instalador comenta las asignaciones vacías sin truncarlo. El `env` queda en `0600` y
   la unidad **no arranca** si el token falta o está vacío (con `HOST` vacío o ausente,
   Ovis usa loopback y no hace falta token).
2. **HTTP plano con token = token legible en el camino de red.** Abrir `0.0.0.0` es lo que
   permite llegar desde el teléfono o desde otra máquina, pero sobre `http://` cualquiera
   que vea el tráfico lee el token y después cada tecla. Para eso hay tres salidas, y no
   son excluyentes:
   - **Tailscale** (recomendado fuera de la LAN): `tailscale serve --bg --https=443
     http://127.0.0.1:7317` y usar esa URL desde el teléfono.
   - **Listener HTTPS en la LAN**: `OVIS_LAN_HTTPS_PORT=7318` en el `env`. Escucha sólo en
     las IPv4 **privadas** (`10.x`, `172.16-31.x`, `192.168.x`, `169.254.x`) con
     certificado (autofirmado, comparar la huella SHA-256 que imprime al arrancar, o
     `OVIS_LAN_HTTPS_CERT`/`_KEY`). Ojo: **no cubre** una IP pública ni una tailnet
     `100.x`, así que no reemplaza a `HOST=0.0.0.0`.
   - **Red confiable** punto a punto: es lo único que protege el token en claro.
   Y no mezclar: si el listener principal (`HOST`) apunta a la misma IP de la LAN por
   `http://`, el navegador guarda la cookie por dirección y te tira afuera de la pestaña
   HTTPS.
3. **`loginctl enable-linger` puede fallar sin polkitd** (`Failed to execute
   /usr/bin/pkttyagent`). Salida: `sudo loginctl enable-linger $USER`, o
   `sudo apt-get install -y polkitd` y reintentar. Los scripts lo intentan, avisan y no
   cortan.
4. **Ovis no sobrevive si lo arrancó el TUI.** En la ruta del plugin, el dueño de ovis es
   el proceso del TUI: muere al cerrarlo, al reiniciar el core y en el reboot.
   `ovis.service` ejecuta el mismo `server/managed.ts` con el mismo `env`, así que el
   plugin lo detecta y no lo duplica.
5. **No hay que reiniciar el core para arreglar nada.** `install-herdr-core.sh` sólo
   arranca un core detenido; reiniciarlo mata las terminales y los agentes que viven
   adentro. Para bajarlo hay un camino explícito: `hc server stop`.

## Verificación

```bash
hc server status                       # core vivo, keeps_running_after_logout: true
systemctl --user status herdr-core ovis --no-pager | head -20
curl -s http://127.0.0.1:7317/api/health
# esperado: "runtime":"herdr-core", "terminal_attach":true y la versión de hc (0.1.x)

# que se llegue por las IP del equipo y no sólo por loopback:
for ip in $(ip -o -4 addr show scope global | awk '{print $4}' | cut -d/ -f1); do
  printf '%s → ' "$ip"; curl -s -o /dev/null -w '%{http_code}\n' "http://$ip:7317/api/health"
done
curl -s -o /dev/null -w '%{http_code}\n' http://<ip>:7317/api/terminals   # 401: los datos piden token
```

Si el health responde con la versión del TUI (0.9.x) y sin `runtime`, el `OVIS_RUNTIME`
no se aplicó: revisá el `env` (`~/.config/ovis/env` en la ruta del instalador,
`<config-dir del plugin>/env` en la ruta del plugin, ambos `0600`).

## Variables

| Variable | Efecto |
| --- | --- |
| `HC_INSTALL_DIR` | Dónde instalar `herdr-core` (default `~/.local/bin`) |
| `HC_VERSION` / `--version` | Fija la versión de `hc` en vez de la última |
| `HERDR_RELEASES_URL` | Otro servidor de releases de herdr-core |
| `OVIS_INSTALLER_URL` | Otro instalador de ovis (default `https://ovis.sh/install.sh`) |
| `OVIS_RUNTIME` / `OVIS_HC_BIN` | Runtime y binario que usa ovis; los scripts los fuerzan |
| `OVIS_HOST` / `--host` | Dirección donde escucha Ovis (default `0.0.0.0`; `127.0.0.1` = sólo loopback). Si Ovis ya está activo como servicio, indicar una dirección explícita reinicia Ovis, no herdr-core. La escucha efectiva se verifica con `ss` (`iproute2`) contra las IP resueltas del nombre, si corresponde. `--dry-run` no requiere `ss`. |
| `OVIS_LAN_HTTPS_PORT` | Segundo listener HTTPS en las IPv4 privadas (ej. `7318`) |
| `--no-service` | Sin unidad systemd: sólo se instala/arranca una vez |
| `--dry-run` | Muestra el plan sin tocar nada |
