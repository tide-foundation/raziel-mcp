import { useEffect } from "react";
import { useTideCloak, Authenticated, Unauthenticated } from "@tidecloak/react";
import { useTideAuth } from "./useTideAuth";

// IMPORTANT: isInitializing must be checked BEFORE Authenticated/Unauthenticated guards.
// Unauthenticated renders during init because the user is not yet authenticated.
function App() {
  const { isInitializing, initError } = useTideCloak();

  // Login and logout return to /auth/redirect (useTideAuth). The provider processes the OIDC callback
  // while it initialises; once it has, leave the callback path. @tidecloak 0.14.46 removed
  // useAuthCallback: importing it fails the build.
  const onCallbackPath = window.location.pathname === "/auth/redirect";
  useEffect(() => {
    if (onCallbackPath && !isInitializing) window.location.replace("/");
  }, [onCallbackPath, isInitializing]);

  if (initError) return <p>Authentication failed: {initError.message}</p>;
  if (onCallbackPath) return <p>Completing login...</p>;
  if (isInitializing) return <p>Initializing TideCloak...</p>;

  return (
    <>
      <Authenticated>
        <Dashboard />
      </Authenticated>
      <Unauthenticated>
        <LoginPage />
      </Unauthenticated>
    </>
  );
}

function LoginPage() {
  const { login } = useTideAuth();
  return (
    <div>
      <h1>Internal Dashboard</h1>
      <button onClick={login}>Login with Tide</button>
    </div>
  );
}

function Dashboard() {
  const { hasRealmRole, token, fetch: tideFetch } = useTideCloak();
  const { logout } = useTideAuth();

  // hasRealmRole() is UI gating only. It does NOT protect APIs.
  // Your backend must verify JWT server-side for any protected endpoint.
  const isAdmin = hasRealmRole("admin");

  async function fetchProtectedData() {
    // Replace this URL with your actual backend API.
    // The backend MUST verify the JWT server-side. This template has no backend.
    // The hook's fetch sees `Bearer <token>` and upgrades it to `DPoP <token>` plus a proof.
    // A plain fetch sends a DPoP-bound token without a proof, and the server's proof check rejects it (401).
    const res = await tideFetch("http://localhost:4000/api/data", {
      headers: { Authorization: `Bearer ${token}` },
    });
    if (!res.ok) {
      alert(`API returned ${res.status}. Is your backend running?`);
      return;
    }
    const data = await res.json();
    console.log("Protected data:", data);
  }

  return (
    <div>
      <h1>Dashboard</h1>

      {isAdmin && (
        <section>
          <h2>Admin Section</h2>
          <p>
            Visible to admins (UI gating only). API enforces the real check.
          </p>
        </section>
      )}

      <button onClick={fetchProtectedData}>Fetch Protected Data</button>
      <button onClick={logout}>Logout</button>
    </div>
  );
}

export default App;
