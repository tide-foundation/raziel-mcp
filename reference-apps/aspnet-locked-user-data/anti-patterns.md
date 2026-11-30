# Anti-Patterns — ASP.NET Locked User Data

## AP-AL01: Treating unlock as "the server can read everything"

Asgard can unlock (asgard `>= 4f41371`; from `8b5d81b` also on a backend reached over mTLS), but every unlock is judged by the ORKs against the policy and
**the caller's** doken. Unlock only inside a request from the user who may read that record, behind
your own role check. Return the plaintext to that caller only; never log it, cache it, or unlock in a
background job (there is no user, so it fails; and it would be the wrong design). Unlock with the
exact tags used at lock time; store them with the cipher.

## AP-AL02: Letting the first user to lock create the policy

The vendor example does this. TideCloak's `tide-policy/add` has no role check, and without IGA it writes
straight through (GAP-076, AP-91). Deploy from an admin-only endpoint, at setup time.

## AP-AL03: Short or shared policy ids

`find/{id}` is not realm-scoped. `"default"` or the example's fixed id collides across realms. Use
`{realm}:{app}:{purpose}`.

## AP-AL04: Caching a change-request id in memory

The example keeps `ChangeRequestId` on a singleton, so a DENIED request returns 202 until restart. Ask
TideCloak (`GetPolicy`) each time; the scaffold returns 409 until the policy is live.

## AP-AL05: Storing plaintext "temporarily"

The backend receives the plaintext to lock it. Never write it to a database, cache, or log on the way.
Asgard before `8b5d81b` logs exchanged tokens and dokens to stdout (GAP-077); fixed on `main`. On an older checkout, filter stdout in production.

## AP-AL06: Using the DPoP level for locking

Locking needs the doken, which only the **Tide-secured** delegation returns. Use
`[RequireExchangeApproval(ApprovalRequirement.TideEnabled)]` (named `TideSecuredDPoP` before asgard `12a4591`).
