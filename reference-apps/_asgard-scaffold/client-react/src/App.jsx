import { useEffect, useState } from "react";
import { IAMService } from "@tidecloak/js";
import config from "../tidecloak.json"; // the PUBLIC client's adapter config (tide-asgard-realm.sh export)

// Keep the token fresh while the page stays open - approvals can take longer than a token lasts.
IAMService.on("tokenExpired", () => IAMService.updateToken().catch(() => IAMService.doLogin()));

// Started at module load, not in the component, so StrictMode's double render logs in exactly once.
const login = IAMService.init(config, {
  onLoad: "login-required",
  checkLoginIframe: false,
  setupRequestEnclave: false, // started on demand when a Tide-secured delegation is requested
  dpopConfig: { mode: "strict", alg: "EdDSA" },
  // EXACT redirect URIs: the realm registers only these two (no wildcard, AP-94). PKCE S256 is
  // tidecloak-js's default (lib/tidecloak.js pkceMethod = 'S256'); the realm requires it.
  redirectUri: `${location.origin}/auth/redirect`,
  silentCheckSsoRedirectUri: `${location.origin}/silent-check-sso.html`,
  pkceMethod: "S256",
}).then((authenticated) => {
  // The login came back to /auth/redirect (the server serves index.html there). tidecloak-js has
  // already exchanged the code and cleared it from the URL; show the app at "/".
  if (location.pathname === "/auth/redirect") history.replaceState(null, "", "/");
  return authenticated;
});

// IAMService.fetch adds the DPoP proof and answers the backend's delegation 401 (signing with the DPoP
// key, and the Tide session key for Tide-secured endpoints), then retries - inside this one call.
async function call(path, init = {}) {
  const headers = { Authorization: `Bearer ${IAMService.getToken()}`, ...(init.headers ?? {}) };
  const res = await IAMService.fetch(new URL(path, location.origin).href, { ...init, headers });
  const code = res.headers.get("Asgard-Exception");
  const body = await res.text();
  let text = `${res.status} ${res.statusText}${code ? ` - ${code}` : ""}\n\n${body}`;
  if (code === "ResourceIdentityNotRegistered") {
    text += "\n\nThe backend's certificate is waiting for approval in TideCloak (REQUEST_REALM_CERT, then REQUEST_SERVER_CERT).";
  }
  return { text, ok: res.ok, body };
}

export default function App() {
  const [status, setStatus] = useState("Logging in...");
  const [ready, setReady] = useState(false);
  const [busy, setBusy] = useState(false);
  const [out, setOut] = useState("");
// [lock]
  const [text, setText] = useState("");
  const [cipher, setCipher] = useState(""); // the app would store this, not the text
// [/lock]

  useEffect(() => {
    login.then(
      () => { setStatus(`Logged in as ${IAMService.getName()}`); setReady(true); },
      (error) => setStatus(error.message),
    );
  }, []);

  const run = (path, init, onOk) => async (event) => {
    event?.preventDefault();
    setBusy(true);
    try {
      const result = await call(path, init);
      setOut(result.text);
      if (result.ok && onOk) onOk(JSON.parse(result.body));
    } catch (error) { setOut(error.message); }
    setBusy(false);
  };

  const disabled = !ready || busy;
  return (
    <>
      <h1>__APP_TITLE__</h1>
      <p>{status}</p>
      <section>
        <button disabled={disabled} onClick={run("/api/me")}>Who am I (GET /api/me)</button>
{/* [delegation] */}
        <button disabled={disabled} onClick={run("/api/delegated/users")}>Backend acts for me (GET /api/delegated/users)</button>
{/* [/delegation] */}
      </section>
{/* [lock] */}
      <form onSubmit={run("/api/lock", {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ text }),
      }, (json) => setCipher(json.cipher))}>
        <section>
          <input value={text} onChange={(e) => setText(e.target.value)} placeholder="Something to lock" required />
          <button disabled={disabled}>Lock</button>
          <button type="button" disabled={disabled} onClick={run("/api/admin/lock-policy", { method: "POST" })}>
            Admin: deploy lock policy
          </button>
        </section>
      </form>
      {/* Unlock goes through the backend: the ORKs check the policy and this user's roles, and the
          backend decrypts. A Tide-secured delegation, so the enclave may ask the user to approve. */}
      <form onSubmit={run("/api/unlock", {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ cipher }),
      })}>
        <section>
          <input value={cipher} onChange={(e) => setCipher(e.target.value)} placeholder="Cipher (base64) - filled in after Lock" required />
          <button disabled={disabled}>Unlock</button>
        </section>
      </form>
{/* [/lock] */}
      {out && <pre>{out}</pre>}
    </>
  );
}
