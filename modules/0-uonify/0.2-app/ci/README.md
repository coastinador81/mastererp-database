# Puente de migraciones Uonify

Esta carpeta contiene las guardas, el empaquetado reproducible y la réplica de `migrate()` usados por `Uonify puente de migraciones`.

El job `validar` no accede a AWS: comprueba el historial aditivo, las reglas de las migraciones y la cadena completa dos veces en PostgreSQL desechable. El job `publicar` solo puede ejecutarse después de un push a `dev` fusionado por la cuenta técnica autorizada; rehace el paquete desde Git y lo escribe una sola vez en S3 mediante OIDC.

Si `validar` termina correctamente pero `publicar` queda omitido, comprobar el
actor original del push y `triggering_actor`: ambos deben corresponder a `uonify`
según la condición del workflow. La cuenta activa de `gh` puede ser distinta de
la usada por el remoto Git SSH. Relanzar un run conserva su actor original;
autenticarse después como `uonify` no corrige un push hecho por otra cuenta.
Un push nuevo debe usar la identidad autorizada y afectar a una ruta incluida
en el filtro del workflow. No modificar migraciones existentes para dispararlo,
ni fijar sus huellas en Platform hasta que `publicar` termine correctamente.

La cadena incorpora todas las migraciones de `../migrations`, en orden numérico.
La última, la huella y el número exacto de archivos se calculan en cada ejecución
y se publican en el resumen del workflow; este README no replica esos valores
mutables.

Recuperación del 30-11-2026: `145_admin_customer_access.sql` se añadió con un
número ya ocupado y se renombró a `147_admin_customer_access.sql`. Como la guarda
también inspecciona el historial, el ancla se avanza al commit `9b4188a` únicamente
después de revisar que el árbol resultante conserva todas las migraciones, que
`147` es aditiva y que la cadena completa vuelve a pasar dos veces.

Publicar el paquete no aplica migraciones en DEV, no toca la RDS compartida y no despliega la aplicación. Platform debe fijar después el commit publicado en `migrations.lock`; la CI de la imagen vuelve a validar el tarball y aplica la cadena en una base desechable antes de permitir su uso.
