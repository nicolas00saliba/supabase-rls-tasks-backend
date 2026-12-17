-- Row Level Security for every tenant table.
--
-- Authorization data lives in public.memberships. It is never read from
-- auth.jwt() user_metadata, which end users can edit.
--
-- private.my_memberships() is SECURITY DEFINER so policies can resolve the
-- caller's organizations without recursively evaluating the memberships
-- policies. It returns only rows for auth.uid().

CREATE SCHEMA IF NOT EXISTS private;

REVOKE ALL ON SCHEMA private FROM PUBLIC;
GRANT USAGE ON SCHEMA private TO authenticated;

CREATE OR REPLACE FUNCTION private.my_memberships()
RETURNS TABLE (organization_id uuid, role text)
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
  SELECT m.organization_id, m.role
  FROM public.memberships AS m
  WHERE m.user_id = (SELECT auth.uid());
$$;

REVOKE ALL ON FUNCTION private.my_memberships() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION private.my_memberships() TO authenticated;

CREATE OR REPLACE FUNCTION private.add_creator_membership()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
  IF (SELECT auth.uid()) IS NOT NULL
     AND NEW.created_by IS DISTINCT FROM (SELECT auth.uid()) THEN
    RAISE EXCEPTION 'created_by must be the signed-in user'
      USING ERRCODE = '42501';
  END IF;

  INSERT INTO public.memberships (organization_id, user_id, role)
  VALUES (NEW.id, NEW.created_by, 'owner')
  ON CONFLICT (organization_id, user_id) DO NOTHING;

  RETURN NEW;
END;
$$;

REVOKE ALL ON FUNCTION private.add_creator_membership() FROM PUBLIC;

CREATE OR REPLACE FUNCTION private.guard_membership()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  owner_count integer;
BEGIN
  IF TG_OP = 'UPDATE' THEN
    IF NEW.organization_id IS DISTINCT FROM OLD.organization_id
       OR NEW.user_id IS DISTINCT FROM OLD.user_id THEN
      RAISE EXCEPTION 'membership identity is immutable'
        USING ERRCODE = '42501';
    END IF;
  END IF;

  IF OLD.role = 'owner'
     AND (TG_OP = 'DELETE' OR NEW.role IS DISTINCT FROM 'owner') THEN
    SELECT count(*)::integer INTO owner_count
    FROM public.memberships AS m
    WHERE m.organization_id = OLD.organization_id
      AND m.role = 'owner';

    IF owner_count <= 1 THEN
      RAISE EXCEPTION 'organization must keep an owner'
        USING ERRCODE = '42501';
    END IF;
  END IF;

  IF TG_OP = 'DELETE' THEN
    RETURN OLD;
  END IF;
  RETURN NEW;
END;
$$;

REVOKE ALL ON FUNCTION private.guard_membership() FROM PUBLIC;

CREATE OR REPLACE FUNCTION private.guard_project()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = ''
AS $$
BEGIN
  IF TG_OP = 'INSERT'
     AND (SELECT auth.uid()) IS NOT NULL
     AND NEW.created_by IS DISTINCT FROM (SELECT auth.uid()) THEN
    RAISE EXCEPTION 'created_by must be the signed-in user'
      USING ERRCODE = '42501';
  END IF;

  IF TG_OP = 'UPDATE' THEN
    IF NEW.organization_id IS DISTINCT FROM OLD.organization_id THEN
      RAISE EXCEPTION 'organization_id is immutable'
        USING ERRCODE = '42501';
    END IF;
    IF NEW.created_by IS DISTINCT FROM OLD.created_by THEN
      RAISE EXCEPTION 'created_by is immutable'
        USING ERRCODE = '42501';
    END IF;
  END IF;

  RETURN NEW;
END;
$$;

REVOKE ALL ON FUNCTION private.guard_project() FROM PUBLIC;

CREATE OR REPLACE FUNCTION private.guard_task()
RETURNS trigger
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = ''
AS $$
DECLARE
  project_org uuid;
BEGIN
  SELECT p.organization_id INTO project_org
  FROM public.projects AS p
  WHERE p.id = NEW.project_id;

  IF project_org IS NULL THEN
    RAISE EXCEPTION 'project not found'
      USING ERRCODE = '42501';
  END IF;

  IF NEW.organization_id IS DISTINCT FROM project_org THEN
    RAISE EXCEPTION 'task organization must match its project'
      USING ERRCODE = '42501';
  END IF;

  IF TG_OP = 'INSERT'
     AND (SELECT auth.uid()) IS NOT NULL
     AND NEW.created_by IS DISTINCT FROM (SELECT auth.uid()) THEN
    RAISE EXCEPTION 'created_by must be the signed-in user'
      USING ERRCODE = '42501';
  END IF;

  IF TG_OP = 'UPDATE' THEN
    IF NEW.organization_id IS DISTINCT FROM OLD.organization_id THEN
      RAISE EXCEPTION 'organization_id is immutable'
        USING ERRCODE = '42501';
    END IF;
    IF NEW.created_by IS DISTINCT FROM OLD.created_by THEN
      RAISE EXCEPTION 'created_by is immutable'
        USING ERRCODE = '42501';
    END IF;
  END IF;

  RETURN NEW;
END;
$$;

REVOKE ALL ON FUNCTION private.guard_task() FROM PUBLIC;

CREATE OR REPLACE FUNCTION private.audit_row()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  org_id uuid;
  row_id uuid;
  entity text;
  summary text;
  payload jsonb;
BEGIN
  IF TG_OP = 'DELETE' THEN
    payload := to_jsonb(OLD);
  ELSE
    payload := to_jsonb(NEW);
  END IF;

  row_id := (payload ->> 'id')::uuid;
  IF TG_TABLE_NAME = 'organizations' THEN
    org_id := row_id;
  ELSE
    org_id := (payload ->> 'organization_id')::uuid;
  END IF;

  entity := CASE TG_TABLE_NAME
    WHEN 'organizations' THEN 'organization'
    WHEN 'memberships' THEN 'membership'
    WHEN 'projects' THEN 'project'
    WHEN 'tasks' THEN 'task'
    ELSE NULL
  END;

  summary := COALESCE(
    payload ->> 'title',
    payload ->> 'name',
    (payload ->> 'role') || ' membership'
  );

  INSERT INTO public.audit_logs (
    organization_id, actor_id, action, entity_type, entity_id, summary
  )
  VALUES (
    org_id,
    (SELECT auth.uid()),
    lower(TG_OP),
    entity,
    row_id,
    left(summary, 280)
  );

  IF TG_OP = 'DELETE' THEN
    RETURN OLD;
  END IF;
  RETURN NEW;
END;
$$;

REVOKE ALL ON FUNCTION private.audit_row() FROM PUBLIC;

CREATE TRIGGER organizations_add_creator
  AFTER INSERT ON public.organizations
  FOR EACH ROW EXECUTE FUNCTION private.add_creator_membership();

CREATE TRIGGER memberships_guard
  BEFORE UPDATE OR DELETE ON public.memberships
  FOR EACH ROW EXECUTE FUNCTION private.guard_membership();

CREATE TRIGGER projects_guard
  BEFORE INSERT OR UPDATE ON public.projects
  FOR EACH ROW EXECUTE FUNCTION private.guard_project();

CREATE TRIGGER tasks_guard
  BEFORE INSERT OR UPDATE ON public.tasks
  FOR EACH ROW EXECUTE FUNCTION private.guard_task();

CREATE TRIGGER organizations_audit
  AFTER INSERT OR UPDATE OR DELETE ON public.organizations
  FOR EACH ROW EXECUTE FUNCTION private.audit_row();

CREATE TRIGGER memberships_audit
  AFTER INSERT OR UPDATE OR DELETE ON public.memberships
  FOR EACH ROW EXECUTE FUNCTION private.audit_row();

CREATE TRIGGER projects_audit
  AFTER INSERT OR UPDATE OR DELETE ON public.projects
  FOR EACH ROW EXECUTE FUNCTION private.audit_row();

CREATE TRIGGER tasks_audit
  AFTER INSERT OR UPDATE OR DELETE ON public.tasks
  FOR EACH ROW EXECUTE FUNCTION private.audit_row();

ALTER TABLE public.organizations ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.memberships ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.projects ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.tasks ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.audit_logs ENABLE ROW LEVEL SECURITY;

ALTER TABLE public.organizations FORCE ROW LEVEL SECURITY;
ALTER TABLE public.memberships FORCE ROW LEVEL SECURITY;
ALTER TABLE public.projects FORCE ROW LEVEL SECURITY;
ALTER TABLE public.tasks FORCE ROW LEVEL SECURITY;
ALTER TABLE public.audit_logs FORCE ROW LEVEL SECURITY;

CREATE POLICY organizations_select ON public.organizations
  FOR SELECT TO authenticated
  USING (
    id IN (SELECT m.organization_id FROM private.my_memberships() AS m)
  );

CREATE POLICY organizations_insert ON public.organizations
  FOR INSERT TO authenticated
  WITH CHECK (created_by = (SELECT auth.uid()));

CREATE POLICY organizations_update ON public.organizations
  FOR UPDATE TO authenticated
  USING (
    EXISTS (
      SELECT 1 FROM private.my_memberships() AS m
      WHERE m.organization_id = organizations.id
        AND m.role = 'owner'
    )
  )
  WITH CHECK (
    EXISTS (
      SELECT 1 FROM private.my_memberships() AS m
      WHERE m.organization_id = organizations.id
        AND m.role = 'owner'
    )
  );

CREATE POLICY organizations_delete ON public.organizations
  FOR DELETE TO authenticated
  USING (
    EXISTS (
      SELECT 1 FROM private.my_memberships() AS m
      WHERE m.organization_id = organizations.id
        AND m.role = 'owner'
    )
  );

CREATE POLICY memberships_select ON public.memberships
  FOR SELECT TO authenticated
  USING (
    organization_id IN (SELECT m.organization_id FROM private.my_memberships() AS m)
  );

CREATE POLICY memberships_insert ON public.memberships
  FOR INSERT TO authenticated
  WITH CHECK (
    EXISTS (
      SELECT 1 FROM private.my_memberships() AS m
      WHERE m.organization_id = memberships.organization_id
        AND (
          m.role = 'owner'
          OR (m.role = 'admin' AND memberships.role IN ('member', 'viewer'))
        )
    )
  );

CREATE POLICY memberships_update ON public.memberships
  FOR UPDATE TO authenticated
  USING (
    EXISTS (
      SELECT 1 FROM private.my_memberships() AS m
      WHERE m.organization_id = memberships.organization_id
        AND (
          m.role = 'owner'
          OR (m.role = 'admin' AND memberships.role IN ('member', 'viewer'))
        )
    )
  )
  WITH CHECK (
    EXISTS (
      SELECT 1 FROM private.my_memberships() AS m
      WHERE m.organization_id = memberships.organization_id
        AND (
          m.role = 'owner'
          OR (m.role = 'admin' AND memberships.role IN ('member', 'viewer'))
        )
    )
  );

CREATE POLICY memberships_delete ON public.memberships
  FOR DELETE TO authenticated
  USING (
    user_id = (SELECT auth.uid())
    OR EXISTS (
      SELECT 1 FROM private.my_memberships() AS m
      WHERE m.organization_id = memberships.organization_id
        AND (
          m.role = 'owner'
          OR (m.role = 'admin' AND memberships.role IN ('member', 'viewer'))
        )
    )
  );

CREATE POLICY projects_select ON public.projects
  FOR SELECT TO authenticated
  USING (
    organization_id IN (SELECT m.organization_id FROM private.my_memberships() AS m)
  );

CREATE POLICY projects_insert ON public.projects
  FOR INSERT TO authenticated
  WITH CHECK (
    created_by = (SELECT auth.uid())
    AND EXISTS (
      SELECT 1 FROM private.my_memberships() AS m
      WHERE m.organization_id = projects.organization_id
        AND m.role IN ('member', 'admin', 'owner')
    )
  );

CREATE POLICY projects_update ON public.projects
  FOR UPDATE TO authenticated
  USING (
    EXISTS (
      SELECT 1 FROM private.my_memberships() AS m
      WHERE m.organization_id = projects.organization_id
        AND m.role IN ('member', 'admin', 'owner')
    )
  )
  WITH CHECK (
    EXISTS (
      SELECT 1 FROM private.my_memberships() AS m
      WHERE m.organization_id = projects.organization_id
        AND m.role IN ('member', 'admin', 'owner')
    )
  );

CREATE POLICY projects_delete ON public.projects
  FOR DELETE TO authenticated
  USING (
    EXISTS (
      SELECT 1 FROM private.my_memberships() AS m
      WHERE m.organization_id = projects.organization_id
        AND m.role IN ('admin', 'owner')
    )
  );

CREATE POLICY tasks_select ON public.tasks
  FOR SELECT TO authenticated
  USING (
    organization_id IN (SELECT m.organization_id FROM private.my_memberships() AS m)
  );

CREATE POLICY tasks_insert ON public.tasks
  FOR INSERT TO authenticated
  WITH CHECK (
    created_by = (SELECT auth.uid())
    AND EXISTS (
      SELECT 1 FROM private.my_memberships() AS m
      WHERE m.organization_id = tasks.organization_id
        AND m.role IN ('member', 'admin', 'owner')
    )
  );

CREATE POLICY tasks_update ON public.tasks
  FOR UPDATE TO authenticated
  USING (
    EXISTS (
      SELECT 1 FROM private.my_memberships() AS m
      WHERE m.organization_id = tasks.organization_id
        AND m.role IN ('member', 'admin', 'owner')
    )
  )
  WITH CHECK (
    EXISTS (
      SELECT 1 FROM private.my_memberships() AS m
      WHERE m.organization_id = tasks.organization_id
        AND m.role IN ('member', 'admin', 'owner')
    )
  );

CREATE POLICY tasks_delete ON public.tasks
  FOR DELETE TO authenticated
  USING (
    EXISTS (
      SELECT 1 FROM private.my_memberships() AS m
      WHERE m.organization_id = tasks.organization_id
        AND m.role IN ('admin', 'owner')
    )
  );

CREATE POLICY audit_logs_select ON public.audit_logs
  FOR SELECT TO authenticated
  USING (
    organization_id IN (SELECT m.organization_id FROM private.my_memberships() AS m)
  );

-- security_invoker is required. A default view runs as its owner and would
-- bypass RLS on the underlying tables.
CREATE VIEW public.organization_task_metrics
WITH (security_invoker = true) AS
SELECT
  o.id AS organization_id,
  o.name AS organization_name,
  o.slug AS organization_slug,
  count(t.id)::integer AS total_tasks,
  count(t.id) FILTER (WHERE t.status = 'todo')::integer AS todo_count,
  count(t.id) FILTER (WHERE t.status = 'in_progress')::integer AS in_progress_count,
  count(t.id) FILTER (WHERE t.status = 'done')::integer AS done_count,
  count(t.id) FILTER (WHERE t.status = 'cancelled')::integer AS cancelled_count,
  count(t.id) FILTER (
    WHERE t.status IN ('todo', 'in_progress')
      AND t.due_at IS NOT NULL
      AND t.due_at < pg_catalog.now()
  )::integer AS overdue_count
FROM public.organizations AS o
LEFT JOIN public.tasks AS t ON t.organization_id = o.id
GROUP BY o.id, o.name, o.slug;

CREATE VIEW public.project_task_metrics
WITH (security_invoker = true) AS
SELECT
  p.organization_id,
  p.id AS project_id,
  p.name AS project_name,
  p.status AS project_status,
  count(t.id)::integer AS total_tasks,
  count(t.id) FILTER (
    WHERE t.status IN ('todo', 'in_progress')
      AND t.due_at IS NOT NULL
      AND t.due_at < pg_catalog.now()
  )::integer AS overdue_count
FROM public.projects AS p
LEFT JOIN public.tasks AS t ON t.project_id = p.id
GROUP BY p.id;

COMMENT ON VIEW public.organization_task_metrics IS
  'Per-tenant task counts. security_invoker so RLS on organizations and tasks applies.';

REVOKE ALL ON TABLE public.organizations FROM PUBLIC, anon;
REVOKE ALL ON TABLE public.memberships FROM PUBLIC, anon;
REVOKE ALL ON TABLE public.projects FROM PUBLIC, anon;
REVOKE ALL ON TABLE public.tasks FROM PUBLIC, anon;
REVOKE ALL ON TABLE public.audit_logs FROM PUBLIC, anon;
REVOKE ALL ON TABLE public.organization_task_metrics FROM PUBLIC, anon;
REVOKE ALL ON TABLE public.project_task_metrics FROM PUBLIC, anon;

GRANT SELECT, INSERT, UPDATE, DELETE ON public.organizations TO authenticated, service_role;
GRANT SELECT, INSERT, UPDATE, DELETE ON public.memberships TO authenticated, service_role;
GRANT SELECT, INSERT, UPDATE, DELETE ON public.projects TO authenticated, service_role;
GRANT SELECT, INSERT, UPDATE, DELETE ON public.tasks TO authenticated, service_role;
GRANT SELECT ON public.audit_logs TO authenticated, service_role;
GRANT SELECT ON public.organization_task_metrics TO authenticated, service_role;
GRANT SELECT ON public.project_task_metrics TO authenticated, service_role;

GRANT USAGE ON SCHEMA public TO anon, authenticated, service_role;
REVOKE CREATE ON SCHEMA public FROM PUBLIC;

ALTER DEFAULT PRIVILEGES IN SCHEMA public
  REVOKE ALL ON TABLES FROM anon, authenticated, service_role;
