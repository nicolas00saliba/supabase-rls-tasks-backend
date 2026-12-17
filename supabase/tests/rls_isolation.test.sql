-- pgTAP checks for `supabase test db` after migrations and seed.sql.
-- GitHub Actions runs the Vitest suite in tests/rls-isolation.test.js
-- against a Postgres service container. That suite is the CI gate.
-- This file is the same isolation story for the Supabase CLI.

BEGIN;

SELECT plan(8);

SELECT set_config('request.jwt.claim.sub', '10000000-0000-4000-8000-000000000001', true);
SELECT set_config('request.jwt.claim.role', 'authenticated', true);
SET LOCAL ROLE authenticated;

SELECT is(
  (SELECT count(*) FROM public.organizations),
  1::bigint,
  'Northwind owner sees one organization'
);

SELECT is(
  (SELECT count(*) FROM public.tasks),
  15::bigint,
  'Northwind owner sees only Northwind tasks'
);

SELECT is(
  (SELECT count(*) FROM public.tasks WHERE organization_id = 'b0a70000-0000-4000-8000-000000000001'),
  0::bigint,
  'Northwind owner cannot read Harbor tasks'
);

SELECT throws_ok(
  $$INSERT INTO public.tasks (organization_id, project_id, title, description, created_by)
    VALUES (
      'b0a70000-0000-4000-8000-000000000001',
      'b0a70000-0000-4000-8000-000000000011',
      'Cross tenant',
      'Denied.',
      auth.uid()
    )$$,
  '42501',
  'Northwind owner cannot insert a Harbor task'
);

RESET ROLE;
SELECT set_config('request.jwt.claim.sub', '10000000-0000-4000-8000-000000000004', true);

SET LOCAL ROLE authenticated;

SELECT is(
  (SELECT count(*) FROM public.tasks),
  15::bigint,
  'viewer can read Northwind tasks'
);

SELECT throws_ok(
  $$INSERT INTO public.tasks (organization_id, project_id, title, description, created_by)
    VALUES (
      'a11ce000-0000-4000-8000-000000000001',
      'a11ce000-0000-4000-8000-000000000011',
      'Viewer insert',
      'Denied.',
      auth.uid()
    )$$,
  '42501',
  'viewer cannot insert a task'
);

RESET ROLE;
SELECT set_config('request.jwt.claim.sub', '10000000-0000-4000-8000-000000000005', true);
SET LOCAL ROLE authenticated;

SELECT is(
  (SELECT count(*) FROM public.organizations),
  2::bigint,
  'a member of both tenants sees both organizations'
);

SELECT is(
  (SELECT overdue_count FROM public.organization_task_metrics WHERE organization_slug = 'northwind-studio'),
  4,
  'security invoker metrics stay inside the caller tenants'
);

SELECT * FROM finish();

ROLLBACK;
