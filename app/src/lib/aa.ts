import { create7702KernelAccount, create7702KernelAccountClient } from "@zerodev/ecdsa-validator";
import { createZeroDevPaymasterClient, getUserOperationGasPrice } from "@zerodev/sdk";
import { getEntryPoint, KERNEL_V3_3, KernelVersionToAddressesMap } from "@zerodev/sdk/constants";
import { http, type Hex } from "viem";
import {
  createPaymasterClient,
  type GetPaymasterDataParameters,
  type GetPaymasterDataReturnType,
  type GetPaymasterStubDataParameters,
  type GetPaymasterStubDataReturnType,
} from "viem/account-abstraction";
import { generatePrivateKey, privateKeyToAccount } from "viem/accounts";
import { baseSepolia } from "@colosseo/sdk";
import { chain, publicClient } from "./env";

export const aa: "fork" | "zerodev" = (import.meta.env.VITE_AA ?? (chain.id === baseSepolia.id ? "zerodev" : "fork")) === "zerodev" ? "zerodev" : "fork";
export const cheats = aa === "fork";

function backend() {
  if (aa === "zerodev") {
    const url = `${location.origin}/api/zerodev/${chain.id}`;
    const pm = createZeroDevPaymasterClient({ chain, transport: http(url) });
    const paymaster = {
      getPaymasterStubData: (p: GetPaymasterStubDataParameters) => pm.getPaymasterStubData(p).catch(() => ({}) as GetPaymasterStubDataReturnType),
      getPaymasterData: (p: GetPaymasterDataParameters) => pm.getPaymasterData(p).catch(() => ({}) as GetPaymasterDataReturnType),
    };
    return { bundler: url, paymaster };
  }
  return { bundler: "http://127.0.0.1:4337", paymaster: createPaymasterClient({ transport: http("http://127.0.0.1:4338") }) };
}

export function storedKey(name: string): Hex {
  let k = localStorage.getItem(name) as Hex | null;
  if (!k) {
    k = generatePrivateKey();
    localStorage.setItem(name, k);
  }
  return k;
}

export async function createSmartAccountClient(privateKey: Hex) {
  const account = await create7702KernelAccount(publicClient, {
    signer: privateKeyToAccount(privateKey),
    entryPoint: getEntryPoint("0.7"),
    kernelVersion: KERNEL_V3_3,
    accountImplementationAddress: KernelVersionToAddressesMap[KERNEL_V3_3].accountImplementationAddress,
  });
  const { bundler, paymaster } = backend();
  return create7702KernelAccountClient({
    account,
    chain,
    bundlerTransport: http(bundler),
    paymaster,
    client: publicClient,
    userOperation: { estimateFeesPerGas: ({ bundlerClient }) => getUserOperationGasPrice(bundlerClient) },
  });
}

export type SmartAccountClient = Awaited<ReturnType<typeof createSmartAccountClient>>;
