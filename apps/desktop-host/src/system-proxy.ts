/** Supply the Linux desktop's manual HTTP proxy when the Host has no explicit proxy. */
import { execFile } from 'node:child_process'
import { isIP } from 'node:net'
import { promisify } from 'node:util'
import type { loadLayeredEnv } from '@deepseek-ai/dsh-app-boot'

const run = promisify(execFile)
const SCHEMA = 'org.gnome.system.proxy'
const PROXY_NAMES = ['http_proxy', 'https_proxy', 'all_proxy']
type LaunchEnvironment = ReturnType<typeof loadLayeredEnv>
type ReadSetting = (schema: string, key: string) => Promise<string>

async function gsettings(schema: string, key: string): Promise<string> {
  try {
    const { stdout } = await run('/usr/bin/gsettings', ['get', schema, key], { timeout: 1500, maxBuffer: 16 * 1024 })
    return stdout.trim()
  } catch (_unavailable) {
    // Minimal Linux installations may have neither GSettings nor the GNOME proxy schemas.
    return ''
  }
}

function proxyAddress(rawHost: string, rawPort: string): string | undefined {
  const host = /^'([^']+)'$/u.exec(rawHost)?.[1]?.trim()
  const port = Number(rawPort)
  if (!host || !/^\d+$/u.test(rawPort) || !Number.isInteger(port) || port < 1 || port > 65535) return undefined
  if (isIP(host) === 6) return `http://[${host}]:${port}`
  if (!/^[\p{L}\p{N}_.-]+$/u.test(host)) return undefined
  const url = URL.parse(`http://${host}:${port}`)
  return url?.origin
}

function hostExceptions(raw: string): string {
  // GSettings prints a GVariant string array. Keep only entries representable in NO_PROXY.
  return [...raw.matchAll(/'([\p{L}\p{N}.*:_\[\]-]+)'/gu)].map(match => match[1]).join(',')
}

/**
 * Add system HTTP(S) proxy defaults to the Desktop Host's launch snapshot.
 * @param environment - Snapshot after loading the login shell and both dotenv layers.
 * @param platform - Host platform; only Linux uses this fallback.
 * @param read - Reads one GSettings value in its GVariant text form.
 * @returns The original snapshot or a snapshot with Linux manual proxy defaults. An explicit proxy, even if invalid, prevents fallback.
 */
export async function withDesktopSystemProxy(
  environment: LaunchEnvironment,
  platform: NodeJS.Platform = process.platform,
  read: ReadSetting = gsettings,
): Promise<LaunchEnvironment> {
  if (platform !== 'linux' || PROXY_NAMES.some(lower => [lower, lower.toUpperCase()]
    .some(name => Boolean(environment.get(name)?.value.trim())))) return environment
  if (await read(SCHEMA, 'mode') !== "'manual'") return environment

  const [httpHost, httpPort, httpsHost, httpsPort, same, exceptions, authenticated] = await Promise.all([
    read(`${SCHEMA}.http`, 'host'), read(`${SCHEMA}.http`, 'port'),
    read(`${SCHEMA}.https`, 'host'), read(`${SCHEMA}.https`, 'port'),
    read(SCHEMA, 'use-same-proxy'), read(SCHEMA, 'ignore-hosts'), read(`${SCHEMA}.http`, 'use-authentication'),
  ])
  // Do not read desktop-stored credentials or send unauthenticated requests to an authenticated proxy.
  if (authenticated === 'true') return environment
  const http = proxyAddress(httpHost, httpPort)
  const https = same === 'true' ? http : proxyAddress(httpsHost, httpsPort)
  if (http === undefined && https === undefined) return environment
  const defaults = new Map([
    ['http_proxy', http], ['https_proxy', https],
    ['no_proxy', environment.get('NO_PROXY')?.value.trim() ? undefined : hostExceptions(exceptions)],
  ])
  const fallback = (name: string) => {
    const value = defaults.get(name)
    return value ? { value, source: 'process' as const } : undefined
  }
  return {
    get: (name) => {
      const entry = environment.get(name)
      return entry?.value.trim() ? entry : fallback(name) ?? entry
    },
    getFrom: (name, sources) => {
      const entry = environment.getFrom(name, sources)
      return !sources.includes('process') || entry?.value.trim() ? entry : fallback(name) ?? entry
    },
  }
}
