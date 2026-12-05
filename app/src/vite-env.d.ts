interface ImportMetaEnv {
  readonly VITE_EXPLORER_URL?: string;
  readonly VITE_RPC_URL?: string;
  readonly VITE_ADMIN_RPC?: string;
  readonly VITE_AA?: string;
}

declare module "@deployment" {
  const value: any;
  export default value;
}
