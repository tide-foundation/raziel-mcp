# Bootstrap Sequence — ASP.NET Delegated Backend

Call **`tide_asgard_scaffold`** with `features: ["delegation"]` first. It returns every file below.

> **⛔ Before Phase 1 — ask the user, and wait (AP-90).** Setting up the realm licenses it to an
> email address under Tide's Terms & Conditions (**https://tide.org/legal**). Ask: (1) *which email
> address should manage your Tide licence?* and (2) *do you agree to the Terms & Conditions at that
> link? (yes/no)*. Never invent the email, never accept for them, and stop if they decline. Pass the
> answers as `TIDE_LICENSE_EMAIL` and `TIDE_TERMS_ACCEPTED=yes`. Any init script you write must exit
> non-zero without both — the block to paste is in canon `tidecloak-bootstrap`.

## Phase 1: realm (before IGA where possible)

1. Start TideCloak (`start-tidecloak-dev` / `tide_hosting`), create the realm.
2. `bash scripts/tide-asgard-realm.sh clients` — public `<app>-web` (DPoP-bound, app origin), audience
   mapper → `<app>-api`, confidential `<app>-api` (`tide-mtls`, token exchange on). Idempotent.
3. License (`setUpTideRealm`), enable IGA (form-encoded `isIGAEnabled=true`). The adopt-scan attests the
   clients and mapper. Create the admin, link the Tide account, assign `tide-realm-admin`
   (`initialize-admin-and-link-account`).
   - Realm already has IGA? `clients` still works; each write is a change request to approve.

## Phase 2: app

4. `bash scripts/tide-asgard-realm.sh export` → `<client>/tidecloak.json`, `<Server>/appsettings.Tide.json`
   (enrollment_token; mode 600; gitignored).
5. Locally: `127.0.0.1 {realm}.client.localhost` in `/etc/hosts`.
6. `dotnet run --project <Server>` — files `REQUEST_REALM_CERT` + `REQUEST_SERVER_CERT`.
7. Approve REQUEST_REALM_CERT, then REQUEST_SERVER_CERT. `bash scripts/tide-asgard-realm.sh check` until the
   realm certificate is 200; wait for `Resource identity enrolled` (no restart).

## Phase 3: end-user questions

8. Ask about branding and post-signup details (tide_branding, tide_onboarding).

## Verification

- `check` all `ok`; `/api/me` 200 in the page; delegated call 401 → 200 inside one `IAMService.fetch`.
