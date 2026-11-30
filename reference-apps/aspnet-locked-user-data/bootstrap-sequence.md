# Bootstrap Sequence — ASP.NET Locked User Data

> **⛔ Before Phase 1 — ask the user, and wait (AP-90).** Setting up the realm licenses it to an
> email address under Tide's Terms & Conditions (**https://tide.org/legal**). Ask: (1) *which email
> address should manage your Tide licence?* and (2) *do you agree to the Terms & Conditions at that
> link? (yes/no)*. Never invent the email, never accept for them, and stop if they decline. Pass the
> answers as `TIDE_LICENSE_EMAIL` and `TIDE_TERMS_ACCEPTED=yes`. Any init script you write must exit
> non-zero without both — the block to paste is in canon `tidecloak-bootstrap`.

## Phase 1-2: realm, clients, certificate

Call **`tide_asgard_scaffold`** with `features: ["lock"]` (plus `"delegation"` if needed). Then follow
`aspnet-delegated-backend` Phases 1-2 (realm, clients + audience mapper, IGA, export, hosts entry,
certificate approval), with `REALM_ROLES="<app>-admin <app>-user"` on the `clients` step.

## Phase 3: policy

1. Assign `<app>-admin` to an admin and `<app>-user` to users (one role per request on IGA realms).
2. Confirm the contract exists on the ORK network, or deploy yours (`deploy-forseti-policy`).
3. As `<app>-admin`, `POST /api/admin/lock-policy` → `202` with `changeRequestId`.
4. The `tide-realm-admin` quorum approves `CREATE_TIDE_POLICY` (browser → TideCloak, AP-89).
5. `POST /api/admin/lock-policy` again → `{"state":"live"}`.

## Phase 4: use

6. `POST /api/lock` → 200 + cipher. Store the cipher.
7. Ask the end-user questions (branding, post-signup details).
