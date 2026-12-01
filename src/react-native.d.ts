// The few React Native pieces Clearlook uses, so the package builds without React Native installed.
declare module 'react-native' {
  export const NativeModules: Record<string, any>
  export const Platform: { OS: 'android' | 'ios' | string; Version: string | number }
}
declare const ErrorUtils: { getGlobalHandler(): (e: any, fatal?: boolean) => void; setGlobalHandler(h: (e: any, fatal?: boolean) => void): void } | undefined
declare const HermesInternal: { enablePromiseRejectionTracker?: (o: { allRejections: boolean; onUnhandled: (id: number, e: any) => void }) => void } | undefined
declare const __DEV__: boolean
declare function fetch(url: string, init: { method: string; headers: Record<string, string>; body: string }): Promise<{ status: number; headers: { get(k: string): string | null } }>
declare function setTimeout(f: () => void, ms: number): unknown
declare const console: { warn(...a: unknown[]): void }
declare function require(name: string): unknown
