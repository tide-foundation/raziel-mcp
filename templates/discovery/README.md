# `tide-discover.sh` — where does this user actually stand?

Collects **facts** about a project and the TideCloak/Skycloak it talks to, and writes them to
`.tide/state.json`. `tide_plan` routes on those facts instead of on keywords.

## Why

The pack could answer "what is true about Tide" but never "where is THIS user, right now". Once a
server exists and realms can be printed on demand, an agent re-derives the world from the sentence
you last typed — so it re-creates clusters you already have, and proposes writes against doors you
already walked through.

## Run it

```bash
templates/discovery/tide-discover.sh                     # this directory
templates/discovery/tide-discover.sh ../my-app           # somewhere else
templates/discovery/tide-discover.sh --no-live           # repo facts only
templates/discovery/tide-discover.sh --out /tmp/s.json   # relative to where you INVOKED it
```

Needs `jq`. Exit code is 0 whenever the scan completes — **read the `status` fields, not the exit
code.** A partial scan is a normal, useful result and must not look like a failure.

## Credentials

All optional. Each missing one degrades exactly one section to `skipped_no_credential`.

| Variable | Unlocks |
|---|---|
| `SKYCLOAK_API_KEY` | clusters, supported versions |
| `TIDECLOAK_URL` | realm plane base URL (default `http://localhost:8080`) |
| `TIDECLOAK_CLIENT_ID` / `_SECRET` | hosted — the automation client already in your env |
| `KC_BOOTSTRAP_ADMIN_USERNAME` / `_PASSWORD` | local docker — `admin-cli` password grant |
| `CLIENT_APP_URL` | the redirect-URI coverage check (default `http://localhost:3000`) |

The script **never fetches a credential** — it does not call `GET /clusters/{id}/credentials`,
which returns a client secret. It consumes what is already in the environment and writes none of
it out. `.tide/state.json` is safe to commit.

## What you get

```
repo      framework, next major, router, interception file, SDK, provider, adapter JSON,
          existing auth, JWT verifier + EdDSA capability, RS256 pins, remote JWKS,
          headless surfaces, which API routes actually verify
skycloak  clusters (id, type, version, status), whether any is below the 0.14.17 floor,
          whether any is type=keycloak (the identityPlatform trap, already sprung)
realms    per realm: defaultSignatureAlgorithm, is_tide, pending change requests, Tide IdP,
          _tide_* roles, encryption model, admin_mode, and the bound client's redirect URIs
binding   bound | drifted | unverified | unbound, plus a drift list
```

Every section carries `status` and `provenance` (`repo` | `live` | `assumed`). Never merge the
three — that is what stops a stale live fact being read as a repo fact.

## The check that pays for the script

Redirect-URI coverage. Adding a URI **after** the multiAdmin flip is a manual enclave approval in
the admin console. Catching a missing one here catches a one-way door while it is still a scripted
write.

```
client "myapp-client" redirectUris do not cover http://localhost:3000/auth/redirect
  — adding one after the multiAdmin flip is a MANUAL enclave approval
```

It checks `<app>/auth/redirect`, the URI the SDKs redirect to. It also reports any wildcard redirect URI
(`.../*`): register exact `<origin>/auth/redirect` and `<origin>/silent-check-sso.html` instead (AP-94).

## Three rules it obeys

1. **Every probe is a GET.** In particular it never calls `POST /tide-admin/toggle-iga`: that
   endpoint reads the *form* parameter `isIGAEnabled`, so a JSON body's missing parameter **fails
   open to `true`**. The pack has already enabled IGA on `master` by accident this way and
   triggered a Phase-6 ADOPT scan across every entity.
2. **No credential is fetched, printed, or written.**
3. **Unreachable is not absent.** A server it could not reach reports `unreachable`, never an empty
   cluster list. Same error class the provisioning playbook calls out for API keys: a connection
   failure is not a dead key.

## What it cannot see

Read the `cannot_see` array in the output. It is not decoration — the most likely tidify blocker is
outside the repo entirely:

- API gateways, ingress JWT filters, managed serverless authorizers
- reverse proxies terminating auth
- SaaS accepting OIDC but pinning RS256
- whether the `admin_mode` inference is right — it is **INFERRED**, not measured
- route protection reached through more than one level of indirection

## Known limits

- **`admin_mode`** has no VERIFIED read-only probe. Finding out by attempting an approve is
  destructive and forbidden, so the script infers it from committed holders of `tide-realm-admin`.
  Treat `unknown` as **multiAdmin**: guessing `firstAdmin` wrongly costs a 409 loop against a door
  that cannot be reopened; guessing the other way costs one question.
- **Route verification follows one level of indirection.** `export const GET = withAuth(...)` is
  resolved; a wrapper around a wrapper is not, and lands in `cannot_see` rather than a confident
  `true`. The scan deliberately errs toward reporting a route *unprotected*: a false "protected"
  hides a real hole, a false "unprotected" costs one glance.
- **A public route reporting `verified: false` is a fact, not a finding.** The customer-portal
  template's `/api/config` serves the adapter's *public* verification key and is correctly
  unprotected. Facts, not verdicts.

## Verify it behaves

```bash
# mutates nothing — run twice, compare
./tide-discover.sh --out /tmp/a.json && ./tide-discover.sh --out /tmp/b.json
diff <(jq 'del(.generated_at)' /tmp/a.json) <(jq 'del(.generated_at)' /tmp/b.json)   # expect: no output

# leaks nothing
grep -riE 'API-Key|client_secret|password|full_key' /tmp/a.json                       # expect: no match

# unreachable is not absent
TIDECLOAK_URL=http://localhost:59999 ./tide-discover.sh --out /tmp/c.json
jq -r '.realms.status' /tmp/c.json                                                    # expect: unreachable
```
