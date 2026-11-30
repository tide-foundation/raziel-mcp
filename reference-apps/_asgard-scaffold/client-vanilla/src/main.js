import { IAMService } from "@tidecloak/js";
import config from "../tidecloak.json"; // the PUBLIC client's adapter config (tide-asgard-realm.sh export)

const $ = (s) => document.querySelector(s);
const status = $("#status");
const out = $("#out");

// Keep the token fresh while the page stays open - approvals can take longer than a token lasts.
IAMService.on("tokenExpired", () => IAMService.updateToken().catch(() => IAMService.doLogin()));

// IAMService.fetch adds the DPoP proof. When the backend answers 401 asking for a resource delegation,
// tidecloak-js signs one with the DPoP key (and, for Tide-secured endpoints, the user's Tide session
// key), then retries - all inside this one call. Plain fetch() or secureFetch cannot do this.
async function call(path, init = {}) {
  const headers = { Authorization: `Bearer ${IAMService.getToken()}`, ...(init.headers ?? {}) };
  const res = await IAMService.fetch(new URL(path, location.origin).href, { ...init, headers });
  const code = res.headers.get("Asgard-Exception"); // Asgard's error code, when there is one
  const body = await res.text();
  out.hidden = false;
  out.textContent = `${res.status} ${res.statusText}${code ? ` - ${code}` : ""}\n\n${body}`;
  if (code === "ResourceIdentityNotRegistered") {
    out.textContent += "\n\nThe backend's certificate is waiting for approval in TideCloak (REQUEST_REALM_CERT, then REQUEST_SERVER_CERT).";
  }
  return { res, body };
}

async function main() {
  await IAMService.init(config, {
    onLoad: "login-required",
    checkLoginIframe: false,
    setupRequestEnclave: false, // started on demand when a Tide-secured delegation is requested
    dpopConfig: { mode: "strict", alg: "EdDSA" },
    // EXACT redirect URIs: the realm registers only these two (no wildcard, AP-94). PKCE S256 is
    // tidecloak-js's default (lib/tidecloak.js pkceMethod = 'S256'); the realm requires it.
    redirectUri: `${location.origin}/auth/redirect`,
    silentCheckSsoRedirectUri: `${location.origin}/silent-check-sso.html`,
    pkceMethod: "S256",
  });
  // The login came back to /auth/redirect (the server serves index.html there). tidecloak-js has
  // already exchanged the code and cleared it from the URL; show the app at "/".
  if (location.pathname === "/auth/redirect") history.replaceState(null, "", "/");
  status.textContent = `Logged in as ${IAMService.getName()}`;
  document.querySelectorAll("button").forEach((b) => (b.disabled = false));

  $("#me").onclick = () => call("/api/me");
// [delegation]
  $("#delegated").onclick = () => call("/api/delegated/users");
// [/delegation]
// [lock]
  $("#deploy").onclick = () => call("/api/admin/lock-policy", { method: "POST" });
  $("#lock").onsubmit = async (e) => {
    e.preventDefault();
    const { res, body } = await call("/api/lock", {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({ text: $("#text").value }),
    });
    if (res.ok) $("#cipher").value = JSON.parse(body).cipher; // the app would store this, not the text
  };
  // Unlock goes through the backend: the ORKs check the policy and this user's roles, and the backend
  // decrypts. A Tide-secured delegation, so the enclave may ask the user to approve.
  $("#unlock").onsubmit = (e) => {
    e.preventDefault();
    call("/api/unlock", {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({ cipher: $("#cipher").value }),
    });
  };
// [/lock]
}

main().catch((error) => (status.textContent = error.message));
