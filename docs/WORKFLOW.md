# Workflow

## 1. First run

```powershell
cd starter
copy .env.example .env
npm install
npm start
```

`.env` needs a working `DATABASE_URL` and a long random `SECRET_KEY`. Use a disposable local
database for development. The setup/check scripts named in older instructions
(`sql/setup_all.sql` and `sql/check_setup.sql`) are not present in this checkout; review the current
base setup and owner routine files with the group and agree their order before applying them.

Check <http://127.0.0.1:5000/health> — it must say `{"database":"ok"}`.

## 2. Git flow

- `main` is the shared branch. Never commit straight to it.
- One branch per owner: `batiola/products`, `decembrano/attendance`, `po/promos-refunds`,
  `pono/sales`, `rivera/inventory`.
- Pull `main` before starting a session; push your branch and open a pull request when a screen works.
- Commit in small steps, one screen or one route group per commit.
- Never force-push a shared branch and never rewrite someone else's commits.

Because each owner has a folder, merges should be clean. If two people must touch one file, agree in
chat first and let one person finish.

## 3. Feature changes and database contracts

The current checkout already has route handlers across the owner modules; do not assume a screen is
a stub from the old starter instructions. Check the registered routes and their current tests first.
If you add a route, keep its URL and endpoint names consistent with `urls.js` and the templates.

Rules for handlers:

1. Keep the route path and endpoint string exactly as the stub has them. Templates call `url_for()`
   with those endpoint names.
2. Use `loginRequired` or `roleRequired('AD')` as the stub does. Admin POSTs are also checked against
   the approval PIN by `approval.js`; you do not write that yourself.
3. Use `db.callFunction`, `db.callFunctionOne` or `db.callProcedure`. No SQL strings, no `pg` import.
4. Handle database errors without exposing credentials or SQL internals.
5. Open the template to see which locals it expects and pass those values.
6. POST forms carry `_csrf` already (see the templates). Do not remove it.
7. Redirect after a successful POST; do not re-render a stale form.

`backend/shared/dashboard.js` is a reference for the route shape.

## 4. Reading the database contract

Routines are defined in `sql/` and split across the current base setup and owner routine files. The
old consolidated `sql/setup_all.sql` file is absent. Check a routine's actual signature before
calling it; do not infer installation from a routine definition being present in a file:

```powershell
Select-String -Path sql\*.sql -Pattern 'fn_list_inventory' -Context 0,25
```

Functions return rows: `db.callFunction('fn_x', arg1, arg2)` → array; `callFunctionOne` → first row or null.
Procedures take an INOUT last argument: pass `null` and read the returned `p_*` field.

## 5. Checks before you push

```powershell
node --check backend\<your-folder>\*.js
node --test tests\attendance-service.js tests\audit-format.test.js tests\cart.test.js
```

The full `npm test` suite uses the configured database and includes writes; run it only against a
disposable test database with known test accounts. Also click through the relevant preview/app flow
and test edge cases (empty result, invalid number, out of stock, already refunded).

## 6. Definition of done (one route)

- [ ] The route renders and its database behavior is verified against the intended schema.
- [ ] The guard matches the stub (`loginRequired` or `roleRequired('AD')`).
- [ ] Errors flash the database message instead of crashing.
- [ ] Invalid input is rejected before the database call (use `toInt` / `toDecimal` from `utils.js`).
- [ ] Money, dates and stock render with the provided filters (`peso`, `dt`, `label`).
- [ ] After a POST, the page redirects and shows a success flash.
- [ ] CSRF still enforced (POST without `_csrf` returns 400).
- [ ] No other owner's files changed.
