# Anti-Patterns — ASP.NET Delegated Backend

## AP-AD01: Giving the backend a service account instead of delegation

A service account with `view-users` lets the backend act for anyone, any time. Delegation lets it act
only for the user who just signed the approval, with that user's roles. Keep `serviceAccountsEnabled=false`.

## AP-AD02: Missing or id-token-only audience mapper

The backend rejects tokens without its client id in `aud`, and Token Exchange v2 refuses a subject token
that lacks it. The mapper must have `access.token.claim=true`.

## AP-AD03: Calling the API with plain fetch, or with secureFetch from an older SDK

Only `IAMService.fetch` (tidecloak-js `main-asgard-merge`) answers the 401 delegation challenge. Anything
else loops on `DelegationProofNotFound`. tidecloak-js older than `fd6c41f` loops too: it speaks the pre-`12a4591`
protocol (`DPoP-Resource-Delegation`). The scaffold's `check-tidecloak-js.mjs` fails the build early.

## AP-AD04: Sending the exchanged token through a plain HttpClient

The exchanged token is bound to the backend's certificate (`cnf.x5t#S256`). Use
`IHttpClientFactory.CreateClient("Tidecloak")`, which presents it.

## AP-AD05: AddAsgard() without RequireTokenBinding

Since asgard `12a4591` (still at `a77fd5a`), `builder.AddAsgard()` alone, or `RequireTokenBinding` with `SupportBindings = 0`,
accepts unbound, replayable bearer tokens. `DPoPModes` no longer exists. Always call
`.RequireTokenBinding(o => o.SupportBindings = Binding.DPoP)` (AP-93). Also: identity paths go under
`Asgard:`, not `Keycloak:`.

## AP-AD06: Identity files in the working directory or a container's ephemeral layer

Asgard defaults to `./resource.key` etc. relative to the process working directory, written
world-readable. Two backends started from one folder share an identity; a redeploy loses it and needs a
new approval. The scaffold pins them to `<Server>/.tide-identity/` (mode 700, gitignored).

## AP-AD07: Serving the relay page with Asgard's UseTide_over_DPoP (formerly UseTideSecuredDPoP)

Its embedded `tide_dpop_auth.html` failed the enclave's CSP script-hash pin, so login hung at the
"verification" pop-up (measured at asgard `ad6298f`). From asgard `8b5d81b` the embedded page is the
known-good page and its CSP pins the matching hash (VERIFIED by reading), but a login through it is not
yet measured. Until it is, serve the known-good page (`tide_dpop_asset`) at the same path with
`Cache-Control: no-store`, as the scaffold does. After fixing, clear the browser cache: the stale page
was cached.

## AP-AD08: Picking the called backend from the request

`GetHttpClient(id)` keeps pooled connections per id for the app's lifetime, and the id decides which
certificate subject (`CN=client_<id>`) is accepted. Pass a fixed id from code, and put the same id in
`[RequireExchangeApproval(level, id)]`. Use `https://` URLs only: `http://` throws rather than skip
mTLS.

## AP-AD09: Copying the vendor R2R example's `agent` endpoints

In asgard `Examples/ResourceToResourceDelegation/WebApplication/WebApp.Server/Program.cs`,
`MedicalSummary` and `AverageAge` call `GetHttpClient("agent")` with `http://` URLs while their
attributes target `"analytics"`. Both would throw. Copy only `PersonalSummary`.

