-- Fictional portfolio seed. Two tenants, no shared write access.
-- Northwind Studio is a brand studio. Harbor & Co. is a freight advisory.
-- None of these people, companies, or messages are real client work.
--
-- On the Supabase stack this also creates auth users with the demo password
-- from .env.example. On vanilla Postgres (CI) it fills the auth stub.

DO $seed_users$
BEGIN
  IF EXISTS (
    SELECT 1
    FROM information_schema.columns
    WHERE table_schema = 'auth'
      AND table_name = 'users'
      AND column_name = 'instance_id'
  ) THEN
    INSERT INTO auth.users (
      instance_id,
      id,
      aud,
      role,
      email,
      encrypted_password,
      email_confirmed_at,
      raw_app_meta_data,
      raw_user_meta_data,
      created_at,
      updated_at,
      confirmation_token,
      email_change,
      email_change_token_new,
      recovery_token
    )
    SELECT
      '00000000-0000-0000-0000-000000000000'::uuid,
      u.id,
      'authenticated',
      'authenticated',
      u.email,
      extensions.crypt('demo-password', extensions.gen_salt('bf')),
      pg_catalog.now(),
      '{"provider":"email","providers":["email"]}'::jsonb,
      '{}'::jsonb,
      pg_catalog.now(),
      pg_catalog.now(),
      '',
      '',
      '',
      ''
    FROM (
      VALUES
        ('10000000-0000-4000-8000-000000000001'::uuid, 'avery.chen@example.test'),
        ('10000000-0000-4000-8000-000000000002'::uuid, 'jordan.lee@example.test'),
        ('10000000-0000-4000-8000-000000000003'::uuid, 'sam.patel@example.test'),
        ('10000000-0000-4000-8000-000000000004'::uuid, 'riley.nguyen@example.test'),
        ('10000000-0000-4000-8000-000000000005'::uuid, 'alex.rivera@example.test'),
        ('20000000-0000-4000-8000-000000000001'::uuid, 'morgan.diaz@example.test'),
        ('20000000-0000-4000-8000-000000000002'::uuid, 'casey.brooks@example.test'),
        ('20000000-0000-4000-8000-000000000003'::uuid, 'taylor.okonkwo@example.test'),
        ('20000000-0000-4000-8000-000000000004'::uuid, 'quinn.harper@example.test')
    ) AS u(id, email);

    INSERT INTO auth.identities (
      id,
      user_id,
      identity_data,
      provider,
      provider_id,
      last_sign_in_at,
      created_at,
      updated_at
    )
    SELECT
      gen_random_uuid(),
      u.id,
      jsonb_build_object('sub', u.id::text, 'email', u.email),
      'email',
      u.id::text,
      pg_catalog.now(),
      pg_catalog.now(),
      pg_catalog.now()
    FROM auth.users AS u
    WHERE u.email LIKE '%@example.test'
      AND NOT EXISTS (
        SELECT 1 FROM auth.identities AS i WHERE i.user_id = u.id
      );
  ELSE
    INSERT INTO auth.users (id, email)
    VALUES
      ('10000000-0000-4000-8000-000000000001', 'avery.chen@example.test'),
      ('10000000-0000-4000-8000-000000000002', 'jordan.lee@example.test'),
      ('10000000-0000-4000-8000-000000000003', 'sam.patel@example.test'),
      ('10000000-0000-4000-8000-000000000004', 'riley.nguyen@example.test'),
      ('10000000-0000-4000-8000-000000000005', 'alex.rivera@example.test'),
      ('20000000-0000-4000-8000-000000000001', 'morgan.diaz@example.test'),
      ('20000000-0000-4000-8000-000000000002', 'casey.brooks@example.test'),
      ('20000000-0000-4000-8000-000000000003', 'taylor.okonkwo@example.test'),
      ('20000000-0000-4000-8000-000000000004', 'quinn.harper@example.test')
    ON CONFLICT (id) DO NOTHING;
  END IF;
END
$seed_users$;

ALTER TABLE public.organizations DISABLE TRIGGER USER;
ALTER TABLE public.memberships DISABLE TRIGGER USER;
ALTER TABLE public.projects DISABLE TRIGGER USER;
ALTER TABLE public.tasks DISABLE TRIGGER USER;

INSERT INTO public.organizations (id, name, slug, description, created_by)
SELECT v.id, v.name, v.slug, v.description, u.id
FROM (
  VALUES
    (
      'a11ce000-0000-4000-8000-000000000001'::uuid,
      'Northwind Studio',
      'northwind-studio',
      'Fictional brand and product studio used to demonstrate tenant isolation.',
      'avery.chen@example.test'
    ),
    (
      'b0a70000-0000-4000-8000-000000000001'::uuid,
      'Harbor & Co.',
      'harbor-and-co',
      'Fictional freight advisory used to demonstrate tenant isolation.',
      'morgan.diaz@example.test'
    )
) AS v(id, name, slug, description, owner_email)
JOIN auth.users AS u ON u.email = v.owner_email;

INSERT INTO public.memberships (organization_id, user_id, role)
SELECT v.organization_id, u.id, v.role
FROM (
  VALUES
    ('a11ce000-0000-4000-8000-000000000001'::uuid, 'avery.chen@example.test', 'owner'),
    ('a11ce000-0000-4000-8000-000000000001'::uuid, 'jordan.lee@example.test', 'admin'),
    ('a11ce000-0000-4000-8000-000000000001'::uuid, 'sam.patel@example.test', 'member'),
    ('a11ce000-0000-4000-8000-000000000001'::uuid, 'riley.nguyen@example.test', 'viewer'),
    ('a11ce000-0000-4000-8000-000000000001'::uuid, 'alex.rivera@example.test', 'member'),
    ('b0a70000-0000-4000-8000-000000000001'::uuid, 'morgan.diaz@example.test', 'owner'),
    ('b0a70000-0000-4000-8000-000000000001'::uuid, 'casey.brooks@example.test', 'admin'),
    ('b0a70000-0000-4000-8000-000000000001'::uuid, 'taylor.okonkwo@example.test', 'member'),
    ('b0a70000-0000-4000-8000-000000000001'::uuid, 'quinn.harper@example.test', 'viewer'),
    ('b0a70000-0000-4000-8000-000000000001'::uuid, 'alex.rivera@example.test', 'viewer')
) AS v(organization_id, email, role)
JOIN auth.users AS u ON u.email = v.email;

INSERT INTO public.projects (id, organization_id, name, description, status, created_by)
SELECT v.id, v.organization_id, v.name, v.description, v.status, u.id
FROM (
  VALUES
    (
      'a11ce000-0000-4000-8000-000000000011'::uuid,
      'a11ce000-0000-4000-8000-000000000001'::uuid,
      'Atlas Rebrand',
      'Visual system and naming for a fictional consumer brand.',
      'active',
      'avery.chen@example.test'
    ),
    (
      'a11ce000-0000-4000-8000-000000000012'::uuid,
      'a11ce000-0000-4000-8000-000000000001'::uuid,
      'Client Portal MVP',
      'Billing, access, and empty states for a retainer portal.',
      'active',
      'jordan.lee@example.test'
    ),
    (
      'a11ce000-0000-4000-8000-000000000013'::uuid,
      'a11ce000-0000-4000-8000-000000000001'::uuid,
      'Q1 Case Studies',
      'Three launch stories for the studio site.',
      'active',
      'avery.chen@example.test'
    ),
    (
      'b0a70000-0000-4000-8000-000000000011'::uuid,
      'b0a70000-0000-4000-8000-000000000001'::uuid,
      'Pacific Lane Onboarding',
      'First-month operating rhythm for a fictional liner account.',
      'active',
      'morgan.diaz@example.test'
    ),
    (
      'b0a70000-0000-4000-8000-000000000012'::uuid,
      'b0a70000-0000-4000-8000-000000000001'::uuid,
      'Warehouse SLA Review',
      'Dwell time and carrier exceptions across two hubs.',
      'active',
      'casey.brooks@example.test'
    ),
    (
      'b0a70000-0000-4000-8000-000000000013'::uuid,
      'b0a70000-0000-4000-8000-000000000001'::uuid,
      'Customs API Cutover',
      'Replace the legacy filing path without a missed entry.',
      'active',
      'casey.brooks@example.test'
    )
) AS v(id, organization_id, name, description, status, creator_email)
JOIN auth.users AS u ON u.email = v.creator_email;

INSERT INTO public.tasks (
  id, organization_id, project_id, title, description, status, priority, due_at, assignee_id, created_by
)
SELECT
  v.id,
  v.organization_id,
  v.project_id,
  v.title,
  v.description,
  v.status,
  v.priority,
  pg_catalog.now() + v.due_offset,
  assignee.id,
  creator.id
FROM (
  VALUES
    ('a11ce000-0000-4000-8000-000000000101'::uuid, 'a11ce000-0000-4000-8000-000000000001'::uuid, 'a11ce000-0000-4000-8000-000000000011'::uuid, 'Lock wordmark clearance', 'Freeze the Atlas wordmark against the new grid.', 'in_progress', 'high', interval '3 days', 'jordan.lee@example.test', 'jordan.lee@example.test'),
    ('a11ce000-0000-4000-8000-000000000102'::uuid, 'a11ce000-0000-4000-8000-000000000001'::uuid, 'a11ce000-0000-4000-8000-000000000011'::uuid, 'Retire legacy teal palette', 'Remove the previous teal from UI and print files.', 'todo', 'medium', interval '-2 days', 'sam.patel@example.test', 'sam.patel@example.test'),
    ('a11ce000-0000-4000-8000-000000000103'::uuid, 'a11ce000-0000-4000-8000-000000000001'::uuid, 'a11ce000-0000-4000-8000-000000000011'::uuid, 'Photograph studio stills', 'Shoot three stills for the rebrand announcement.', 'todo', 'low', interval '10 days', 'riley.nguyen@example.test', 'riley.nguyen@example.test'),
    ('a11ce000-0000-4000-8000-000000000104'::uuid, 'a11ce000-0000-4000-8000-000000000001'::uuid, 'a11ce000-0000-4000-8000-000000000011'::uuid, 'Legal review of Atlas name', 'Confirm the Atlas name is clear in the launch markets.', 'in_progress', 'urgent', interval '-1 days', 'avery.chen@example.test', 'avery.chen@example.test'),
    ('a11ce000-0000-4000-8000-000000000105'::uuid, 'a11ce000-0000-4000-8000-000000000001'::uuid, 'a11ce000-0000-4000-8000-000000000011'::uuid, 'Motion principles, twelve frames', 'Document twelve frames of the mark in motion.', 'todo', 'medium', interval '8 days', 'sam.patel@example.test', 'sam.patel@example.test'),
    ('a11ce000-0000-4000-8000-000000000106'::uuid, 'a11ce000-0000-4000-8000-000000000001'::uuid, 'a11ce000-0000-4000-8000-000000000012'::uuid, 'Map billing states', 'List every invoice state the portal has to render.', 'in_progress', 'high', interval '1 days', 'jordan.lee@example.test', 'jordan.lee@example.test'),
    ('a11ce000-0000-4000-8000-000000000107'::uuid, 'a11ce000-0000-4000-8000-000000000001'::uuid, 'a11ce000-0000-4000-8000-000000000012'::uuid, 'Empty-state illustrations', 'Draw the empty invoice and empty project states.', 'todo', 'medium', interval '5 days', 'sam.patel@example.test', 'sam.patel@example.test'),
    ('a11ce000-0000-4000-8000-000000000108'::uuid, 'a11ce000-0000-4000-8000-000000000001'::uuid, 'a11ce000-0000-4000-8000-000000000012'::uuid, 'SSO error copy', 'Write the signed-out and expired-session messages.', 'done', 'low', interval '-6 days', 'riley.nguyen@example.test', 'riley.nguyen@example.test'),
    ('a11ce000-0000-4000-8000-000000000109'::uuid, 'a11ce000-0000-4000-8000-000000000001'::uuid, 'a11ce000-0000-4000-8000-000000000012'::uuid, 'Instrument activation funnel', 'Track invite, accept, and first invoice events.', 'in_progress', 'high', interval '-3 days', 'jordan.lee@example.test', 'jordan.lee@example.test'),
    ('a11ce000-0000-4000-8000-000000000110'::uuid, 'a11ce000-0000-4000-8000-000000000001'::uuid, 'a11ce000-0000-4000-8000-000000000012'::uuid, 'Accessibility pass on settings', 'Keyboard and contrast pass on the settings screens.', 'todo', 'high', interval '4 days', 'alex.rivera@example.test', 'alex.rivera@example.test'),
    ('a11ce000-0000-4000-8000-000000000111'::uuid, 'a11ce000-0000-4000-8000-000000000001'::uuid, 'a11ce000-0000-4000-8000-000000000013'::uuid, 'Draft Lumen Health story', 'First draft of the Lumen Health launch story.', 'todo', 'medium', interval '12 days', 'riley.nguyen@example.test', 'riley.nguyen@example.test'),
    ('a11ce000-0000-4000-8000-000000000112'::uuid, 'a11ce000-0000-4000-8000-000000000001'::uuid, 'a11ce000-0000-4000-8000-000000000013'::uuid, 'Pull metrics from launch', 'Collect the launch numbers the case study will cite.', 'done', 'medium', interval '-8 days', 'alex.rivera@example.test', 'alex.rivera@example.test'),
    ('a11ce000-0000-4000-8000-000000000113'::uuid, 'a11ce000-0000-4000-8000-000000000001'::uuid, 'a11ce000-0000-4000-8000-000000000013'::uuid, 'Art-direct cover crop', 'Crop the case-study cover for the site grid.', 'in_progress', 'high', interval '2 days', 'sam.patel@example.test', 'sam.patel@example.test'),
    ('a11ce000-0000-4000-8000-000000000114'::uuid, 'a11ce000-0000-4000-8000-000000000001'::uuid, 'a11ce000-0000-4000-8000-000000000013'::uuid, 'Send client approval packet', 'Send the approval packet for the three stories.', 'todo', 'urgent', interval '-5 days', 'avery.chen@example.test', 'avery.chen@example.test'),
    ('a11ce000-0000-4000-8000-000000000115'::uuid, 'a11ce000-0000-4000-8000-000000000001'::uuid, 'a11ce000-0000-4000-8000-000000000013'::uuid, 'Pause print vendor RFP', 'Hold the print RFP until the rebrand locks.', 'cancelled', 'low', interval '-12 days', 'jordan.lee@example.test', 'jordan.lee@example.test'),
    ('b0a70000-0000-4000-8000-000000000101'::uuid, 'b0a70000-0000-4000-8000-000000000001'::uuid, 'b0a70000-0000-4000-8000-000000000011'::uuid, 'Confirm berth windows with terminal', 'Confirm the first month of berth windows.', 'in_progress', 'urgent', interval '-1 days', 'casey.brooks@example.test', 'casey.brooks@example.test'),
    ('b0a70000-0000-4000-8000-000000000102'::uuid, 'b0a70000-0000-4000-8000-000000000001'::uuid, 'b0a70000-0000-4000-8000-000000000011'::uuid, 'Collect packing lists from shippers', 'Gather packing lists before the first sailing.', 'todo', 'high', interval '2 days', 'taylor.okonkwo@example.test', 'taylor.okonkwo@example.test'),
    ('b0a70000-0000-4000-8000-000000000103'::uuid, 'b0a70000-0000-4000-8000-000000000001'::uuid, 'b0a70000-0000-4000-8000-000000000011'::uuid, 'Issue welcome brief', 'Send the operating brief to the new account team.', 'done', 'medium', interval '-10 days', 'quinn.harper@example.test', 'quinn.harper@example.test'),
    ('b0a70000-0000-4000-8000-000000000104'::uuid, 'b0a70000-0000-4000-8000-000000000001'::uuid, 'b0a70000-0000-4000-8000-000000000012'::uuid, 'Sample dwell time, Oakland', 'Sample a week of Oakland dwell time.', 'in_progress', 'high', interval '3 days', 'taylor.okonkwo@example.test', 'taylor.okonkwo@example.test'),
    ('b0a70000-0000-4000-8000-000000000105'::uuid, 'b0a70000-0000-4000-8000-000000000001'::uuid, 'b0a70000-0000-4000-8000-000000000012'::uuid, 'Flag carriers over 48h', 'Flag carriers whose dwell exceeds 48 hours.', 'todo', 'urgent', interval '-4 days', 'morgan.diaz@example.test', 'morgan.diaz@example.test'),
    ('b0a70000-0000-4000-8000-000000000106'::uuid, 'b0a70000-0000-4000-8000-000000000001'::uuid, 'b0a70000-0000-4000-8000-000000000012'::uuid, 'Write exception playbook', 'Write the playbook for missed handoffs.', 'todo', 'medium', interval '9 days', 'quinn.harper@example.test', 'quinn.harper@example.test'),
    ('b0a70000-0000-4000-8000-000000000107'::uuid, 'b0a70000-0000-4000-8000-000000000001'::uuid, 'b0a70000-0000-4000-8000-000000000012'::uuid, 'Archive 2024 scorecards', 'Archive last year''s carrier scorecards.', 'done', 'low', interval '-15 days', 'casey.brooks@example.test', 'casey.brooks@example.test'),
    ('b0a70000-0000-4000-8000-000000000108'::uuid, 'b0a70000-0000-4000-8000-000000000001'::uuid, 'b0a70000-0000-4000-8000-000000000013'::uuid, 'Map HS codes to the new schema', 'Map the active HS codes onto the new payload.', 'in_progress', 'high', interval '6 days', 'taylor.okonkwo@example.test', 'taylor.okonkwo@example.test'),
    ('b0a70000-0000-4000-8000-000000000109'::uuid, 'b0a70000-0000-4000-8000-000000000001'::uuid, 'b0a70000-0000-4000-8000-000000000013'::uuid, 'Dry-run entry summaries', 'Dry-run a day of entry summaries against the new API.', 'todo', 'high', interval '-2 days', 'casey.brooks@example.test', 'casey.brooks@example.test'),
    ('b0a70000-0000-4000-8000-000000000110'::uuid, 'b0a70000-0000-4000-8000-000000000001'::uuid, 'b0a70000-0000-4000-8000-000000000013'::uuid, 'Schedule broker downtime', 'Book the broker window for the cutover night.', 'todo', 'medium', interval '7 days', 'morgan.diaz@example.test', 'morgan.diaz@example.test'),
    ('b0a70000-0000-4000-8000-000000000111'::uuid, 'b0a70000-0000-4000-8000-000000000001'::uuid, 'b0a70000-0000-4000-8000-000000000013'::uuid, 'Cut over filing endpoint', 'Switch filing traffic to the new endpoint.', 'in_progress', 'urgent', interval '1 days', 'casey.brooks@example.test', 'casey.brooks@example.test'),
    ('b0a70000-0000-4000-8000-000000000112'::uuid, 'b0a70000-0000-4000-8000-000000000001'::uuid, 'b0a70000-0000-4000-8000-000000000013'::uuid, 'Decommission legacy EDI map', 'Retire the legacy EDI map after a clean week.', 'cancelled', 'low', interval '-20 days', 'taylor.okonkwo@example.test', 'taylor.okonkwo@example.test')
) AS v(
  id, organization_id, project_id, title, description, status, priority, due_offset, assignee_email, creator_email
)
JOIN auth.users AS assignee ON assignee.email = v.assignee_email
JOIN auth.users AS creator ON creator.email = v.creator_email;

ALTER TABLE public.organizations ENABLE TRIGGER USER;
ALTER TABLE public.memberships ENABLE TRIGGER USER;
ALTER TABLE public.projects ENABLE TRIGGER USER;
ALTER TABLE public.tasks ENABLE TRIGGER USER;

INSERT INTO public.audit_logs (
  organization_id, actor_id, action, entity_type, entity_id, summary, created_at
)
SELECT v.organization_id, u.id, v.action, v.entity_type, v.entity_id, v.summary, pg_catalog.now() + v.created_offset
FROM (
  VALUES
    ('a11ce000-0000-4000-8000-000000000001'::uuid, 'avery.chen@example.test', 'update', 'task', 'a11ce000-0000-4000-8000-000000000104'::uuid, 'Legal review of Atlas name', interval '-2 hours'),
    ('a11ce000-0000-4000-8000-000000000001'::uuid, 'jordan.lee@example.test', 'update', 'task', 'a11ce000-0000-4000-8000-000000000109'::uuid, 'Instrument activation funnel', interval '-5 hours'),
    ('a11ce000-0000-4000-8000-000000000001'::uuid, 'sam.patel@example.test', 'insert', 'task', 'a11ce000-0000-4000-8000-000000000107'::uuid, 'Empty-state illustrations', interval '-1 days'),
    ('a11ce000-0000-4000-8000-000000000001'::uuid, 'jordan.lee@example.test', 'update', 'project', 'a11ce000-0000-4000-8000-000000000012'::uuid, 'Client Portal MVP', interval '-26 hours'),
    ('a11ce000-0000-4000-8000-000000000001'::uuid, 'avery.chen@example.test', 'insert', 'membership', 'a11ce000-0000-4000-8000-000000000001'::uuid, 'viewer membership', interval '-3 days'),
    ('a11ce000-0000-4000-8000-000000000001'::uuid, 'alex.rivera@example.test', 'update', 'task', 'a11ce000-0000-4000-8000-000000000110'::uuid, 'Accessibility pass on settings', interval '-8 hours'),
    ('b0a70000-0000-4000-8000-000000000001'::uuid, 'morgan.diaz@example.test', 'update', 'task', 'b0a70000-0000-4000-8000-000000000105'::uuid, 'Flag carriers over 48h', interval '-3 hours'),
    ('b0a70000-0000-4000-8000-000000000001'::uuid, 'casey.brooks@example.test', 'update', 'task', 'b0a70000-0000-4000-8000-000000000111'::uuid, 'Cut over filing endpoint', interval '-6 hours'),
    ('b0a70000-0000-4000-8000-000000000001'::uuid, 'taylor.okonkwo@example.test', 'insert', 'task', 'b0a70000-0000-4000-8000-000000000108'::uuid, 'Map HS codes to the new schema', interval '-20 hours'),
    ('b0a70000-0000-4000-8000-000000000001'::uuid, 'casey.brooks@example.test', 'update', 'project', 'b0a70000-0000-4000-8000-000000000013'::uuid, 'Customs API Cutover', interval '-2 days'),
    ('b0a70000-0000-4000-8000-000000000001'::uuid, 'quinn.harper@example.test', 'insert', 'task', 'b0a70000-0000-4000-8000-000000000106'::uuid, 'Write exception playbook', interval '-30 hours'),
    ('b0a70000-0000-4000-8000-000000000001'::uuid, 'morgan.diaz@example.test', 'update', 'organization', 'b0a70000-0000-4000-8000-000000000001'::uuid, 'Harbor & Co.', interval '-4 days')
) AS v(organization_id, actor_email, action, entity_type, entity_id, summary, created_offset)
JOIN auth.users AS u ON u.email = v.actor_email;
