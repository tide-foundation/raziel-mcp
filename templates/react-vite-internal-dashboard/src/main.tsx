import React from "react";
import ReactDOM from "react-dom/client";
import { TideCloakContextProvider } from "@tidecloak/react";
import App from "./App";
import tcConfig from "../public/tidecloak.json";

// The provider takes the adapter JSON directly as the config prop.
// dpopConfig goes inside the config object, not as a separate JSX prop (I-12).
// From @tidecloak 0.14.46 the key is dpopConfig. The old useDPoP key is ignored without an error,
// and login then fails with 400 "DPoP proof is missing".
ReactDOM.createRoot(document.getElementById("root")!).render(
  <React.StrictMode>
    <TideCloakContextProvider
      config={{ ...tcConfig, dpopConfig: { mode: "strict", alg: "ES256" } }}
    >
      <App />
    </TideCloakContextProvider>
  </React.StrictMode>
);
