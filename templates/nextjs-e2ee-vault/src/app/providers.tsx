"use client";

import { TideCloakProvider } from "@tidecloak/nextjs";
import tcConfig from "../../data/tidecloak.json";

// The provider takes the adapter JSON directly as the config prop.
// dpopConfig goes inside the config object, not as a separate JSX prop (I-12).
// From @tidecloak 0.14.46 the key is dpopConfig. The old useDPoP key is ignored without an error,
// and login then fails with 400 "DPoP proof is missing".
export function Providers({ children }: { children: React.ReactNode }) {
  return (
    <TideCloakProvider
      config={{ ...tcConfig, dpopConfig: { mode: "strict", alg: "ES256" } }}
    >
      {children}
    </TideCloakProvider>
  );
}
