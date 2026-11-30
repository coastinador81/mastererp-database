# Puente de migraciones Uonify

Esta carpeta contiene las guardas, el empaquetado reproducible y la réplica de `migrate()` usados por `Uonify puente de migraciones`.

El job `validar` no accede a AWS: comprueba el historial aditivo, las reglas de las migraciones y la cadena completa dos veces en PostgreSQL desechable. El job `publicar` solo puede ejecutarse después de un push a `dev` fusionado por la cuenta técnica autorizada; rehace el paquete desde Git y lo escribe una sola vez en S3 mediante OIDC.

La cadena incorpora actualmente el alta asistida, el dominio de Storefront y el
estado de acceso del propietario hasta `147_admin_customer_access.sql`. La huella
y el número exacto de archivos se calculan en cada ejecución y se publican en el
resumen del workflow; este README no replica esos valores mutables.

Publicar el paquete no aplica migraciones en DEV, no toca la RDS compartida y no despliega la aplicación. Platform debe fijar después el commit publicado en `migrations.lock`; la CI de la imagen vuelve a validar el tarball y aplica la cadena en una base desechable antes de permitir su uso.
