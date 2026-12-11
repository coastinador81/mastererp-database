# Aplicación Uonify

## Identidad central de acceso — migración 156 en preparación

`156_cognito_auth_identities.sql` conserva las asociaciones Cognito existentes en
un almacén de identidad que sobrevive al cierre de sesión y la revocación de
credenciales. Su clave es emisor y subject, nunca correo. Una asociación
incompatible hace fallar la transacción; no se fusionan usuarios ni permisos.
Google pasa a ser opcional para admitir el acceso nativo por correo. Las sesiones
registran el proveedor usado y las identidades se eliminan con su usuario.

Las migraciones 154 y 155 ya se publicaron. La 156 pasó la cadena local de pruebas
de autenticación sobre PostgreSQL desechable (78 pruebas). Pendiente de publicar
el paquete por el puente y de su aplicación mediante una imagen Platform validada.

La sección siguiente conserva el historial de preparación de 154 y 155.

## Login unificado preparado — 10 de diciembre de 2026

La nueva migración 155 añade el registro privado de intentos de vinculación
explícita: doble prueba con caducidad, sesión/navegador, estado y lease de operación.
No almacena contraseñas, códigos OAuth ni tokens ID/access/refresh; el verificador
PKCE temporal se guarda cifrado por Platform. No modifica usuarios, membresías ni
la migración 154 publicada. Los resultados inciertos se conservan para conciliar;
el registro se elimina con la baja de la cuenta. Pendiente de validar y publicar
por el puente antes de actualizar `migrations.lock` en Platform.

La migración 154 añade unicidad e índice de búsqueda por `(issuer, cognito_sub)`
en `erp_connections`. No vincula Google, no crea usuarios y no modifica permisos.
Si existen duplicados, falla sin fusionarlos ni borrarlos. Antes de aplicar,
revisar el conteo de grupos duplicados y los tiempos de bloqueo en una copia
desechable. No se ha ejecutado SQL ni se ha publicado esta migración.
Platform debe consumir el paquete del puente que incluya 154 y actualizar su
`migrations.lock` con la evidencia real del puente; no fabricar hashes ni commits.

Antes de trabajar aquí, leer el [README de `0-uonify`](../README.md): sus «Reglas comunes de Uonify (0)» y su sección «Esta capa: database» valen también para esta carpeta. Este README solo añade lo propio de `0.2-app` en database.

Objetivo específico: guardar en git, como copia exacta, las migraciones de la base de datos propia de la app de Uonify que corre en https://dev.uonify.com, y las reglas para cambiarlas.

Responsabilidad: las migraciones SQL del PostgreSQL propio de Uonify en DEV. No es SQL de MasterERP: no va a la RDS compartida ni pasa por el migrador del equipo.
Estado: las 139 migraciones de la base propia llegaron a `migrations/` en `48bbbfa` (PR #4, fusionado en `1236254`, 08-11-2026), como copia exacta de `/app/migrations` de la imagen de la API de DEV, y la 143 en `25c7c2f` (PR #9, 10-11-2026). La 144 añadió el control local de clientes, módulos e instalaciones; de la 145 a la 147, el alta asistida, el dominio de Storefront y el acceso del propietario, la 148, la tarjeta del Estudio que se guarda con su turno (`estudio_card` de `uony_requests`), la 149, la conexión Amazon Vendor de solo lectura (`amazon_vendor_connections` y la columna `partner` de `amazon_oauth_attempts`), la 150, la tarjeta de Vendor en la conversación (`uony_connection_actions_valid` admite `amazon-vendor`) la 151, las comprobaciones del proyecto en preparación (`project_check` de `google_setup_operations`, «Preparar este proyecto») la 152, la baja de cuenta en cascada (38 FK de 23 tablas pasan a `ON DELETE CASCADE`) y la 153, la baja con datos del motor creativo (`creative_candidate_inspections` deja borrar solo durante la baja; no cambia ninguna FK): hoy son 150. Fusionar aquí no aplica nada en DEV ni en la RDS: el puente de migraciones (sección «CI») las prueba en un PostgreSQL desechable y publica el conjunto en S3.

## Contrato y estado de esta capa

Código: 0.2. Nombre/ruta: `0-uonify/0.2-app`. Propietario funcional: el dueño de Uonify (Product Owner). Propietario de los datos: Uonify; su base propia no comparte tablas con MasterERP.

Capa: datos. Dependencias: la API de Uonify en platform (`backend/modules/0-uonify/0.2-app`), que aplica estas migraciones al arrancar, y el host de DEV en infrastructure (`modules/0-uonify/0.2-app`), donde corre su PostgreSQL. Exclusiones: `schema/`, `seeds/`, `tests/`, el migrador (`migrations/lambda/`) y la RDS compartida. APIs/eventos/MCP: ninguno en esta capa.

Estado verificable: 139 de 139 en git, con la misma huella que la imagen (bloque de «Qué hay»; comprobado en `dev` `2d062f2`, 08-11-2026). Una carpeta o un README no acreditan implementación.

Validaciones: ver Reglas comunes, sección 10, y la prueba del punto 4 de «Cambiar o añadir una migración».

## Por qué aquí y no en `schema/` (D4)

D4 (08-11-2026) la decidió el CEO al aplicar la regla del dueño «database para la base de datos»: las migraciones de la base propia viven en `0.2-app/migrations`, fuera de `schema/` y del uso documental que `docs/HOW_TO_BUILD_A_MODULE.md:42` da a `modules/` («no se ejecuta automáticamente»). Desde el plan F1 (20-11-2026), D4 abarca también `0.2-app/ci/`, el código con el que el puente de migraciones las valida y publica (sección «CI»): cada PR y cada push a `dev` que las toca ejecuta `ci/` y aplica las migraciones, pero solo en un PostgreSQL desechable del runner, sin tocar la RDS compartida ni DEV. Según `AGENTS.md:32`, como excepción necesita la confirmación expresa del dueño con este alcance (estas migraciones y su `ci/`); hasta tenerla, figura en Pendientes. El SQL de MasterERP sigue en `schema/` (`docs/IMPLEMENTATION_PATTERN.md:3-5`).

- Ningún pipeline del equipo las ejecuta: `modules/**` no está en los `paths` de `apply-dev-database.yml:15-24`, y el migrador solo empaqueta lo que fija `scripts/package_migrator.py:12-30` (su manifiesto, módulos fijos y `tests/administration/*.sql`), nada de `modules/`. Solo las aplica el puente de Uonify, en un PostgreSQL desechable (sección «CI»). En `schema/`, `seeds/` o `tests/`, cada fusión redesplegaría el migrador y validaría contra la RDS compartida.
- Las aplica la propia API al arrancar, en su PostgreSQL de la EC2 de DEV (`app/main.py:68-69` y `app/database.py:14-27` de la imagen; detalle en «Cómo se aplican»).
- Siguen un modelo que la RDS compartida no admite: unas 165 tablas en `public`, sin `tenant_id` ni RLS; identidad propia (`users.google_subject`, en `001_identity.sql`); roles propios `uonify_*`, y contenido de conversación (`010_onboarding_completion.sql:6-7`, `075_uony_live_turns.sql:9`), que el equipo prohíbe en PostgreSQL (`documentation/onboarding-data-model.md:9`).

## Qué hay

`migrations/`: copia exacta de `/app/migrations` de la imagen de la API que corre hoy en DEV (`uonify-dev-api:devorigin-20261107`, id `sha256:7e3743d0cbc9…`, repositorio ECR `uonify-dev/api`). La imagen de `clips-worker` lleva la misma carpeta.

| Dato | Valor |
| --- | --- |
| Ficheros | 139 `.sql`, de `001_identity.sql` a `142_creative_clip_drive_deliveries.sql` |
| Numeración | `083` aparece dos veces (`083_backfill_live_access_reply.sql` y `083_uony_live_creative_handoff.sql`); no existen 127, 131, 135 ni 136 |
| Más de 500 líneas | 7, en la lista de excepción de abajo |
| Huella del conjunto | La del bloque siguiente, calculada el 08-11-2026 sobre el `/app` extraído de la imagen (con `sha256sum` sale igual) |

```bash
cd modules/0-uonify/0.2-app/migrations && shasum -a 256 *.sql | shasum -a 256
# de2bd0f29f078d04717257d5c694f852c94407ab06db547a39414c58c1fed4b5  -
```

- La única fuente es la imagen desplegada, no un árbol de trabajo: el árbol local anterior tiene en 131, 135, 136 y 137 migraciones que no son las de DEV.
- El conversation-worker (línea CONV, `uonify-dev-conv:devorigin-20261107`) lleva solo 108 de las 139, con el mismo sha256. Se unificará con la API en un paso propio.
- Después llegaron la 143 (`143_erp_connections.sql`) y la 144 (`144_admin_customer_control_plane.sql`), que no vienen de la imagen original, y después de la 145 a la 153: hoy hay 150 ficheros. El puente validó la cadena 001→144 dos veces en el run `45837246291`; su huella es `bdcb422b05c952549af5f56c6245abaf3cdd72e6e9097f6c13d6c32c25abd8dc`. La publicación en S3 sigue siendo una operación separada y restringida a la cuenta autorizada.

## Cómo se aplican

Rutas del backend en platform (`backend/modules/0-uonify/0.2-app`, en git desde `7608ad5`), iguales a las de la imagen.

- La API ejecuta `database.migrate()` al arrancar (`app/main.py:68-69`), y también los workers (`app/run_conversation_worker.py:27`, `app/run_material_worker.py:33`, `app/billing_worker.py:66` y `app/run_clips_only_worker.py:44`).
- `migrate()` (`app/database.py:14-27`) toma un bloqueo de PostgreSQL, crea si falta `schema_migrations (name, checksum)`, recorre `/app/migrations/*.sql` (la carpeta `migrations/` junto a `app/`, `app/database.py:18`) por orden de nombre y aplica una sola vez cada fichero que falte, guardando su sha256. Todo va en una transacción: si una falla, no queda aplicada ninguna de esa vuelta.
- Si cambia una ya aplicada, falla con «Una migración aplicada ha cambiado» y la API no arranca (`app/database.py:23-24`).
- Destino: el PostgreSQL 17 propio de la EC2 de DEV (servicio `db` de Docker Compose, base `uonify`, datos en el volumen cifrado del host), elegido por `PGHOST` (`app/settings.py:176`). Fusionar en git no aplica nada: una migración llega a la base cuando arranca en DEV una imagen que la contiene.

⚠ Nunca contra la RDS compartida. Si `PGHOST` apuntara a ella, `migrate()` crearía allí `schema_migrations`, los roles `uonify_*` y todas estas tablas en `public`, conversaciones incluidas.

## Datos de DEV y copia previa

La base de DEV arrancó vacía (decisión del dueño del 07-11-2026) y ya guarda datos del dueño: su usuario y su periodo de prueba. Antes de cualquier cambio (imagen con migraciones nuevas, restauración o mudanza), copia de la base y comprobación:

- El código del host instala la copia nocturna `uonify-pg-backup` (02:15 UTC). Sube a S3, cifrados con la clave KMS del stack de DEV, `.roles.sql` (roles sin contraseñas), `.dump` (`pg_dump -Fc` de la base `uonify`) y, el último, `.manifest` con sus sha256. Una copia sin `.manifest` no vale.
- No basta la nocturna, porque hoy no hay alarma si falla. Antes de aplicar, copia a demanda en la EC2, por SSM: `sudo systemctl start uonify-pg-backup.service`, y comprobar su `.manifest`. Antes de desplegar una imagen, además, snapshot del volumen de datos desde fuera del host (`aws ec2 create-snapshot`; el rol del host no puede), como pide el runbook del stack.
- Restaurar sustituye datos del dueño: solo con su OK. Resumen del script: comprobar los sha256 del `.manifest`, crear solo los roles `uonify_craft_*` que use el volcado y lanzar `pg_restore -d uonify` sin `--no-owner` ni `--no-privileges`.
- Ningún volcado, copia ni dato real entra en git (`.gitignore` de esta carpeta; ver Reglas comunes, sección 8).

El código del host, con la copia nocturna, está en infrastructure, en `modules/0-uonify/0.2-app/host/bootstrap/files/` (`uonify-pg-backup.sh`, `.service` y `.timer`), desde `9595886`.

## Lista de excepción de 500 líneas (D3) de esta capa

Migraciones ya aplicadas en DEV que llegaron como copia exacta (lista cerrada; ver Reglas comunes, sección 3). No se editan ni se parten: editada, cambia su checksum y la API no arranca; partida, los trozos son ficheros nuevos y se aplicarían otra vez. Una corrección es una migración nueva de 500 líneas como máximo.

| Migración | Líneas | sha256 (12 primeros) |
| --- | --- | --- |
| `116_creative_craft_materialization_intents.sql` | 3254 | `4aa6f14b0fd9` |
| `114_creative_craft_physical_transition_authority.sql` | 2439 | `dc1617710c3a` |
| `120_creative_craft_legacy_input_cohort.sql` | 1500 | `5d16720f16c0` |
| `119_creative_craft_input_consumption_authority.sql` | 1223 | `5fd4c2d966ed` |
| `118_creative_craft_input_mint_authority.sql` | 984 | `9967cee66e3c` |
| `113_creative_craft_transition_multi_installation.sql` | 612 | `f6123e357887` |
| `117_creative_craft_orchestrator_v2.sql` | 594 | `b228aeaba735` |

## Cambiar o añadir una migración

1. Una migración aplicada no se edita, renombra, borra ni reordena: su nombre es la clave de `schema_migrations` y su sha256 se comprueba en cada arranque. Corregir es añadir una nueva.
2. Número: el siguiente por encima del mayor de `dev` (hoy la 153, así que la próxima es la 154); antes de numerar, traer el `dev` real con `git fetch origin`, porque otras ramas también añaden migraciones. Nunca se rellenan huecos (127, 131, 135, 136) ni se repite un número: una base nueva las aplicaría en otro orden que DEV.
3. Nombre `NNN_<tema>.sql` en snake_case, como las existentes; un tema por fichero; 500 líneas como máximo; sin secretos, UUID ni datos reales.
4. Prueba: la cadena completa, de la 001 a la nueva, con el mismo `Database.migrate()` de la API sobre un PostgreSQL 17 desechable y vacío, dos veces. Aplicar los ficheros con `psql` no equivale: `migrate()` los ejecuta todos en una sola transacción, y una migración que solo funcione fichero a fichero impediría arrancar la API en DEV. La hace el job `validar` del puente en cada PR (sección «CI»), con el `postgres:17-alpine` de DEV fijado por digest y usuario y base `uonify` (infrastructure, `modules/0-uonify/0.2-app/host/runtime/compose.yaml:135-143`); nada se prueba en local. Por último, las pruebas que indique el README de `backend/modules/0-uonify/0.2-app` en platform.
5. El SQL va en este repo y el código que lo usa, en platform: los dos PR se fusionan el mismo día.
6. Llega a DEV cuando arranca una imagen que la contiene: antes, la copia de la sección «Datos de DEV y copia previa».

## CI: puente de migraciones (F1.4)

`.github/workflows/uonify-migraciones-puente.yml` (plan F1, 20-11-2026) corre con cada PR a `dev` y cada push a `dev` que tocan `migrations/`, `ci/` o el propio workflow. Su nombre forma parte de la confianza del rol de AWS: no se renombra. Nada de esta CI corre en local. Estado: en marcha desde el 21-11-2026. El primer push a `dev` (`bfd234d`, run 44886060899) pasó las 35 pruebas de `probar.sh` y la cadena (140 migraciones en una transacción y, en la segunda pasada, ninguna), y `publicar` subió `migraciones/bfd234d….tar.gz` (sha256 `2f11592f3e45…`) con la identidad `assumed-role/uonify-dev-gha-migraciones`: es el control positivo P6.5 del plan F1.1. Las desviaciones del diseño F1 que listaba su PR (#16) las aprobaron REA, ciberseguridad y el Consultor el 20-11-2026.

- `validar` (runner arm64, sin AWS): `ci/probar.sh` prueba la guarda y las reglas con repos desechables (casos M, D, T y enlace, entre otros). `ci/guarda.sh` rechaza todo lo que no sea añadir (M, D o T) contra la base del PR o del push, contra el ancla `dadbf38` y commit a commit en la línea principal de `dev` (primer padre) desde el ancla, y cualquier enlace, ejecutable, submódulo o subcarpeta en `migrations/`. No ve un cambio que solo esté en el segundo padre de una fusión (dev fusionado en una rama que después se empuja a `dev`) ni una historia reescrita que conserve el ancla: eso lo ven REA y la comprobación previa del despliegue. El ancla está fijada en el workflow: moverla es cambiarlo, con su PR y su revisión. `ci/reglas.py` aplica a todas las añadidas desde el ancla, no solo a las del PR o el push, los puntos 2 y 3 de la sección anterior y una lista prohibida (`COPY … PROGRAM`, `ALTER SYSTEM`, roles y otras salidas del servidor, sin mirar los comentarios), y avisa sin bloquear de lo que no es aditivo. Un `SET LOCAL ROLE` solo pasa con un `RESET ROLE` detrás, como el relleno de la 116, y con aviso para REA; un `SET ROLE` de sesión, `SESSION AUTHORIZATION` o `set_config('role', …)`, nunca, tampoco con el nombre entre comillas ni como parámetro. Una columna llamada `role` se actualiza con `SET (role) = ROW(…)`. Un rol nuevo (`CREATE ROLE`, por ejemplo un componente más de Craft) tampoco pasa: necesita cambiar la lista, con su PR y la revisión de REA, el Consultor y ciberseguridad. `ci/empaquetar.py` hace desde git el tarball reproducible y el manifiesto (su sha256 es la huella del conjunto, calculada como en «Qué hay»). `ci/cadena.py` aplica la cadena 001→N dos veces con la réplica literal de `migrate()` (`ci/database.py`, sha256 `e301a663a72d…`, igual a `app/database.py` de platform) sobre el PostgreSQL 17 de DEV fijado por digest, sin red.
- `publicar` (solo en el push a `dev` que fusiona la cuenta `uonify`, y no en un re-run que lance otra cuenta): rehace el paquete, exige los mismos sha256 que `validar`, asume `uonify-dev-gha-migraciones` (con el número del run en el nombre de la sesión) y sube `migraciones/<commit>.tar.gz` una sola vez a `uonify-dev-artefactos-277352717693-eu-west-1`. Si ya existe, lo descarga y exige que sea idéntico.
- Cada push a `dev` tiene su propio run y no se cancelan entre sí; en un PR, un push nuevo cancela el run anterior.
- Publicar no aplica nada en DEV ni en la RDS: platform fija en `migrations.lock` el tarball de cada imagen. Si cambia `app/database.py` en platform, la réplica y su sha256 (en el workflow) se cambian aquí el mismo día. Desde F1.5a, la CI del backend de platform (`uonify-backend-ci.yml`) lee ese tarball con el rol de solo lectura `uonify-dev-gha-lectura`, lo comprueba contra `migrations.lock`, lo copia a `/app/migrations`, aplica la cadena dos veces con el `migrate()` de la propia imagen y exige que `app/database.py` tenga el sha256 de la réplica.
- Escaneo de secretos (Reglas comunes, sección 8): sus 3 coincidencias en `ci/reglas.py:39-41` son los propios patrones del escaneo, que `reglas.py` aplica a las migraciones nuevas; están revisadas.

## Pendientes

- Confirmación expresa del dueño de D4 como excepción (`AGENTS.md:32`), con el alcance de «Por qué aquí y no en `schema/`», que ya incluye `ci/` y su ejecución por el puente.
- Con K: revisión obligatoria (CODEOWNERS) de `ci/` y de este workflow, para que una fusión no pueda neutralizarlos en silencio (ciberseguridad, C-F14·1), y decidir si la lista cubre también una función `SECURITY DEFINER` con `GRANT EXECUTE` (ciberseguridad, 21-11-2026). Hasta entonces, `dev` sigue sin proteger por decisión del dueño.
- Unificar la línea CONV (108 migraciones) con la de la API.
- Alarma de copia fallida en el host (infraestructura).
- D6 (ver Reglas comunes, sección 3): si DEV se alinea con la RDS compartida, el historial de conversación de esta base no podrá ir allí (`documentation/onboarding-data-model.md:9`).
