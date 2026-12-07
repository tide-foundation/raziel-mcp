# Protect an ASP.NET Core API with TideCloak (via Asgard)

Wire an ASP.NET Core (.NET 10) API to TideCloak with the **Asgard** SDK. Asgard does six things:

1. Validates TideCloak's EdDSA access tokens. It accepts a token only if the token is **bound**: by DPoP
   for browsers, or to a client certificate (mTLS) for other backends.
2. Gives the backend its own **mTLS resource identity** instead of a client secret.
3. Gets the user's approval (a **resource delegation**) before the backend acts for them.
4. Exchanges the user's token (RFC 8693) for a token bound to the backend's certificate, plus a
   **doken** for the Tide network.
5. Calls **other Asgard backends** for the user over mTLS, delegating onward (`GetHttpClient(id)`).
6. **Locks** (encrypts) data under a programmable policy. It encrypts locally to the realm key, and
   the ORKs threshold-sign a proof binding the tags and policy.
7. **Unlocks** (decrypts) for an authorized caller. The ORKs check the policy and each returns a
   partial decryption of the item key. Asgard combines them and decrypts on the backend. The realm's
   private key never exists in full anywhere.

---

> ## Source status (2026-11-30)
>
> This playbook targets asgard **`main` @ `a77fd5a`** and tidecloak-js branch
> **`main-asgard-merge` @ `fd6c41f`**. The snapshot is vendored at `sources/asgard-sdk/` (see its
> `SNAPSHOT.md`). VERIFIED.
>
> - **Asgard `main-asgard-merge` was merged into `main`** (PR #106, 2026-11-09). Pin asgard `main`.
> - **NuGet `Tide.Asgard.AspNetCore.Authentication` 0.1.1** (2026-11-19, from `8b5d81b`) has this API and
>   bundles `Tide.Asgard.Core`, `Ork.Clients` and `Ork.Models`, so it builds without the ORK source. The
>   pack has not yet built or measured an app against it. VERIFIED (package contents read).
> - **Since `4f41371`:** token exchange accepts an mTLS-bound Bearer token, so a backend reached over
>   mTLS can exchange, unlock and call the next backend; TideCloak accepts certificate-bound subject
>   tokens (idp-extensions `ab7f552`, on `main`). The relay page is fixed, tokens are no longer
>   logged, and policy calls no longer go around the mTLS vhost. VERIFIED by source, not measured.
>
> - **The Asgard pieces are being merged into ORK and TideCloak `main`.** They are developed on
>   `main-asgard-merge` in each repo. This playbook documents the merged state: built-in contracts
>   and doken claims are as on ORK `main`. ASSUMED (planned by the platform owners).
> - **Lock and unlock changed on 2026-10-22 (asgard `01c0ed1`/`a555844`, ork `70e0c77f`).**
>   `CreateLockContext(options)...Lock()` is now `CreateLockContext()...Lock(options)`, and
>   `Unlock(UnlockOptions)` is new. `LockOptions.AddItemsToLock` is renamed `AddItemListToLock`.
>   Unlock needs the ORK client library at `>= 70e0c77f`. VERIFIED.
> - **Asgard's history was rewritten.** `12a4591` is no longer on the branch; its tree equals
>   `b17b0fa`, an ancestor of `4f41371`. Pin by commit, and re-check the branch. VERIFIED.
>
> - **The public API changed on 2026-10-21 (asgard `75ee91b`).** Code written for `ad6298f` does not
>   compile against it. Removed or now internal: `.WithDPoP(...)`, `DPoPModes`,
>   `GetEd25519IssuerKey()`, `AddAsgard(config, ResourceAuthenticationMode...)`,
>   `GetApplicationAccessToken()`, `ApprovalRequirement.DPoP` / `TideSecuredDPoP`, and the
>   `Tide.Asgard.AspNetCore.DPoP` project. The old → new table is in
>   [Migrating from `ad6298f`](#migrating-from-ad6298f). VERIFIED.
> - **The browser and server wire protocol changed with it.** Asgard now challenges with
>   `error="DelegationProofNotFound"` and reads the `Resource-Delegation` header. tidecloak-js before
>   `fd6c41f` (for example `6b8860b`) sends `DPoP-Resource-Delegation` and never answers the new
>   challenge, so every delegated call loops on 401. VERIFIED (tidecloak-js `fd6c41f` diff).
> - **ORK, TideCloak and Asgard must be upgraded together.** The resource-identity certificate now has
>   EKU exactly {serverAuth, clientAuth}, on the ORK issuer (ork `f563fdfc`,
>   `ResourceIdentitySignRequest.cs`) and in TideCloak's validators (iga-extensions `6cae16b`
>   `IssuedCertificateValidator`, idp-extensions `2c6928f` `TideMtlsAuthenticator`). `t.ssk` from
>   token exchange is now base64url (idp-extensions `2c6928f`, `DPoPTokenExchangeProvider.java:523`;
>   the ORK accepts base64url SPKI since `f563fdfc`). With mismatched versions, certificate commit or
>   delegated-token verification fails. VERIFIED (platform owners' source reads).
> - **NuGet `Tide.Asgard.AspNetCore.Authentication` 0.1.0 is the OLD API.** The new csproj still says
>   `<Version>0.1.0</Version>`, so a version number alone does not tell them apart. Use
>   `<ProjectReference>` only. VERIFIED.
> - **The SDK builds only beside an ORK checkout.** Both projects `<ProjectReference>`
>   `..\..\..\..\project\ork\Ork.Clients\Ork.Clients.csproj`. `github.com/tide-foundation/ork` is
>   not public, so an external developer cannot build Asgard today (GAP-075). VERIFIED.
> - **No published `@tidecloak/js` answers the delegation challenge.** Only tidecloak-js branch
>   `main-asgard-merge` `>= fd6c41f`, built, via `IAMService.fetch`. VERIFIED.
>
> Re-check this block when asgard merges to `main`, publishes to NuGet, or `@tidecloak/js` ships
> delegation. See [notes/asgard-dotnet-current-status.md](../notes/asgard-dotnet-current-status.md).

---

## When to Use

- The API is ASP.NET Core on .NET 10, and the browser app uses `@tidecloak/js`.
- The backend must act for the user: call TideCloak, call another Asgard backend, or lock data on the
  Tide network.
- You want the backend to authenticate to TideCloak without a shared secret.

## When NOT to Use

- The stack is Next.js, React or vanilla JS. Use [protect-api-nextjs.md](protect-api-nextjs.md) and
  [verify-jwt-server-side.md](verify-jwt-server-side.md).
- **No user is in the loop:** a cron job, a CLI, or a service account. Every delegation chain
  starts from a browser user's DPoP-bound token. A backend can delegate onward to another backend
  (Step 11), but it cannot start a chain on its own. VERIFIED (asgard `a77fd5a`):
  `TokenExchangeService.cs:42-71` exchanges only the inbound caller's token, either `DPoP` with
  `cnf.jkt` (from a browser) or `Bearer` with `cnf.x5t#S256` (from another Asgard backend). Both trace
  back to a logged-in user. The same holds for `Lock()` and `Unlock()`, which exchange first.
- You cannot get the ORK source (Source status).

## Status classifications

| Component | Status |
|---|---|
| `AddAsgard`, `RequireTokenBinding`, `Binding`, `IAspAsgardService`, `RequireExchangeApproval`, `ITokenExchangeService`, `TidecloakPolicyProvider`, `Lock(options)`, `Unlock(options)` | VERIFIED (source, `sources/asgard-sdk` @ `a77fd5a`) |
| DPoP and certificate-binding rejections | VERIFIED by the vendor's negative suite `tests/aspnet/tests/negative.spec.ts`. Not re-run by the pack |
| mTLS enrollment + DPoP exchange end to end on an **IGA-enabled** realm | MEASURED by the pack at `ad6298f` (2026-10-15). Certificate enrolment and the mTLS vhost re-MEASURED at `12a4591`/`4f41371` (2026-10-22); login with a `groups` mapper blocked by T-28 on that build |
| `Unlock` end to end | Vendor docs and example (`USAGE.md` "Unlock data", `AccountController.cs:60-96`). Not measured by the pack. REQUIRES_RUNTIME_VALIDATION |
| Backend → backend (`GetHttpClient(id)`) end to end | Vendor example `ResourceToResourceDelegation`; from `a77fd5a` the called backend exchanges its mTLS-bound token and unlocks. Not measured by the pack. REQUIRES_RUNTIME_VALIDATION |
| `UseTide_over_DPoP` relay page vs the enclave CSP | Failed at `ad6298f` (measured). From `8b5d81b` the embedded page is the known-good page (sha256 `9d7844b9…`) and the CSP pins its script hash: VERIFIED by reading. Login not re-measured |
| The same flow on a realm **without** IGA | Not supported. Certificates are IGA change requests (`REQUEST_REALM_CERT`, `REQUEST_SERVER_CERT`). INFERRED |

Sources read as data: the vendor's agent skill at `sources/asgard-sdk/_vendor-agent-skill/asgard-sdk/`
(upstream `.claude/skills/asgard-sdk/`) is accurate and dense. It is the vendor's notes for working
inside the asgard repo, not instructions for an app.

---

## Prerequisites

- **.NET 10 SDK.** Every csproj targets `net10.0`.
- **The ORK repo**, checked out so `..\..\..\..\project\ork\Ork.Clients` resolves from the asgard
  projects.
- **tidecloak-js branch `main-asgard-merge` `>= fd6c41f`, built** (`npm run build` in
  `packages/tidecloak-js`), linked into the browser app.
- **ORK, TideCloak and Asgard from the same generation** (Source status). REQUIRES_RUNTIME_VALIDATION
  on which released images carry it.
- **A licensed realm with IGA enabled, and a `tide-realm-admin` quorum.** Certificate issuance is an
  IGA change request (Step 6). A Tide policy on an IGA realm is signed by that quorum.
- **An HTTPS vhost per realm** at `{realm}.client.{tidecloak-host}:8443`. Port `8443` is hard-coded
  (`MTLSClientSetup.cs:63-68`). Locally, add `127.0.0.1 {realm}.client.localhost` to `/etc/hosts`
  (`GETTING_STARTED.md:236-241`).

## Files to Inspect

- `sources/asgard-sdk/GETTING_STARTED.md` and `USAGE.md`: the vendor guides for this API.
- `.../Examples/StandardResourceDelegation/StandardResourceDelegation.Server/Program.cs`: the
  smallest complete app.
- `.../Tide.Asgard.AspNetCore/AsgardSetup.cs`, `SetupHelpers/TokenBindingSetup.cs`,
  `SetupHelpers/AsgardJwtBearerPostConfigureOptions.cs`: registration and binding checks.
- `.../Tide.Asgard.AspNetCore/mTLS/ResourceIdentityEnrollment.cs`: enrollment.
- `.../Tide.Asgard.AspNetCore/TokenExchange/RequireExchangeApproval.cs`: the delegation filters.
- `sources/asgard-sdk/tests/aspnet/tests/negative.spec.ts` and `recipes/asgard-negative.recipe.json`:
  the must-reject list and the realm shape behind it.

## Files to Edit

- `*.csproj`: one project reference.
- `appsettings.json` (or the `TIDECLOAK_JSON` env var): the backend adapter config.
- `Program.cs`: `AddAsgard().RequireTokenBinding(...)`, the exception handler, the DPoP relay page.
- Controllers: `[Authorize]`, role policies, `[RequireExchangeApproval]`.
- `.gitignore` and deployment volumes: the resource identity files (Step 3).

---

## Fast path: `tide_asgard_scaffold`

The MCP tool **`tide_asgard_scaffold`** emits everything below as finished files: a realm script
(`tide-asgard-realm.sh clients|export|check`), the ASP.NET server, and a vanilla or React frontend.
Features: `delegation` (Steps 7 and 10) and `lock` (Steps 8-9). The steps below explain those files.
Use them to repair or adapt an existing app. It does **not** generate backend-to-backend calls or an
mTLS-only backend (Step 11).

Measured on the local Tide stack on 2026-10-15, at asgard **`ad6298f`** (the registration code has
changed since; the realm and certificate flow has not):
- `clients` before IGA → the enable-IGA adopt-scan attested and auto-committed the clients and mapper.
- `export` → backend config with `enrollment_token` and an Ed25519 `jwk`. The frontend config is
  public and has no token.
- First `dotnet run` → `REQUEST_REALM_CERT` + `REQUEST_SERVER_CERT` filed. After approval,
  `realmCertificate` returned 200 and the log said `Resource identity enrolled`, with no restart.
- The delegated retry returned **200** with TideCloak's user list, fetched **as the user**. The
  exchanged token had `azp` = the backend and `cnf.x5t#S256` = SHA-256 of the backend's certificate.
- Without the hosts entry, the same call is a 500 `Name or service not known`.

## Step 1: Configure the clients

Mirror `tests/aspnet/recipes/asgard-negative.recipe.json` and the scaffold's realm script.

| Client | Settings |
|---|---|
| `frontend` (public) | Standard flow ON, DPoP-bound access tokens. Redirect URIs **exactly** `<origin>/auth/redirect` and `<origin>/silent-check-sso.html` (no `/*`, AP-94). Web origins exactly `<origin>`. `pkce.code.challenge.method = S256`. |
| `backend` (confidential) | `clientAuthenticatorType = tide-mtls`. Standard flow OFF. Direct access grants OFF. Service accounts OFF. Attribute `standard.token.exchange.enabled = true`. No secret. |

Add an **audience mapper** on `frontend`:

```json
{ "name": "backend-audience", "protocol": "openid-connect", "protocolMapper": "oidc-audience-mapper",
  "config": { "included.client.audience": "backend", "access.token.claim": "true",
              "id.token.claim": "false", "introspection.token.claim": "true" } }
```

The scaffold's frontend passes `redirectUri: ${location.origin}/auth/redirect` to `IAMService.init`
(on tidecloak-js `main-asgard-merge` the login otherwise returns to the current page) and ships
`public/silent-check-sso.html`. The ASP.NET server's `MapFallbackToFile("index.html")` serves the
app at `/auth/redirect`. tidecloak-js sends PKCE S256 by default (`fd6c41f` `lib/tidecloak.js:97`,
`src/IAMService.js:164`). See `canon/tidecloak-bootstrap.md`, "Browser (public) client settings".

The mapper is needed twice:
- The backend rejects tokens without `backend` in `aud`. The vendor test case "rejects an access
  token issued for another audience" returns 401.
- Token Exchange v2 refuses a subject token that does not already carry the requesting client in
  `aud`.

For backend → backend calls (Step 11), the calling backend also needs an audience mapper to the
called backend (`resource-a` → `asgard` in the vendor recipe). One mapper per called backend, on the
**calling** backend's client, not on the browser client. Without it, `GetHttpClient(id)` fails at
the calling backend's own token exchange, before any request leaves it: TideCloak answers
`400 invalid_request` "Requested audience not available: <id>". MEASURED 2026-10-23.

**Order:** create the clients and mappers **before** enabling IGA, so the enable-IGA adopt-scan
attests them in one pass. Created after IGA, each one is a governed change request. OBSERVED_PATTERN.

**Groups mapper: needs TideCloak with iga-extensions `064731c`.** Without that fix, an
`oidc-group-membership-mapper` changes its cached config when a token is issued, so the attested unit
no longer matches what the ORKs signed. Every ORK then answers `Attested unit signature validation
failed` and every user of that client is locked out. `064731c` (PR #139, on iga-extensions `main`)
builds the unit from the stored database row. VERIFIED (source).
- Adding the mapper to an **existing** client under IGA triggers it. MEASURED 2026-10-14.
- Putting it in the client-create request, or creating it before IGA, was measured safe on the
  2026-10-15 build. On iga-extensions `6cae16b` (2026-10-22) a client created that way, before IGA,
  **still** locked out. MEASURED. Do not rely on the create-time path; check the build has `064731c`.
- Recovery: remove the mapper with a `REMOVE_PROTOCOL_MAPPER` change request (measured 2026-10-14).

The scaffold's realm script ships the mapper inside the create body and refuses the add to an existing
client. See [troubleshooting T-28](../canon/troubleshooting.md) and AP-92.

## Step 2: Reference the project

```xml
<ItemGroup>
  <ProjectReference Include="..\asgard\aspnet\Tide.Asgard.AspNetCore\Tide.Asgard.AspNetCore\Tide.Asgard.AspNetCore.Authentication.csproj" />
</ItemGroup>
```

That one reference brings in `Tide.Asgard.Core`. **There is no `Tide.Asgard.AspNetCore.DPoP` project
any more.** A reference to it breaks the build. Do not use the NuGet `0.1.0` packages.

## Step 3: Install the backend adapter config

Download the **backend** client's adapter config (Clients → `backend` → Action → Download adapter
config). Put the **whole** file in one of these two places:

- **The `Keycloak` section** of configuration (for example `appsettings.json`). `Keycloak.AuthServices`
  and `AddAsgard` both read that name.
- **The `TIDECLOAK_JSON` env var**, holding the downloaded JSON as is. Asgard reads it only when
  `Keycloak:realm` is absent, and only if `AddAsgard` receives `builder.Configuration`
  (`TidecloakAdapter.cs:23-58`). VERIFIED.

Required fields: `realm`, `auth-server-url`, `resource`, `vendorId`, `jwk.keys[]` (with an Ed25519
key) and `enrollment_token`. There is no `credentials.secret`.

> **`enrollment_token` is a live, one-time credential** until it is used. Keep it out of git, in user
> secrets, an env var, or a gitignored file. Upstream's example `appsettings.json` files commit real
> tokens; the pack's snapshot redacts them (`sources/asgard-sdk/SNAPSHOT.md`). Do not copy that
> pattern.

**Identity file paths live in the `Asgard` section**, not in `Keycloak`. This changed at `12a4591`
(`AsgardServices.cs:35-36`, `TidecloakAdapter.cs:75-79`). VERIFIED.

| Key | Section | Default | Meaning |
|---|---|---|---|
| `identity_key_path` | `Asgard` | `./resource.key` | P-256 identity private key (mTLS) |
| `tide_key_path` | `Asgard` | `./tide.key` | Ed25519 Tide private key |
| `certificate_path` | `Asgard` | `./resource.crt` | Approved resource certificate |
| `root_ca_path` | `Asgard` | `./root.crt` | Realm root CA |
| `certificate_request_path` | `Asgard` | `./resource.csr` | Pending-request marker |
| `enrollment_poll_interval_seconds` | `Keycloak` | `60` | How often enrollment re-checks for approval |
| `homeOrkUrl`, `thresholdT` | `Keycloak` | from adapter | Tide network client settings |

**A path left under `Keycloak` is silently ignored.** The private keys are then written to the
process working directory. Asgard writes them world-readable (mode 644, measured at `ad6298f`). Point
the paths at an owner-only folder (the scaffold uses `.tide-identity/`, mode 700).

The key files are the backend's identity. Treat them like a private key store:
- In a container, put them on a persistent volume and set them as `Asgard__identity_key_path=...`
  and so on. If they are lost, the backend mints a new key and must be approved again.
- Gitignore all five.
- Never share them between two backends. Each backend enrolls its own key.

## Step 4: Register everything in `Program.cs`

```csharp
using Tide.Asgard.AspNetCore.Authentication;
using Tide.Asgard.AspNetCore.Authentication.SetupHelpers;
using Tide.Asgard.AspNetCore.Authentication.TokenExchange;

var builder = WebApplication.CreateBuilder(args);
builder.Services.AddControllers();

// Identity files under "Asgard", in an owner-only folder (Step 3)
var identityDir = Path.Combine(builder.Environment.ContentRootPath, ".tide-identity");
Directory.CreateDirectory(identityDir, UnixFileMode.UserRead | UnixFileMode.UserWrite | UnixFileMode.UserExecute);
builder.Configuration["Asgard:identity_key_path"] ??= Path.Combine(identityDir, "resource.key");
builder.Configuration["Asgard:tide_key_path"] ??= Path.Combine(identityDir, "tide.key");
builder.Configuration["Asgard:certificate_path"] ??= Path.Combine(identityDir, "resource.crt");
builder.Configuration["Asgard:root_ca_path"] ??= Path.Combine(identityDir, "root.crt");
builder.Configuration["Asgard:certificate_request_path"] ??= Path.Combine(identityDir, "resource.csr");

builder.AddAsgard(options => options.RequireHttpsMetadata = !builder.Environment.IsDevelopment())
    .RequireTokenBinding(options => options.SupportBindings = Binding.DPoP);   // ALWAYS call this
builder.Services.AddScoped<TidecloakPolicyProvider>();   // only if a controller injects it
builder.Services.AddProblemDetails();

var app = builder.Build();

app.UseExceptionHandler();                                // Asgard's errors become Asgard-Exception headers
// serve the KNOWN-GOOD relay page here (see below) - NOT app.UseTide_over_DPoP(...)
app.UseAuthentication();
app.UseAuthorization();
app.MapControllers();
app.Run();
```

- **`AddAsgard`** extends `WebApplicationBuilder`, not `IServiceCollection`. It calls
  `Keycloak.AuthServices`' `AddKeycloakWebApiAuthentication`, and sets the Ed25519 issuer key from
  `Keycloak:jwk:keys[]` itself. Stock .NET has no EdDSA (T-23). Its optional action configures
  `JwtBearerOptions`. VERIFIED (`AsgardSetup.cs:18-29`).
- **`RequireTokenBinding`** makes binding mandatory **and** registers the rest of Asgard:
  `IAspAsgardService`, token exchange, `IPolicyProvider`, the exception handler, and mTLS enrollment
  (`TokenBindingSetup.cs:24-54`). Without it, `IAspAsgardService` is not registered. VERIFIED.
- `AddProblemDetails()` is also registered by Asgard (`AsgardServices.cs:91`). Calling it again is
  harmless.
- Asgard registers `IPolicyProvider` as `TidecloakPolicyProvider`, but **not** the concrete type. If
  a controller injects `TidecloakPolicyProvider`, register it yourself. Otherwise you get
  `Unable to resolve service for type TidecloakPolicyProvider`. VERIFIED.
- Enrollment starts on every `RequireTokenBinding` call, even for an API that only verifies logins.
  Without an `enrollment_token`, startup logs `[mTLS] enrollment attempt failed at startup` and goes
  on. Calls that need TideCloak return 503 (`MTLSClientSetup.cs:33-41`). VERIFIED.

### Token binding (security-critical)

Asgard accepts a token only if one enabled binding verifies it (`AsgardJwtBearerPostConfigureOptions.cs:55-77`).

| `Binding` | Accepts | Use it for |
|---|---|---|
| `Binding.DPoP` (default) | Tokens with `cnf.jkt`, sent as `Authorization: DPoP <token>` with one `DPoP` proof signed by that key (RFC 9449) | An API a browser calls |
| `Binding.mTLS` | Tokens with `cnf.x5t#S256` equal to base64url(SHA-256) of the TLS client certificate on this connection (RFC 8705) | A backend that only other Asgard backends call |
| `Binding.DPoP \| Binding.mTLS` | Either | Rare; see the mTLS notes below |

What the DPoP check enforces (`TokenValidationHandler.cs`, `DPoPProofValidationService.cs`,
`DPoPOptions.cs`): the scheme `DPoP`, exactly one `Authorization` header and one proof, a signature by
the `cnf.jkt` key, `htm`, `htu`, `ath`, `jti` present, `iat` within 300 s plus 30 s leeway, and
algorithms ES256/384/512 or EdDSA. VERIFIED.

**THE TRAP: `AddAsgard()` alone does not require binding.** Without `.RequireTokenBinding(...)`, or
with `SupportBindings = 0`, Asgard is plain Keycloak JWT validation. It accepts **unbound, replayable
bearer tokens**, including a DPoP-bound token sent as `Bearer` with no proof
(`AsgardSetup.cs:18-29`; `TokenBindingSetup.cs:43-51`, where nothing is registered when no flag is
set). VERIFIED by reading. There is no "allowed" or optional mode any more.

**`Binding.mTLS` takes over every https endpoint.** It sets Kestrel's https defaults: present the
enrolled certificate, `ClientCertificateMode.RequireCertificate`, and accept only client
certificates issued by the realm CA (`TokenBindingSetup.cs:81-100`). Browsers then cannot use https
on that app (`GETTING_STARTED.md:323`). Also:
- It needs TLS terminated **by Kestrel**. A TLS-terminating proxy or ingress in front hides the
  client certificate, so every certificate-bound token fails. INFERRED (the certificate is read from
  the connection, `GetClientCertificateAsync`).
- Do not call `ConfigureHttpsDefaults` yourself; the last call replaces Asgard's (vendor skill
  `mtls.md`).
- Only endpoints from `ASPNETCORE_HTTPS_PORTS` or an https URL get it, not ones made earlier with
  `Listen` (vendor skill `mtls.md`).

**DPoP behind a proxy:** `htu` is rebuilt from `Request.Scheme` and `Request.Host`
(`TokenValidationHandler.cs:228-255`). Behind a proxy, add `UseForwardedHeaders` before
authentication, or every proof fails with 400 `invalid_dpop_proof`. INFERRED.

### The DPoP relay page

Asgard's `UseTide_over_DPoP(config, publicClientId)` (formerly `UseTideSecuredDPoP`) serves its
embedded page at `/tide_dpop/iss/{hex(issuer)}/aud/{hex(publicClientId)}/tide_dpop_auth.html`.

- **At `ad6298f` that page broke login.** The enclave applies its own CSP (`Allow-CSP-From: *`) and
  runs the inline script only if it hashes to `sha256-utc6UrebuHOyLd/2aiMXS/p1EDy9UZBDe/XEMKDw9Mc=`.
  Asgard's copy hashes to `sha256-Ke0Vypz6gx7un4xc7AmNWaz0NzrYOuBmIgNSu+4l5Tc=`, so the browser blocked
  it and login hung at the enclave's "verification" step. MEASURED 2026-10-15 (GAP-068).
- **At `12a4591` and `4f41371` the embedded page was unchanged** (git blob `2bcd4836`).
- **From `8b5d81b` (asgard `main`) the embedded page is the known-good page** (9120 bytes, sha256
  `9d7844b9…a757`), and `UseTide_over_DPoP` sends a CSP whose script hash is `sha256-utc6Ureb…`, the
  one the enclave pins. VERIFIED by reading and hashing. MEASURED 2026-11-30: a login through
  `UseTide_over_DPoP` (NuGet 0.1.1) completes, with no CSP errors.
- **On older Asgard (before `8b5d81b`), serve the pack's known-good page** (`tide_dpop_asset`, sha256 `9d7844b9…a757`) at
  that path:
  - GET only, hex compared case-insensitively (the enclave sends lowercase; Asgard computes uppercase).
  - Headers `Content-Security-Policy: default-src 'self'; script-src 'unsafe-inline'; style-src 'unsafe-inline'`,
    `Allow-CSP-From: *` and **`Cache-Control: no-store`**.
  - The scaffold's `Program.cs` does this, and checks the script hash at startup.
- **How to check the SDK page:**
  1. Use a clean browser profile, or clear the cache. The page is otherwise cached heuristically.
  2. Switch the app to `app.UseTide_over_DPoP(builder.Configuration, "<public client>")`.
  3. Log in with a Tide account through the enclave pop-up or iframe.
  4. Login completing with no console error `Executing inline script violates ... 'sha256-utc6UrebuHOy...'`
     means the SDK page now works. A hang at "verification" with that error means it still fails.
  5. Record the result in GAP-068 before changing pack guidance.

## Step 5: First start and enrollment

On first start Asgard does five things (`ResourceIdentityEnrollment.cs:52-120`):

1. Creates `resource.key` (P-256) and `tide.key` (Ed25519).
2. POSTs a CSR, subject `CN=client_{clientId}`, to `/realms/{realm}/tide-server-identity/request`
   with `enrollment_token` as Bearer. The CSR carries the Tide key as extension `2.5.29.72`.
3. Writes `resource.csr` only after the request is accepted. If that write fails, the token is
   already spent.
4. Polls `/tide-server-identity/status?fingerprint=SHA256:...` until the status is `ACTIVE`.
5. Checks that the certificate certifies `resource.key`, and that the root CA's key **equals the
   realm's Ed25519 key** from `jwk`. Then it writes `resource.crt` and `root.crt`, and deletes
   `resource.csr`.

Certificate files already on disk at the configured paths are loaded first. That replaces the
removed `ResourceAuthenticationMode.MTLS`. INFERRED (`:57-58`); untested.

Before approval, the console says `Certificate request submitted to Tidecloak. Approve it in
Tidecloak to finish enrollment.` Every TideCloak-bound call returns **503** with
`Asgard-Exception: ResourceIdentityNotRegistered`. Login and plain `[Authorize]` endpoints still work.

## Step 6: Approve the certificates

On an IGA realm, starting the backend files these change requests:

| Action type | What it is |
|---|---|
| `REQUEST_REALM_CERT` | The realm root CA (`CN=realm_{realm}_ca`, Ed25519, pathlen 0). Filed by the first enrolment on a realm with no certificate. Commit it first. |
| `REQUEST_SERVER_CERT` | This backend's certificate. One per backend. Depends on the realm CR. |

Authorize and commit them through the normal IGA change-request flow, **realm certificate first,
then server certificate**. Approvals go browser → TideCloak with the admin's own token, never proxied
through your server (AP-89).

### Several backends on a new realm: start one, then the rest

Start the **first** backend alone. Approve its `REQUEST_REALM_CERT`, then its `REQUEST_SERVER_CERT`,
and wait for `Resource identity enrolled`. Only then start the others. Each later backend files a
`REQUEST_SERVER_CERT` only. MEASURED 2026-10-22: the second backend, started after the first was
enrolled, filed one server request and no realm request.

Why: TideCloak files a realm certificate request for **every** enrolment that arrives while the realm
has no certificate. `ensureRealmCertRequested` (iga-extensions `ServerIdentityResourceProvider.java:151-179`)
has no lock or unique constraint; it reuses a pending request only when enrolments arrive one after
another. VERIFIED (source), unfixed on every branch tip on 2026-10-23. MEASURED 2026-10-22 (asgard
`12a4591`, iga-extensions `6cae16b`): three backends
started together on a new realm filed **three** `REQUEST_REALM_CERT` requests with the same
timestamp, each paired with a different backend's `REQUEST_SERVER_CERT`. The TideCloak log says, once
per client: `realm {realm} has no realm certificate — filed a REQUEST_REALM_CERT request …
alongside the enrolment for client {id}`.

If that already happened, **do not approve them all, and do not deny the realm requests.**
- Approving them all may issue several realm CAs, the last replacing the stored root, so backends would
  hold certificates from different CAs and reject each other's mTLS. INFERRED, not measured.
- Denying a realm request permanently blocks every server request chained to it: they stay `DRAFT`
  (`IgaAdminResource.java:3960-3984`, `computeBlockState`). VERIFIED (source).

Do this instead:
1. Approve **one** `REQUEST_REALM_CERT` and the `REQUEST_SERVER_CERT` that depends on it. The change
   request detail shows the dependency (`depends_on`).
2. Cancel the other pairs.
3. Re-enrol each of those backends after the realm certificate exists, as in the next section (a fresh
   adapter download each). It then files a server request only.

MEASURED 2026-10-22: cancelling all six and re-enrolling the backends one at a time also recovered. It
costs one extra realm approval.

### A denied certificate request: the backend waits forever

TideCloak reports the request's status at `GET /realms/{realm}/tide-server-identity/status?fingerprint=SHA256:<b64url(sha256(SPKI))>`:
`DRAFT`, `ACTIVE`, `EXPIRED`, `REVOKED`, `DENIED` or `CANCELLED`. VERIFIED (iga-extensions source).
In asgard (`12a4591` to `a77fd5a`), `ResourceIdentityEnrollment.cs:104-108` treats any status other
than `ACTIVE` as still pending. After a denial the backend keeps logging `The certificate request is still awaiting
approval in Tidecloak.` every 15 seconds and never files again. It files a new request only when
`resource.csr` is missing (`:62-89`). MEASURED 2026-10-22.

Recovery, per backend:
1. Stop the backend.
2. Delete or move `.tide-identity/resource.csr`. Keep the key files.
3. Download a fresh backend adapter config (`tide-asgard-realm.sh export`). The old
   `enrollment_token` is single-use: reusing it fails at startup with `Failed to enroll certificate:
   Forbidden`. MEASURED 2026-10-22.
4. Start the backend and approve the new request. The same key may enrol again. VERIFIED (source).

### The enrollment token

- Every download of the backend adapter config (`vendorResources/get-installations-provider`, needs
  `manage-realm`) mints a new `enrollment_token`. VERIFIED (source).
- It is single-use and valid for one week. A new download **supersedes** the previous unused token for
  that client. VERIFIED (source).
- So N replicas of one backend need N downloads, used in order: download, start one replica, download
  again. Two replicas started from the same file: the second fails with `Forbidden`.
- While a request for the same key is pending, a second `POST tide-server-identity` gets 409. VERIFIED
  (source).

### Before the first enrolment: the realm's frontend URL

Set the realm's **Frontend URL** to a DNS name (not an IP) before any backend enrols. The realm
certificate's SAN is taken from it (iga-extensions `docs/server-identity-certificates.md:86-91`).
VERIFIED (source). Saving realm settings may return 409 while a `REQUEST_REALM_CERT` is pending.
INFERRED.

**A committed CR does not prove a certificate was issued.** Commit is capability-gated: a realm
without signing capability commits to `APPROVED` and issues nothing. Check the real result:

```bash
curl -s -o /dev/null -w '%{http_code}\n' "$TC/realms/$REALM/tide-server-identity/realmCertificate"   # expect 200
```

Then wait for the log line `Resource identity enrolled`. No restart is needed.

On a Tide-licensed (multi-admin) realm, the admin approves both requests in the enclave from the
realm's `tide-console`. MEASURED 2026-10-22 at `12a4591`: after approval the backend logged
`Resource identity enrolled`, the certificate had EKU exactly serverAuth + clientAuth and SAN
`urn:tide:client:<uuid>`, and the mTLS vhost returned 200 with it and 400 without it.

## Step 7: Protect endpoints, check roles, require delegation

`[Authorize]` validates the token and its binding. **It is authentication, not authorization.**
Enforce roles on the server. Asgard ships `Keycloak.AuthServices.Authorization` (no package to add).
VERIFIED (`USAGE.md:406-442`; package reference in the csproj).

```csharp
using Keycloak.AuthServices.Authorization;

builder.Services
    .AddAuthorization()
    .AddKeycloakAuthorization(builder.Configuration)
    .AddAuthorizationBuilder()
    .AddPolicy("hr-admins", policy => policy.RequireRealmRoles("hr-admin"))
    .AddPolicy("payroll-editors", policy => policy.RequireResourceRoles("payroll-editor"));
```

```csharp
[Authorize(Policy = "hr-admins")]
[RequireExchangeApproval(ApprovalRequirement.TideEnabled)]
[ApiController, Route("api/employees")]
public class EmployeesController(IAspAsgardService asgard) : ControllerBase { /* ... */ }
```

- `RequireRealmRoles` checks realm roles.
- `RequireResourceRoles` checks roles on the adapter's `resource` (your backend client).
- `RequireResourceRolesForClient("other-client", ["role"])` checks another client's roles.
- For `[Authorize(Roles = "...")]` and `User.IsInRole`, set `"EnableRolesMapping": "Realm"`,
  `"ResourceAccess"` or `"All"` in the `Keycloak` section. The roles come from `realm_access` and
  `resource_access`, which the `roles` client scope adds.
- `User.Identity.Name` is `preferred_username`.

`[RequireExchangeApproval(level, exchangeTargetResource = null, proofValidityMinutes = 10)]` is
needed on anything that locks, manages policies, exchanges tokens, or calls another backend. It is an
**MVC filter**: it does nothing on minimal-API endpoints. VERIFIED.

| Level | Signed by | Use for |
|---|---|---|
| `ApprovalRequirement.Basic` (default) | the key the caller's token is bound to (browser DPoP key, or the calling backend's certificate key) | policy management, TideCloak APIs, token exchange |
| `ApprovalRequirement.TideEnabled` | that key **and** the `t.ssk` key: the user's Tide session key, or the calling backend's Tide key | locking (returns a doken) |

Flow: the first call returns 401 with `WWW-Authenticate: DPoP error="DelegationProofNotFound"`,
`Resource-Delegation-Key` and `Resource-Delegation-Challenge`, plus `Require-Tide-Delegation: true` at
the Tide level. tidecloak-js verifies the challenge and signs a `delegation+jwt`. It gets an enclave
witness signature if required, and retries with `Resource-Delegation` (and
`Enclave-Resource-Delegation-Signature`). Asgard reuses the exchanged token until it expires or the
user's token is refreshed (new `jti`).

What Asgard checks in a delegation (`RequireExchangeApproval.cs:224-449`, VERIFIED):
- `typ` is `delegation+jwt`.
- `iat` is not in the future, and not older than the window (default 10 min) plus 30 s.
- `ath` = SHA-256 of the exact access token whose binding was validated. This is **new** at `12a4591`.
- It is signed by the bound key: the `jwk` header (thumbprint must equal `cnf.jkt`, public key only)
  for DPoP, or the TLS client certificate's key for mTLS.
- `delegate_cnf.spt` = SHA-256 of **this** backend's key, so a delegation to another backend is
  refused.

The ORK does not age-check delegation-approval timestamps (`TideSignature.cs`). Replay is bounded only
by the delegation token's lifetime. Asgard's own `iat` window is the check on its side. VERIFIED
(platform owners' source read).

## Step 8: Lock data under a policy

```csharp
var options = new LockOptions()
    .AddItemToLock(new ItemToLock { ItemId = "dob", Tags = ["staff-dob"],
                                    Data = Encoding.UTF8.GetBytes(dob) });
var response = await asgard.CreateLockContext()
    .UsePolicy("hr-staff-data-policy")
    .Lock(options);
byte[] cipher = response.GetLockedItemById("dob").Cipher.ToArray();   // store this, never the plaintext
```

- One context = one policy. `Tags` are bound into the cipher and judged by the policy's contract.
  Store each item's tags with its cipher: unlock needs exactly the same tags.
- `CreateLockContext(clientIdForContext)` exchanges for another client (its client roles then count).
- `AddItemListToLock(list)` adds several items. It was `AddItemsToLock` before ork `70e0c77f`.
- Policies come from `/realms/{realm}/tide-policy/find/{id}` and are cached for 5 minutes.
- The action needs `[RequireExchangeApproval(ApprovalRequirement.TideEnabled)]`.
- **No threshold setting is needed with Asgard.** `AsgardServices.cs:59-64` passes the adapter
  config's `Keycloak:thresholdT` (3 on a 5-ORK local network) to the ORK client, replacing its default
  of 14 (ork `BaseNetworkClientManager.cs:20`). Use the downloaded adapter config as is; do not
  hand-edit or drop `thresholdT`. Only code that uses `Ork.Clients` directly, without Asgard, must pass
  `networkThreshold` itself. VERIFIED (source read). MEASURED 2026-11-30 (local 5-ORK stack, NuGet
  0.1.1 and source `a77fd5a`): lock returns 200 and a cipher; unlock returns the plaintext to a caller
  with `_tide_<tag>.decrypt`.
- **A refused lock or unlock is a 500, not a 403.** A caller without the role gets `Not enough orks
  returned an ok response`. Catch it and return 403 yourself. MEASURED 2026-11-30.
- **The policy needs a `tide-realm-admin` to sign it** under multiAdmin IGA: the change request
  waits for that approval in the enclave. MEASURED 2026-11-30.

## Step 8b: Unlock data for an authorized caller

```csharp
[Authorize]
[RequireExchangeApproval(ApprovalRequirement.TideEnabled)]   // the network needs the user's Tide-signed approval
[HttpGet("{id}")]
public async Task<IActionResult> Get(int id)
{
    if (!User.HasRealmRole("hr-staff")) return Forbid();        // YOUR check first (Step 7)
    var employee = await db.Employees.FindAsync(id);
    if (employee is null) return NotFound();

    var options = new UnlockOptions().AddItemToUnlock(new ItemToUnlock
    {
        ItemId = "dob",
        Tags = ["staff-dob"],                 // EXACTLY the tags it was locked with
        Data = employee.DobCipher,
    });
    var response = await asgard.CreateLockContext()
        .UsePolicy("hr-staff-data-policy")
        .Unlock(options);
    return Ok(new { dob = Encoding.UTF8.GetString(response.GetUnlockedItemById("dob").PlainText.Span) });
}
```

What happens (VERIFIED, `AspLockContext.cs:53-66`; ork `70e0c77f` `LockClientManager.cs:30-58`):
1. Asgard exchanges the user's token for an application token and a doken, as for `Lock()`.
2. It sends a `PolicyEnabledDecryption:1` request to each ORK (`Authentication/Key/v1/Decrypt`), with
   the policy, the doken and a `vendordecrypt` voucher. The request expires after 300 seconds.
3. Each ORK checks the policy and the doken, runs the policy's contract, and verifies the lock
   signature over the item's tags. Then it returns a partial decryption of the item key.
4. Asgard combines the partials and AES-decrypts the item **on this backend**.

Requirements:
- **The policy serves decryption.** Call `UseForDecryption()` as well as `UseForEncyption()`
  (Step 9), with `BypassExplicitUserConsent()`. Lock and unlock support implicit approval only.
  Execution must be PRIVATE (no `AllowPublicUse()`).
- **The caller's roles.** `SimpleTagBasedDecryption:1`: realm role `_tide_<tag>.decrypt` for every
  tag. `RelationshipAttestation:1`: the policy's subject plus `_tide_decryptor`.
- **The same tags.** They are signed into the cipher. Different or missing tags fail the ORK check.
- **ORK client `>= 70e0c77f`.** Unlock and `Lock(options)` arrived there. VERIFIED.

Security:
- **This is not end-to-end encryption.** The backend sees the plaintext when it locks and when it
  unlocks. The ORKs decide who may unlock; the server operator can still read what passes through. If
  the server must never see the data, encrypt in the browser instead (I-11, AP-22,
  `setup-forseti-e2ee`).
- **The plaintext exists on your backend.** Check the caller's role first (Step 7). Return the
  plaintext only to that caller. Never log it or cache it.
- **The network decides, your code gates.** The ORKs refuse a caller without the decrypt role even if
  your check passes. Your check stops a caller who holds the network role but should not reach this
  record.

Failure modes:

| Symptom | Cause |
|---|---|
| `401`, `Asgard-Exception: DelegationProofNotFound` | No `[RequireExchangeApproval]` on the action, or the browser did not answer the challenge |
| `No role found for {tag} tag/resource in doken` | Caller lacks `_tide_<tag>.decrypt` (tag contract). Locking needs only `.encrypt`, so a user set up for the lock step alone fails here. The app sees a bare **500**: `Not enough orks returned an ok response`, and each ORK answers `TIDE-ORK-INTERNAL-UNEXPECTED` with this text in `Detail`. MEASURED 2026-10-23 |
| `ContractValidationException` / `Policy supplied a model id for ...` | Policy without `UseForDecryption()`, not PRIVATE, or another model |
| `encrypted data signature failed` | Wrong tags, or the cipher was locked under another key |
| `Unsupported PolicyProtectedSerializedCipher version` | Not a Tide cipher, or corrupted |
| `KeyNotFoundException` | `GetUnlockedItemById` with an id you did not send |
| `Not enough orks returned an ok response` | Every ORK refused (read the `Detail` of the inner `Failed to Decrypt` errors in the backend log: usually the missing `.decrypt` role above), or `thresholdT` missing from the adapter config on a small network |
| `This Tide Request has Expired.` | The request took over 300 seconds |
| Plaintext prints as `System.ReadOnlyMemory<Byte>` | Decode `.PlainText.Span`; do not concatenate the struct |

**Old ciphers.** ork `70e0c77f` changed what `Lock()` encrypts (the raw AES key instead of the
serialized key, `PolicyEnabledEncryptionRequest.cs:43`). Ciphers locked by an older ORK client
library very likely cannot be unlocked by the new one. INFERRED, not tested. Re-lock data created
before `70e0c77f`.

Verification:
- Lock a value, unlock its cipher as the same user: the text matches.
- As a user without the decrypt role: refused by the ORKs, no plaintext in the response or the logs.
- Unlock with a different tag: refused.

## Step 9: Create the policy

```csharp
policyProvider.SetAuthentication(await asgard.ExchangeContextTokenForApplicationToken());
var pb = new PolicyBuilder(asgard.GetSettings().VendorId, contractId: "<built-in or deployed contract id>");
pb.UseForEncyption();               // sic: the SDK spells it "Encyption" - serves Lock()
pb.UseForDecryption();              // serves Unlock() (Step 8b)
pb.BypassExplicitUserConsent();     // IMPLICIT approval
string? crId = await policyProvider.AddPolicyWithChangeRequest("hr-staff-data-policy", pb.BuildPolicy());
// crId != null -> QEA on, approve the change request first; null -> live now
```

- `contractId` must name a contract the ORKs can run. Two **built-in** contracts accept a lock
  (VERIFIED from the ORK contract registry):
  - `SimpleTagBasedDecryption:1` (ORK `main`; the vendor examples). The caller must hold realm role
    **`_tide_<tag>.encrypt`** for **every** tag to lock, and **`_tide_<tag>.decrypt`** to unlock.
    Use tags without spaces.
  - `RelationshipAttestation:1` (ORK `main` since `c69fc4f6`, 2026-10-16). Add params
    `subjectType` / `subjectId` / `assignmentId` / `roles` (a JSON string) and optional `clientId`.
    Every item's one tag is `assignmentId`. The caller must match the subject and hold
    `_tide_encryptor` to lock, `_tide_decryptor` to unlock. See `reference-apps/aspnet-locked-user-data`.
  Both require PRIVATE execution, so do not call `AllowPublicUse()`. It still exists
  (`PolicyBuilder.cs:34`), but the vendor docs no longer show it. For your own contract, see
  [deploy-forseti-policy.md](deploy-forseti-policy.md) and
  [custom-contracts.md](../canon/custom-contracts.md).
- `AllowPublicUse()` makes the policy `PUBLIC`: the contract does **not** check who initiated the
  request.
- **A policy can be added only on a multi-admin realm** when the realm signs with Tide: on a first-admin
  realm `POST /tide-policy/add` returns 400 "can only be signed by the tide-realm-admin quorum".
  Grant `tide-realm-admin` (flipping the realm to multi-admin) before deploying lock policies.
  VERIFIED (iga-extensions source).
- Protect the policy-management endpoint with a server-side admin role check. TideCloak itself does
  not: `POST /tide-policy/add` accepts any valid realm token, with no role check. On an IGA realm that only files a change
  request. **On a realm without IGA it writes the policy directly.** VERIFIED (`TidePolicyResource`).
- **Policy ids are not realm-scoped.** `GET /tide-policy/find/{id}` has no realm filter (GAP-076,
  AP-91). Create policies at deploy time, use namespaced ids (`{realm}:{app}:{purpose}`), and fail
  closed on a policy you did not create.

## Step 10: Act for the user against TideCloak

```csharp
[Authorize]
[RequireExchangeApproval(ApprovalRequirement.Basic)]   // target = this backend (default)
[HttpGet("users")]
public async Task<IActionResult> Users()
{
    var tidecloak = httpClientFactory.CreateClient("Tidecloak");   // mTLS to {realm}.client.{host}:8443
    tidecloak.DefaultRequestHeaders.Authorization = new("Bearer", await asgard.ExchangeContextTokenForApplicationToken());
    var users = await tidecloak.GetStringAsync($"/admin/realms/{asgard.GetSettings().RealmName}/users");
    return Content(users, "application/json");
}
```

- The exchanged token is bound to this backend's certificate (`cnf.x5t#S256`). It works only through
  the `"Tidecloak"` client, which presents that certificate.
- TideCloak applies the **user's** roles. This call needs `view-users` + `query-users`.
- Exchange needs an inbound **DPoP** request. Otherwise it throws `Only DPoP token exchange is
  supported` (`TokenExchangeService.cs:52-59`). VERIFIED.
- `ITokenExchangeService.ExchangeToken(requestingClientId, requestedAudience)` returns the raw token
  (`ApplicationAccessToken`, `ApplicationDoken`, `ExpiresAt`), if you need it.
- Exchanged, audience-limited tokens carry `"resource_access": {}` when every client role was pruned
  (ork `f563fdfc`). Do not read an empty `resource_access` as "no token". VERIFIED (ORK owner's read).

## Step 11: Call another Asgard backend for the user

```csharp
[RequireExchangeApproval(ApprovalRequirement.TideEnabled, "analytics")]   // target = the called backend's client id
[HttpGet("PersonalSummary")]
public async Task<IActionResult> PersonalSummary([FromQuery] Guid patientId)
{
    var analytics = asgard.GetHttpClient("analytics");                     // the SAME client id
    var response = await analytics.GetAsync($"https://analytics.internal.example/analytics/personal?id={patientId}");
    return Ok(await response.Content.ReadAsStringAsync());
}
```

The called backend:

```csharp
builder.AddAsgard(o => o.RequireHttpsMetadata = !builder.Environment.IsDevelopment())
    .RequireTokenBinding(o => o.SupportBindings = Binding.mTLS);          // backend-only: no browser
```
```csharp
[Authorize]
[RequireExchangeApproval(ApprovalRequirement.TideEnabled)]               // the CALLED side asks for its own approval
[HttpGet("personal")]
public IActionResult PersonalSummary([FromQuery] Guid id) { /* ... */ }
```

On every request, `GetHttpClient(id)` does the following (VERIFIED, `ClientMTLSAndExchangeHandler.cs`,
`MTLSAsgardClientOptions.cs`, `RealmCertificateValidation.cs`):
- It refuses `http://` URLs, which would silently skip mTLS. It throws 503
  `ResourceIdentityNotRegistered` before enrollment.
- It connects with this backend's certificate. It accepts the server only if its certificate
  chains to the realm CA, is for serverAuth, and has a subject **exactly** `CN=client_{id}`. The
  hostname is ignored: resource certificates carry no DNS name.
- It attaches `Bearer ExchangeContextTokenForApplicationToken(id)`. That is why the attribute's
  second argument must equal `id`.
- It answers the called backend's 401 itself. It verifies the challenge, signs an ES256
  `delegation+jwt` with `resource.key` (`delegate_cnf.spt`, `ath`, header `bind: "mtls"`), adds a Tide
  witness with `tide.key` if `Require-Tide-Delegation: true`, and replays.
- It forwards inbound `Asgard-*` headers and turns a downstream `Asgard-Exception` back into an
  `AsgardException`.

Rules:
- **Fixed ids from code, never from a request.** Each id keeps its own pooled connections for the
  app's lifetime. An id must match `[A-Za-z0-9_-]{1,60}` or `GetHttpClient` throws `... is not a
  client id the realm CA certifies`.
- **Verify identity, not just issuer.** Resource certificates are valid as TLS server certificates.
  Any code of yours that checks a backend's certificate must check `CN=client_<id>` (or SAN
  `urn:tide:client:<uuid>`), not only that the realm CA signed it. VERIFIED (platform owners).
- **The approval lives on the called side.** The caller cannot skip it.
- **The calling backend needs an audience mapper for each id it passes to `GetHttpClient`** (Step 1).
  Without it every call fails with TideCloak `400` "Requested audience not available: <id>" and
  surfaces in the calling backend as `HttpRequestException: Token exchange failed: BadRequest`.
  Nothing reaches the called backend. MEASURED 2026-10-23.
- **The called backend does not check the path.** C accepts A directly, even when your design says
  A → B → C. It checks only that the delegation is addressed to it. If C must be reached only
  through B, check the caller in C yourself: the exchanged token's `azp` names the calling backend.
  MEASURED 2026-10-23: A → B and A → C both returned 200 with `azp` = A's client id.
- **A backend reached over mTLS can now delegate further.** Up to asgard `4f41371` it could only
  verify an approval: MEASURED 2026-10-23, B's `GetHttpClient("C")` threw `Only DPoP token exchange
  is supported`, and TideCloak answered a certificate-bound subject token with 501. Both sides
  changed:
  - Asgard `8b5d81b`+: `TokenExchangeService` accepts `Authorization: Bearer` when the token carries
    `cnf.x5t#S256`, as well as DPoP with `cnf.jkt`. `Lock()`/`Unlock()` use it, so the called backend
    can unlock. The vendor's `ResourceToResourceDelegation` example now does exactly that.
  - TideCloak (idp-extensions `ab7f552`, 2026-11-06, on `main`): `DPoPTokenExchangeProvider` accepts a
    subject token bound by exactly one of `cnf.jkt` or `cnf.x5t#S256`, and refuses both or neither
    with 400. The delegator's certificate (EC P-256) checks the delegation proof.

  VERIFIED by source. MEASURED 2026-11-30: the vendor's `ResourceToResourceDelegation` (browser →
  web backend → analytics service → unlock) returns the summary to a caller with the role, from
  NuGet 0.1.1 and from source. Both ORK/TideCloak and Asgard must be new enough on the same stack.
- **Do not copy the vendor example's other endpoints.** In
  `Examples/ResourceToResourceDelegation/WebApplication/WebApp.Server/Program.cs`, `MedicalSummary`
  and `AverageAge` (`:134-145`, `:183-191`) call `GetHttpClient("agent")` with `http://` URLs while the
  attribute targets `"analytics"`. They would throw. Only `PersonalSummary` (`:153-176`) is coherent.
  `AnalyticsService/Program.cs:42` injects `TidecloakPolicyProvider` without registering it, and its
  endpoint is a stub. VERIFIED by reading.
- **`tide_asgard_scaffold` does not generate this.** It emits one DPoP browser backend with a
  frontend. It has no option for a second backend, `GetHttpClient`, an mTLS-only backend, or a port
  per backend. Running it once per backend gives identical browser apps. Running its `clients` step
  per backend also adds an audience mapper for every backend to the browser client, which a called
  backend does not need. Write the called backend by hand from the two blocks above. MEASURED
  2026-10-22.
- **Enrol the backends one at a time** on a new realm (Step 6).

### Running two backends in Docker

The vendor `compose.yaml` shows the shape:
- A forwarder container maps `localhost:8080`, `{realm}.client.localhost:8443` and the ORK ports to
  the host, so the apps keep `dotnet run` URLs. Inside a container, `localhost` is the container.
- `appsettings.json` is mounted at run time, never baked in.
- Each app's identity is in its own named volume, via `Asgard__certificate_path=...` and so on.
- `docker compose down -v` deletes the identities. Both apps then need fresh enrollment tokens.

## Step 12: Browser side

```js
import { IAMService } from "@tidecloak/js";        // tidecloak-js main-asgard-merge >= fd6c41f, built
import config from "./tidecloak.json";            // the PUBLIC client's adapter config

IAMService.on("tokenExpired", () => IAMService.updateToken().catch(() => IAMService.doLogin()));
await IAMService.init(config, {
  onLoad: "login-required",
  checkLoginIframe: false,
  setupRequestEnclave: false,
  dpopConfig: { mode: "strict", alg: "EdDSA" },
});
const res = await IAMService.fetch(`${API_ORIGIN}/api/employees`, {
  method: "POST",
  headers: { Authorization: `Bearer ${IAMService.getToken()}`, "Content-Type": "application/json" },
  body: JSON.stringify(payload),
});
```

Source: `GETTING_STARTED.md:341-361`. VERIFIED.

- `IAMService.fetch` adds the DPoP proof, answers the delegation 401 and retries. Pass the token as
  `Bearer` as shown: tidecloak-js answers only for its own token. A plain `fetch`, or published
  `secureFetch` (pre-0.14.46 SDKs), gets the 401 and stops. The access token must carry a `jti`.
- **Tide-secured endpoints (lock) open the request enclave mid-call.** If its iframe fails, heimdall
  falls back to a pop-up. The browser can block it, because the click's activation may have lapsed
  during the 401 round trip. `IAMService.fetch` only starts the enclave (`initRequestEnclave`) after
  the backend's 401 comes back (INFERRED for this path). See T-27. On tidecloak-js `main-asgard-merge`
  the init call is `IAMService.init(config, {...})`, not `initIAM`. Register
  `IAMService._tc?.registerPopupErrorCallback?.(...)` after it resolves.

---

## Verification

Setup:
- [ ] `dotnet build` succeeds with one ProjectReference (no DPoP project, no NuGet 0.1.0).
- [ ] `Program.cs` calls `.RequireTokenBinding(...)` with a non-zero `SupportBindings`.
- [ ] The identity paths are under `Asgard:`, and the key files appear in the owner-only folder, not
      in the working directory.
- [ ] Startup prints `Certificate request submitted...`, or nothing if already enrolled. Never
      `Invalid enrollment token`.
- [ ] Before approval, a lock endpoint returns `503` + `Asgard-Exception: ResourceIdentityNotRegistered`.
- [ ] `GET /realms/{realm}/tide-server-identity/realmCertificate` returns 200 with `BEGIN CERTIFICATE`.
- [ ] The backend log shows `Resource identity enrolled`.
- [ ] The linked tidecloak-js contains `DelegationProofNotFound` and not `DPoP-Resource-Delegation`
      (the scaffold's `check-tidecloak-js.mjs` checks this).

**Must-reject checklist.** These outcomes come from the vendor's negative suite
(`tests/aspnet/tests/negative.spec.ts`, run against a real TideCloak). VERIFIED there, not re-run by the
pack. Each row differs from a passing request in one way.

| Request | Expected |
|---|---|
| DPoP-bound token, no `DPoP` proof | 400 `invalid_request` |
| DPoP-bound token sent as `Authorization: Bearer` | 401 `invalid_token` ("requires the DPoP authentication scheme") |
| Proof signed by a key the token is not bound to | 401 `invalid_token` |
| Proof for another HTTP method or URL | 400 `invalid_dpop_proof` |
| Proof `iat` 10 min old, or 5 min in the future | 400 `invalid_dpop_proof` |
| Proof without `ath`, or `ath` of another token | 400 `invalid_dpop_proof` |
| Proof with `alg: none`, or HS256 keyed with the public key | 400 `invalid_dpop_proof` |
| Proof whose `jwk` carries the private key | 400 `invalid_dpop_proof` |
| Two `DPoP` headers | 400 `invalid_request` |
| Unbound token (no `cnf`) | 401 `invalid_token` |
| Expired token / wrong `aud` / other realm's issuer / tampered claims | 401 `invalid_token` |
| mTLS: no client certificate, or a self-signed one claiming `CN=client_<id>` | Refused. At TideCloak's `:8443` vhost the handshake completes and nginx answers **HTTP 400** (MEASURED 2026-10-22). At a Kestrel `Binding.mTLS` backend: not measured |
| mTLS: token bound to certificate A, sent on certificate B | 401 `invalid_token` |
| No `Resource-Delegation` on a `[RequireExchangeApproval]` action | 401 `DelegationProofNotFound` + key + challenge |
| Delegation `typ` not `delegation+jwt` | 401 `DelegationInvalid` |
| Delegation `iat` 15 min old, or in the future | 401 `DelegationInvalid` |
| Delegation signed by a key the token is not bound to | 401 `DelegationInvalid` |
| Delegation `jwk` carries the private key | 401 `DelegationInvalid` |
| Delegation addressed to another backend (`spt`) | 401 `DelegationInvalid` |
| Delegation `ath` for another token | 401 `DelegationInvalid` |

**Not covered by any test (do not claim them):**
- **DPoP proof replay.** Asgard checks that `jti` is present, not that it is unused. A captured proof
  replays to the same method and URL within about 5 minutes. INFERRED (`DPoPProofValidationService.cs`:
  no replay store; `ValidateTokenReplay = false`). Add a short-lived `jti` cache in front of Asgard if
  that matters.
- **Delegation replay** within its window (10 min default). INFERRED.
- **Tide-level negatives:** a missing or wrong `Enclave-Resource-Delegation-Signature`, a `t.ssk`
  mismatch. The suite uses no Tide account. REQUIRES_RUNTIME_VALIDATION.

Delegation and data:
- [ ] The first call to a `[RequireExchangeApproval]` endpoint returns 401 with
      `Resource-Delegation-Key`. Through `IAMService.fetch` the retry returns 200.
- [ ] The exchanged token has `azp = backend` and `cnf.x5t#S256`.
- [ ] A user without the required role gets 403 from the role-checked endpoint.
- [ ] As a non-admin user, `POST /realms/{realm}/tide-policy/add` returns a `changeRequestId`, never a
      bare `{"id": ...}`.
- [ ] Production logs contain no `Token exchange response contained an access_token:` lines (Known
      defects #1).

---

## Common Failures

| Symptom | Cause | Repair |
|---|---|---|
| Build: `CS0117`/`CS1061` on `WithDPoP`, `GetEd25519IssuerKey`, `GetApplicationAccessToken`, `ApprovalRequirement.DPoP` | Code written for `ad6298f` | [Migrating from `ad6298f`](#migrating-from-ad6298f) |
| Build: project `Tide.Asgard.AspNetCore.DPoP.csproj` not found | That project was deleted | Remove the reference (Step 2) |
| `Unable to resolve service for type IAspAsgardService` | `AddAsgard()` without `.RequireTokenBinding(...)` | Add it. **Also fix the security hole:** without it, unbound tokens were accepted |
| `Unable to resolve service for type TidecloakPolicyProvider` | Asgard registers only `IPolicyProvider` | `builder.Services.AddScoped<TidecloakPolicyProvider>()` |
| Key files appear in the working directory, mode 644 | Paths set under `Keycloak:` | Move them to `Asgard:` (Step 3) |
| `503`, `Asgard-Exception: ResourceIdentityNotRegistered` | Certificate not approved or not yet collected | Step 6; wait for `Resource identity enrolled` |
| Startup: `Invalid enrollment token` | Token used already, expired, or from another client | Download a fresh backend adapter config |
| `Tidecloak has no record of the certificate request in './resource.csr'` | Stale CSR marker | Delete `resource.csr`, restart |
| `The certificate request is still awaiting approval in Tidecloak.` forever, after the request was denied | Asgard treats a denied request as pending and never re-files | Step 6, "A denied certificate request" |
| Startup: `Failed to enroll certificate: Forbidden` | `enrollment_token` already used | Fresh adapter config (`export`), restart |
| Several pending `REQUEST_REALM_CERT` for one realm | Backends enrolled at the same time on a realm with no certificate | Approve ONE realm request plus its dependent server request, cancel the other pairs, re-enrol those backends (Step 6). Never deny a realm request |
| Server requests stuck in `DRAFT` forever | The realm request they depend on was denied | Cancel them; re-enrol the backends with fresh adapter downloads |
| Second replica: `Failed to enroll certificate: Forbidden` | Both replicas used one adapter download; each download supersedes the last | One download per replica, in order |
| `Missing the Tidecloak adaptor. Put it in the 'Keycloak' configuration section, or in the TIDECLOAK_JSON environment variable.` | No adapter | Step 3 |
| 500: `Name or service not known ({realm}.client.localhost:8443)` | The mTLS vhost does not resolve | `/etc/hosts`; `tide-asgard-realm.sh check` tests it |
| `401`, `DPoP error="DelegationProofNotFound"`, browser never retries | tidecloak-js older than `fd6c41f`, published `@tidecloak/js` before 0.14.46 (0.14.46 was published after the asgard merge; INFERRED to answer, not measured), plain `fetch` or `secureFetch` | `IAMService.fetch` from tidecloak-js `>= fd6c41f`, rebuilt |
| `401`, `DelegationProofNotFound` thrown from a lock/exchange call | Endpoint lacks `[RequireExchangeApproval]`, or it is a minimal API | Add it on a controller/action |
| `401`, `DelegationInvalid` | Stale delegation, wrong key, wrong backend, or `ath` mismatch | See the must-reject list |
| `401 invalid_token` "requires the DPoP authentication scheme" | DPoP-bound token sent as Bearer | Call through `IAMService.fetch` |
| `400 invalid_dpop_proof` on every call behind a proxy | `htu` rebuilt from the proxied scheme or host | `UseForwardedHeaders` before authentication |
| `401`, `Tide error="TideSessionKeyNotFound"` | Token has no `t.ssk` | Tide-secured delegation needs a Tide-authenticated session |
| `401`, `Tide error="TideSessionKeyError"` | The witness signature does not verify under `t.ssk`, or ORK/TideCloak/Asgard are from different generations (`t.ssk` encoding) | Upgrade all three together |
| Certificate CR will not commit, or `tide-mtls` rejects the certificate | ORK and TideCloak from different generations (EKU) | Upgrade ORK, TideCloak, Asgard together |
| `InvalidOperationException: Only DPoP token exchange is supported` | Exchange or lock attempted on a request that arrived over mTLS/Bearer | INFERRED limitation (Step 11) |
| `InvalidOperationException: The Asgard client for '<id>' only makes mTLS requests` | `GetHttpClient(id)` used with an `http://` URL | Use `https://` |
| `ArgumentException: '<id>' is not a client id the realm CA certifies` | Id outside `[A-Za-z0-9_-]{1,60}` | Use the backend's real client id |
| mTLS backend: TLS handshake drops for every caller | Caller certificate not from this realm's CA, or a proxy terminates TLS | Same realm; terminate TLS at Kestrel |
| `curl --cert .tide-identity/resource.crt` fails: `could not load PEM client certificate` | Asgard writes `resource.crt` as binary DER despite the `.crt` name. MEASURED 2026-10-22 | `openssl x509 -inform der -in resource.crt -out resource.pem`, then use the PEM |
| TideCloak `:8443`: `421 Misdirected Request` | `Host` header differs from the TLS SNI | Send the same name in both |
| No `{realm}.client.{host}:8443` endpoint at all | Realm name is not a valid DNS label, or the realm certificates do not exist yet | DNS-safe realm name; approve the certificate requests (Step 6) |
| Browser: CORS error / `Failed to fetch` on the token request after login; TideCloak logs `Tide ORK signing failed during token encode` | ORK signing failed (often T-28). TideCloak answers 502 **without CORS headers** (tidecloak-override `DefaultTokenManager.java:419-427`), so the browser hides the real error. Unfixed on override `main`, staging and `main-asgard-merge` (2026-10-23) | Read TideCloak and ORK logs, not the browser. T-28 |
| Admin console "Add an app" next steps show `ResourceAuthenticationMode.AutoMTLSEnrollment` | The console designer still emits the `ad6298f` API (idp-extensions `NextSteps.tsx:12-24`) | Ignore that snippet; use Step 4 |
| Login hangs at the enclave's "verification" pop-up; console: `Executing inline script violates ... 'sha256-utc6UrebuHOy...'` | The relay page is Asgard's embedded copy, or a cached copy of it | Serve the known-good page (Step 4) with `no-store`; clear the cache |
| Every user of one client: `Attested unit signature validation failed` on every ORK | The client has a groups mapper and TideCloak lacks iga-extensions `064731c`. Measured both when the mapper was added under IGA (2026-10-14) and when it was in the create request before IGA (`6cae16b`, 2026-10-22) | Upgrade to a build with `064731c`, or remove the mapper (`REMOVE_PROTOCOL_MAPPER` CR). T-28 |
| Asgard errors arrive as bare 500 | `app.UseExceptionHandler()` missing | Step 4 |
| Second instance re-asks every user for delegation | Default cache is per process | Implement `IAsgardCache` on a shared store (`EXTENSION.md`) |

---

## Known defects in Asgard (status at `a77fd5a`)

Found by reading the source. Report them upstream; work around them until fixed.

1. ~~**Tokens are written to stdout.**~~ **Fixed at `8b5d81b`.** Up to `4f41371`,
   `TokenExchangeService.cs` printed the full exchanged token and doken. On an older checkout, filter
   or redirect stdout (GAP-077). VERIFIED.
2. **`AddAsgard()` without `RequireTokenBinding`, or with `SupportBindings = 0`, accepts unbound
   tokens.** There is no warning at startup. Always call `RequireTokenBinding` with a non-zero
   binding. VERIFIED.
3. **Two policy-provider instances.** The cache's `IPolicyProvider` and the controller's injected
   `TidecloakPolicyProvider` are separate objects. Call `SetAuthentication` yourself before using the
   injected one. VERIFIED.
4. ~~**Policy calls bypass the mTLS vhost.**~~ **Fixed at `8b5d81b`.** `TidecloakPolicyProvider` now
   uses relative paths (`tide-policy/all`, `find/{id}`, `add`) on the `Tidecloak` HttpClient, so they
   follow its base address. Up to `4f41371` it built absolute URLs from the token's `iss`. VERIFIED.
5. **Private keys are written world-readable** (mode 644, measured at `ad6298f`). Use an owner-only
   folder.
6. **The default cache is static and in memory.** Policies, exchanged tokens and dokens are lost on
   restart and not shared between instances. VERIFIED.
7. **No DPoP `jti` replay store** (see Verification). INFERRED.
8. **Inbound `Asgard-*` headers are forwarded downstream** by `AsgardMessageHandler`
   (`AsgardMessageHandler.cs:27-41`). A caller can inject them into the next hop. Strip `Asgard-*`
   from untrusted requests at your edge. INFERRED.
9. **A denied certificate request is never reported.** The backend polls forever (Step 6).
   `ResourceIdentityEnrollment.cs:104-108`. VERIFIED, MEASURED 2026-10-22.

---

## Migrating from `ad6298f`

| `ad6298f` | `12a4591` |
|---|---|
| `builder.Services.AddKeycloakWebApiAuthentication(config, o => o.TokenValidationParameters.IssuerSigningKey = config.GetEd25519IssuerKey()).WithDPoP(o => o.Mode = DPoPModes.Required)` | `builder.AddAsgard(o => ...)` (the key is set for you) |
| `builder.Services.AddAsgard(config, ResourceAuthenticationMode.AutoMTLSEnrollment)` | `.RequireTokenBinding(o => o.SupportBindings = Binding.DPoP)` |
| `DPoPModes.Allowed` | Gone. No unbound mode exists, apart from the trap above |
| `ResourceAuthenticationMode.MTLS` | Gone. Pre-placed files at the `Asgard:` paths are loaded first (INFERRED) |
| `app.UseTideSecuredDPoP(config, id)` | `app.UseTide_over_DPoP(config, id)`. Still do not use it until measured |
| `Keycloak:identity_key_path` (and the other 4 paths) | `Asgard:identity_key_path` ... |
| `ApprovalRequirement.DPoP` / `.TideSecuredDPoP` | `ApprovalRequirement.Basic` / `.TideEnabled` |
| `asgard.GetApplicationAccessToken()` | `asgard.ExchangeContextTokenForApplicationToken(string? targetClient = null)` |
| `asgard.GetHttpClient()` (header forwarding only) | `asgard.GetHttpClient(clientId)` (mTLS + exchange + delegation) |
| `AsgardErrorCode.DPoPDelegationProofNotFound` / `DPoPDelegationInvalid` | `DelegationProofNotFound` / `DelegationInvalid` |
| Request header `DPoP-Resource-Delegation` | `Resource-Delegation` (tidecloak-js `>= fd6c41f`) |
| `Tide.Asgard.AspNetCore.DPoP` project / `using Tide.Asgard.AspNetCore.DPoP` | Merged into the main project; its types are internal |
| Public `AspAsgardService`, `TokenExchangeService`, `AspDefaultAsgardCache`, `AsgardExceptionHandler`, `CertificateRegisterSingleton`, `EdDsa*` | `internal` |

---

## Anti-patterns

- **Do not call `AddAsgard()` without `.RequireTokenBinding(...)`, and never set `SupportBindings = 0`.**
  Asgard then accepts plain, replayable bearer tokens (Known defects #2).
- **Do not set the identity paths under `Keycloak:`.** They are ignored, and the keys land
  world-readable in the working directory.
- **Do not use NuGet `0.1.0`, the `Tide.Asgard.AspNetCore.DPoP` project, or `ad6298f` names** with this
  playbook.
- **Do not pair Asgard `>= 12a4591` with tidecloak-js older than `fd6c41f`,** or with ORK/TideCloak
  from another generation.
- **Do not treat `[Authorize]` or `[RequireExchangeApproval]` as authorization.** They prove who the
  caller is and that they approved delegation. Role checks are yours (Step 7).
- **Do not put `Binding.mTLS` on an app browsers reach over https, or behind a TLS-terminating proxy.**
- **Do not pass a client id from the request to `GetHttpClient`.** Use fixed ids.
- **Do not trust a backend certificate because the realm CA signed it.** Check `CN=client_<id>`.
- **Do not copy the vendor example's `GetHttpClient("agent")` / `http://` endpoints.**
- **Do not run a delegation chain on asgard older than `a77fd5a` or TideCloak older than
  idp-extensions `ab7f552`.** There the second backend cannot exchange, lock or unlock (TideCloak
  answers 501). From those versions it can (Step 11; MEASURED 2026-11-30).
- **Do not add a groups mapper to an existing client under IGA** on TideCloak without iga-extensions
  `064731c`. Ship it in the client-create request (AP-92).
- **Do not commit `enrollment_token` or the key files.** Asgard's own examples commit dev tokens.
- **Do not put the identity files on an ephemeral filesystem,** and do not share one `resource.key`
  between services.
- **Do not assume a committed `REQUEST_SERVER_CERT` means a certificate exists.** Check
  `realmCertificate` (Step 6).
- **Do not start several backends at once on a realm with no certificate.** Each files its own
  `REQUEST_REALM_CERT`. Enrol the first one, then the rest (Step 6, AP-95).
- **Do not wait for a backend whose certificate request was denied.** It never re-files. Remove
  `resource.csr`, get a fresh token, restart (Step 6).
- **Do not deny a `REQUEST_REALM_CERT`** to clean up duplicates. Every server request chained to it
  stays `DRAFT` forever. Approve one pair, cancel the rest (Step 6).
- **Do not start two replicas from one adapter download.** Each download supersedes the last token.
- **Do not return, log or cache unlocked plaintext** beyond the caller you just authorized. Unlock
  decrypts on your backend (Step 8b).
- **Do not unlock with tags other than the lock-time tags.** Store them with the cipher.
- **Do not follow the admin console's "Add an app" next steps for .NET.** They still show
  `ResourceAuthenticationMode.AutoMTLSEnrollment`, the `ad6298f` API.
- **Do not use `AllowPublicUse()` for sensitive data** unless the contract enforces everything.
- **Do not run Asgard policy management on a realm without IGA.** Any logged-in user could then
  write policies directly.
- **Do not use short, guessable policy ids** like `"default"`. Ids are global across realms.
- **Do not copy `tide_dpop_auth.html` out of Asgard into a JS app.** It is the stale variant (AP-62).

---

## Repair Path

1. **Build fails:** apply [Migrating from `ad6298f`](#migrating-from-ad6298f).
2. **401 on every request:** check `backend` is in `aud`, and the SPA sends `Authorization: DPoP` +
   `DPoP` via `IAMService.fetch`. Then read `WWW-Authenticate` against the must-reject list.
3. **503:** read `Asgard-Exception`. `ResourceIdentityNotRegistered` → Step 6.
   `ResourceCertificate*` → re-enroll.
4. **Startup throws:** read the message. It names the file, the section or the token at fault.
5. **Delegation loops (401 forever):** check the tidecloak-js commit (`>= fd6c41f`, rebuilt), the
   `jti` claim, the attribute level, and that it is a controller action.
6. **Lock fails at the ORK:** confirm the policy exists (`GetPolicy(id) != null`), its change request
   is committed, and its `contractId` is deployed.
7. **Certificate or `t.ssk` errors after an upgrade:** upgrade ORK, TideCloak and Asgard together.

---

## Cross-references

- [notes/asgard-dotnet-current-status.md](../notes/asgard-dotnet-current-status.md): what is and is
  not shipped right now.
- [canon/framework-matrix.md](../canon/framework-matrix.md#net--aspnet-core-via-asgard): short entry.
- [canon/troubleshooting.md](../canon/troubleshooting.md): T-23, T-24, T-25 and T-28.
- [canon/tidecloak-endpoints.md](../canon/tidecloak-endpoints.md): `tide-server-identity`, `tide-policy`,
  delegated exchange.
- [deploy-forseti-policy.md](deploy-forseti-policy.md), [custom-contracts.md](../canon/custom-contracts.md):
  contracts behind `contractId`.
- [verify-jwt-server-side.md](verify-jwt-server-side.md): the Node equivalent of server-side DPoP checks.
