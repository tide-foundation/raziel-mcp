#!/usr/bin/env bash
# tide-discover.sh — WHERE DOES THIS USER ACTUALLY STAND?
#
# WHY THIS EXISTS
# ---------------
# Every tool in the MCP server is read-only and takes a filename or a free-text string. Nothing
# takes the repo, nothing queries a live server, nothing persists. So the pack can answer "what is
# true about Tide" but never "where is THIS user, right now" — and once a server exists and realms
# can be printed on demand, an agent re-derives the world from the sentence you last typed.
#
# This script collects FACTS. It writes them to .tide/state.json. tide_plan routes on those facts
# instead of on keywords.
#
# WHAT IT IS NOT
# --------------
# Not a verdict, and not a clearance. It reports evidence and it states its blind spots (section
# `cannot_see`). Anything outside the repo that validates a JWT — gateways, ingress filters,
# managed authorizers, SaaS consuming TideCloak as upstream OIDC — is invisible here and is the
# most likely blocker.
#
# THREE RULES THIS SCRIPT OBEYS
# -----------------------------
#  1. EVERY PROBE IS A GET. Discovery mutates nothing. In particular it NEVER calls
#     POST /tide-admin/toggle-iga: that endpoint reads the FORM parameter `isIGAEnabled`, so a
#     JSON body's missing parameter FAILS OPEN TO true. The pack has already enabled IGA on
#     `master` by accident this way and triggered a Phase-6 ADOPT scan across every entity.
#  2. NO CREDENTIAL IS FETCHED, PRINTED, OR WRITTEN. It never calls GET /clusters/{id}/credentials
#     (that returns a client secret). It consumes credentials already in the environment and puts
#     none of them in the output. .tide/state.json is safe to commit.
#  3. UNREACHABLE IS NOT ABSENT. A section that could not run reports its status. "Could not reach
#     the server" must never render as "no cluster exists" — that produces a plan which recreates
#     infrastructure the user already has, which is the exact failure this script exists to
#     prevent. (Same error class the provisioning playbook calls out for API keys: a connection
#     failure is not a dead key.)
#
# USAGE
#   ./tide-discover.sh [project-dir]            # repo facts + live probes if creds are present
#   ./tide-discover.sh --no-live                # repo facts only
#   ./tide-discover.sh --out path/state.json    # default: <project-dir>/.tide/state.json
#
# CREDENTIALS (all optional; each missing one degrades ONE section to skipped_no_credential)
#   SKYCLOAK_API_KEY          -> Skycloak control plane (clusters, supported versions)
#   TIDECLOAK_URL             -> realm plane base URL (default http://localhost:8080)
#   TIDECLOAK_CLIENT_ID/_SECRET  -> hosted: automation client already in your env
#   KC_BOOTSTRAP_ADMIN_USERNAME/_PASSWORD -> local docker: admin-cli password grant
#
# Exit 0 always when the scan completes. Read `status` fields, not the exit code: a partial scan
# is a normal, useful result and must not look like a failure.

set -uo pipefail

DIR="."
OUT=""
NO_LIVE=0
while [ $# -gt 0 ]; do
  case "$1" in
    --no-live) NO_LIVE=1; shift ;;
    --out)     OUT="$2"; shift 2 ;;
    -h|--help) sed -n '2,50p' "$0"; exit 0 ;;
    *)         DIR="$1"; shift ;;
  esac
done

# Resolve --out against the INVOKING directory, before we cd. A relative --out that silently
# lands inside the scanned project is a surprise, and worse, it drops a file into a repo the user
# only asked us to read.
if [ -n "$OUT" ]; then
  case "$OUT" in /*) ;; *) OUT="$(pwd)/$OUT" ;; esac
fi

cd "$DIR" || { echo "no such dir: $DIR" >&2; exit 2; }
DIR="$(pwd)"
OUT="${OUT:-$DIR/.tide/state.json}"

command -v jq >/dev/null 2>&1 || { echo "ERROR: jq is required" >&2; exit 2; }

API="${SKYCLOAK_API:-https://api.skycloak.io}"
API_VERSION="${SKYCLOAK_API_VERSION:-2026-06-01.beta}"   # required on EVERY request (AP-HOST-4)
TIDECLOAK_URL="${TIDECLOAK_URL:-http://localhost:8080}"
PACK_VERSION="${TIDE_PACK_VERSION:-1.9.26}"
TTL=900
VERSION_FLOOR="0.14.46"   # MEASURED floor (2026-11-30). 0.14.17 is rejected by create; 0.14.20/0.14.41 fail licensing (KEYGEN_FAILED).

say() { [ "${QUIET:-0}" = "1" ] || echo "$@" >&2; }

# ============================================================================================
# TIER 1 — REPO FACTS. No credentials. No network.
# ============================================================================================

GREP() {
  grep -rnIE \
    --exclude-dir=node_modules --exclude-dir=.git --exclude-dir=dist --exclude-dir=build \
    --exclude-dir=.next --exclude-dir=vendor --exclude-dir=target --exclude-dir=__pycache__ \
    --exclude-dir=.tide \
    --exclude=*.tsbuildinfo --exclude=*-lock.json --exclude=*.lock --exclude=*.min.js \
    --exclude=*.map --exclude=*.snap \
    "$@" . 2>/dev/null
}

# CODE vs COMMENT. Lifted from templates/tidify-preflight/check-tidify.sh, and for the same
# reason: a good codebase DOCUMENTS the rules it follows, and a naive grep reports a COMPLIANT app
# as broken. A checker that punishes a codebase for explaining itself trains people to ignore it.
# Comment hits are dropped; only code counts.
COMMENT_RE='^[[:space:]]*(//|#|\*|/\*|--)'
code_only() {
  [ -z "$1" ] && return 0
  while IFS= read -r line; do
    [ -z "$line" ] && continue
    body=${line#*:}; body=${body#*:}
    printf '%s\n' "$body" | grep -qE "$COMMENT_RE" || printf '%s\n' "$line"
  done <<< "$1"
}

# Turn "file:line:text" lines into a JSON array of {file,line,text}.
hits_to_json() {
  local input="$1" limit="${2:-20}"
  if [ -z "$input" ]; then echo "[]"; return; fi
  printf '%s\n' "$input" | head -"$limit" | jq -R -s '
    split("\n") | map(select(length > 0)) | map(
      capture("^(?<file>[^:]*):(?<line>[0-9]+):(?<text>.*)$") // {file:".",line:"0",text:.}
      | {file: .file, line: (.line|tonumber), text: (.text | .[0:160])}
    )'
}

PKG="package.json"
has_dep() { [ -f "$PKG" ] && jq -e --arg d "$1" '((.dependencies//{}) + (.devDependencies//{})) | has($d)' "$PKG" >/dev/null 2>&1; }
dep_ver() { [ -f "$PKG" ] && jq -r --arg d "$1" '((.dependencies//{}) + (.devDependencies//{}))[$d] // empty' "$PKG" 2>/dev/null; }

say "==> scanning repo: $DIR"

# --- framework -------------------------------------------------------------------------------
FRAMEWORK="unknown"
if has_dep next; then FRAMEWORK="nextjs"
elif has_dep vite && has_dep react; then FRAMEWORK="react-vite"
elif ls ./*.csproj >/dev/null 2>&1 || find . -maxdepth 3 -name '*.csproj' -not -path './node_modules/*' 2>/dev/null | grep -q .; then FRAMEWORK="aspnet"
elif [ -f index.html ] || [ -f public/index.html ] || [ -f src/index.html ]; then FRAMEWORK="vanilla"
elif has_dep @tidecloak/js; then FRAMEWORK="vanilla"
fi

# next_major decides proxy.ts (16+) vs middleware.ts (<=15). Getting this wrong wires request
# interception into a file the framework never loads, which fails silently — no error, no guard.
NEXT_MAJOR="null"
if [ "$FRAMEWORK" = "nextjs" ]; then
  _nv="$(dep_ver next | sed 's/[^0-9.]//g' | cut -d. -f1)"
  [ -n "$_nv" ] && NEXT_MAJOR="$_nv"
fi

ROUTER="unknown"
if [ -f app/layout.tsx ] || [ -f app/layout.jsx ] || [ -f src/app/layout.tsx ]; then ROUTER="app"
elif [ -d pages ] || [ -d src/pages ]; then ROUTER="pages"
fi

INTERCEPTION="null"
for f in proxy.ts proxy.js src/proxy.ts src/proxy.js middleware.ts middleware.js src/middleware.ts src/middleware.js; do
  [ -f "$f" ] && { INTERCEPTION="\"$f\""; break; }
done

# --- Tide SDK + provider ---------------------------------------------------------------------
TIDE_SDK="null"
for s in @tidecloak/nextjs @tidecloak/react @tidecloak/js; do
  if has_dep "$s"; then TIDE_SDK="$(jq -n --arg n "$s" --arg v "$(dep_ver "$s")" '{name:$n,version:$v}')"; break; fi
done

PROVIDER="null"
_pv="$(code_only "$(GREP 'TideCloakProvider|TideCloakContextProvider' | head -5)")"
if [ -n "$_pv" ]; then
  _pf="$(printf '%s\n' "$_pv" | head -1 | cut -d: -f1)"
  _pc="$(printf '%s\n' "$_pv" | head -1 | grep -oE 'TideCloak(Context)?Provider' | head -1)"
  PROVIDER="$(jq -n --arg c "$_pc" --arg f "$_pf" '{component:$c,file:$f}')"
fi

# --- adapter JSON: this ALREADY holds the repo<->realm binding ---------------------------------
# realm + auth-server-url + resource have been sitting in this file the whole time. The binding
# exists; it has simply never been read as state. Everything in tier 4 is a join on these fields.
ADAPTER="null"
for p in data/tidecloak.json public/tidecloak.json tidecloak.json src/tidecloak.json; do
  if [ -f "$p" ]; then
    ADAPTER="$(jq --arg p "$p" '{
      path:$p, realm:(.realm//null), auth_server_url:(."auth-server-url"//null),
      resource:(.resource//null), has_jwk:(has("jwk")), has_vendor_id:(has("vendorId")),
      has_home_ork_url:(has("homeOrkUrl"))}' "$p" 2>/dev/null || echo "null")"
    break
  fi
done

# --- existing auth ----------------------------------------------------------------------------
EXISTING_AUTH="[]"
_ea=""
for d in next-auth @auth0/nextjs-auth0 @clerk/nextjs @supabase/supabase-js passport; do
  has_dep "$d" && _ea="$_ea $d"
done
[ -n "$_ea" ] && EXISTING_AUTH="$(printf '%s' "$_ea" | tr ' ' '\n' | jq -R -s 'split("\n")|map(select(length>0))')"

# --- JWT verifier + EdDSA capability -----------------------------------------------------------
# THE headline tidify blocker. A Tide realm sets defaultSignatureAlgorithm=EdDSA and every client
# inherits it (MEASURED: non-Tide realms are RS256 with no Ed25519 key at all). jsonwebtoken's
# algorithm allowlist is HS*/RS*/ES*/PS* with NO EdDSA. jwks-rsa fetches a REMOTE JWKS and pairs
# with RS256 — and the realm's OIDC JWKS also serves an RSA key, so pointing there can return the
# WRONG key with a 200. "It uses Keycloak" does not mean it can be tidified.
VERIFIERS=""
has_dep jose            && VERIFIERS="$VERIFIERS jose"
has_dep jsonwebtoken    && VERIFIERS="$VERIFIERS jsonwebtoken"
has_dep jwks-rsa        && VERIFIERS="$VERIFIERS jwks-rsa"
if GREP -l 'Microsoft\.IdentityModel|AddJwtBearer' --include=*.cs --include=*.csproj >/dev/null 2>&1; then
  VERIFIERS="$VERIFIERS microsoft.identitymodel"
fi
JWT_VERIFIER="$(printf '%s' "$VERIFIERS" | tr ' ' '\n' | jq -R -s 'split("\n")|map(select(length>0))')"

EDDSA_CAPABLE="null"
case "$VERIFIERS" in
  *jose*)                    EDDSA_CAPABLE="true" ;;
  *jsonwebtoken*|*jwks-rsa*) EDDSA_CAPABLE="false" ;;
  # Stock Microsoft.IdentityModel.Tokens ships no EdDSA (T-23). Capable only via Tide.Asgard.Core's
  # Ed25519 provider, which this scan cannot confirm from dependencies alone -> unknown, not false.
  *microsoft.identitymodel*) EDDSA_CAPABLE="null" ;;
esac

# --- algorithm pins that would REJECT a valid EdDSA token --------------------------------------
RS_PIN='algorithms?.{0,6}[:=].{0,6}[[]?.{0,3}(RS|PS|HS|ES)(256|384|512)|ValidAlgorithms.{0,40}RS256|"?alg"?.{0,4}[:=].{0,4}"?RS256'
ALG_PINS="$(hits_to_json "$(code_only "$(GREP "$RS_PIN" | head -20)")")"

# --- remote JWKS (must become the EMBEDDED adapter jwk — I-04 / AP-01) --------------------------
REMOTE_JWKS="$(hits_to_json "$(code_only "$(GREP 'createRemoteJWKSet|jwks_uri|/protocol/openid-connect/certs' | head -20)")")"

# --- surfaces that CANNOT be tidified (no headless Tide identity — GAP-063/064) -----------------
HEADLESS="$(hits_to_json "$(code_only "$(GREP 'client_credentials|serviceAccount|service_account|node-cron|cron\.schedule|CronJob|BullMQ|new Queue\(|celery|sidekiq' | head -20)")")"

# --- protected routes: which handlers actually verify, which only look like they do -------------
# Layers 1 and 2 (UI gating, route guards) are worth nothing for an API. Only a handler that
# verifies the token server-side is real. This lists both so the gap is visible.
#
# ⚠️ FOLLOW ONE LEVEL OF INDIRECTION. Real apps do not call verifyTideJWT in the handler; they call
# a wrapper. The pack's OWN customer-portal template is `export const GET = withAuth(...)` where
# withAuth lives in lib/auth/protect.ts. A scan that greps only the handler file reports that
# CORRECTLY PROTECTED route as unprotected — and a security scanner that cries wolf on a compliant
# codebase is one people learn to ignore. (Same lesson as the code-vs-comment classifier above.)
#
# So: the verifier symbol set is verifyTideJWT plus any FUNCTION exported by a file that calls it.
# `via` records how each verdict was reached, so a human can audit the claim instead of trusting it.
#
# ERR TOWARD "UNPROTECTED". A false "protected" hides a real hole; a false "unprotected" costs one
# glance. Only exported functions count — not types, not constants — and only one level is
# followed. Deeper indirection lands in `cannot_see`, not in a confident `true`.
VERIFIER_CORE='verifyTideJWT|verifyTideToken'
VERIFIER_SYMS="$VERIFIER_CORE"
while IFS= read -r vf; do
  [ -z "$vf" ] && continue
  for sym in $(grep -oE '^[[:space:]]*export[[:space:]]+(const|async[[:space:]]+function|function)[[:space:]]+[A-Za-z_][A-Za-z0-9_]*' "$vf" 2>/dev/null | awk '{print $NF}'); do
    VERIFIER_SYMS="$VERIFIER_SYMS|$sym"
  done
done <<< "$(GREP -l "$VERIFIER_CORE" 2>/dev/null | head -20)"

ROUTES="[]"
_rl=""
while IFS= read -r rf; do
  [ -z "$rf" ] && continue
  if grep -qE "\b($VERIFIER_CORE)\b" "$rf" 2>/dev/null; then
    _rl="$_rl$rf|true|direct"$'\n'
  elif _m="$(grep -oE "\b($VERIFIER_SYMS)\b" "$rf" 2>/dev/null | head -1)" && [ -n "$_m" ]; then
    _rl="$_rl$rf|true|wrapper:$_m"$'\n'
  else
    _rl="$_rl$rf|false|none"$'\n'
  fi
done <<< "$(find . -path ./node_modules -prune -o \( -path '*/api/*' -o -name 'route.ts' -o -name 'route.js' \) -type f -print 2>/dev/null | grep -E '\.(ts|js|tsx|jsx)$' | head -60)"
[ -n "$(printf '%s' "$_rl" | tr -d '[:space:]')" ] && ROUTES="$(printf '%s\n' "$_rl" | jq -R -s '
  split("\n")|map(select(length>0))|map(split("|")|{file:.[0], verified:(.[1]=="true"), via:.[2]})')"

# --- git --------------------------------------------------------------------------------------
GIT="null"
if git rev-parse --git-dir >/dev/null 2>&1; then
  GIT="$(jq -n --arg b "$(git rev-parse --abbrev-ref HEAD 2>/dev/null)" \
               --argjson d "$([ -n "$(git status --porcelain 2>/dev/null)" ] && echo true || echo false)" \
               '{branch:$b,dirty:$d}')"
fi

REPO_JSON="$(jq -n \
  --arg fw "$FRAMEWORK" --argjson nm "$NEXT_MAJOR" --arg router "$ROUTER" \
  --argjson interception "$INTERCEPTION" --argjson sdk "$TIDE_SDK" --argjson provider "$PROVIDER" \
  --argjson adapter "$ADAPTER" --argjson ea "$EXISTING_AUTH" --argjson jv "$JWT_VERIFIER" \
  --argjson ed "$EDDSA_CAPABLE" --argjson pins "$ALG_PINS" --argjson rj "$REMOTE_JWKS" \
  --argjson hl "$HEADLESS" --argjson routes "$ROUTES" --argjson git "$GIT" \
  '{status:"ok", provenance:"repo", framework:$fw, next_major:$nm, router:$router,
    interception_file:$interception, tide_sdk:$sdk, provider_wired:$provider, adapter_json:$adapter,
    existing_auth:$ea, jwt_verifier:$jv, eddsa_capable:$ed, alg_pins:$pins, remote_jwks:$rj,
    headless_surfaces:$hl, protected_routes:$routes, git:$git}')"

# ============================================================================================
# TIER 2 — SKYCLOAK CONTROL PLANE. Needs SKYCLOAK_API_KEY.
# ============================================================================================

SKY_JSON='{"status":"skipped_no_credential","provenance":"live","clusters":[]}'
if [ "$NO_LIVE" = "0" ] && [ -n "${SKYCLOAK_API_KEY:-}" ]; then
  say "==> probing Skycloak control plane"
  _resp="$(curl -s -m 20 -w '\n%{http_code}' "$API/clusters" \
            -H "API-Key: $SKYCLOAK_API_KEY" -H "API-Version: $API_VERSION" 2>/dev/null)"
  _code="$(printf '%s' "$_resp" | tail -1)"
  _body="$(printf '%s' "$_resp" | sed '$d')"
  case "$_code" in
    200)
      # `type` MUST be tidecloak. Skycloak's docs say identityPlatform:"TideCloak"; that field is
      # NOT schema-validated — accepted, ignored, and you get a plain Keycloak with no Tide
      # extensions. A cluster listed here as type=keycloak is that trap, already sprung.
      # Public-API version list. NOT /clusters/versions or /clusters/supported-versions: those are
      # dashboard endpoints, and on api.skycloak.io /clusters/<x> takes a cluster ID (400 uuid).
      # Response shape not yet measured; accept the likely ones.
      _sup="$(curl -s -m 20 "$API/cluster-types/tidecloak/versions" \
                -H "API-Key: $SKYCLOAK_API_KEY" -H "API-Version: $API_VERSION" 2>/dev/null \
              | jq -c '(if type=="array" then . else (.tidecloak // .versions // .supported_versions // .data // .items // []) end)
                       | map(if type=="object" then .version else . end) | map(select(type=="string"))' 2>/dev/null || echo '[]')"
      SKY_JSON="$(printf '%s' "$_body" | jq -c --argjson sup "${_sup:-[]}" --arg floor "$VERSION_FLOOR" '
        (if type=="array" then . else (.clusters // .items // []) end) as $cl |
        {status:"ok", provenance:"live",
         supported_versions:$sup,
         clusters: ($cl | map({
           id:(.id//null), name:(.name//null), type:(.type//null),
           version:(.version//null), status:(.status//null), location:(.location//null),
           is_tidecloak: ((.type//"") == "tidecloak"),
           below_floor: (((.version//"0")|split(".")|map(tonumber? // 0)) as $v |
                         ($floor|split(".")|map(tonumber? // 0)) as $f |
                         ($v[0]<$f[0]) or ($v[0]==$f[0] and ($v[1]<$f[1] or ($v[1]==$f[1] and $v[2]<$f[2]))))
         }))}' 2>/dev/null || echo '{"status":"ok","provenance":"live","clusters":[]}')" ;;
    401|403) SKY_JSON='{"status":"forbidden","provenance":"live","clusters":[],"note":"API key revoked or under-scoped. Keys are unlistable and undeletable with a device token; prune in the dashboard."}' ;;
    *)       SKY_JSON="$(jq -n --arg c "$_code" '{status:"unreachable",provenance:"live",clusters:[],http:$c,note:"Could NOT reach the control plane. This is not evidence that no cluster exists."}')" ;;
  esac
fi

# ============================================================================================
# TIER 3 — TIDECLOAK REALM PLANE. All GET. Needs a bearer token.
# ============================================================================================

REALMS_JSON='{"status":"skipped_no_credential","provenance":"live","realms":[]}'
get_token() {
  if [ -n "${TIDECLOAK_CLIENT_ID:-}" ] && [ -n "${TIDECLOAK_CLIENT_SECRET:-}" ]; then
    curl -s -m 15 -X POST "$TIDECLOAK_URL/realms/master/protocol/openid-connect/token" \
      --data-urlencode "grant_type=client_credentials" \
      --data-urlencode "client_id=$TIDECLOAK_CLIENT_ID" \
      --data-urlencode "client_secret=$TIDECLOAK_CLIENT_SECRET" 2>/dev/null | jq -r '.access_token // empty'
  elif [ -n "${KC_BOOTSTRAP_ADMIN_PASSWORD:-${KC_ADMIN_PASSWORD:-}}" ]; then
    curl -s -m 15 -X POST "$TIDECLOAK_URL/realms/master/protocol/openid-connect/token" \
      -d "client_id=admin-cli" -d "grant_type=password" \
      --data-urlencode "username=${KC_BOOTSTRAP_ADMIN_USERNAME:-${KC_ADMIN_USER:-admin}}" \
      --data-urlencode "password=${KC_BOOTSTRAP_ADMIN_PASSWORD:-${KC_ADMIN_PASSWORD}}" 2>/dev/null \
      | jq -r '.access_token // empty'
  fi
}

if [ "$NO_LIVE" = "0" ]; then
  if curl -sf -m 5 "$TIDECLOAK_URL/realms/master" >/dev/null 2>&1; then
    say "==> probing realm plane: $TIDECLOAK_URL"
    TOKEN="$(get_token)"
    if [ -z "$TOKEN" ]; then
      REALMS_JSON='{"status":"skipped_no_credential","provenance":"live","realms":[],"note":"Server is up but no usable credential in the environment."}'
    else
      _rl="$(curl -s -m 20 "$TIDECLOAK_URL/admin/realms" -H "Authorization: Bearer $TOKEN" 2>/dev/null \
             | jq -r '.[]?.realm' 2>/dev/null)"
      _acc="[]"
      while IFS= read -r r; do
        [ -z "$r" ] && continue
        # defaultSignatureAlgorithm is the single best "is this realm Tide" probe, and it is
        # MEASURED: non-Tide realms are RS256 with no Ed25519 key at all.
        _alg="$(curl -s -m 15 "$TIDECLOAK_URL/admin/realms/$r" -H "Authorization: Bearer $TOKEN" 2>/dev/null \
                | jq -r '.defaultSignatureAlgorithm // "unknown"')"
        # 200 = real TideCloak, 404 = plain Keycloak. iga-core-specific, READ-ONLY, mutates nothing.
        # NEVER probe this with POST /tide-admin/toggle-iga — it fails open and ENABLES IGA.
        _igc="$(curl -s -m 15 -o /dev/null -w '%{http_code}' \
                "$TIDECLOAK_URL/admin/realms/$r/iga/change-requests?status=PENDING" \
                -H "Authorization: Bearer $TOKEN" 2>/dev/null)"
        _crs=0
        [ "$_igc" = "200" ] && _crs="$(curl -s -m 15 "$TIDECLOAK_URL/admin/realms/$r/iga/change-requests?status=PENDING" \
                -H "Authorization: Bearer $TOKEN" 2>/dev/null | jq 'if type=="array" then length else 0 end' 2>/dev/null || echo 0)"
        _idp="$(curl -s -m 15 -o /dev/null -w '%{http_code}' \
                "$TIDECLOAK_URL/admin/realms/$r/identity-provider/instances/tide" \
                -H "Authorization: Bearer $TOKEN" 2>/dev/null)"
        _roles="$(curl -s -m 15 "$TIDECLOAK_URL/admin/realms/$r/roles" -H "Authorization: Bearer $TOKEN" 2>/dev/null \
                 | jq -c '[.[]?.name | select(startswith("_tide_"))]' 2>/dev/null || echo '[]')"
        # Encryption model is a ONE-WAY DOOR: self-encryption is permanently user-bound and cannot
        # be upgraded to shared later. The SDK call path is fundamentally different.
        _enc="none"
        printf '%s' "$_roles" | grep -q 'selfencrypt' && _enc="self"
        printf '%s' "$_roles" | grep -qE 'vvk|policy' && _enc="policy-governed"
        # admin_mode: INFERRED, never asserted. There is no VERIFIED read-only probe for the
        # firstAdmin -> multiAdmin flip, and finding out by attempting an approve is destructive
        # and forbidden. Counting committed holders of tide-realm-admin is the proposed inference;
        # until it is measured against a realm in each state this stays "unknown" unless clearly
        # positive. `unknown` MUST be treated downstream as multiAdmin: guessing firstAdmin wrongly
        # costs a 409 loop against a door that cannot be reopened; guessing the other way costs one
        # question. See GAP register entry for admin_mode.
        _mode="unknown"
        _rmuuid="$(curl -s -m 15 "$TIDECLOAK_URL/admin/realms/$r/clients?clientId=realm-management" \
                  -H "Authorization: Bearer $TOKEN" 2>/dev/null | jq -r '.[0].id // empty')"
        if [ -n "$_rmuuid" ]; then
          _holders="$(curl -s -m 15 "$TIDECLOAK_URL/admin/realms/$r/clients/$_rmuuid/roles/tide-realm-admin/users" \
                     -H "Authorization: Bearer $TOKEN" 2>/dev/null | jq 'if type=="array" then length else -1 end' 2>/dev/null || echo -1)"
          [ "${_holders:-0}" -ge 1 ] 2>/dev/null && _mode="multiAdmin"
        fi
        # CLIENT CONFIG for the realm this repo is actually bound to. Only that one: enumerating
        # every client on every realm is a lot of requests for facts nothing will consult.
        #
        # This is the highest-value probe in the script. Adding a redirect URI AFTER the multiAdmin
        # flip is a manual enclave approval in the admin console — so catching a missing one HERE
        # catches a one-way door while it is still a scripted write. "Plan redirect URIs up front"
        # is the standing rule; this is what makes it checkable instead of aspirational.
        _client="null"
        _adapter_realm="$(printf '%s' "$ADAPTER" | jq -r '.realm // empty' 2>/dev/null)"
        _adapter_client="$(printf '%s' "$ADAPTER" | jq -r '.resource // empty' 2>/dev/null)"
        if [ -n "$_adapter_client" ] && [ "$r" = "$_adapter_realm" ]; then
          _client="$(curl -s -m 15 "$TIDECLOAK_URL/admin/realms/$r/clients?clientId=$_adapter_client" \
                    -H "Authorization: Bearer $TOKEN" 2>/dev/null \
                    | jq -c '(.[0] // null) | if . == null then null else
                        {clientId:.clientId, redirect_uris:(.redirectUris//[]), web_origins:(.webOrigins//[])}
                      end' 2>/dev/null || echo null)"
          [ -z "$_client" ] && _client="null"
        fi
        _acc="$(printf '%s' "$_acc" | jq -c \
          --arg r "$r" --arg alg "$_alg" --arg igc "$_igc" --argjson crs "${_crs:-0}" \
          --arg idp "$_idp" --argjson roles "$_roles" --arg enc "$_enc" --arg mode "$_mode" \
          --argjson client "$_client" \
          '. + [{realm:$r, client:$client, default_signature_algorithm:$alg,
                 is_tide: (($alg=="EdDSA") and ($igc=="200")),
                 tidecloak_vendor_surface: ($igc=="200"),
                 pending_crs:$crs, tide_idp_present: ($idp=="200"),
                 tide_roles:$roles, encryption_model:$enc, admin_mode:$mode,
                 admin_mode_provenance:"inferred"}]')"
      done <<< "$_rl"
      REALMS_JSON="$(jq -n --argjson r "$_acc" --arg u "$TIDECLOAK_URL" \
        '{status:"ok", provenance:"live", url:$u, realms:$r}')"
    fi
  else
    REALMS_JSON="$(jq -n --arg u "$TIDECLOAK_URL" \
      '{status:"unreachable", provenance:"live", url:$u, realms:[],
        note:"No response. This is NOT evidence that the realm does not exist."}')"
  fi
fi

# ============================================================================================
# TIER 4 — BINDING AND DRIFT. The join. Cheapest high-value output in the whole script.
# ============================================================================================
#
# The redirect-URI check is worth the script on its own: adding a URI AFTER the multiAdmin flip is
# a manual enclave approval in the admin console. Catching it here catches a one-way door while it
# is still a scripted write.

APP_URL="${CLIENT_APP_URL:-http://localhost:3000}"
BINDING="$(jq -n \
  --argjson repo "$REPO_JSON" --argjson realms "$REALMS_JSON" --argjson sky "$SKY_JSON" \
  --arg appurl "$APP_URL" '
  # Bind BOTH lookups up front. A `... as $x |` used inside an array element swallows every
  # element after it, so the redirect-URI check silently vanished when it was inlined there.
  ($repo.adapter_json) as $a |
  (($appurl | rtrimstr("/")) + "/auth/redirect") as $target |
  (($realms.realms // []) | map(select(.realm == ($a.realm // ""))) | first) as $mine |
  if $a == null then
    {status:"ok", provenance:"repo", binding_status:"unbound", drift:[],
     note:"No adapter JSON in the repo. Nothing binds this app to a realm yet."}
  else
    {status:"ok", provenance:"repo",
     realm: $a.realm, auth_server_url: $a.auth_server_url, client: $a.resource,
     binding_status:
       (if $realms.status != "ok" then "unverified"
        elif ($realms.realms | map(.realm) | index($a.realm)) != null then "bound"
        else "drifted" end),
     drift:
       ([ # realm named by the adapter is not on the server
          (if ($realms.status == "ok") and (($realms.realms | map(.realm) | index($a.realm)) == null)
           then "adapter realm \"" + ($a.realm//"?") + "\" is not present on " + ($realms.url//"the server")
           else empty end),
          # no embedded jwk -> server-side verification cannot use createLocalJWKSet (I-04/AP-01)
          (if ($a.has_jwk|not)
           then "adapter JSON has no embedded jwk — server-side verification cannot use createLocalJWKSet (I-04/AP-01)"
           else empty end),
          # redirect-URI coverage. The SDKs redirect to <app>/auth/redirect (tidecloak-js IAMService
          # doLogin/doLogout default), so that is the URI that must be registered. A trailing "*" is a
          # prefix wildcard, so compare accordingly. Reported ONLY when the client was actually read —
          # never inferred from its absence.
          (if ($mine.client // null) != null
              # Bind the URI to $u first. Inside `$target | startswith(...)` the `.` rebinds to
              # $target, so `.[0:-1]` was a prefix of the APP URL, not of the registered URI —
              # every entry then matched itself and the check silently always passed.
              and (($mine.client.redirect_uris // []) | map(
                     . as $u |
                     if ($u | endswith("*")) then ($target | startswith($u[0:-1])) else $u == $target end
                   ) | any | not)
           then "client \"" + ($a.resource//"?") + "\" redirectUris do not cover " + $target
                + " — adding one after the multiAdmin flip is a MANUAL enclave approval"
           else empty end),
          # wildcard redirect URIs: any path on the origin can receive an authorization code (AP-94)
          (if ($mine.client // null) != null
              and (($mine.client.redirect_uris // []) | map(select(test("\\*"))) | length) > 0
           then "client \"" + ($a.resource//"?") + "\" has wildcard redirectUris "
                + (($mine.client.redirect_uris | map(select(test("\\*")))) | join(", "))
                + " — use exact <origin>/auth/redirect and <origin>/silent-check-sso.html (AP-94)"
           else empty end),
          # adapter points at a cluster that is not in this Skycloak account
          (if ($sky.status == "ok") and ($a.auth_server_url != null)
              and (($sky.clusters | length) > 0)
              and (($sky.clusters | map(select(.id != null and ($a.auth_server_url | contains(.id)))) | length) == 0)
           then "adapter auth-server-url does not match any cluster in your Skycloak account"
           else empty end)
        ])}
  end')"

# ============================================================================================
# EMIT
# ============================================================================================

# SCOPE THE DOORS TO THE BOUND REALM. A door crossed on some OTHER realm on the same server is not
# a door this app has crossed. Reporting every realm's doors makes an unbound app look locked in and
# an app bound to a fresh realm look like it has already flipped — which is the more expensive
# direction, because the plan would then skip governed writes that are still perfectly possible.
DOORS="$(jq -n --argjson b "$BINDING" --argjson r "$REALMS_JSON" '
  (($r.realms // []) | map(select(.realm == ($b.realm // ""))) | first) as $mine |
  [ (if ($b.auth_server_url // "") | test("skycloak\\.io") then "hosted_vs_local:hosted"
     elif ($b.auth_server_url // "") | test("localhost|127\\.0\\.0\\.1") then "hosted_vs_local:local"
     else empty end),
    (if ($mine.admin_mode // "") == "multiAdmin" then "multi_admin" else empty end),
    (if ($mine.encryption_model // "none") != "none"
     then "encryption_model:" + $mine.encryption_model else empty end)
  ]')"

mkdir -p "$(dirname "$OUT")"
jq -n \
  --arg ts "$(date -u +%Y-%m-%dT%H:%M:%SZ)" --arg pv "$PACK_VERSION" --argjson ttl "$TTL" \
  --argjson repo "$REPO_JSON" --argjson sky "$SKY_JSON" --argjson realms "$REALMS_JSON" \
  --argjson binding "$BINDING" --argjson doors "$DOORS" '
  {schema:1, generated_at:$ts, pack_version:$pv, ttl_seconds:$ttl,
   repo:$repo, skycloak:$sky, realms:$realms, binding:$binding,
   one_way_doors_crossed:$doors,
   cannot_see:[
     "API gateways, ingress JWT filters, managed serverless authorizers",
     "reverse proxies terminating auth",
     "SaaS products accepting OIDC but pinning RS256",
     "anything consuming TideCloak as an upstream OIDC provider",
     "whether admin_mode inference is correct — it is INFERRED, not measured",
     "route protection reached through MORE THAN ONE level of indirection — only one is followed"
   ]}' > "$OUT"

say "==> wrote $OUT"
say "    repo=$(jq -r .repo.framework "$OUT")  skycloak=$(jq -r .skycloak.status "$OUT")  realms=$(jq -r .realms.status "$OUT")  binding=$(jq -r .binding.binding_status "$OUT")"

# A partial scan is a normal result. Read the status fields, not this exit code.
exit 0
