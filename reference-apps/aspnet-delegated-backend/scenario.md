# ASP.NET Backend Acting On The User's Behalf

## What this is

A browser app (tidecloak-js) calls an ASP.NET Core API. For some endpoints the API must act **as the
user**: call TideCloak's admin API, another protected service, or the Tide network with the user's
authority. The user approves that per session. Asgard turns the approval into a token exchange.

Built from the asgard example `StandardResourceDelegation`. Scaffold it with
**`tide_asgard_scaffold` (features `["delegation"]`)**. It returns the realm script, the server and the
frontend as finished files.

## Built-in contract: not applicable

Delegation exchanges tokens; it encrypts nothing, so the ORK's built-in `RelationshipAttestation:1`
contract plays no part. If the backend must also **lock** user data, see `aspnet-locked-user-data`,
which can use it.

## When to use

- C#/.NET/ASP.NET backend plus a browser frontend.
- "The backend calls X on behalf of the user", "an agent/service acts for the user", "token exchange".

Do NOT use when:
- the backend only needs to validate the user's token → `protect-aspnet-core-asgard` (Steps 1-7)
- the backend must encrypt user data → `aspnet-locked-user-data`
- the caller is not a browser (no DPoP key, no enclave) → unsupported (GAP-064)
- the stack is Node/Next.js → `protect-api-nextjs` / `verify-jwt-server-side`

## How it works (VERIFIED by reading asgard 12a4591, unchanged at 4f41371; tidecloak-js fd6c41f; tidecloak-dpop-exchange)

1. **Realm shape** — public `<app>-web` client (DPoP-bound tokens) with an **audience mapper** putting
   `<app>-api` in its access tokens; confidential `<app>-api` client with `clientAuthenticatorType=tide-mtls`
   and `standard.token.exchange.enabled=true`. No client secret anywhere.
2. **Backend identity** — on first start Asgard makes a P-256 identity key and an Ed25519 Tide key, sends
   a CSR with the one-time `enrollment_token`, and polls. TideCloak files `REQUEST_REALM_CERT` +
   `REQUEST_SERVER_CERT`; once approved, the backend collects its certificate and talks to TideCloak only
   over mTLS at `https://{realm}.client.{host}:8443`.
3. **Delegation** — `[RequireExchangeApproval]` answers the first call with 401 + `Resource-Delegation-Key`
   + `Resource-Delegation-Challenge`. `IAMService.fetch` verifies the challenge, signs a `delegation+jwt`
   with the browser's DPoP key (`delegate_cnf.spt` = backend key thumbprint, `ath` = token hash) and retries.
4. **Exchange** — the backend posts an RFC 8693 exchange over mTLS (subject = user's DPoP token,
   actor = delegation). TideCloak checks `jti`/`iat`/`ath`, checks `spt` against the **TLS client
   certificate**, and stamps `cnf.x5t#S256` on the new token.
5. **Act** — the backend calls through the `Tidecloak` named client. TideCloak applies the **user's**
   roles; the backend gains no privilege of its own.
6. **Another backend (optional, asgard `>= 12a4591`)** — `asgard.GetHttpClient("<other client id>")` on an
   action marked `[RequireExchangeApproval(level, "<other client id>")]` calls a second Asgard backend
   over mTLS. That backend uses `RequireTokenBinding(o => o.SupportBindings = Binding.mTLS)` and asks for
   its own approval, which the first backend signs with its certificate key. From asgard `a77fd5a`
   and idp-extensions `ab7f552` the second backend can itself exchange, lock and unlock (`Bearer` +
   `cnf.x5t#S256`, `TokenExchangeService.cs:42-71`); older versions refuse it with 501. Not scaffolded (`tide_asgard_scaffold` emits one browser
   backend); see the playbook, Step 11. MEASURED 2026-11-30 at asgard `a77fd5a`: the vendor's
   `ResourceToResourceDelegation` chain (A → B → unlock) passes; see the playbook, Step 11.

## What must exist before first use

1. Licensed realm with IGA enabled.
2. Both clients + audience mapper (create them BEFORE enabling IGA when possible — adopt-scan attests them).
3. Backend adapter config with `enrollment_token` in `appsettings.Tide.json` (gitignored).
4. Certificate CRs approved; `tide-server-identity/realmCertificate` returns 200.
5. `{realm}.client.{host}` resolvable from the backend (locally: `/etc/hosts`).
6. The browser on tidecloak-js `main-asgard-merge` `>= fd6c41f` (built), calling via `IAMService.fetch`.
7. ORK, TideCloak and Asgard from the same `main-asgard-merge` generation (certificate EKU and `t.ssk`
   encoding changed together; see the playbook's Source status).

## Verification

Run `tide-asgard-realm.sh check`, then the scaffold's verify list. Measured on a local stack
(2026-10-15, asgard `ad6298f`) with a headless client built the way tidecloak-js builds it. Not
re-measured at `12a4591`:
- token `alg=EdDSA`, `token_type=DPoP`, `aud` includes the backend, `cnf.jkt` present
- first delegated call → `401 DPoP error="DPoPDelegationProofNotFound"` with key + challenge; challenge verifies
  (at `12a4591` the error is `DelegationProofNotFound`)
- `Bearer` replay of the token → `400 invalid_request` at `ad6298f`. At `12a4591` the same request is
  **401 `invalid_token`** ("requires the DPoP authentication scheme"), per the SDK's own negative suite
  (`tests/aspnet/tests/negative.spec.ts`). The pack has not re-measured it.
- certificate enrollment → `Resource identity enrolled`, mTLS vhost accepts the client certificate
- delegated retry → **200**, TideCloak's user list fetched as the user; exchanged token `azp` = backend,
  `cnf.x5t#S256` = SHA-256 of the backend certificate; repeat call served from the cached exchange
