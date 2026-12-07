"use client";

import { TideCloakProvider } from "@tidecloak/nextjs";
import tcConfig from "../../data/tidecloak.json";

// Playbook: add-auth-nextjs-fresh Step 4a
// dpopConfig goes inside the config object, not as a separate JSX prop (I-12).
// From @tidecloak 0.14.46 the key is dpopConfig. The old useDPoP key is ignored without an error,
// and login then fails with 400 "DPoP proof is missing".
// Enables client-side DPoP proof generation (required for the hook's fetch).
export function Providers({ children }: { children: React.ReactNode }) {
  return (
    <TideCloakProvider
      config={{ ...tcConfig, dpopConfig: { mode: "strict", alg: "ES256" } }}
    >
      {children}
    </TideCloakProvider>
  );
}
