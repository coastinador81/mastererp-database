-- 152 · La baja de cuenta borra también lo que colgaba de ella sin cascada (encargo del CEO del
-- 07-12-2026, sobre la radiografía REA-BORRADO-CUENTA-COBERTURA-20261207).
-- 23 tablas con user_id fuera de PRIVATE_TABLES tenían FK sin ON DELETE (NO ACTION) hacia filas
-- que la baja borra: 10 hacían abortar la baja entera (sin borrar nada) y 13 quedaban huérfanas.
-- Aquí sus FK ligadas al usuario (las que llevan user_id) pasan a ON DELETE CASCADE, como las de
-- sus tablas hermanas: el borrado lo guía la cascada y no el orden de la app. Cada FK se quita y
-- se vuelve a crear con el mismo nombre, columnas y padre; solo cambia ON DELETE. Los nombres sin
-- CONSTRAINT explícito son los que eligió PostgreSQL (tabla_columnas_fkey, truncado a 63). Las FK
-- hacia tablas globales (installation bindings, cohortes) no cambian: la baja no borra esas tablas.
-- brand_gpsr y brand_gpsr_revisions no tienen guardia: caen con users. Las tablas de Craft sí:
-- solo dejan borrar durante la baja y con la fila de users presente (uonify.deleting_user y
-- deletion_requested_at), así que caen en cascada antes del DELETE de users, desde una tabla de
-- PRIVATE_TABLES. Por eso creative_craft_physical_challenges (su FK al intent admite NULL) y
-- creative_craft_input_namespace_leases (no tiene FK al usuario) los borra platform de forma
-- explícita (PRIVATE_TABLES, mismo encargo); sin ese cambio, esta migración no basta.
-- Fuera de la baja nada cambia de efecto: erase_threads borra uony_creative_plans y la cascada
-- llega a creative_craft_input_plan_head_consumptions, cuyo guardia lo rechaza igual que la FK.
-- account_deletions (SET NULL, el registro de la baja) no cambia.


ALTER TABLE brand_gpsr
  DROP CONSTRAINT brand_gpsr_user_id_fkey,
  ADD CONSTRAINT brand_gpsr_user_id_fkey
    FOREIGN KEY (user_id)
    REFERENCES users(id)
    ON DELETE CASCADE;

ALTER TABLE creative_craft_physical_challenges
  DROP CONSTRAINT creative_craft_physical_challenges_user_id_fkey,
  DROP CONSTRAINT creative_craft_physical_challenges_intent_fk,
  DROP CONSTRAINT creative_craft_physical_challenges_population_fk,
  ADD CONSTRAINT creative_craft_physical_challenges_user_id_fkey
    FOREIGN KEY (user_id)
    REFERENCES users(id)
    ON DELETE CASCADE,
  ADD CONSTRAINT creative_craft_physical_challenges_intent_fk
    FOREIGN KEY (user_id,materialization_intent_id,attempt_id)
    REFERENCES creative_craft_materialization_intents(user_id,intent_id,attempt_id)
    ON DELETE CASCADE,
  ADD CONSTRAINT creative_craft_physical_challenges_population_fk
    FOREIGN KEY (user_id,materialization_intent_id,attempt_id,materialization_generation_id)
    REFERENCES creative_craft_materialization_populations(user_id,intent_id,attempt_id,
      population_generation_id)
    ON DELETE CASCADE;

ALTER TABLE creative_generation_lotes
  DROP CONSTRAINT creative_generation_lotes_user_id_thread_id_fkey,
  ADD CONSTRAINT creative_generation_lotes_user_id_thread_id_fkey
    FOREIGN KEY (user_id,thread_id)
    REFERENCES uony_threads(user_id,id)
    ON DELETE CASCADE;

ALTER TABLE creative_runtime_reconciliation_outbox
  DROP CONSTRAINT creative_runtime_reconciliation_outbox_user_id_attempt_id_fkey,
  ADD CONSTRAINT creative_runtime_reconciliation_outbox_user_id_attempt_id_fkey
    FOREIGN KEY (user_id,attempt_id)
    REFERENCES creative_execution_attempts(user_id,id)
    ON DELETE CASCADE;

ALTER TABLE creative_craft_input_legacy_exemptions
  DROP CONSTRAINT creative_craft_input_legacy_e_user_id_job_id_step_id_attem_fkey,
  ADD CONSTRAINT creative_craft_input_legacy_e_user_id_job_id_step_id_attem_fkey
    FOREIGN KEY (user_id,job_id,step_id,attempt_no,attempt_id,claim_lease_token,fence_epoch,
      admission_id,admission_sha256,claim_set_sha256)
    REFERENCES creative_execution_attempts(user_id,job_id,step_id,attempt_no,id,
      claim_lease_token,fence_epoch,admission_id,admission_sha256,claim_set_sha256)
    ON DELETE CASCADE;

ALTER TABLE creative_craft_materialization_intents
  DROP CONSTRAINT creative_craft_materializatio_user_id_job_id_step_id_attem_fkey,
  ADD CONSTRAINT creative_craft_materializatio_user_id_job_id_step_id_attem_fkey
    FOREIGN KEY (user_id,job_id,step_id,attempt_no,attempt_id,claim_lease_token,fence_epoch,
      admission_id,admission_sha256,claim_set_sha256)
    REFERENCES creative_execution_attempts(user_id,job_id,step_id,attempt_no,id,
      claim_lease_token,fence_epoch,admission_id,admission_sha256,claim_set_sha256)
    ON DELETE CASCADE;

ALTER TABLE creative_craft_launcher_reservations
  DROP CONSTRAINT creative_craft_launcher_reser_user_id_job_id_step_id_attem_fkey,
  DROP CONSTRAINT creative_craft_launcher_materialization_fk,
  DROP CONSTRAINT creative_craft_launcher_population_fk,
  ADD CONSTRAINT creative_craft_launcher_reser_user_id_job_id_step_id_attem_fkey
    FOREIGN KEY (user_id,job_id,step_id,attempt_no,attempt_id,claim_lease_token,fence_epoch,
      admission_id,admission_sha256,claim_set_sha256)
    REFERENCES creative_execution_attempts(user_id,job_id,step_id,attempt_no,id,
      claim_lease_token,fence_epoch,admission_id,admission_sha256,claim_set_sha256)
    ON DELETE CASCADE,
  ADD CONSTRAINT creative_craft_launcher_materialization_fk
    FOREIGN KEY (user_id,materialization_intent_id,attempt_id)
    REFERENCES creative_craft_materialization_intents(user_id,intent_id,attempt_id)
    ON DELETE CASCADE,
  ADD CONSTRAINT creative_craft_launcher_population_fk
    FOREIGN KEY (user_id,materialization_intent_id,attempt_id,materialization_generation_id)
    REFERENCES creative_craft_materialization_populations(user_id,intent_id,attempt_id,
      population_generation_id)
    ON DELETE CASCADE;

ALTER TABLE creative_craft_input_plan_head_consumptions
  DROP CONSTRAINT creative_craft_input_plan_head_consumpt_user_id_attempt_id_fkey,
  DROP CONSTRAINT creative_craft_input_plan_head_consumption_user_id_plan_id_fkey,
  DROP CONSTRAINT creative_craft_input_plan_head_consumpti_user_id_thread_id_fkey,
  ADD CONSTRAINT creative_craft_input_plan_head_consumpt_user_id_attempt_id_fkey
    FOREIGN KEY (user_id,attempt_id)
    REFERENCES creative_craft_input_attestation_consumptions(user_id,attempt_id)
    ON DELETE CASCADE,
  ADD CONSTRAINT creative_craft_input_plan_head_consumption_user_id_plan_id_fkey
    FOREIGN KEY (user_id,plan_id)
    REFERENCES uony_creative_plans(user_id,id)
    ON DELETE CASCADE,
  ADD CONSTRAINT creative_craft_input_plan_head_consumpti_user_id_thread_id_fkey
    FOREIGN KEY (user_id,thread_id)
    REFERENCES uony_creative_plan_heads(user_id,thread_id)
    ON DELETE CASCADE;

ALTER TABLE creative_craft_launcher_ack_outbox
  DROP CONSTRAINT creative_craft_launcher_ack_o_user_id_source_attempt_id_jo_fkey,
  DROP CONSTRAINT creative_craft_launcher_ack__user_id_source_attempt_id_jo_fkey1,
  DROP CONSTRAINT creative_craft_launcher_ack_o_user_id_candidate_id_source__fkey,
  DROP CONSTRAINT creative_craft_launcher_ack_o_user_id_candidate_id_quarant_fkey,
  ADD CONSTRAINT creative_craft_launcher_ack_o_user_id_source_attempt_id_jo_fkey
    FOREIGN KEY (user_id,source_attempt_id,job_id,source_step_id,attempt_no,claim_lease_token,
      fence_epoch,admission_sha256,claim_set_sha256,dispatch_id,request_sha256,authority_sha256)
    REFERENCES creative_craft_launcher_reservations(user_id,attempt_id,job_id,step_id,
      attempt_no,claim_lease_token,fence_epoch,admission_sha256,claim_set_sha256,dispatch_id,
      request_sha256,authority_sha256)
    ON DELETE CASCADE,
  ADD CONSTRAINT creative_craft_launcher_ack__user_id_source_attempt_id_jo_fkey1
    FOREIGN KEY (user_id,source_attempt_id,job_id,source_step_id,attempt_no,claim_lease_token,
      fence_epoch,admission_sha256,claim_set_sha256,kind,provider_call,terminal_status)
    REFERENCES creative_runtime_reconciliation_outbox(user_id,attempt_id,job_id,step_id,
      attempt_no,claim_lease_token,fence_epoch,admission_sha256,claim_set_sha256,kind,
      provider_call,terminal_status)
    ON DELETE CASCADE,
  ADD CONSTRAINT creative_craft_launcher_ack_o_user_id_candidate_id_source__fkey
    FOREIGN KEY (user_id,candidate_id,source_attempt_id)
    REFERENCES creative_candidate_receipts(user_id,id,attempt_id)
    ON DELETE CASCADE,
  ADD CONSTRAINT creative_craft_launcher_ack_o_user_id_candidate_id_quarant_fkey
    FOREIGN KEY (user_id,candidate_id,quarantine_set_sha256,adoption_attempt_id,
      adoption_fence_epoch,adoption_result_sha256)
    REFERENCES creative_candidate_quarantines(user_id,candidate_id,quarantine_set_sha256,
      adoption_attempt_id,adoption_fence_epoch,adoption_result_sha256)
    ON DELETE CASCADE;

ALTER TABLE creative_craft_output_adoption_outbox
  DROP CONSTRAINT creative_craft_output_adoptio_user_id_source_attempt_id_jo_fkey,
  DROP CONSTRAINT creative_craft_output_adopti_user_id_source_attempt_id_jo_fkey1,
  DROP CONSTRAINT creative_craft_output_adoptio_user_id_candidate_id_source__fkey,
  DROP CONSTRAINT creative_craft_output_adoptio_user_id_candidate_id_quarant_fkey,
  ADD CONSTRAINT creative_craft_output_adoptio_user_id_source_attempt_id_jo_fkey
    FOREIGN KEY (user_id,source_attempt_id,job_id,source_step_id,attempt_no,claim_lease_token,
      fence_epoch,admission_sha256,claim_set_sha256,dispatch_id,request_sha256,authority_sha256)
    REFERENCES creative_craft_launcher_reservations(user_id,attempt_id,job_id,step_id,
      attempt_no,claim_lease_token,fence_epoch,admission_sha256,claim_set_sha256,dispatch_id,
      request_sha256,authority_sha256)
    ON DELETE CASCADE,
  ADD CONSTRAINT creative_craft_output_adopti_user_id_source_attempt_id_jo_fkey1
    FOREIGN KEY (user_id,source_attempt_id,job_id,source_step_id,attempt_no,claim_lease_token,
      fence_epoch,admission_sha256,claim_set_sha256,kind,provider_call,terminal_status)
    REFERENCES creative_runtime_reconciliation_outbox(user_id,attempt_id,job_id,step_id,
      attempt_no,claim_lease_token,fence_epoch,admission_sha256,claim_set_sha256,kind,
      provider_call,terminal_status)
    ON DELETE CASCADE,
  ADD CONSTRAINT creative_craft_output_adoptio_user_id_candidate_id_source__fkey
    FOREIGN KEY (user_id,candidate_id,source_attempt_id)
    REFERENCES creative_candidate_receipts(user_id,id,attempt_id)
    ON DELETE CASCADE,
  ADD CONSTRAINT creative_craft_output_adoptio_user_id_candidate_id_quarant_fkey
    FOREIGN KEY (user_id,candidate_id,quarantine_set_sha256,adoption_attempt_id,
      adoption_fence_epoch,adoption_result_sha256)
    REFERENCES creative_candidate_quarantines(user_id,candidate_id,quarantine_set_sha256,
      adoption_attempt_id,adoption_fence_epoch,adoption_result_sha256)
    ON DELETE CASCADE;

ALTER TABLE brand_gpsr_revisions
  DROP CONSTRAINT brand_gpsr_revisions_user_id_brand_gpsr_id_fkey,
  ADD CONSTRAINT brand_gpsr_revisions_user_id_brand_gpsr_id_fkey
    FOREIGN KEY (user_id,brand_gpsr_id)
    REFERENCES brand_gpsr(user_id,id)
    ON DELETE CASCADE;

ALTER TABLE creative_craft_input_attestation_consumptions
  DROP CONSTRAINT creative_craft_input_attestation_consumpti_user_id_mint_id_fkey,
  DROP CONSTRAINT creative_craft_input_attestat_user_id_population_generatio_fkey,
  DROP CONSTRAINT creative_craft_input_attestat_user_id_intent_id_attempt_id_fkey,
  ADD CONSTRAINT creative_craft_input_attestation_consumpti_user_id_mint_id_fkey
    FOREIGN KEY (user_id,mint_id)
    REFERENCES creative_craft_input_mints(user_id,mint_id)
    ON DELETE CASCADE,
  ADD CONSTRAINT creative_craft_input_attestat_user_id_population_generatio_fkey
    FOREIGN KEY (user_id,population_generation_id)
    REFERENCES creative_craft_input_mints(user_id,population_generation_id)
    ON DELETE CASCADE,
  ADD CONSTRAINT creative_craft_input_attestat_user_id_intent_id_attempt_id_fkey
    FOREIGN KEY (user_id,intent_id,attempt_id,population_generation_id)
    REFERENCES creative_craft_materialization_populations(user_id,intent_id,attempt_id,
      population_generation_id)
    ON DELETE CASCADE;

ALTER TABLE creative_craft_input_cancellation_completions
  DROP CONSTRAINT creative_craft_input_cancellation_comple_user_id_intent_id_fkey,
  DROP CONSTRAINT creative_craft_input_cancella_user_id_population_generatio_fkey,
  DROP CONSTRAINT creative_craft_input_cancellati_user_id_cleanup_receipt_id_fkey,
  ADD CONSTRAINT creative_craft_input_cancellation_comple_user_id_intent_id_fkey
    FOREIGN KEY (user_id,intent_id)
    REFERENCES creative_craft_input_cancellations(user_id,intent_id)
    ON DELETE CASCADE,
  ADD CONSTRAINT creative_craft_input_cancella_user_id_population_generatio_fkey
    FOREIGN KEY (user_id,population_generation_id)
    REFERENCES creative_craft_materialization_populations(user_id,population_generation_id)
    ON DELETE CASCADE,
  ADD CONSTRAINT creative_craft_input_cancellati_user_id_cleanup_receipt_id_fkey
    FOREIGN KEY (user_id,cleanup_receipt_id)
    REFERENCES creative_craft_physical_receipts(user_id,receipt_id)
    ON DELETE CASCADE;

ALTER TABLE creative_craft_input_cancellations
  DROP CONSTRAINT creative_craft_input_cancellations_user_id_intent_id_fkey,
  ADD CONSTRAINT creative_craft_input_cancellations_user_id_intent_id_fkey
    FOREIGN KEY (user_id,intent_id)
    REFERENCES creative_craft_materialization_intents(user_id,intent_id)
    ON DELETE CASCADE;

ALTER TABLE creative_craft_input_generation_journal
  DROP CONSTRAINT creative_craft_input_generation_journal_user_id_lease_id_fkey,
  ADD CONSTRAINT creative_craft_input_generation_journal_user_id_lease_id_fkey
    FOREIGN KEY (user_id,lease_id)
    REFERENCES creative_craft_input_namespace_leases(user_id,lease_id)
    ON DELETE CASCADE;

ALTER TABLE creative_craft_input_manifests
  DROP CONSTRAINT creative_craft_input_manifest_user_id_intent_id_attempt_id_fkey,
  ADD CONSTRAINT creative_craft_input_manifest_user_id_intent_id_attempt_id_fkey
    FOREIGN KEY (user_id,intent_id,attempt_id,population_generation_id)
    REFERENCES creative_craft_materialization_populations(user_id,intent_id,attempt_id,
      population_generation_id)
    ON DELETE CASCADE;

ALTER TABLE creative_craft_input_mints
  DROP CONSTRAINT creative_craft_input_mints_user_id_mint_id_population_gene_fkey,
  ADD CONSTRAINT creative_craft_input_mints_user_id_mint_id_population_gene_fkey
    FOREIGN KEY (user_id,mint_id,population_generation_id,writer_token,manifest_sha256)
    REFERENCES creative_craft_input_manifests(user_id,mint_id,population_generation_id,
      writer_token,manifest_sha256)
    ON DELETE CASCADE;

ALTER TABLE creative_craft_input_resumption_state
  DROP CONSTRAINT creative_craft_input_resumption_state_user_id_lease_id_fkey,
  ADD CONSTRAINT creative_craft_input_resumption_state_user_id_lease_id_fkey
    FOREIGN KEY (user_id,lease_id)
    REFERENCES creative_craft_input_namespace_leases(user_id,lease_id)
    ON DELETE CASCADE;

ALTER TABLE creative_craft_materialization_populations
  DROP CONSTRAINT creative_craft_materializatio_user_id_intent_id_attempt_id_fkey,
  ADD CONSTRAINT creative_craft_materializatio_user_id_intent_id_attempt_id_fkey
    FOREIGN KEY (user_id,intent_id,attempt_id)
    REFERENCES creative_craft_materialization_intents(user_id,intent_id,attempt_id)
    ON DELETE CASCADE;

ALTER TABLE creative_craft_physical_receipt_consumptions
  DROP CONSTRAINT creative_craft_physical_receipt_consump_user_id_receipt_id_fkey,
  DROP CONSTRAINT creative_craft_receipt_consumption_population_fk,
  ADD CONSTRAINT creative_craft_physical_receipt_consump_user_id_receipt_id_fkey
    FOREIGN KEY (user_id,receipt_id)
    REFERENCES creative_craft_physical_receipts(user_id,receipt_id)
    ON DELETE CASCADE,
  ADD CONSTRAINT creative_craft_receipt_consumption_population_fk
    FOREIGN KEY (user_id,materialization_generation_id)
    REFERENCES creative_craft_materialization_populations(user_id,population_generation_id)
    ON DELETE CASCADE;

ALTER TABLE creative_craft_physical_receipts
  DROP CONSTRAINT creative_craft_physical_receipts_user_id_challenge_id_fkey,
  ADD CONSTRAINT creative_craft_physical_receipts_user_id_challenge_id_fkey
    FOREIGN KEY (user_id,challenge_id)
    REFERENCES creative_craft_physical_challenges(user_id,challenge_id)
    ON DELETE CASCADE;
