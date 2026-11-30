#!/usr/bin/env bash
# tide-asgard-realm.sh — realm side of an Asgard (ASP.NET Core) app.
#
#   clients   create the public FRONTEND client, the tide-mtls BACKEND client, the audience
#             mapper that puts BACKEND into the frontend's access tokens, and the `groups` mapper
#             (claim name mandated) on both clients
#   export    download both adapter configs into the app:
#               $CLIENT_DIR/tidecloak.json          (frontend, public)
#               $SERVER_DIR/appsettings.Tide.json   ({"Keycloak": <backend config>}, holds enrollment_token)
#   check     read the realm back and report what is missing, plus certificate enrollment state
#
# Required env:  REALM FRONTEND_CLIENT BACKEND_CLIENT APP_ORIGIN
# Optional env:  TIDECLOAK_URL (http://localhost:8080)  SERVER_DIR (./Server)  CLIENT_DIR (./ClientApp)
#                ALLOW_GROUPS_MAPPER_ON_EXISTING_CLIENT=1  add the groups mapper to an EXISTING client even
#                             with IGA on (only on TideCloak with iga-extensions 064731c; see below)
#                REALM_ROLES  space-separated realm roles the app's server-side checks need (created
#                             by `clients`; assigning them to users is left to the admin)
# Credentials:   KC_BOOTSTRAP_ADMIN_USERNAME / KC_BOOTSTRAP_ADMIN_PASSWORD from the environment or ./.env.
#                Never hardcode them (AP-41).
#
# ORDER: run `clients` BEFORE IGA is enabled when you can. The enable-IGA adopt-scan then attests both
# clients and the mappers in one pass. With IGA already on, every write here becomes a change request
# that must be approved before it exists (the script lists them).
#
# Source of the realm shape: asgard tests/aspnet/recipes/mtls-exchange.recipe.json (VERIFIED by the
# vendor's mtls-exchange.spec.ts). Requires: curl, jq.

set -euo pipefail

[ -f .env ] && { set -a; . ./.env; set +a; }

TIDECLOAK_URL="${TIDECLOAK_URL:-http://localhost:8080}"
TIDECLOAK_URL="${TIDECLOAK_URL%/}"
SERVER_DIR="${SERVER_DIR:-./Server}"
CLIENT_DIR="${CLIENT_DIR:-./ClientApp}"
: "${REALM:?set REALM}"
: "${FRONTEND_CLIENT:?set FRONTEND_CLIENT (the public browser client)}"
: "${BACKEND_CLIENT:?set BACKEND_CLIENT (the confidential tide-mtls client)}"
: "${APP_ORIGIN:?set APP_ORIGIN, e.g. http://localhost:3000}"
APP_ORIGIN="${APP_ORIGIN%/}"

ADMIN_USER="${KC_BOOTSTRAP_ADMIN_USERNAME:-${KC_ADMIN_USER:-admin}}"
ADMIN_PASS="${KC_BOOTSTRAP_ADMIN_PASSWORD:-${KC_ADMIN_PASSWORD:-}}"
if [ -z "$ADMIN_PASS" ]; then
  echo "ERROR: KC_BOOTSTRAP_ADMIN_PASSWORD is not set. Put it in a gitignored .env (AP-41)." >&2
  exit 1
fi

for bin in curl jq; do command -v "$bin" >/dev/null || { echo "ERROR: $bin is required" >&2; exit 1; }; done

ADMIN="$TIDECLOAK_URL/admin/realms/$REALM"

token() {
  # Master-admin tokens live ~60s: mint one per call rather than reusing.
  curl -sf -X POST "$TIDECLOAK_URL/realms/master/protocol/openid-connect/token" \
    --data-urlencode grant_type=password --data-urlencode client_id=admin-cli \
    --data-urlencode "username=$ADMIN_USER" --data-urlencode "password=$ADMIN_PASS" \
    | jq -r .access_token
}

# api METHOD PATH [JSON] — sets API_CODE and API_BODY. Call it directly (not in $(...)) when you need
# both; json() below is the subshell-safe form that prints only the body.
api() {
  local method="$1" path="$2" body="${3:-}" out
  out="$(mktemp)"
  local args=(-s -o "$out" -w '%{http_code}' -X "$method" "$ADMIN$path" -H "Authorization: Bearer $(token)")
  [ -n "$body" ] && args+=(-H 'Content-Type: application/json' -d "$body")
  API_CODE=$(curl "${args[@]}")
  API_BODY="$(cat "$out")"; rm -f "$out"
}

json() { api GET "$1"; printf '%s' "$API_BODY"; }

client_json() { json "/clients?clientId=$(jq -rn --arg v "$1" '$v|@uri')" | jq -c '.[0] // empty'; }

iga_enabled() { json "" | jq -r '.attributes.isIGAEnabled // "false"'; }

pending_crs() { json "/iga/change-requests?status=PENDING" | jq -c 'if type=="array" then . else [] end' 2>/dev/null || echo '[]'; }

report_write() { # report_write LABEL — reads API_CODE/API_BODY from the api call just made
  case "$API_CODE" in
    201|204)
      # With IGA on, Keycloak can answer 201 and still file a change request (MEASURED): say so.
      if [ "${IGA_ON:-false}" = "true" ]; then
        echo "  filed     $1 — IGA is on: approve its change request before tokens carry it"
      else
        echo "  created   $1"
      fi ;;
    202)     echo "  PENDING   $1 — filed as an IGA change request; approve it before it exists" ;;
    *)       echo "  FAILED    $1 — HTTP $API_CODE: ${API_BODY:0:300}" >&2; return 1 ;;
  esac
}

# The `groups` claim: name mandated by Tide (the ORK copies the access token's `groups` array into the
# doken; RelationshipAttestation Group subjects match it). Full path on, so same-named subgroups in
# different parents never collapse into one value. Declared before IGA so the adopt-scan attests it.
GROUPS_MAPPER='{"name":"groups","protocol":"openid-connect","protocolMapper":"oidc-group-membership-mapper",
  "config":{"claim.name":"groups","full.path":"true","access.token.claim":"true","id.token.claim":"false",
  "userinfo.token.claim":"false","introspection.token.claim":"true","lightweight.claim":"true"}}'

has_groups_mapper() { # has_groups_mapper CLIENT_JSON
  echo "$1" | jq -e '(.protocolMappers // []) | any(.protocolMapper=="oidc-group-membership-mapper"
    and .config["claim.name"]=="groups" and .config["access.token.claim"]=="true")' >/dev/null
}

# A browser client is right when it has EXACTLY <origin>/auth/redirect and <origin>/silent-check-sso.html
# (no wildcard: any path on the origin could otherwise receive an authorization code, AP-94), the
# exact web origin, and PKCE S256 (tidecloak-js sends S256 by default; the realm then refuses a code
# redemption without the verifier).
browser_client_ok() { # browser_client_ok CLIENT_JSON
  echo "$1" | jq -e --arg o "$APP_ORIGIN" '
    ((.redirectUris // []) | sort) == ([($o+"/auth/redirect"),($o+"/silent-check-sso.html")] | sort)
    and (.webOrigins // []) == [$o]
    and .attributes["pkce.code.challenge.method"] == "S256"' >/dev/null
}

# GROUPS-MAPPER SIGN-IN LOCKOUT. On a TideCloak built from tidecloak-iga-extensions `main-asgard-merge`
# (up to 6cae16b), ADDING a group-membership mapper to an EXISTING client while IGA is on breaks sign-in
# for that client for every user: every ORK answers "Attested unit signature validation failed". Fixed on
# iga-extensions origin/main by 064731c (PR #139); not on main-asgard-merge. A mapper shipped INSIDE the
# client-create request, or present before IGA is enabled (adopt-scan), is not affected. So: new clients
# get the mapper in their create body (below); an existing client under IGA is only given one when you
# set ALLOW_GROUPS_MAPPER_ON_EXISTING_CLIENT=1 because your TideCloak has the fix.
# Recovery if it happened: remove the mapper (a REMOVE_PROTOCOL_MAPPER change request), approve it.
ensure_groups_mapper() { # ensure_groups_mapper CLIENT_ID
  local c; c="$(client_json "$1")"
  if [ -z "$c" ]; then
    echo "  WAITING   groups mapper — $1 does not exist yet (approve its change request, rerun)"
  elif has_groups_mapper "$c"; then
    echo "  exists    groups mapper on $1"
  elif [ "${IGA_ON:-false}" = "true" ] && [ "${ALLOW_GROUPS_MAPPER_ON_EXISTING_CLIENT:-0}" != "1" ]; then
    echo "  SKIPPED   groups mapper on $1 — it already exists and IGA is on. Adding the mapper now locks every" >&2
    echo "            user out of $1 on TideCloak builds without iga-extensions 064731c" >&2
    echo "            (\"Attested unit signature validation failed\"). If your TideCloak has that fix, rerun with" >&2
    echo "            ALLOW_GROUPS_MAPPER_ON_EXISTING_CLIENT=1. Otherwise recreate the client or leave groups out." >&2
  else
    api POST "/clients/$(echo "$c" | jq -r .id)/protocol-mappers/models" "$GROUPS_MAPPER"
    report_write "groups mapper on $1 (claim \"groups\", access token, full path)"
  fi
}

cmd_clients() {
  IGA_ON="$(iga_enabled)"
  echo "Realm $REALM at $TIDECLOAK_URL (IGA enabled: $IGA_ON)"

  # 1. Frontend: public, standard flow, DPoP-bound tokens, the app origin.
  if [ -z "$(client_json "$FRONTEND_CLIENT")" ]; then
    api POST /clients "$(jq -nc \
      --arg id "$FRONTEND_CLIENT" --arg o "$APP_ORIGIN" --argjson gm "$GROUPS_MAPPER" '{
        clientId:$id, name:$id, enabled:true, publicClient:true, protocol:"openid-connect",
        standardFlowEnabled:true, implicitFlowEnabled:false, directAccessGrantsEnabled:false,
        rootUrl:$o, baseUrl:"/", redirectUris:[($o+"/auth/redirect"),($o+"/silent-check-sso.html")],
        webOrigins:[$o], fullScopeAllowed:true,
        attributes:{"dpop.bound.access.tokens":"true","pkce.code.challenge.method":"S256",
                    "post.logout.redirect.uris":($o+"/auth/redirect")},
        protocolMappers:[$gm]}')"   # groups mapper INSIDE the create request: never the lockout path
    report_write "public client $FRONTEND_CLIENT"
  elif browser_client_ok "$(client_json "$FRONTEND_CLIENT")"; then
    echo "  exists    public client $FRONTEND_CLIENT"
  else
    # An older client (wildcard redirect URIs, no PKCE): tighten it. Not a groups-mapper change, so this
    # is safe under IGA (it becomes a change request to approve).
    local fe0; fe0="$(client_json "$FRONTEND_CLIENT")"
    api PUT "/clients/$(echo "$fe0" | jq -r .id)" "$(echo "$fe0" | jq -c --arg o "$APP_ORIGIN" '
        .redirectUris=[($o+"/auth/redirect"),($o+"/silent-check-sso.html")] | .webOrigins=[$o]
        | .attributes["pkce.code.challenge.method"]="S256"
        | .attributes["post.logout.redirect.uris"]=($o+"/auth/redirect")')"
    report_write "fix $FRONTEND_CLIENT (exact redirect URIs, PKCE S256)"
  fi

  # 2. Backend: confidential, authenticated by its TideCloak-issued certificate, may call token exchange.
  local be; be="$(client_json "$BACKEND_CLIENT")"
  if [ -z "$be" ]; then
    api POST /clients "$(jq -nc --arg id "$BACKEND_CLIENT" --argjson gm "$GROUPS_MAPPER" '{
        clientId:$id, name:$id, enabled:true, publicClient:false, protocol:"openid-connect",
        clientAuthenticatorType:"tide-mtls", standardFlowEnabled:false, directAccessGrantsEnabled:false,
        serviceAccountsEnabled:false, fullScopeAllowed:true,
        attributes:{"standard.token.exchange.enabled":"true"}, protocolMappers:[$gm]}')"
    report_write "tide-mtls client $BACKEND_CLIENT"
  else
    local auth exch
    auth="$(echo "$be" | jq -r .clientAuthenticatorType)"
    exch="$(echo "$be" | jq -r '.attributes["standard.token.exchange.enabled"] // "false"')"
    if [ "$auth" = "tide-mtls" ] && [ "$exch" = "true" ] && [ "$(echo "$be" | jq -r .publicClient)" = "false" ]; then
      echo "  exists    tide-mtls client $BACKEND_CLIENT"
    else
      api PUT "/clients/$(echo "$be" | jq -r .id)" "$(echo "$be" | jq -c '
          .publicClient=false | .clientAuthenticatorType="tide-mtls"
          | .attributes["standard.token.exchange.enabled"]="true"')"
      report_write "fix $BACKEND_CLIENT (authenticator=$auth, token exchange=$exch)"
    fi
  fi

  # 3. Audience mapper on the frontend: BACKEND must be in the ACCESS token's aud. The backend's JWT
  #    validation needs it, and Token Exchange v2 refuses a subject token without it.
  local fe; fe="$(client_json "$FRONTEND_CLIENT")"
  if [ -z "$fe" ]; then
    echo "  WAITING   audience mapper — $FRONTEND_CLIENT does not exist yet (approve its change request, rerun)"
  elif echo "$fe" | jq -e --arg b "$BACKEND_CLIENT" \
      '(.protocolMappers // []) | any(.protocolMapper=="oidc-audience-mapper"
        and .config["included.client.audience"]==$b and .config["access.token.claim"]=="true")' >/dev/null; then
    echo "  exists    audience mapper $FRONTEND_CLIENT -> aud:$BACKEND_CLIENT"
  else
    api POST "/clients/$(echo "$fe" | jq -r .id)/protocol-mappers/models" "$(jq -nc --arg b "$BACKEND_CLIENT" '{
        name:($b+"-audience"), protocol:"openid-connect", protocolMapper:"oidc-audience-mapper",
        config:{"included.client.audience":$b,"access.token.claim":"true",
                "id.token.claim":"false","introspection.token.claim":"true"}}')"
    report_write "audience mapper $FRONTEND_CLIENT -> aud:$BACKEND_CLIENT"
  fi

  # 4. The `groups` claim on both clients: the browser's token comes from the frontend, and the token
  #    Asgard gets from token exchange is issued to the backend, so both must carry it.
  ensure_groups_mapper "$FRONTEND_CLIENT"
  ensure_groups_mapper "$BACKEND_CLIENT"

  # 5. Realm roles the server checks (e.g. who may deploy the lock policy, who may lock).
  local role
  for role in ${REALM_ROLES:-}; do
    api GET "/roles/$(jq -rn --arg v "$role" '$v|@uri')"
    if [ "$API_CODE" = "200" ]; then
      echo "  exists    realm role $role"
    else
      api POST /roles "$(jq -nc --arg n "$role" '{name:$n, description:"used by the app server for server-side authorization"}')"
      report_write "realm role $role (assign it to users in the admin console)"
    fi
  done

  if [ "$(iga_enabled)" = "true" ]; then
    echo
    echo "IGA is on. Pending change requests (approve and commit them, then rerun 'clients' and 'check'):"
    pending_crs | jq -r '.[] | "  \(.id)  \(.actionType)  \(.entityType // "")"'
  fi
}

cmd_export() {
  mkdir -p "$SERVER_DIR" "$CLIENT_DIR"
  local fe be fe_cfg be_cfg
  fe="$(client_json "$FRONTEND_CLIENT" | jq -r '.id // empty')"
  be="$(client_json "$BACKEND_CLIENT" | jq -r '.id // empty')"
  [ -n "$fe" ] && [ -n "$be" ] || { echo "ERROR: run 'clients' first (and approve its change requests)" >&2; exit 1; }

  local pairs=("$FRONTEND_CLIENT:$fe" "$BACKEND_CLIENT:$be") p
  for p in "${pairs[@]}"; do
    api GET "/vendorResources/get-installations-provider?clientId=${p#*:}&providerId=keycloak-oidc-keycloak-json"
    [ "$API_CODE" = "200" ] || {
      echo "ERROR: adapter export for ${p%%:*} returned HTTP $API_CODE. Is the realm licensed (setUpTideRealm)?" >&2; exit 1; }
    if [ "${p%%:*}" = "$FRONTEND_CLIENT" ]; then fe_cfg="$API_BODY"; else be_cfg="$API_BODY"; fi
  done

  echo "$fe_cfg" | jq -e '.["public-client"]==true and (has("enrollment_token")|not)' >/dev/null \
    || { echo "ERROR: $FRONTEND_CLIENT export is not a public config, or carries an enrollment_token" >&2; exit 1; }
  echo "$be_cfg" | jq -e '(.enrollment_token // "") != ""' >/dev/null \
    || { echo "ERROR: $BACKEND_CLIENT export has no enrollment_token — is its authenticator tide-mtls?" >&2; exit 1; }
  echo "$be_cfg" | jq -e '.jwk.keys | any(.crv=="Ed25519")' >/dev/null \
    || { echo "ERROR: no Ed25519 key in the adapter jwk — the realm needs IGA enabled for jwk to be exported" >&2; exit 1; }

  echo "$fe_cfg" | jq . > "$CLIENT_DIR/tidecloak.json"
  ( umask 077; echo "$be_cfg" | jq '{Keycloak: .}' > "$SERVER_DIR/appsettings.Tide.json" )
  echo "  wrote     $CLIENT_DIR/tidecloak.json (public)"
  echo "  wrote     $SERVER_DIR/appsettings.Tide.json (mode 600 — holds a LIVE enrollment_token)"
  if git -C "$SERVER_DIR" rev-parse >/dev/null 2>&1 && ! git -C "$SERVER_DIR" check-ignore -q appsettings.Tide.json; then
    echo "  WARNING   appsettings.Tide.json is NOT gitignored. Add it before committing." >&2
  fi
}

cmd_check() {
  local fail=0 fe be
  ok()  { echo "  ok        $1"; }
  bad() { echo "  MISSING   $1"; fail=1; }
  [ "$(iga_enabled)" = "true" ] && ok "IGA enabled" || bad "IGA enabled (Asgard enrollment is an IGA change request)"
  fe="$(client_json "$FRONTEND_CLIENT")"; be="$(client_json "$BACKEND_CLIENT")"
  [ -n "$fe" ] && echo "$fe" | jq -e '.publicClient and .standardFlowEnabled' >/dev/null \
    && ok "$FRONTEND_CLIENT is public with standard flow" || bad "$FRONTEND_CLIENT public client"
  [ -n "$fe" ] && echo "$fe" | jq -e --arg o "$APP_ORIGIN" '(.webOrigins // []) | index($o)' >/dev/null \
    && ok "$FRONTEND_CLIENT allows web origin $APP_ORIGIN" || bad "$FRONTEND_CLIENT web origin $APP_ORIGIN"
  [ -n "$fe" ] && browser_client_ok "$fe" \
    && ok "$FRONTEND_CLIENT has exact redirect URIs (/auth/redirect, /silent-check-sso.html) and PKCE S256" \
    || bad "$FRONTEND_CLIENT exact redirect URIs + PKCE S256 (rerun 'clients' to fix; no wildcards, AP-94)"
  [ -n "$fe" ] && echo "$fe" | jq -e --arg b "$BACKEND_CLIENT" '(.protocolMappers // []) | any(.protocolMapper=="oidc-audience-mapper"
      and .config["included.client.audience"]==$b and .config["access.token.claim"]=="true")' >/dev/null \
    && ok "audience mapper puts $BACKEND_CLIENT in the access token" || bad "audience mapper -> $BACKEND_CLIENT"
  [ -n "$be" ] && echo "$be" | jq -e '.clientAuthenticatorType=="tide-mtls" and (.publicClient|not)' >/dev/null \
    && ok "$BACKEND_CLIENT authenticates with tide-mtls" || bad "$BACKEND_CLIENT tide-mtls authenticator"
  [ -n "$be" ] && echo "$be" | jq -e '.attributes["standard.token.exchange.enabled"]=="true"' >/dev/null \
    && ok "$BACKEND_CLIENT may call token exchange" || bad "$BACKEND_CLIENT standard.token.exchange.enabled"
  [ -n "$fe" ] && has_groups_mapper "$fe" && ok "$FRONTEND_CLIENT carries the groups claim" || bad "$FRONTEND_CLIENT groups mapper (claim \"groups\", access token)"
  [ -n "$be" ] && has_groups_mapper "$be" && ok "$BACKEND_CLIENT carries the groups claim" || bad "$BACKEND_CLIENT groups mapper (claim \"groups\", access token)"
  local role
  for role in ${REALM_ROLES:-}; do
    api GET "/roles/$(jq -rn --arg v "$role" '$v|@uri')"
    [ "$API_CODE" = "200" ] && ok "realm role $role" || bad "realm role $role"
  done

  # The backend reaches TideCloak ONLY through the per-realm mTLS vhost. .NET does not resolve
  # *.localhost on its own, so locally this needs an /etc/hosts line.
  local vhost; vhost="$REALM.client.$(echo "$TIDECLOAK_URL" | sed -E 's|^[a-z]+://||; s|[:/].*$||')"
  if getent hosts "$vhost" >/dev/null 2>&1; then
    ok "$vhost resolves (the backend's mTLS endpoint, port 8443)"
  else
    bad "$vhost does not resolve — add \"127.0.0.1 $vhost\" to /etc/hosts (local) or publish DNS for it"
  fi

  echo
  echo "Certificate enrollment (starts when the server first runs):"
  local certs; certs=$(pending_crs)
  # Only point at the realm request when one is actually pending; a later backend files a server
  # request alone, against the realm certificate that already exists.
  echo "$certs" | jq -r '([.[] | select(.actionType=="REQUEST_REALM_CERT")] | length) as $realm
             | .[] | select(.actionType=="REQUEST_REALM_CERT" or .actionType=="REQUEST_SERVER_CERT")
             | "  PENDING   \(.actionType) \(.id)"
               + (if .actionType=="REQUEST_SERVER_CERT" and $realm > 0 then " — approve REQUEST_REALM_CERT first" else "" end)'
  # Backends that enrol at the same time on a realm with no certificate each file a realm CR.
  # Approving them all may leave backends on different realm CAs, and denying a realm request blocks
  # every server request chained to it for good (they stay DRAFT). So stop here and say what to do.
  local realm_crs; realm_crs=$(echo "$certs" | jq '[.[] | select(.actionType=="REQUEST_REALM_CERT")] | length')
  if [ "${realm_crs:-0}" -gt 1 ]; then
    echo "  PROBLEM   $realm_crs pending REQUEST_REALM_CERT for one realm — backends enrolled at the same time. Approve ONE realm request and the REQUEST_SERVER_CERT that depends on it, CANCEL the other pairs (never deny a realm request: its server requests stay DRAFT), then re-enrol each other backend: delete .tide-identity/resource.csr, run 'export' for a fresh token, start it (playbook Step 6)"
    fail=1
  fi
  local rc; rc=$(curl -s -o /dev/null -w '%{http_code}' "$TIDECLOAK_URL/realms/$REALM/tide-server-identity/realmCertificate")
  [ "$rc" = "200" ] && ok "realm certificate issued (a committed CR alone is not proof)" \
    || echo "  not yet   realm certificate (HTTP $rc) — start the server, then approve its change requests"
  return $fail
}

case "${1:-}" in
  clients) cmd_clients ;;
  export)  cmd_export ;;
  check)   cmd_check ;;
  *) sed -n '2,20p' "$0"; exit 2 ;;
esac
