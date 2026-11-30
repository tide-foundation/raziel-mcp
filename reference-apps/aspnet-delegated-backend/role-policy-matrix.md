# Role-Policy Matrix — ASP.NET Delegated Backend

| Role | Purpose | Created by | Approved by | Required before first use | Notes |
|------|---------|------------|-------------|---------------------------|-------|
| `_tide_enabled` | Enables Tide operations for the user | Realm template | N/A (realm.json) | Yes | Default role |
| `tide-realm-admin` | Approves change requests, incl. the backend's certificate | Bootstrap | First admin | Yes | Client role on `realm-management` |
| Whatever the delegated call needs (sample: `realm-management` `view-users` + `query-users`) | TideCloak authorizes the exchanged token with the **user's** roles | Admin | IGA | For that call | The backend has no roles of its own; if the user can't, the backend can't |
| App roles checked by the server (e.g. `<app>-user`) | Server-side authorization of your own endpoints | Admin / `tide-asgard-realm.sh clients` with `REALM_ROLES` | IGA | Yes, if the endpoint checks them | `[Authorize]` and `[RequireExchangeApproval]` are NOT authorization |

## Key rules

1. The backend client gets **no** service account and **no** roles. Its only power is what users delegate.
2. On an IGA realm, assign client roles **one per request** — two in one call returned 409 (measured).
3. Role changes appear in tokens after the next refresh.
