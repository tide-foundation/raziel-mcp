"use client";

import { useTideCloak } from "@tidecloak/nextjs";
import { useTideAuth } from "@/lib/useTideAuth";
import { useEffect } from "react";

// Playbook: protect-routes-nextjs
// This is UI gating only — NOT real authorization.
// Real authorization happens in API routes via JWT verification.
export default function DashboardLayout({
  children,
}: {
  children: React.ReactNode;
}) {
  const { authenticated, isInitializing } = useTideCloak();
  const { login } = useTideAuth();

  useEffect(() => {
    if (!isInitializing && !authenticated) {
      login();
    }
  }, [isInitializing, authenticated, login]);

  if (isInitializing || !authenticated) {
    return <p>Checking authentication...</p>;
  }

  return <>{children}</>;
}
