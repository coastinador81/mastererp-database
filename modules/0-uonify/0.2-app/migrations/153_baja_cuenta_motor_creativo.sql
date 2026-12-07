-- 153 · La baja de cuenta termina también con datos del motor creativo (encargo del CEO del
-- 07-12-2026, tras simular la baja sobre la 152: AMAZON-BORRADO-CUENTA-SIMULACION-20261207).
-- Dos cosas, solo para la baja de la cuenta entera; fuera de ella nada cambia de efecto:
-- 1) creative_candidate_inspections era inmutable también para DELETE (migración 100), sin la
--    excepción de baja que tienen sus tablas hermanas, así que la cascada desde
--    creative_candidate_quarantines abortaba la baja. UPDATE sigue prohibido con el mismo
--    disparador; DELETE pasa a la convención de la casa (como en la 118): solo durante la baja de
--    su dueño (uonify.deleting_user) y con su fila de users marcada (deletion_requested_at).
-- 2) Cinco FK NO ACTION entre tablas que la baja sí borra se comprobaban antes de que su hija
--    cayera, según la profundidad de las cascadas, y abortaban la baja. Pasan a ON DELETE CASCADE
--    con el mismo nombre, columnas y padre. La app no borra esos padres fuera de la baja.
-- El RESTRICT de Elementos 4.1 hacia creative_owned_inputs NO cambia: borrar un elemento sigue sin
-- tocar las piezas del cliente. Platform borra elementos y referencias antes que sus proyectos y
-- deja uony_product_intakes detrás de product_material_jobs (PRIVATE_TABLES, mismo encargo).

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

ALTER TABLE creative_candidate_quarantines
  DROP CONSTRAINT creative_candidate_quarantine_user_id_job_id_adoption_step_fkey,
  ADD CONSTRAINT creative_candidate_quarantine_user_id_job_id_adoption_step_fkey
    FOREIGN KEY (user_id,job_id,adoption_step_id,adoption_attempt_no,adoption_attempt_id,
      adoption_lease_token,adoption_fence_epoch,admission_id,admission_sha256,claim_set_sha256)
    REFERENCES creative_execution_attempts(user_id,job_id,step_id,attempt_no,id,
      claim_lease_token,fence_epoch,admission_id,admission_sha256,claim_set_sha256)
    ON DELETE CASCADE;

ALTER TABLE creative_execution_attempts
  DROP CONSTRAINT creative_execution_attempts_user_id_job_id_admission_id_ad_fkey,
  ADD CONSTRAINT creative_execution_attempts_user_id_job_id_admission_id_ad_fkey
    FOREIGN KEY (user_id,job_id,admission_id,admission_sha256)
    REFERENCES creative_execution_admissions(user_id,job_id,id,admission_sha256)
    ON DELETE CASCADE;

ALTER TABLE creative_native_project_revisions
  DROP CONSTRAINT creative_native_project_revis_user_id_source_job_id_source_fkey,
  ADD CONSTRAINT creative_native_project_revis_user_id_source_job_id_source_fkey
    FOREIGN KEY (user_id,source_job_id,source_step_id)
    REFERENCES creative_execution_steps(user_id,job_id,step_id)
    ON DELETE CASCADE;

ALTER TABLE creative_candidate_native_projects
  DROP CONSTRAINT creative_candidate_native_pro_user_id_project_id_revision__fkey,
  ADD CONSTRAINT creative_candidate_native_pro_user_id_project_id_revision__fkey
    FOREIGN KEY (user_id,project_id,revision,snapshot_sha256,candidate_id)
    REFERENCES creative_native_project_revisions(user_id,project_id,revision,snapshot_sha256,
      candidate_id)
    ON DELETE CASCADE;

ALTER TABLE creative_asset_lineage_sources
  DROP CONSTRAINT creative_asset_lineage_source_user_id_source_asset_id_sour_fkey,
  ADD CONSTRAINT creative_asset_lineage_source_user_id_source_asset_id_sour_fkey
    FOREIGN KEY (user_id,source_asset_id,source_revision,source_snapshot_sha256)
    REFERENCES creative_asset_revisions(user_id,asset_id,revision,snapshot_sha256)
    ON DELETE CASCADE;
