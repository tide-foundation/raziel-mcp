"use client";

import { useEffect } from "react";
import { useRouter } from "next/navigation";
import { useTideCloak } from "@tidecloak/nextjs";

// Post-auth redirect handler (I-16).
// The provider processes the OIDC callback (?code=...) while it initialises; this page only waits for
// that to finish, then leaves. @tidecloak 0.14.46 removed useAuthCallback: importing it fails the build.
// Login and logout both land here (see src/lib/useTideAuth.ts), so "not authenticated" is normal after
// a logout and is not an error.
export default function AuthRedirectPage() {
  const { authenticated, isInitializing, initError } = useTideCloak();
  const router = useRouter();

  useEffect(() => {
    if (!isInitializing) router.replace(authenticated ? "/dashboard" : "/");
  }, [authenticated, isInitializing, router]);

  if (initError) return <p>Authentication failed: {initError.message}</p>;
  return <p>Completing login...</p>;
}
