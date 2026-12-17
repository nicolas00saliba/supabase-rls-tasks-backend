// Portfolio demonstration.
// Validates the caller as a signed-in user, then reads task metrics with the
// user-scoped client so Postgres Row Level Security stays in force.
// Do not query with the service role. That role can bypass RLS on Supabase.

import { withSupabase } from "npm:@supabase/server@^1"

type OrgMetric = {
  organization_id: string
  organization_name: string
  organization_slug: string
  total_tasks: number
  todo_count: number
  in_progress_count: number
  done_count: number
  cancelled_count: number
  overdue_count: number
}

type ProjectMetric = {
  organization_id: string
  project_id: string
  project_name: string
  project_status: string
  total_tasks: number
  overdue_count: number
}

const UUID_RE =
  /^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i

export default {
  fetch: withSupabase({ auth: "user" }, async (req, ctx) => {
    if (req.method !== "GET" && req.method !== "POST") {
      return Response.json({ error: "method not allowed" }, { status: 405 })
    }

    const userId = ctx.userClaims?.sub
    if (!userId) {
      return Response.json({ error: "invalid token" }, { status: 401 })
    }

    const organizationId = await requestedOrganization(req)
    if (organizationId instanceof Response) return organizationId

    let orgQuery = ctx.supabase.from("organization_task_metrics").select("*")
    let projectQuery = ctx.supabase.from("project_task_metrics").select("*")
    if (organizationId) {
      orgQuery = orgQuery.eq("organization_id", organizationId)
      projectQuery = projectQuery.eq("organization_id", organizationId)
    }

    const [orgs, projects] = await Promise.all([orgQuery, projectQuery])
    if (orgs.error || projects.error) {
      console.error(
        "task-summary query failed",
        orgs.error?.message,
        projects.error?.message,
      )
      return Response.json({ error: "could not load task summary" }, { status: 400 })
    }

    const orgRows = (orgs.data ?? []) as OrgMetric[]
    if (organizationId && orgRows.length === 0) {
      return Response.json({ error: "organization not found" }, { status: 404 })
    }

    const projectRows = (projects.data ?? []) as ProjectMetric[]
    const organizations = orgRows.map((org) => ({
      ...normalizeOrg(org),
      projects: projectRows
        .filter((project) => project.organization_id === org.organization_id)
        .map(normalizeProject),
    }))

    return Response.json({
      user_id: userId,
      generated_at: new Date().toISOString(),
      organizations,
    })
  }),
}

function normalizeOrg(org: OrgMetric) {
  return {
    organization_id: org.organization_id,
    organization_name: org.organization_name,
    organization_slug: org.organization_slug,
    total_tasks: Number(org.total_tasks),
    todo_count: Number(org.todo_count),
    in_progress_count: Number(org.in_progress_count),
    done_count: Number(org.done_count),
    cancelled_count: Number(org.cancelled_count),
    overdue_count: Number(org.overdue_count),
  }
}

function normalizeProject(project: ProjectMetric) {
  return {
    project_id: project.project_id,
    project_name: project.project_name,
    project_status: project.project_status,
    total_tasks: Number(project.total_tasks),
    overdue_count: Number(project.overdue_count),
  }
}

async function requestedOrganization(req: Request): Promise<string | Response | null> {
  const url = new URL(req.url)
  let value = url.searchParams.get("organization_id")
  if (!value && req.method === "POST") {
    const body = await req.clone().json().catch(() => null) as { organization_id?: unknown } | null
    if (body && typeof body.organization_id === "string") value = body.organization_id
  }
  if (!value) return null
  if (!UUID_RE.test(value)) {
    return Response.json({ error: "organization_id must be a uuid" }, { status: 400 })
  }
  return value
}
