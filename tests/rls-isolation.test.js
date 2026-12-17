import { readFileSync } from "node:fs"
import { dirname, join } from "node:path"
import { fileURLToPath } from "node:url"
import pg from "pg"
import { afterAll, beforeAll, describe, expect, it } from "vitest"

const root = join(dirname(fileURLToPath(import.meta.url)), "..")
const adminUrl = process.env.DATABASE_URL ?? "postgresql://postgres:postgres@127.0.0.1:5432/postgres"

const NORTHWIND = "a11ce000-0000-4000-8000-000000000001"
const HARBOR = "b0a70000-0000-4000-8000-000000000001"
const ATLAS = "a11ce000-0000-4000-8000-000000000011"
const PACIFIC = "b0a70000-0000-4000-8000-000000000011"
const NORTHWIND_TASK = "a11ce000-0000-4000-8000-000000000102"
const HARBOR_TASK = "b0a70000-0000-4000-8000-000000000101"
const AVERY = "10000000-0000-4000-8000-000000000001"
const SAM = "10000000-0000-4000-8000-000000000003"
const MORGAN = "20000000-0000-4000-8000-000000000001"

const SQL_FILES = [
  "supabase/tests/00_ci_auth_stubs.sql",
  "supabase/migrations/20261217120000_schema.sql",
  "supabase/migrations/20261217120100_rls.sql",
  "supabase/seed.sql",
]

let pool

beforeAll(async () => {
  const admin = new pg.Client({ connectionString: adminUrl })
  await admin.connect()
  await admin.query(`
    SELECT pg_terminate_backend(pid)
    FROM pg_stat_activity
    WHERE datname = 'rls_demo' AND pid <> pg_backend_pid()
  `)
  await admin.query("DROP DATABASE IF EXISTS rls_demo")
  await admin.query("CREATE DATABASE rls_demo")
  await admin.end()

  const databaseUrl = new URL(adminUrl)
  databaseUrl.pathname = "/rls_demo"
  const loader = new pg.Client({ connectionString: databaseUrl.toString() })
  await loader.connect()
  for (const file of SQL_FILES) {
    await loader.query(readFileSync(join(root, file), "utf8"))
  }
  await loader.end()

  pool = new pg.Pool({ connectionString: databaseUrl.toString(), max: 4 })
})

afterAll(async () => {
  await pool?.end()
})

async function withRole(role, fn, email) {
  const client = await pool.connect()
  try {
    await client.query("BEGIN")
    if (email) {
      const found = await client.query("SELECT id FROM auth.users WHERE email = $1", [email])
      const userId = found.rows[0]?.id
      if (!userId) throw new Error(`missing sample user ${email}`)
      await client.query("SELECT set_config('request.jwt.claim.sub', $1, true)", [userId])
      await client.query("SELECT set_config('request.jwt.claim.role', 'authenticated', true)")
      await client.query("SELECT set_config('request.jwt.claims', $1, true)", [
        JSON.stringify({ sub: userId, role: "authenticated", aud: "authenticated" }),
      ])
    }
    await client.query(`SET LOCAL ROLE ${role}`)
    return await fn(client)
  } finally {
    await client.query("ROLLBACK")
    client.release()
  }
}

function asUser(email, fn) {
  return withRole("authenticated", fn, email)
}

describe("tenant isolation and role enforcement", () => {
  it("enables and forces RLS on every tenant table", async () => {
    const client = await pool.connect()
    try {
      const { rows } = await client.query(`
        SELECT c.relname
        FROM pg_class AS c
        JOIN pg_namespace AS n ON n.oid = c.relnamespace
        WHERE n.nspname = 'public'
          AND c.relkind = 'r'
          AND c.relname IN ('organizations', 'memberships', 'projects', 'tasks', 'audit_logs')
          AND c.relrowsecurity
          AND c.relforcerowsecurity
        ORDER BY c.relname
      `)
      expect(rows.map((row) => row.relname)).toEqual([
        "audit_logs",
        "memberships",
        "organizations",
        "projects",
        "tasks",
      ])
    } finally {
      client.release()
    }
  })

  it("keeps metric views as security invokers", async () => {
    const client = await pool.connect()
    try {
      const { rows } = await client.query(`
        SELECT c.relname, c.reloptions
        FROM pg_class AS c
        JOIN pg_namespace AS n ON n.oid = c.relnamespace
        WHERE n.nspname = 'public'
          AND c.relkind = 'v'
          AND c.relname IN ('organization_task_metrics', 'project_task_metrics')
      `)
      expect(rows).toHaveLength(2)
      for (const row of rows) {
        expect(row.reloptions).toContain("security_invoker=true")
      }
    } finally {
      client.release()
    }
  })

  it("loads two fictional organizations", async () => {
    const client = await pool.connect()
    try {
      const { rows } = await client.query(
        "SELECT slug FROM public.organizations ORDER BY slug",
      )
      expect(rows.map((row) => row.slug)).toEqual(["harbor-and-co", "northwind-studio"])
    } finally {
      client.release()
    }
  })

  it("shows a Northwind owner only Northwind rows", async () => {
    const visible = await asUser("avery.chen@example.test", async (client) => {
      const orgs = await client.query("SELECT slug FROM public.organizations ORDER BY slug")
      const tasks = await client.query("SELECT count(*)::int AS n FROM public.tasks")
      const projects = await client.query("SELECT count(*)::int AS n FROM public.projects")
      const harborTasks = await client.query(
        "SELECT count(*)::int AS n FROM public.tasks WHERE organization_id = $1",
        [HARBOR],
      )
      const harborAudit = await client.query(
        "SELECT count(*)::int AS n FROM public.audit_logs WHERE organization_id = $1",
        [HARBOR],
      )
      return {
        orgs: orgs.rows.map((row) => row.slug),
        tasks: tasks.rows[0].n,
        projects: projects.rows[0].n,
        harborTasks: harborTasks.rows[0].n,
        harborAudit: harborAudit.rows[0].n,
      }
    })

    expect(visible).toEqual({
      orgs: ["northwind-studio"],
      tasks: 15,
      projects: 3,
      harborTasks: 0,
      harborAudit: 0,
    })
  })

  it("shows a Harbor owner only Harbor rows", async () => {
    const visible = await asUser("morgan.diaz@example.test", async (client) => {
      const orgs = await client.query("SELECT slug FROM public.organizations")
      const tasks = await client.query("SELECT count(*)::int AS n FROM public.tasks")
      return { slug: orgs.rows[0].slug, tasks: tasks.rows[0].n, orgs: orgs.rowCount }
    })
    expect(visible).toEqual({ slug: "harbor-and-co", tasks: 12, orgs: 1 })
  })

  it("lets a dual member read both tenants and write only where the role allows", async () => {
    const counts = await asUser("alex.rivera@example.test", async (client) => {
      const tasks = await client.query("SELECT count(*)::int AS n FROM public.tasks")
      const orgs = await client.query("SELECT count(*)::int AS n FROM public.organizations")
      return { tasks: tasks.rows[0].n, orgs: orgs.rows[0].n }
    })
    expect(counts).toEqual({ tasks: 27, orgs: 2 })

    const inserted = await asUser("alex.rivera@example.test", async (client) => {
      const user = await client.query("SELECT auth.uid() AS id")
      const created = await client.query(
        `INSERT INTO public.tasks (organization_id, project_id, title, description, created_by)
         VALUES ($1, $2, 'Dual-member probe', 'Written inside a rolled-back test.', $3)
         RETURNING organization_id`,
        [NORTHWIND, ATLAS, user.rows[0].id],
      )
      return created.rows[0].organization_id
    })
    expect(inserted).toBe(NORTHWIND)

    await expect(
      asUser("alex.rivera@example.test", async (client) => {
        const user = await client.query("SELECT auth.uid() AS id")
        await client.query(
          `INSERT INTO public.tasks (organization_id, project_id, title, description, created_by)
           VALUES ($1, $2, 'Harbor write probe', 'Should be rejected.', $3)`,
          [HARBOR, PACIFIC, user.rows[0].id],
        )
      }),
    ).rejects.toMatchObject({ code: "42501" })
  })

  it("rejects cross-tenant inserts, updates, and deletes", async () => {
    await expect(
      asUser("avery.chen@example.test", async (client) => {
        const user = await client.query("SELECT auth.uid() AS id")
        await client.query(
          `INSERT INTO public.tasks (organization_id, project_id, title, description, created_by)
           VALUES ($1, $2, 'Leaked task', 'Should never land.', $3)`,
          [HARBOR, PACIFIC, user.rows[0].id],
        )
      }),
    ).rejects.toMatchObject({ code: "42501" })

    const updated = await asUser("avery.chen@example.test", async (client) => {
      const result = await client.query(
        "UPDATE public.tasks SET title = 'rewritten' WHERE id = $1",
        [HARBOR_TASK],
      )
      return result.rowCount
    })
    expect(updated).toBe(0)

    const deleted = await asUser("avery.chen@example.test", async (client) => {
      const result = await client.query("DELETE FROM public.projects WHERE organization_id = $1", [HARBOR])
      return result.rowCount
    })
    expect(deleted).toBe(0)

    const stillThere = await pool.query("SELECT title FROM public.tasks WHERE id = $1", [HARBOR_TASK])
    expect(stillThere.rows[0].title).toBe("Confirm berth windows with terminal")
  })

  it("stops a member from moving a task into the other tenant", async () => {
    await expect(
      asUser("sam.patel@example.test", async (client) => {
        await client.query(
          "UPDATE public.tasks SET organization_id = $1, project_id = $2 WHERE id = $3",
          [HARBOR, PACIFIC, NORTHWIND_TASK],
        )
      }),
    ).rejects.toMatchObject({ code: "42501" })
  })

  it("lets viewers read and blocks their writes", async () => {
    const readable = await asUser("riley.nguyen@example.test", async (client) => {
      const result = await client.query("SELECT count(*)::int AS n FROM public.tasks")
      return result.rows[0].n
    })
    expect(readable).toBe(15)

    await expect(
      asUser("riley.nguyen@example.test", async (client) => {
        const user = await client.query("SELECT auth.uid() AS id")
        await client.query(
          `INSERT INTO public.tasks (organization_id, project_id, title, description, created_by)
           VALUES ($1, $2, 'Viewer insert', 'Should fail.', $3)`,
          [NORTHWIND, ATLAS, user.rows[0].id],
        )
      }),
    ).rejects.toMatchObject({ code: "42501" })

    const updated = await asUser("riley.nguyen@example.test", async (client) => {
      const result = await client.query(
        "UPDATE public.tasks SET title = 'viewer edit' WHERE id = $1",
        [NORTHWIND_TASK],
      )
      return result.rowCount
    })
    expect(updated).toBe(0)
  })

  it("lets members write tasks and blocks member deletes", async () => {
    const renamed = await asUser("sam.patel@example.test", async (client) => {
      const result = await client.query(
        "UPDATE public.tasks SET title = 'Palette retired in review' WHERE id = $1 RETURNING title",
        [NORTHWIND_TASK],
      )
      return result.rows[0]?.title
    })
    expect(renamed).toBe("Palette retired in review")

    const deleted = await asUser("sam.patel@example.test", async (client) => {
      const result = await client.query("DELETE FROM public.tasks WHERE id = $1", [NORTHWIND_TASK])
      return result.rowCount
    })
    expect(deleted).toBe(0)
  })

  it("lets admins delete tasks but not rename the organization", async () => {
    const deleted = await asUser("jordan.lee@example.test", async (client) => {
      const result = await client.query(
        "DELETE FROM public.tasks WHERE id = $1 RETURNING id",
        [NORTHWIND_TASK],
      )
      const audit = await client.query(
        "SELECT count(*)::int AS n FROM public.audit_logs WHERE entity_id = $1 AND action = 'delete'",
        [NORTHWIND_TASK],
      )
      return { deleted: result.rowCount, audit: audit.rows[0].n }
    })
    expect(deleted).toEqual({ deleted: 1, audit: 1 })

    const renamed = await asUser("jordan.lee@example.test", async (client) => {
      const result = await client.query(
        "UPDATE public.organizations SET name = 'Taken over' WHERE id = $1",
        [NORTHWIND],
      )
      return result.rowCount
    })
    expect(renamed).toBe(0)
  })

  it("lets the owner rename the organization and add a viewer", async () => {
    const renamed = await asUser("avery.chen@example.test", async (client) => {
      const result = await client.query(
        "UPDATE public.organizations SET name = 'Northwind Studio Atelier' WHERE id = $1 RETURNING name",
        [NORTHWIND],
      )
      return result.rows[0].name
    })
    expect(renamed).toBe("Northwind Studio Atelier")

    await expect(
      asUser("jordan.lee@example.test", async (client) => {
        await client.query(
          `INSERT INTO public.memberships (organization_id, user_id, role)
           VALUES ($1, $2, 'owner')`,
          [NORTHWIND, SAM],
        )
      }),
    ).rejects.toMatchObject({ code: "42501" })

    const invited = await asUser("avery.chen@example.test", async (client) => {
      const result = await client.query(
        `INSERT INTO public.memberships (organization_id, user_id, role)
         VALUES ($1, $2, 'viewer')
         RETURNING role`,
        [NORTHWIND, MORGAN],
      )
      return result.rows[0].role
    })
    expect(invited).toBe("viewer")
  })

  it("refuses to drop the last owner", async () => {
    await expect(
      asUser("avery.chen@example.test", async (client) => {
        await client.query(
          "DELETE FROM public.memberships WHERE organization_id = $1 AND user_id = auth.uid()",
          [NORTHWIND],
        )
      }),
    ).rejects.toMatchObject({ code: "42501" })
  })

  it("rejects a forged created_by on insert", async () => {
    await expect(
      asUser("sam.patel@example.test", async (client) => {
        await client.query(
          `INSERT INTO public.tasks (organization_id, project_id, title, description, created_by)
           VALUES ($1, $2, 'Forged author', 'Should fail.', $3)`,
          [NORTHWIND, ATLAS, AVERY],
        )
      }),
    ).rejects.toMatchObject({ code: "42501" })
  })

  it("writes an audit row that the other tenant cannot read", async () => {
    const auditId = await asUser("sam.patel@example.test", async (client) => {
      const user = await client.query("SELECT auth.uid() AS id")
      const created = await client.query(
        `INSERT INTO public.tasks (organization_id, project_id, title, description, created_by)
         VALUES ($1, $2, 'Audited insert', 'Probe.', $3)
         RETURNING id`,
        [NORTHWIND, ATLAS, user.rows[0].id],
      )
      const audit = await client.query(
        `SELECT id, actor_id FROM public.audit_logs
         WHERE entity_id = $1 AND action = 'insert'`,
        [created.rows[0].id],
      )
      return { id: audit.rows[0].id, actor: audit.rows[0].actor_id, user: user.rows[0].id }
    })
    expect(auditId.actor).toBe(auditId.user)

    const hidden = await asUser("morgan.diaz@example.test", async (client) => {
      const result = await client.query("SELECT count(*)::int AS n FROM public.audit_logs WHERE id = $1", [
        auditId.id,
      ])
      return result.rows[0].n
    })
    expect(hidden).toBe(0)
  })

  it("blocks direct writes to the audit log", async () => {
    await expect(
      asUser("avery.chen@example.test", async (client) => {
        await client.query(
          `INSERT INTO public.audit_logs (organization_id, action, entity_type, entity_id, summary)
           VALUES ($1, 'insert', 'task', $2, 'forged history')`,
          [NORTHWIND, NORTHWIND_TASK],
        )
      }),
    ).rejects.toMatchObject({ code: "42501" })
  })

  it("returns tenant-scoped overdue metrics", async () => {
    const northwind = await asUser("avery.chen@example.test", async (client) => {
      const result = await client.query(
        `SELECT organization_slug, total_tasks, overdue_count, todo_count, in_progress_count, done_count, cancelled_count
         FROM public.organization_task_metrics
         ORDER BY organization_slug`,
      )
      return result.rows
    })
    expect(northwind).toEqual([
      {
        organization_slug: "northwind-studio",
        total_tasks: 15,
        overdue_count: 4,
        todo_count: 7,
        in_progress_count: 5,
        done_count: 2,
        cancelled_count: 1,
      },
    ])

    const both = await asUser("alex.rivera@example.test", async (client) => {
      const result = await client.query(
        `SELECT organization_slug, total_tasks, overdue_count
         FROM public.organization_task_metrics
         ORDER BY organization_slug`,
      )
      return result.rows
    })
    expect(both).toEqual([
      { organization_slug: "harbor-and-co", total_tasks: 12, overdue_count: 3 },
      { organization_slug: "northwind-studio", total_tasks: 15, overdue_count: 4 },
    ])
  })

  it("gives the anon role no table access", async () => {
    await expect(
      withRole("anon", async (client) => {
        await client.query("SELECT count(*) FROM public.tasks")
      }),
    ).rejects.toMatchObject({ code: "42501" })
  })

  it("does not treat table grants as a substitute for a membership", async () => {
    const visible = await withRole("service_role", async (client) => {
      const result = await client.query("SELECT count(*)::int AS n FROM public.tasks")
      return result.rows[0].n
    })
    expect(visible).toBe(0)
  })

  it("makes the creator the owner of a new organization", async () => {
    const created = await asUser("sam.patel@example.test", async (client) => {
      const user = await client.query("SELECT auth.uid() AS id")
      await client.query(
        `INSERT INTO public.organizations (name, slug, description, created_by)
         VALUES ('Field Notes', 'field-notes', 'Fictional org created in a test.', $1)`,
        [user.rows[0].id],
      )
      const membership = await client.query(
        `SELECT role FROM public.memberships
         WHERE user_id = auth.uid()
           AND organization_id = (SELECT id FROM public.organizations WHERE slug = 'field-notes')`,
      )
      const visible = await client.query(
        "SELECT count(*)::int AS n FROM public.organizations WHERE slug = 'field-notes'",
      )
      return { role: membership.rows[0].role, visible: visible.rows[0].n }
    })
    expect(created).toEqual({ role: "owner", visible: 1 })
  })

  it("hides every tenant from a user with no membership", async () => {
    const visible = await pool.connect().then(async (client) => {
      try {
        await client.query("BEGIN")
        const userId = "30000000-0000-4000-8000-000000000099"
        await client.query(
          "INSERT INTO auth.users (id, email) VALUES ($1, 'outsider@example.test')",
          [userId],
        )
        await client.query("SELECT set_config('request.jwt.claim.sub', $1, true)", [userId])
        await client.query("SELECT set_config('request.jwt.claim.role', 'authenticated', true)")
        await client.query("SET LOCAL ROLE authenticated")
        const orgs = await client.query("SELECT count(*)::int AS n FROM public.organizations")
        const tasks = await client.query("SELECT count(*)::int AS n FROM public.tasks")
        return { orgs: orgs.rows[0].n, tasks: tasks.rows[0].n }
      } finally {
        await client.query("ROLLBACK")
        client.release()
      }
    })
    expect(visible).toEqual({ orgs: 0, tasks: 0 })
  })

  it("keeps the dashboard copy aligned with the seeded task titles", () => {
    const html = readFileSync(join(root, "web/index.html"), "utf8")
    const titles = [
      "Lock wordmark clearance",
      "Retire legacy teal palette",
      "Photograph studio stills",
      "Legal review of Atlas name",
      "Motion principles, twelve frames",
      "Map billing states",
      "Empty-state illustrations",
      "SSO error copy",
      "Instrument activation funnel",
      "Accessibility pass on settings",
      "Draft Lumen Health story",
      "Pull metrics from launch",
      "Art-direct cover crop",
      "Send client approval packet",
      "Pause print vendor RFP",
      "Confirm berth windows with terminal",
      "Collect packing lists from shippers",
      "Issue welcome brief",
      "Sample dwell time, Oakland",
      "Flag carriers over 48h",
      "Write exception playbook",
      "Archive 2024 scorecards",
      "Map HS codes to the new schema",
      "Dry-run entry summaries",
      "Schedule broker downtime",
      "Cut over filing endpoint",
      "Decommission legacy EDI map",
    ]
    for (const title of titles) expect(html).toContain(title)
    expect(html).toContain("Portfolio demonstration")
    expect(html).toContain("Not client work")
  })
})
