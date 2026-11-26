# Puente de migraciones Uonify

Esta carpeta contiene las guardas, el empaquetado reproducible y la réplica de `migrate()` usados por `Uonify puente de migraciones`.

El job `validar` no accede a AWS: comprueba el historial aditivo, las reglas de las migraciones y la cadena completa dos veces en PostgreSQL desechable. El job `publicar` solo puede ejecutarse después de un push a `dev` fusionado por la cuenta técnica autorizada; rehace el paquete desde Git y lo escribe una sola vez en S3 mediante OIDC.

Estado validado al 26-11-2026:

- 141 migraciones, de la 001 a `144_admin_customer_control_plane.sql`.
- Huella del manifiesto: `bdcb422b05c952549af5f56c6245abaf3cdd72e6e9097f6c13d6c32c25abd8dc`.
- Run de validación de la cadena 001→144: `45837246291`.

Publicar el paquete no aplica migraciones en DEV, no toca la RDS compartida y no despliega la aplicación. Platform debe fijar después el commit publicado en `migrations.lock`; la CI de la imagen vuelve a validar el tarball y aplica la cadena en una base desechable antes de permitir su uso.
