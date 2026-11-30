# ASP.NET Backend Locking User Data Under A Policy

## What this is

An ASP.NET Core API receives sensitive fields (date of birth, medical notes, salaries) and must store
them encrypted. With Asgard the backend **locks** them under a programmable policy, and **unlocks**
them later for a caller the policy allows. The backend never holds a key that opens a cipher on its
own: each unlock needs the ORK threshold to agree, under the policy, for that caller.

Built from the asgard example `LockingUserDataWithTide`. Scaffold it with **`tide_asgard_scaffold`
(features `["lock"]`)**.

## When to use

- "Encrypt these fields before we save them", "field-level encryption", "only HR may read the
  medical notes" — on a C#/.NET backend. Lock on write, unlock on read for authorized callers.

Do NOT use when:
- the browser should encrypt (end-to-end) → `setup-forseti-e2ee` / `organisation-password-manager`
- the policy needs EXPLICIT approvals — PolicyEnabledEncryption supports IMPLICIT only (Ork.Models note)

## How Lock works (VERIFIED by reading Ork.Models PolicyEnabledEncryptionRequest + LockClientManager)

1. Delegation at the **Tide-secured** level: the user's browser signs with the DPoP key AND the Tide
   session key (enclave). The exchange returns an app token **and a doken** bound to the backend's
   Ed25519 Tide key.
2. The backend fetches the policy (`/tide-policy/find/{id}`, cached 5 min).
3. Per item: a random AES-256 key encrypts the data; ElGamal wraps that key to the realm public key;
   the ephemeral key signs the tags.
4. The ORKs (threshold of them) check the ephemeral point and tag signature, run the policy's contract
   on the tags, and threshold-sign `(tags, C1, timestamp)`. They never see plaintext or the AES key.
5. The cipher (data + wrapped key + proof) comes back; store it, never the plaintext.

## How Unlock works (VERIFIED by reading asgard `AspLockContext.cs` and Ork.Clients `LockClientManager` @ ork `70e0c77f`)

1. Same Tide-secured delegation as Lock: app token plus doken.
2. The backend sends each cipher's wrapped-key part, the lock signature and **the same tags** to the
   ORKs as a `PolicyEnabledDecryption:1` request under the same policy.
3. Each ORK checks the policy (must allow decryption), runs the contract against the caller's doken,
   verifies the lock signature over the tags, and returns a partial decryption of the item key.
4. The backend combines the partials and decrypts **locally**. The plaintext exists on the backend:
   return it only to the caller you just authorized; never log or cache it.

Ciphers locked by an ORK client library older than `70e0c77f` very likely cannot be unlocked
(the lock format changed). INFERRED. Re-lock old data.

## Built-in contracts for `Lock()` and `Unlock()`

Asgard's `Lock()` produces a `PolicyEnabledEncryption:1` request and `Unlock()` a
`PolicyEnabledDecryption:1` request, so the policy's contract must allow both. Two contracts are built into the ORK. Neither needs anything written or deployed.

| | `SimpleTagBasedDecryption:1` (scaffold default) | `RelationshipAttestation:1` |
|---|---|---|
| Available | ORK `main` | ORK `main` since `c69fc4f6` (2026-10-16); older ORK builds do not have it |
| Caller must hold | realm role **`_tide_<tag>.encrypt`** for **every** tag to lock, **`_tide_<tag>.decrypt`** to unlock | realm role `_tide_encryptor` to lock, `_tide_decryptor` to unlock, **and** match the policy's subject |
| Tags | any number; each needs its own role | exactly one per item: the policy's `assignmentId` |
| Who | anyone with the tag roles | the policy's subject: a user (`User`), a group (`Group`, `groups` claim, name mandated) or a role (`Role`, `clientId` for a client role) |
| Policy params | none | `subjectType`, `subjectId`, `assignmentId`, `roles` (JSON array as a string), optional `clientId` |

Both need `ExecutionType.PRIVATE` (do **not** call `AllowPublicUse()`), IMPLICIT approval
(`BypassExplicitUserConsent()`; lock and unlock support IMPLICIT only), `UseForEncyption()` and
`UseForDecryption()`.

`RelationshipAttestation:1` with Asgard, for "anyone holding `<app>-user` may lock data for this
record, and read it back":

```csharp
var pb = new PolicyBuilder(asgard.GetSettings().VendorId, "RelationshipAttestation:1");
pb.BypassExplicitUserConsent();
pb.UseForEncyption();                                  // serves Lock()
pb.UseForDecryption();                                 // serves Unlock()
pb.AddParameter("subjectType", "Role");
pb.AddParameter("subjectId", "<app>-user");            // realm role; add "clientId" for a client role
pb.AddParameter("assignmentId", recordId);
pb.AddParameter("roles", "[\"_tide_encryptor\",\"_tide_decryptor\"]");   // a JSON STRING
// every ItemToLock: Tags = [recordId]  - one tag, the assignmentId
```

The contract checks the **executor's** doken. Under Asgard that is the doken from the user's
Tide-secured delegation, so the user's realm roles and key are what it sees. INFERRED from the exchange
flow; not run end to end. Unlock with the same policy and the same tag (`Tags = [recordId]`):

```csharp
var r = await asgard.CreateLockContext().UsePolicy(policyId)
    .Unlock(new UnlockOptions().AddItemToUnlock(new ItemToUnlock { ItemId = "notes", Tags = [recordId], Data = cipher }));
var text = Encoding.UTF8.GetString(r.GetUnlockedItemById("notes").PlainText.Span);
```

Whether a browser can also decrypt a cipher Asgard produced is untested (REQUIRES_RUNTIME_VALIDATION).
Prefer one place to read: the backend's unlock endpoint.

`tide_asgard_scaffold` takes `lockContract: "tag-roles"` (default) or `"relationship"` and creates the
matching realm roles.

## What must exist before first use

Everything in `aspnet-delegated-backend`, plus:
1. Realm roles for the server checks (`<app>-admin` deploys the policy, `<app>-user` locks and unlocks).
2. A `tide-realm-admin` quorum — on an IGA realm a Tide policy can only be signed by it. On a
   first-admin realm, adding the policy returns 400 "can only be signed by the tide-realm-admin
   quorum": grant `tide-realm-admin` first.
3. The policy deployed by an admin (`POST /api/admin/lock-policy`) and its change request approved.
4. A contract the ORKs can run, and the realm roles it checks: `SimpleTagBasedDecryption:1` needs
   `_tide_<tag>.encrypt` per tag (and `.decrypt` to unlock); `RelationshipAttestation:1` needs
   `_tide_encryptor` / `_tide_decryptor` plus the subject (see "Built-in contracts" above). For your
   own, `deploy-forseti-policy`.
5. The adapter config used as downloaded. Asgard passes its `thresholdT` to the ORK client; do not
   hand-edit it (without it the client assumes 14 ORKs).

## Verification

- user without `<app>-user` → 403; non-admin deploying the policy → 403
- lock before the policy CR is approved → 409 `policy-not-deployed`
- after approval → 200 with a base64 cipher; DB holds no plaintext
- unlock of that cipher as the same user → the original text
- unlock as a user with `<app>-user` but without the decrypt role → refused by the ORKs, no plaintext
  anywhere (response or logs)
- unlock with another tag → refused
- as a non-admin, `POST /realms/{realm}/tide-policy/add` returns `changeRequestId`, never a bare `id`
