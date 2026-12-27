# ClaudMonWidget

[English](README.md) · [한국어](README.ko.md) · [日本語](README.ja.md) · [简体中文](README.zh-CN.md) · **Español**

Un widget de Windows translúcido y siempre visible que muestra tu consumo de
Claude Code o del CLI de OpenAI Codex.

<img src="docs/detail.png" width="312" alt="detail">

No hay nada que instalar: funciona con el PowerShell 5.1 y el WPF que vienen con
Windows, y reutiliza las credenciales que Claude Code ya guardó. Sin
`npm install` y sin un inicio de sesión aparte.

## Instalación

Windows 10/11 con Claude Code instalado y con la sesión iniciada: ese es todo el
requisito (o el CLI de OpenAI Codex, para el modo Codex). El widget solo lee
archivos que Claude Code/Codex escriben ellos mismos: hay que haber usado uno
de los dos para que aparezcan números, y el token OAuth necesita que Claude
Code se ejecute de vez en cuando para renovarse.

```powershell
git clone https://github.com/onebough/ClaudMonWidget.git
```

También sirve descomprimir un ZIP donde quieras. El widget escribe
`config.json` y `usage-cache.json` en su propia carpeta, así que debe tener
permiso de escritura (evita `C:\Program Files`). No hay instalador ni nada en el
registro: para quitarlo, borra la carpeta.

## Ejecución

Haz doble clic en **`start-hidden.vbs`**. No aparece ninguna consola. O bien:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File widget.ps1 -Skin detail
```

`-ExecutionPolicy Bypass` solo afecta a ese arranque y no cambia la directiva
del sistema.

**Solo se ejecuta un widget a la vez.** Lanzar otro mientras uno está abierto
termina en silencio, así que nunca se apilan con uno viejo encima.

La **carpeta** es portátil: cópiala a donde quieras, incluida una memoria USB, y
la configuración viaja con ella. Los números de consumo siguen viniendo de la
cuenta de Claude Code del equipo donde se ejecute.

## Arranque automático

**Con Windows** — `Win+R` → `shell:startup` y pon ahí un acceso directo a
`start-hidden.vbs`. En Cambiar icono, apunta a `icon.ico` para no quedarte con
el icono de script. Para deshacerlo, borra el acceso directo.

**Con Claude Code** — que arranque con cada sesión:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File install-hook.ps1
powershell -NoProfile -ExecutionPolicy Bypass -File install-hook.ps1 -Uninstall
```

Añade una entrada a `hooks.SessionStart` en `~/.claude/settings.json`, deja
intactos tus otros hooks y escribe antes una copia de seguridad con marca de
tiempo. Ejecutarlo dos veces no duplica nada. Ambas rutas guardan una ruta
absoluta, así que vuelve a ejecutarlo tras mover la carpeta.

**El widget sobrevive a Claude Code**: ciérralo con `종료` (salir) en su propio menú.

## Controles

Arrastra para moverlo. Al pasar el ratón aparece un tooltip con ambas ventanas,
el desglose de tokens y la antigüedad de los números. La interfaz está en
coreano; todos los textos están en `strings.json` y `skins\*.xaml`, así que para
traducirla basta con editar esos archivos. Menú contextual:

- **지금 동기화** (sincronizar ahora) — consulta a Anthropic. Al lado aparece la
  antigüedad de los números actuales.
- **Claude** / **Codex** — qué CLI mostrar. Con ambos marcados se apilan, Claude
  arriba. Siempre queda al menos uno.
- **크기** (tamaño) — pequeño, normal o detallado.
- **배경** (fondo) — panel opaco (predeterminado) o solo texto, y la opacidad.
- **항상 위에 표시** (siempre visible), **자동 동기화** (sincronización automática) —
  interruptores.
- **종료** (salir).

<img src="docs/menu.png" width="340" alt="menu">

## Tamaños

| Nombre | Muestra |
|---|---|
| `small` | Una línea por herramienta: porcentaje, barra y estado. La ventana de 7 días está en el tooltip, y ocupa el estado cuando es la que corre peligro |
| `normal` | Predeterminado. Barras de 5 horas y 7 días, tiempo hasta el reinicio y cuándo se agotará |
| `detail` | Añade la cuenta y el plan, tokens, peticiones y la última actualización |

<img src="docs/small.png" width="312" alt="small"> <img src="docs/normal.png" width="312" alt="normal">

`detail` es el de arriba del todo en esta página.

**Cómo leer la barra.** La parte rellena es lo usado; la marca blanca, el tiempo
transcurrido. Si la barra pasa la marca, al ritmo medio actual se agotará antes
del reinicio, y la línea de abajo dice cuándo. No se predice nada en el primer
10% de la ventana.

| Estado | Significado |
|---|---|
| 여유 (holgado) | Menos del 70% y alcanza hasta el reinicio |
| 주의 (atención) | 70% o más, o a un ritmo que lo agota antes del reinicio |
| 위험 (peligro) / 소진 (agotado) | 90% o más / 100% |
| 대기 (en espera) | No hay ventana en curso; la abre la primera petición |
| 2시간 전 값 (valor de hace 2 horas) | Dejaron de llegar datos nuevos; la línea de abajo dice qué hacer |
| 확인 중 (comprobando) / 값 없음 (sin valor) | La ventana acaba de reiniciarse / aún no hay nada que mostrar |

Los skins antiguos abren el tamaño más parecido: `simple1` y `simple2` abren
`small`; `border1` y `border2`, `normal`.

Un skin propio es un solo archivo `skins\<nombre>.xaml` que se abre con
`-Skin <nombre>`; el contrato de elementos está en PLAN.md.

## De dónde salen los números

Tres orígenes, del más fresco al menos.

**1. Anthropic directamente, cada 5 minutos.**
`GET https://api.anthropic.com/api/oauth/usage` con
`Authorization: Bearer <token>` y `anthropic-beta: oauth-2025-04-20`: el mismo
endpoint que llama Claude Code para dibujar `/usage`, así que los porcentajes
coinciden. El token es el que ya está en
`%USERPROFILE%\.claude\.credentials.json`; el widget nunca te pide iniciar
sesión ni lo envía a ningún otro sitio. La respuesta se guarda en
`usage-cache.json`. **Nunca se escribe en los archivos de Claude Code.**

**2. `%USERPROFILE%\.claude.json` → `cachedUsageUtilization`.**
Los mismos números, pero solo se refrescan cuando Claude Code los pide. Se le vio
44 horas sin actualizar marcando 70% mientras la llamada en vivo devolvía 28%.
Solo como respaldo.

**3. `%USERPROFILE%\.claude\projects\**\*.jsonl`.**
Tokens por petición, releídos cada 5 segundos sin tocar la red. Es nuestro
recuento, no el del servidor. La cifra de tokens de `detail` son tokens facturados; las lecturas
de caché, 20 veces mayores, solo aparecen en el tooltip.

El nombre de cuenta y la insignia de plan salen del bloque `oauthAccount` de
`~/.claude.json`, leído una vez y sin red.

**Codex.** Con **Codex** marcado, el widget lee los registros de sesión del CLI
de OpenAI Codex, `~/.codex/sessions/**/rollout-*.jsonl` (o `$CODEX_HOME`). Codex
escribe en cada turno un bloque `rate_limits` con el porcentaje y la hora de
reinicio. Normalmente `primary` es la ventana de 5 horas y `secondary` la de 7
días, pero se distinguen por `window_minutes`, no por el nombre. El plan Free
tiene una sola ventana de 30 días, que aparece como `30일` (30 días). No hay llamadas de red
ni nada que sincronizar: los números se actualizan al usar Codex. Los tokens y
las peticiones son nuestro recuento de esos mismos registros. La insignia de plan
sale de `plan_type`; no hay nombre de cuenta, así que solo pone `Codex`.

El widget dice la antigüedad de sus números y, si falla la sincronización, el
tooltip explica el motivo en una frase. Un porcentaje
cuyo `resets_at` ya pasó pertenece a una ventana caducada y **no se muestra**:
no presentar nunca un número viejo como si fuera actual es la regla sobre la que
está construido este widget. El sondeo detecta ese cambio de ventana y pide la
nueva de inmediato, así que el hueco dura segundos.

No se muestra el coste en dólares: la línea `cost-state` que lo registra se
escribe cerca del final de una sesión.

## Configuración

`config.json` se crea al cerrar por primera vez; el menú cambia casi todo.

| Clave | Por defecto | Significado |
|---|---|---|
| `claude` / `codex` | `true` / `false` | Qué CLI mostrar; con ambos, se apilan |
| `background` | `solid` | `solid` (panel opaco) o `clear` (solo texto) |
| `skin` | `normal` | Skin inicial; un nombre desconocido vuelve al predeterminado |
| `opacity` | `0.92` | Opacidad de la ventana |
| `left` / `top` | `-1` | Posición; `-1` la coloca abajo a la derecha |
| `topmost` | `true` | Siempre visible |
| `pollSeconds` | `5` | Cada cuánto se releen los archivos locales |
| `syncSeconds` | `300` | Cada cuánto se consulta a Anthropic |
| `autoSync` | `true` | Desactivado, solo `지금 동기화` |
| `windowHours` | `5` | Duración de la ventana de sesión |
| `warnPct` / `dangerPct` | `70` / `90` | Umbrales de ámbar y rojo |

`usage-cache.json` es la última respuesta de sincronización; borrarlo es seguro.

## Resolución de problemas

| Síntoma | Solución |
|---|---|
| No aparece en pantalla | `left` / `top` puede señalar un monitor que ya no tienes. Borra `config.json` |
| `--` en vez de un porcentaje, o un valor antiguo | Pulsa `지금 동기화` y pasa el ratón para leer el motivo |
| Pide ejecutar Claude Code | El token ha caducado; ejecutar Claude Code una vez lo renueva |
| El tiempo restante no coincide con la app | Ambos leen el mismo `resets_at`; busca una versión más nueva. Los segundos se descartan, así que un minuto de diferencia es normal |
| Se bloquea la ejecución de scripts | Todo aquí aplica `-ExecutionPolicy Bypass` por arranque; si persiste, sospecha de una directiva de la organización |

## Desarrollo

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File test-usage.ps1   # agregación, sin red
powershell -NoProfile -ExecutionPolicy Bypass -File test-menu.ps1    # menú y eventos
powershell -NoProfile -ExecutionPolicy Bypass -File build.ps1        # icon.ico + exe lanzador
```

Las pruebas construyen un árbol `.claude` falso en TEMP con el reloj fijado, así
que no tocan la red y dan el mismo resultado siempre. `icon.ico` está en el
repositorio; el exe no, porque solo lanza `widget.ps1` y `start-hidden.vbs` ya
hace eso sin compilar. PLAN.md recoge las notas de diseño, el contrato de
elementos de los skins y las trampas de PowerShell 5.1 de este proyecto.

## Límites conocidos

- El recuento de tokens es nuestro y puede no coincidir con cómo factura
  Anthropic. El `%` es el número del servidor.
- `/api/oauth/usage` no es una API documentada. Si cambia su forma, la
  sincronización registra `unrecognized response` y conserva la última caché
  válida.
- No hay click-through: dejaría el menú contextual fuera de alcance.
- Solo Windows, atado a WPF.
