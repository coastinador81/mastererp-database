-- 153 · La baja de cuenta puede borrar las inspecciones de candidatos (encargo del CEO del
-- 07-12-2026, tras simular la baja sobre la 152: AMAZON-BORRADO-CUENTA-SIMULACION-20261207).
-- creative_candidate_inspections era inmutable también para DELETE (migración 100), sin la
-- excepción de baja que tienen sus tablas hermanas, así que la cascada desde
-- creative_candidate_quarantines abortaba la baja. UPDATE sigue prohibido con el mismo disparador;
-- DELETE pasa a la convención de la casa (como en la 118): solo durante la baja de su dueño
-- (uonify.deleting_user) y con su fila de users marcada (deletion_requested_at).
-- Fuera de la baja nada cambia de efecto: «Borrar conversación» llega aquí en cascada y sigue
-- abortando (antes con el error de inmutable, ahora con 42501).
-- Esta migración no cambia ninguna FK. Las FK NO ACTION del motor creativo entre tablas que la
-- baja borra se quedan como están, para que borrar una conversación no cambie: platform borra
-- esas hijas de forma explícita en PRIVATE_TABLES, antes que sus padres (mismo encargo). El
-- RESTRICT de Elementos 4.1 hacia creative_owned_inputs tampoco cambia.

DROP TRIGGER creative_candidate_inspection_immutable ON creative_candidate_inspections;
CREATE TRIGGER creative_candidate_inspection_immutable
    BEFORE UPDATE ON creative_candidate_inspections
    FOR EACH ROW EXECUTE FUNCTION creative_candidate_receipt_immutable();

CREATE FUNCTION creative_candidate_inspection_delete_guard() RETURNS trigger
LANGUAGE plpgsql AS $$
BEGIN
  IF current_setting('uonify.deleting_user',true)=OLD.user_id::text THEN
    PERFORM pg_advisory_xact_lock(
      hashtextextended('uonify:account:'||OLD.user_id::text,0));
    IF EXISTS(SELECT 1 FROM users WHERE id=OLD.user_id
               AND deletion_requested_at IS NOT NULL FOR NO KEY UPDATE) THEN
      RETURN OLD;
    END IF;
  END IF;
  RAISE EXCEPTION 'creative candidate inspections are deleted only with their account'
    USING ERRCODE='42501';
END $$;
CREATE TRIGGER creative_candidate_inspection_delete_guard
    BEFORE DELETE ON creative_candidate_inspections
    FOR EACH ROW EXECUTE FUNCTION creative_candidate_inspection_delete_guard();
