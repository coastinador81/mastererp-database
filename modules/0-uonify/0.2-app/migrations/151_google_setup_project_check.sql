-- 151 · «Preparar este proyecto» (H2, decisión del dueño del 07-12-2026: «Sí, hasta Listo»).
-- Uony sigue con el proyecto ACTIVO (google_cloud_connections) hasta que el proyecto EN PREPARACIÓN
-- (google_setup_operations) termina entero, prueba de IA incluida. Si la preparación falla, el activo
-- no ha cambiado. Diseño: Consultor Google AI (CONSULTOR-PREPARAR-PROYECTO-H2-20261207), revisado por
-- REA (REA-H2-PREPARAR-PROYECTO-20261207).
--
-- Esta columna guarda las comprobaciones de Google (facturación, Vertex AI, permisos) del proyecto en
-- preparación, que hasta ahora se escribían en la conexión y la cambiaban antes de la prueba de IA.
-- La conexión solo recibe estas comprobaciones cuando el proyecto pasa a activo.
-- ⚠ project_check existe también en google_cloud_connections (006): el uso diario (chat, voz, Estudio)
-- lee siempre el de la conexión. Toda consulta que lea esta columna nombra su tabla.
-- Forward-only, como la 046 y la 048: nullable, sin datos que mover; las operaciones anteriores la
-- rellenan al reanudarse. google_setup_operations ya está en PRIVATE_TABLES: la baja la borra.
ALTER TABLE google_setup_operations ADD COLUMN project_check jsonb;
ALTER TABLE google_setup_operations ADD CONSTRAINT google_setup_project_check_object
 CHECK (project_check IS NULL OR jsonb_typeof(project_check)='object');
