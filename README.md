# The Fad — group project

The project includes the Express app shell, Nunjucks screens, shared styles, backend route modules,
PostgreSQL routines, and a memory-only UI preview. The preview is useful for checking screen flows;
it does not validate real database writes. The application itself depends on a correctly prepared
PostgreSQL database and working staff accounts.

---

## 1. Set up the database (once)

Use an isolated local database, not production. **This checkout does not contain the setup/check
scripts referenced in older instructions (`sql/setup_all.sql` and `sql/check_setup.sql`).** The SQL
directory currently contains a base setup and separately maintained routine files; agree on and
review their install order with the group before applying them. Do not run seed or setup SQL against
a database with data you need to keep.

## 2. Run the starter

```powershell
cd starter
copy .env.example .env     # then edit DATABASE_URL / SECRET_KEY
npm install
npm start
```

Open <http://127.0.0.1:5000>. The demo seed creates `admin / Admin@12345` (management PIN `123456`) and
cashiers `cashier1..3 / Cashier@12345`, but they work only when the seed has been applied to the
database. Tests read `TEST_ADMIN_USER` / `TEST_ADMIN_PASSWORD` and default to `admin / Admin@12345`.

For classroom demos, `DEMO_MODE=true` in `.env` lets signed-in staff open every page without an
active shift (no banner is shown). Set it back to `false` for the normal clock-in gate.

If the demo seed is loaded, `npm run seed:photos` attaches the sample images in
`product-photo-samples/` (named `<product>-<color>.jpg`) to the matching products and every size of
that colour. It skips products that already have photos; add `-- --replace` to refresh them.

The route modules cover the public shop, POS and orders, inventory, products/categories, staff,
attendance/overtime/scheduling, promotions, refunds, account security, and audit history. A usual
staff flow is: sign in → clock in / meet the shift gate → use the role-based workspace → complete a
sale or manage stock/team records → review the resulting order or audit history → clock out. Managers
also manage products, staff, schedules, refunds, and audit records. The public shop is separate from
staff sign-in.

The complete integration suite (`npm test`) uses a database and includes write operations. Run it
only on a disposable test database with known test accounts. The pure attendance and audit-format
unit tests can be run without the database:

```powershell
node --test tests/attendance-service.js tests/audit-format.test.js
```

## 3. Where everything lives

```
starter/
├── app.js, run.js, config.js, db.js, render.js, ...   provided infrastructure
├── templates/     HTML screens (provided)
├── static/        CSS + browser JS (provided)
├── sql/           database schema, routines, seed (provided)
├── backend/
│   ├── index.js   route registry (do not edit)
│   ├── router.js  route helper (do not edit)
│   ├── shared/    sign-in, guards, dashboard reference (provided)
│   ├── batiola/   PRODUCT + CATEGORY
│   ├── decembrano/ USERS + DAILY_TIME_RECORD
│   ├── po/        DISCOUNT + REFUND
│   ├── pono/      SALES + SALE_ITEM
│   └── rivera/    INVENTORY_LOGS
└── docs/
    ├── OWNERSHIP.md   who owns which entity, files and screens
    ├── WORKFLOW.md    setup, git flow, how to replace a stub
    └── design-system.md (provided UI reference)
```

## Rules of thumb

- Work only inside your own `backend/<owner>/` folder and your assigned templates.
- Never edit `backend/index.js`, `backend/router.js`, `db.js`, `app.js` or another owner's folder.
- Keep the existing route paths and endpoint names — `urls.js` and the templates depend on them.
- All database access goes through `db.js`; no SQL strings in route files.
- `backend/shared/dashboard.js` is the reference implementation; copy its shape.

Read `docs/WORKFLOW.md` before your first commit, and `docs/OWNERSHIP.md` for your assignment.
