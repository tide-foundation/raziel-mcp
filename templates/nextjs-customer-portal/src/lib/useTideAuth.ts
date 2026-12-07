"use client";

import { useMemo } from "react";
import { useTideCloak } from "@tidecloak/nextjs";

// Login and logout that return to /auth/redirect, the only redirect URI the realm allows.
//
// @tidecloak 0.14.46 changed the default: the hook's login()/logout() now return to the CURRENT page.
// 0.14.41 returned to <origin>/auth/redirect. With the pack's realm (redirectUris = /auth/redirect)
// the default fails with "Invalid parameter: redirect_uri" from any other page. Do not widen the
// realm to <origin>/* to "fix" that: name the redirect here instead.
export function useTideAuth() {
  const { IAMService } = useTideCloak();
  return useMemo(() => {
    const redirectUri = () => `${window.location.origin}/auth/redirect`;
    return {
      login: () => IAMService.doLogin({ redirectUri: redirectUri() }),
      logout: () => IAMService.doLogout({ redirectUri: redirectUri() }),
    };
  }, [IAMService]);
}
