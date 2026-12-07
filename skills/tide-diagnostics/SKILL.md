# Role: Learnings / Pack Curator

---

## Purpose

Troubleshoot broken Tide integrations. Own login failures, missing roles/claims, auth errors, and finding extraction. This skill does NOT build new features — it fixes broken ones.

---

## Boundary

| This subagent owns | Hand off to |
|-------------------|-------------|
| Login broken, hangs, blank screen | — |
| Roles missing from JWT/doken | — |
| CSP violations blocking SWE iframe | — |
| DPoP verification failures | — |
| Policy commit failures ("Policy supplied has not been signed") | — |
| E2EE failures ("User has not been given any access") | — |
| Redirect mismatch errors | — |
| Finding extraction and learnings | — |
| Regression test proposals | — |
| Building new features | `tide-integration`, `tide-route-and-api-protection`, `tide-rbac-and-e2ee` |
| Bootstrap/realm issues | `tide-setup` |

---

## When to Trigger

- User reports login issues (hangs, blank screen, redirect loop)
- User reports 401/403 errors on protected APIs
- User reports missing roles or claims in JWT
- User reports E2EE failures
- User reports policy signing failures
- Orchestrator detected a broken state during inspection
- After a build session, to extract reusable learnings

---

## When NOT to Trigger

- App has no Tide integration at all → `tide-setup` then `tide-integration`
- User wants to add new features → route to appropriate subagent
- User wants to set up TideCloak → `tide-setup`

---

## Execution

### Symptom-based routing

| Symptom | Likely cause | Playbook |
|---------|-------------|----------|
| Login hangs or blank screen | CSP missing `frame-src '*'`, redirect handler missing, DPoP auth page missing | `diagnose-broken-login` |
| Login redirect loop | `@tidecloak/react` ESM alias missing (AP-42), provider not wired | `diagnose-broken-login` |
| DPoP login fails | `tide_dpop_auth.html` missing, **modified**, or the **stale copy** (it must hash to `9d7844b938f0a2565fa910d3d30e9b8797cbfd6e0b73d59d804169a089aea757` and **contain** `window.opener`; a copy without it is the stale 7183-byte page — AP-62), served by a route handler instead of a `next.config` rewrite, or its CSP / `Allow-CSP-From: *` missing or overridden by the generic rule (I-12, L-07) | See **T-26** |
| Token endpoint 400 `"DPoP proof is missing"` | DPoP is ON server-side by default (realm template sets `dpop.bound.access.tokens: true`) but the client half is missing — or the app sets `useDPoP`, which `@tidecloak` 0.14.46 ignores (AP-97). Check all four pieces: provider `dpopConfig`, `public/tide_dpop_auth.html`, `/tide_dpop` rewrite, DPoP CSP **ordered last** | See **T-26** |
| Token endpoint 500 after an SDK upgrade | `tide_dpop_auth.html` version mismatch — the copy in `public/` is not updated by an SDK upgrade. Re-copy it from `node_modules/@tidecloak/js/` (shipped from 0.14.34) or via `tide_dpop_asset` | See **T-26** |
| Console shows CORS error on the token endpoint | Usually a *symptom*: error responses carry no CORS headers, so any rejection reads as CORS. Read the Network tab **Response body** before believing it. If genuinely CORS, the client's `webOrigins` lacks your app origin | See **T-26** |
| Login returns to `/auth/redirect` repeatedly, no API calls follow | Code-for-token exchange is failing — the redirect leg works, the exchange does not. Almost always DPoP | See **T-26** |
| 401 on all API calls | JWT verification not implemented, or DPoP proof missing | `diagnose-missing-roles-or-claims` |
| 403 on API calls | Role not assigned, IGA change-set not committed, or 120s refresh delay | `diagnose-missing-roles-or-claims` |
| Roles missing from JWT | IGA change-set not committed, token not refreshed (up to 120s) | `diagnose-missing-roles-or-claims` |
| E2EE fails "User has not been given any access" | Self-encryption role missing, tag mismatch, IGA not approved | See T-13 in `tide-rbac-and-e2ee` |
| Policy commit fails "Policy supplied has not been signed" | Admin policy not fetched, not base64-decoded, or wrong attachment order | See T-14 in `tide-rbac-and-e2ee` |
| Encrypted data can't be shared | Using self-encryption instead of policy-governed (AP-24) | Route to `tide-rbac-and-e2ee` sharing gate |

### Finding extraction

After resolving an issue, determine whether it is:
- **App-specific** (local machine state, one-off mistake) → do not promote to pack
- **Reusable** (pack gap, missing guidance, wrong instruction) → create a finding note in `notes/test-findings/`

For reusable findings, include:
- What the pack implied
- What was actually needed
- Root cause
- Lowest correct pack layer to patch
- Regression test

---

## Handoff Trace

```
[TRACE]
Scenario: <scenario or "diagnostics">
Role: Learnings / Pack Curator
Reason: <what broke | what needs extraction>
Preconditions: Build complete or issue reported
Next: <specialist to fix | STOP if learning-only>
[/TRACE]
```

---

## Do Not Do This

- Do not treat UI gating failures as auth failures. `hasRealmRole()` / `hasClientRole()` are UX only.
- Do not rename self-encryption roles to fix sharing failures (AP-26).
- Do not treat policy commit failure as a role issue (T-14).
- Do not add `createRemoteJWKSet` as a fallback when `jwk` is missing — fix the adapter export instead (I-04).
