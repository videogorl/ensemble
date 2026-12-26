import type { Container } from './transport'
import { readLocal, saveLocal } from './cache'

export interface Configuration {
  containerIdentifier: string
  environment: 'development' | 'production'
  apiToken: string
}

interface SDK {
  configure(config: {
    locale: string
    services: {
      logger: Record<'log' | 'warn' | 'info' | 'error', () => void>
      authTokenStore: {
        putToken(container: string, token: string | null): void
        getToken(container: string): string | null
      }
    }
    containers: {
      containerIdentifier: string
      environment: Configuration['environment']
      apiTokenAuth: {
        apiToken: string
        persist: boolean
        signInButton: { id: string; theme: string }
        signOutButton: { id: string; theme: string }
      }
    }[]
  }): void
  getDefaultContainer(): Container
}

export function configuration(env: Record<string, string | undefined>): Configuration | undefined {
  const apiToken = env.VITE_CLOUDKIT_API_TOKEN?.trim()
  const containerIdentifier = env.VITE_CLOUDKIT_CONTAINER?.trim()
  const environment = env.VITE_CLOUDKIT_ENVIRONMENT?.trim() || 'development'
  if (!apiToken || !containerIdentifier || (environment !== 'development' && environment !== 'production')) return
  return { apiToken, containerIdentifier, environment }
}

export function cloudOwnerStorageKey(config: Configuration) {
  return `ensemble.icloud.owner.${config.containerIdentifier}.${config.environment}`
}

export function authControls() {
  const dialog = document.createElement('dialog')
  dialog.setAttribute('aria-label', 'Sign in to iCloud')
  const signIn = document.createElement('div')
  signIn.id = 'ensemble-icloud-sign-in'
  const cancel = document.createElement('button')
  cancel.textContent = 'Cancel'
  cancel.type = 'button'
  cancel.onclick = () => dialog.close()
  const status = document.createElement('p')
  status.setAttribute('role', 'status')
  status.textContent = 'Loading iCloud sign-in…'
  dialog.append(status, signIn, cancel)
  const signOut = document.createElement('div')
  signOut.id = 'ensemble-icloud-sign-out'
  signOut.hidden = true
  document.body.append(dialog, signOut)
  return {
    signInID: signIn.id,
    signOutID: signOut.id,
    get button() {
      const button = signIn.querySelector<HTMLElement>('.apple-auth-button:not([disabled])')
      return button?.onclick && button.style.display !== 'none' ? button : undefined
    },
    show() { if (!dialog.open) dialog.showModal() },
    ready() {
      status.textContent = 'Continue with Apple, then choose “Keep me signed in”. Without it, iCloud signs you out after about 30 minutes away.'
      const button = this.button
      if (!button || button instanceof HTMLButtonElement) return
      button.setAttribute('role', 'button')
      button.setAttribute('aria-label', 'Continue with Apple')
      button.tabIndex = 0
      button.onkeydown = event => {
        if (event.key !== 'Enter' && event.key !== ' ') return
        event.preventDefault()
        button.click()
      }
    },
    close() { if (dialog.open) dialog.close() },
    onClose(listener: () => void) { dialog.addEventListener('close', () => { if (!dialog.open) listener() }) },
  }
}

const sharePageLocales = new Set(('da-dk de-de en-au en-ca en-gb en-us es-es es-mx fi-fi fr-ca fr-fr it-it ja-jp ko-kr nl-nl no-no '
  + 'pl-pl pt-br pt-pt ru-ru sv-se tr-tr zh-cn zh-hk zh-tw').split(' '))

export function appleLocale(browserLanguage: string) {
  const { language, region } = new Intl.Locale(browserLanguage).maximize()
  const locale = `${language === 'nb' || language === 'nn' ? 'no' : language}-${region}`.toLowerCase()
  return sharePageLocales.has(locale) ? locale : 'en-us'
}

export async function loadCloudKit(config: Configuration, controls: ReturnType<typeof authControls>) {
  const browser = window as Window & { CloudKit?: SDK }
  if (!browser.CloudKit) {
    await new Promise<void>((resolve, reject) => {
      const script = document.createElement('script')
      script.src = 'https://cdn.apple-cloudkit.com/ck/2/cloudkit.js'
      script.onload = () => resolve()
      script.onerror = () => {
        script.remove()
        reject(new Error('iCloud sign-in could not load.'))
      }
      document.head.append(script)
    })
  }
  if (!browser.CloudKit) throw new Error('iCloud sign-in could not load.')
  const silent = () => {}
  const { containerIdentifier, environment, apiToken } = config
  const sessionKey = `ensemble.icloud.session.${containerIdentifier}.${environment}`
  browser.CloudKit.configure({
    locale: appleLocale(navigator.language),
    services: {
      logger: { log: silent, warn: silent, info: silent, error: silent },
      authTokenStore: {
        putToken: (_container, token) => saveLocal(sessionKey, token ?? undefined),
        getToken: () => readLocal(sessionKey) ?? null,
      },
    },
    containers: [{
      containerIdentifier, environment,
      apiTokenAuth: {
        apiToken, persist: true,
        signInButton: { id: controls.signInID, theme: 'medium' },
        signOutButton: { id: controls.signOutID, theme: 'medium' },
      },
    }],
  })
  return browser.CloudKit.getDefaultContainer()
}
