# Role-Policy Matrix — ASP.NET Locked User Data

| Role | Purpose | Attached policy | Created by | Approved by | Required before first use | Notes |
|------|---------|----------------|------------|-------------|---------------------------|-------|
| `_tide_enabled` | Enables Tide operations | None | Realm template | N/A | Yes | Default role |
| `tide-realm-admin` | Signs Tide policies and approves the certificate CRs | N/A | Bootstrap | First admin | Yes | Client role on `realm-management`. `tide-policy/add` fails 400 "no tide-realm-admin yet" without it |
| `<app>-admin` (realm role) | May deploy the lock policy via the app | — | `tide-asgard-realm.sh clients` (`REALM_ROLES`) | IGA | Yes | Checked server-side in `DeployPolicy` (AP-91) |
| `<app>-user` (realm role) | May lock data | — | same | IGA | Yes | Checked server-side in `Lock` |
| — | Lock policy `{realm}:{app}:lock` | Contract id (default `SimpleTagBasedDecryption:1`, or `RelationshipAttestation:1`), IMPLICIT, PRIVATE, model `PolicyEnabledEncryption:1` | `<app>-admin` via the app | `tide-realm-admin` quorum (CREATE_TIDE_POLICY CR) | Yes | Ids are global across realms (GAP-076) — keep them namespaced |

## Key rules

1. Never let "any authenticated user" deploy policies — TideCloak does not check (AP-91).
2. Tags are bound into the cipher; choose them as the contract will judge them (e.g. `["staff data", "medical"]`).
3. One lock context = one policy.

## Roles the network checks (in addition to your server's)

| Contract | Realm roles the locking user must hold | Created by |
|---|---|---|
| `SimpleTagBasedDecryption:1` | `_tide_<tag>.encrypt` for every tag (`.decrypt` to read) | `tide-asgard-realm.sh clients` (`REALM_ROLES`) |
| `RelationshipAttestation:1` | `_tide_encryptor` (`_tide_decryptor` to read), and the policy's subject role | same |

A user needs **both** your app role (`<app>-user`, checked by the server) and the contract's role
(checked by the network). Missing the second is a refusal from the ORKs, not a 403 from your API.
