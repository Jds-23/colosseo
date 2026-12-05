interface ImportMetaEnv {
  readonly VITE_EXPLORER_URL?: string;
  readonly VITE_RPC_URL?: string;
  readonly VNET_SEPOLIA_ADMIN_URL?: string;
}

declare module "@deployment" {
  const value: any;
  export default value;
}
