# supabase-rls-tasks-backend

**Portfolio demonstration.** Fictional companies, fictional people, sample tasks. This is not client work and it is not a production tenant.

[![RLS isolation](https://github.com/nicolas00saliba/supabase-rls-tasks-backend/actions/workflows/ci.yml/badge.svg)](https://github.com/nicolas00saliba/supabase-rls-tasks-backend/actions/workflows/ci.yml)

A multi-tenant task backend on Supabase and PostgreSQL. Every tenant table has Row Level Security forced on. Membership roles (`owner`, `admin`, `member`, `viewer`) live in `memberships`, not in editable JWT user metadata. An Edge Function returns per-organization task metrics through the caller's JWT, so the database, not the function, decides which rows exist. GitHub Actions applies the real migrations to a Postgres 16 service container and runs the isolation suite on every push.

## Dashboard

Open `web/index.html`. Demo mode is the default. It switches tenants and roles locally with the same allow and deny rules the SQL policies encode. Connect a live Supabase project from the **Connect** panel with the project URL and a publishable key. The browser never receives a service-role key.

![RLS dashboard for Northwind Studio, with Harbor and Co. locked](docs/rls-dashboard.png)

Jordan Lee is an admin of Northwind Studio. Harbor & Co. shows **No seat**. The overdue count, audit feed, and task list are only Northwind rows.

![Isolation lab: 15 rows returned, 12 withheld, policy matrix holding](docs/tenant-isolation.png)

Avery Chen, owner of Northwind, gets 15 tasks back. Harbor's 12 tasks stay in Postgres. The matrix is the same story the test suite asserts: cross-tenant reads and writes are denied, viewers cannot insert, members cannot delete, and nobody can append to `audit_logs` directly.

## Schema

```mermaid
erDiagram
  organizations ||--o{ memberships : has
  organizations ||--o{ projects : owns
  organizations ||--o{ tasks : scopes
  organizations ||--o{ audit_logs : records
  projects ||--o{ tasks : contains
  organizations {
    uuid id PK
    text slug
    uuid created_by FK
  }
  memberships {
    uuid id PK
    uuid organization_id FK
    uuid user_id FK
    text role
  }
  projects {
    uuid id PK
    uuid organization_id FK
    text status
  }
  tasks {
    uuid id PK
    uuid organization_id FK
    uuid project_id FK
    text status
    timestamptz due_at
  }
  audit_logs {
    uuid id PK
    uuid organization_id FK
    text action
    text summary
  }
```

Primary keys are `uuid` so they can reference `auth.users`. Foreign keys are indexed. Open tasks have a partial index on `(organization_id, due_at)`.

## How a request is filtered

```mermaid
sequenceDiagram
  participant User
  participant API as Data API or task-summary
  participant RLS as Postgres RLS
  participant Memberships as private.my_memberships
  User->>API: Authorization Bearer user JWT
  API->>RLS: query as authenticated
  RLS->>Memberships: organization ids and roles for auth.uid()
  Memberships-->>RLS: caller's memberships only
  alt row is in one of those organizations
    RLS-->>API: row returned
  else another tenant, or a write the role cannot make
    RLS-->>API: row hidden or 42501
  end
  API-->>User: tenant-scoped tasks or metrics
```

`private.my_memberships()` is `SECURITY DEFINER` and reads only `auth.uid()`. Policies call it so they do not recursively evaluate the `memberships` policies. It is not granted to `anon`.

`organization_task_metrics` and `project_task_metrics` are views with `security_invoker = true`. A default view would run as its owner and skip RLS. The test suite checks `reloptions` for that setting.

## Security model

| Capability | viewer | member | admin | owner |
| --- | --- | --- | --- | --- |
| Read the organization's rows | yes | yes | yes | yes |
| Insert and update projects and tasks | no | yes | yes | yes |
| Delete projects and tasks | no | no | yes | yes |
| Rename or delete the organization | no | no | no | yes |
| Invite a member or viewer | no | no | yes | yes |
| Invite an admin or owner | no | no | no | yes |
| Insert, update, or delete `audit_logs` | no | no | no | no |

A role in organization A cannot select, insert, update, or delete organization B. `WITH CHECK` and `BEFORE` triggers also reject moving a row to another organization, forging `created_by`, or removing the last owner.

`audit_logs` is granted `SELECT` only. Inserts happen in a definer trigger after a permitted change. Roles are stored in `memberships`. `raw_user_meta_data` is user-editable in Supabase, so policies do not read it.

On hosted Supabase the `service_role` key bypasses RLS. This demo's Edge Function does not use it. The CI database does not grant `BYPASSRLS` to `service_role`, and a test shows that table grants alone still return zero rows.

Sample tenants:

| Organization | People |
| --- | --- |
| Northwind Studio | Avery Chen, owner. Jordan Lee, admin. Sam Patel, member. Riley Nguyen, viewer. Alex Rivera, member. |
| Harbor & Co. | Morgan Diaz, owner. Casey Brooks, admin. Taylor Okonkwo, member. Quinn Harper, viewer. Alex Rivera, viewer. |

Alex can read both companies and can write only at Northwind.

## Quickstart

Requirements: Node 20+, and either Docker or a local Postgres 16.

```bash
docker run --rm -d --name rls-demo \
  -e POSTGRES_PASSWORD=postgres \
  -p 5432:5432 postgres:16

cp .env.example .env
export DATABASE_URL=postgresql://postgres:postgres@127.0.0.1:5432/postgres
npm ci
npm test
```

`npm test` creates a database named `rls_demo`, applies `supabase/tests/00_ci_auth_stubs.sql`, the migrations, and `supabase/seed.sql`, then runs the Vitest suite. The stub file is for vanilla Postgres only. Do not run it against a Supabase database. Supabase already provides `auth.uid()` and the `anon`, `authenticated`, and `service_role` roles.

Dashboard:

```bash
python3 -m http.server 8080 -d web
```

Open `http://127.0.0.1:8080`.

Local Supabase stack:

```bash
supabase start
supabase db reset
```

`supabase/seed.sql` creates the fictional users when `auth.users` has the hosted shape. Their demo password is `demo-password` (see `.env.example`). It is sample data, not a credential to reuse anywhere else.

Call the summary function with a signed-in user's access token:

```bash
curl -s "$SUPABASE_URL/functions/v1/task-summary" \
  -H "Authorization: Bearer $USER_ACCESS_TOKEN" \
  -H "Content-Type: application/json" \
  -d '{"organization_id":"a11ce000-0000-4000-8000-000000000001"}'
```

`supabase/config.toml` sets `verify_jwt = true`. The function uses `withSupabase({ auth: "user" })` and reads `organization_task_metrics` and `project_task_metrics` with the user-scoped client. A caller who asks for an organization they do not belong to gets `404`. The handler does not tell them whether that organization exists.

## Tests

GitHub Actions job **Postgres RLS isolation** (`.github/workflows/ci.yml`) starts `postgres:16`, runs `npm ci`, and runs `npm test` against that server. The green badge is the migration plus these assertions, not a lint-only check.

Latest local run against PostgreSQL 16: **22 passed**.

| Assertion | Result |
| --- | --- |
| RLS enabled and forced on all five tenant tables | pass |
| Metric views are `security_invoker` | pass |
| Seed loads Northwind Studio and Harbor & Co. | pass |
| Northwind owner sees 15 tasks, 0 Harbor rows, 0 Harbor audit rows | pass |
| Harbor owner sees 12 tasks and one organization | pass |
| Alex Rivera reads both tenants, writes Northwind, and is rejected on Harbor writes | pass |
| Cross-tenant insert, update, and delete are rejected or match 0 rows | pass |
| A member cannot move a task onto the other tenant's project | pass |
| A viewer can read and cannot insert or update | pass |
| A member can update and cannot delete | pass |
| An admin can delete and cannot rename the organization | pass |
| An owner can rename the organization; an admin cannot grant `owner` | pass |
| The last owner cannot be removed | pass |
| `created_by` cannot be forged | pass |
| A permitted insert writes an audit row the other tenant cannot read | pass |
| Direct inserts into `audit_logs` are rejected | pass |
| Metrics view: Northwind 15 tasks / 4 overdue; Harbor 12 / 3; no cross-tenant row | pass |
| `anon` receives `42501` on `tasks` | pass |
| Grants without a membership still return 0 rows | pass |
| Creating an organization makes the creator its owner | pass |
| A user with no membership sees nothing | pass |
| Dashboard copy includes every seeded task title | pass |

`supabase/tests/rls_isolation.test.sql` is the pgTAP form of the headline checks for `supabase test db` after migrations and seed. CI uses the Vitest file because a stock Postgres image does not ship pgTAP, and the suite still executes the real SQL.

## Layout

```text
supabase/migrations/     schema, triggers, RLS policies, security-invoker views
supabase/seed.sql        two fictional organizations
supabase/functions/      task-summary Edge Function
supabase/tests/          CI auth stub and pgTAP checks
tests/rls-isolation.test.js
web/index.html           demo and live dashboard
.github/workflows/ci.yml Postgres service container
```

## License

[MIT](LICENSE)
