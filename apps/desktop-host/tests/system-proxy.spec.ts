import { describe, expect, it, vi } from 'vitest'
import { withDesktopSystemProxy } from '../src/system-proxy.ts'

type Environment = Parameters<typeof withDesktopSystemProxy>[0]
type Source = Parameters<Environment['getFrom']>[1][number]

function snapshot(values: Record<string, string> = {}, source: Source = 'process'): Environment {
  const get = (name: string) => {
    const value = values[name]
    return value === undefined ? undefined : { value, source }
  }
  return { get, getFrom: (name, sources) => sources.includes(source) ? get(name) : undefined }
}

const settings: Record<string, string> = {
  'proxy.mode': "'manual'",
  'proxy.use-same-proxy': 'true',
  'proxy.ignore-hosts': "['localhost', '::1', '*.internal.example', '192.168.0.0/16']",
  'proxy.http.host': "'127.0.0.1'",
  'proxy.http.port': '7890',
  'proxy.http.use-authentication': 'false',
  'proxy.https.host': "'2001:db8::2'",
  'proxy.https.port': '8080',
}

function reader(overrides: Record<string, string> = {}) {
  const values = { ...settings, ...overrides }
  return vi.fn(async (schema: string, key: string) => values[`${schema.replace('org.gnome.system.', '')}.${key}`] ?? '')
}

describe('Linux Desktop system proxy fallback', () => {
  it('follows a shared manual proxy and preserves literal host exceptions', async () => {
    const env = await withDesktopSystemProxy(snapshot({ http_proxy: '' }), 'linux', reader())
    expect(env.get('http_proxy')?.value).toBe('http://127.0.0.1:7890')
    expect(env.get('https_proxy')?.value).toBe('http://127.0.0.1:7890')
    expect(env.get('no_proxy')?.value).toBe('localhost,::1,*.internal.example')
    expect(env.getFrom('http_proxy', ['user-env'])).toBeUndefined()
  })

  it('supports separate proxies, IPv6, and an explicit bypass list', async () => {
    const env = await withDesktopSystemProxy(snapshot({ NO_PROXY: 'private.example' }, 'user-env'), 'linux', reader({ 'proxy.use-same-proxy': 'false' }))
    expect(env.get('https_proxy')?.value).toBe('http://[2001:db8::2]:8080')
    expect(env.get('NO_PROXY')?.value).toBe('private.example')
    expect(env.get('no_proxy')).toBeUndefined()
  })

  it.each(['http_proxy', 'HTTPS_PROXY', 'all_proxy'])('does not override an explicit %s, even if invalid', async (name) => {
    const env = snapshot({ [name]: 'not-an-address' }, 'user-env')
    const read = reader()
    expect(await withDesktopSystemProxy(env, 'linux', read)).toBe(env)
    expect(read).not.toHaveBeenCalled()
  })

  it.each(["'none'", "'auto'", ''])('uses no fallback for system mode %s', async (mode) => {
    const env = snapshot()
    const read = reader({ 'proxy.mode': mode })
    expect(await withDesktopSystemProxy(env, 'linux', read)).toBe(env)
    expect(read).toHaveBeenCalledOnce()
  })

  it.each([{ 'proxy.http.use-authentication': 'true' }, { 'proxy.http.host': "'proxy@unexpected'" }, { 'proxy.http.port': '65536' }])('does not use unsupported or invalid settings %o', async (overrides) => {
    const env = snapshot()
    expect(await withDesktopSystemProxy(env, 'linux', reader(overrides))).toBe(env)
  })

  it.each(['darwin', 'win32'] as const)('does not query system settings on %s', async (platform) => {
    const env = snapshot()
    const read = reader()
    expect(await withDesktopSystemProxy(env, platform, read)).toBe(env)
    expect(read).not.toHaveBeenCalled()
  })
})
