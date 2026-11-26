ALTER TABLE plataforma.deployment_runs
 DROP CONSTRAINT deployment_runs_status_check;
ALTER TABLE plataforma.deployment_runs
 ADD CONSTRAINT deployment_runs_status_check CHECK(status IN(
  'QUEUED','PROVISIONING','VALIDATING','SUCCEEDED',
  'FAILED_RECOVERABLE','ROLLED_BACK','SUPERSEDED'
 ));

DO $$
DECLARE definition text;
BEGIN
 SELECT pg_get_constraintdef(oid) INTO definition
 FROM pg_constraint
 WHERE conrelid='plataforma.deployment_runs'::regclass
   AND conname='deployment_runs_status_check';
 IF definition IS NULL OR position('SUPERSEDED' IN definition)=0 THEN
  RAISE EXCEPTION 'deployment_runs_status_check does not allow SUPERSEDED';
 END IF;
END $$;
