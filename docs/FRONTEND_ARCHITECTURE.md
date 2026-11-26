# Contrato general de arquitectura frontend — MasterERP + Uonify

Estado: arquitectura objetivo aprobada y numeración local reorganizada. No acredita nuevos dominios, SSO federado ni migración de hosting. Fuente oficial: Platform/dev; las copias en Database e Infrastructure deben ser idénticas.

## 1. Entrada única y espacios modulares

MasterERP conserva los datos, reglas, procesos y autorización. Uonify es el producto principal y la entrada general objetivo DEV en `dev.uonify.com`: cuenta, espacios, chat y lanzador. Uony permite iniciar, completar y revisar flujos mediante APIs o herramientas autorizadas; las vistas manuales trabajan sobre los mismos contratos y siguen disponibles. No se exige conversar para abrir un módulo. E-commerce, Transporte, Inventario, NEXUS y los demás módulos contratables se presentan como espacios dentro del shell de Uonify. Administración no es otra aplicación: vive dentro de Finanzas, junto con Contabilidad, BI, MasterPay y Recursos humanos.

Esta decisión restablece el App Shell de Uonify como superficie canónica y sustituye el objetivo transitorio de publicar una aplicación administrativa independiente por cada subdominio. Cada dominio conserva ownership funcional, contratos, backend, datos, permisos y ciclo de despliegue; integrarlo como espacio no autoriza copiar su lógica ni crear otro frontend. El contrato anterior se conserva como referencia histórica en [FRONTEND_ARCHITECTURE_BEFORE_RENUMBERING.md](history/FRONTEND_ARCHITECTURE_BEFORE_RENUMBERING.md).

Los módulos, dominios y rutas están en [MODULE_RENUMBERING.md](MODULE_RENUMBERING.md) y [MODULE_REGISTRY.md](MODULE_REGISTRY.md). Los subdominios administrativos existentes, como `ecom-dev.uonify.com` y `nexus-dev.uonify.com`, son entradas de compatibilidad durante la migración: deben dirigir al espacio canónico o servir exactamente el mismo artefacto, nunca una implementación paralela. La tienda pública `tienda-dev.uonify.com` sí conserva una experiencia independiente porque atiende al comprador final. La biblioteca de catálogo es única y consumida por Inventario, POS, Compras y Ecommerce.

Los espacios no representan productos desconectados: son superficies de un mismo producto modular. Comparten identidad, cuenta y contexto mediante contratos explícitos. La composición visual ocurre en Uonify; las APIs siguen imponiendo tenant, empresa, capacidades y módulos habilitados. `app-dev.uonify.com` es el shell administrativo histórico y no debe describirse como la puerta maestra vigente.

## 2. Cuenta común y acceso a servicios

La experiencia objetivo es una cuenta común para entrar a los servicios y un lanzador que presente únicamente los espacios habilitados. Cada módulo define progresivamente funcionalidades, espacio, habilitación y límites. Mostrar un espacio o permitir visitar su ruta no concede acceso a operaciones ni datos privados. Una reserva documental no es un servicio funcional: identificar pendientes sin enlaces ficticios.

Cognito autentica, con federación Google y otros proveedores solo cuando estén configurados y validados. La identidad interna se resuelve exclusivamente mediante issuer + sub, sin asociación automática por email. No usar grupos Cognito ni platform.admin como bypass de tenants. MasterERP PostgreSQL autoriza cada operación y prevalecen las denegaciones explícitas.

## 3. Sesión, espacios y contexto

Un usuario puede pertenecer a varios tenants y cada tenant tener varias empresas. Cada API valida usuario, tenant y pertenencia activos, empresa compatible, permisos y módulos habilitados conforme al contrato vigente. El hostname, la marca, el menú y los IDs enviados por frontend no conceden permisos ni determinan por sí solos el tenant.

El shell mantiene la sesión y el contexto visual compartido, pero cada API valida de nuevo identidad, tenant, empresa, permiso y módulo habilitado. Las entradas de compatibilidad nunca transportan access tokens, ID tokens ni refresh tokens en URLs. Cognito usa Authorization Code + PKCE donde corresponda. La recuperación del tenant/empresa activos, expiración, pestañas simultáneas y cierre de sesión requieren pruebas explícitas; el almacenamiento del navegador no constituye autoridad de acceso.

Al cambiar usuario, tenant o empresa, cancelar solicitudes anteriores y limpiar datos/cachés de contexto; el destino revalida pertenencia y selección. Menús ocultos o visibles no sustituyen la autorización backend.

## 4. Responsabilidades compartidas

Terceros, productos, empresas, monedas, identidad y servicios de IA se reutilizan mediante sus contratos existentes. El número de carpeta no cambia el identificador del permiso, schema o servicio. Estudio crea vídeo, imágenes y texto; Marketing y Ecommerce pueden consumir esos recursos. Centro de Agentes construye y gobierna agentes; Uonify puede invocarlos sin otorgar permisos adicionales.

Inventario mantiene existencias, nodos y preparación entre canales. Ecommerce presenta los pedidos de su canal y puede invocar preparación; POS reutiliza nodos e inventario. Transporte administra repartidores y rutas. Recursos humanos pertenece a Finanzas, conservando sus permisos específicos y sin acceso automático por tener un permiso financiero general.

La identidad visual común se deriva del manual corporativo de Uonify mediante tokens y componentes neutrales alojados en `frontend/shared`. Los espacios no copian paletas ni implementaciones completas. Mientras la composición actual permanezca en `0-uonify/0.2-app`, se extraen gradualmente límites reutilizables hacia `frontend/shared` sin duplicar ni mover masivamente código estable. Cada canal conserva la composición adecuada a su función —chat, administración, storefront o móvil— y comparte fundamentos de marca, accesibilidad y estados. Los estilos nunca conceden permisos ni sustituyen contratos funcionales.

## 5. Cuatro capas y propiedad

Frontend y backend de Platform, Database e Infrastructure mantienen la misma numeración y rutas funcionales. [FOLDER_STANDARD.md](FOLDER_STANDARD.md) exige README por carpeta funcional y resources.yml en Infrastructure. Una carpeta, pantalla o YAML no obliga a crear Lambda, tabla o stack. Recursos compartidos se declaran una sola vez en el padre común; los consumidores reciben referencias explícitas.

Mover archivos no cambia el stack propietario ni los recursos físicos. Se conservan APIs, autorizadores, Cognito, RDS, secretos, Lambdas y endpoints existentes. La transición de ownership requiere un plan separado. Solo DEV; no se crean QA/PROD ni se inventan dominios de producción.

## 6. Estado y pendientes

Los repositorios contienen hosting y aplicaciones anteriores en distintos grados de implementación. `app-dev.uonify.com` puede seguir apareciendo en evidencia histórica y contratos técnicos en transición; `dev.uonify.com` es la entrada principal vigente. Las pruebas históricas acreditan únicamente sus versiones y alcance originales. La renumeración local no valida de nuevo DNS, certificados, login, permisos SQL ni funcionamiento en AWS.

Pendientes: configurar/validar SSO y federación Google, cerrar continuidad y logout, migrar las entradas administrativas de compatibilidad hacia sus espacios, definir límites de carga y recuperación por espacio, y preparar cualquier migración de propiedad AWS. No afirmar una implementación completa por tener README, build o endpoints health aprobados.

## 7. Fuente oficial y mantenimiento

Editar primero en mastererp-platform/dev, conservar cambios ajenos y copiar el contenido completo a docs/FRONTEND_ARCHITECTURE.md en los otros repositorios. Comparar SHA-256. PROJECT.md se mantiene con la misma fuente oficial y sincronización. Consultar AGENTS, el estándar UX/UI y el mapa de numeración antes de implementar cambios. El Product Owner define progresivamente reglas y criterios; el desarrollador concreta la solución técnica dentro de esos contratos.
