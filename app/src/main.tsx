import { QueryClientProvider } from "@tanstack/react-query";
import { StrictMode } from "react";
import { createRoot } from "react-dom/client";
import { WagmiProvider } from "wagmi";
import { App } from "./App";
import "./lib/posthog";
import { queryClient } from "./lib/queries";
import { TxProvider } from "./lib/txs";
import { WalletProvider, wagmiConfig } from "./lib/wallet";
import "./styles/tokens.css";
import "./styles/replay.css";
import "./styles/app.css";

createRoot(document.getElementById("root")!).render(
  <StrictMode>
    <WagmiProvider config={wagmiConfig}>
      <QueryClientProvider client={queryClient}>
        <WalletProvider>
          <TxProvider>
            <App />
          </TxProvider>
        </WalletProvider>
      </QueryClientProvider>
    </WagmiProvider>
  </StrictMode>,
);
