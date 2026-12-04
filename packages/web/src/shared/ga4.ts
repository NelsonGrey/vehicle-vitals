/**
 * GA4 helpers for the Vehicle-Vitals web property.
 *
 * The Google tag itself is loaded from index.html (gtag.js + gtag('config'))
 * when VITE_GA_MEASUREMENT_ID is set. This module does not load a second tag.
 * GTM-5GHJHB5J must not configure the same measurement ID.
 *
 * G-32PCGDSNT9 is not in the Vehicle-Vitals Analytics account. Never collect
 * with it, including when an older Firebase fallback or secret still carries it.
 */

export const RETIRED_GA_MEASUREMENT_ID = 'G-32PCGDSNT9';

const MEASUREMENT_ID_PATTERN = /^G-[A-Z0-9]+$/;
const APPLE_STORE_HOSTS = new Set([
  'apps.apple.com',
  'itunes.apple.com',
  'geo.itunes.apple.com',
]);

export const APP_STORE_CLICK_EVENT = 'app_store_click';
export const DEFAULT_APP_STORE_PLACEMENT = 'app_store_link';

let listenerInstalled = false;
let measurementIdOverride: string | undefined;
let configuredStoreUrlOverride: string | undefined;

export function collectableGaMeasurementId(value: unknown): string | null {
  if (typeof value !== 'string') {
    return null;
  }
  const id = value.trim();
  if (!MEASUREMENT_ID_PATTERN.test(id) || id === RETIRED_GA_MEASUREMENT_ID) {
    return null;
  }
  return id;
}

export function withoutRetiredMeasurementId(measurementId: unknown): string {
  if (typeof measurementId !== 'string') {
    return '';
  }
  return measurementId.trim() === RETIRED_GA_MEASUREMENT_ID
    ? ''
    : measurementId;
}

function activeMeasurementId(): string | null {
  const raw =
    measurementIdOverride !== undefined
      ? measurementIdOverride
      : import.meta.env.VITE_GA_MEASUREMENT_ID;
  return collectableGaMeasurementId(raw);
}

function configuredStoreUrl(): string {
  if (configuredStoreUrlOverride !== undefined) {
    return configuredStoreUrlOverride.trim();
  }
  return String(import.meta.env.VITE_IOS_APP_STORE_URL || '').trim();
}

export function isAppStoreUrl(href: string, configuredUrl = ''): boolean {
  try {
    const url = new URL(href, window.location.href);
    if (url.protocol === 'itms-apps:' || url.protocol === 'itms:') {
      return true;
    }
    if (APPLE_STORE_HOSTS.has(url.hostname)) {
      return true;
    }
    const expected = configuredUrl.trim();
    if (!expected) {
      return false;
    }
    const configured = new URL(expected, window.location.href);
    return url.href === configured.href;
  } catch {
    return false;
  }
}

function placementFor(anchor: HTMLAnchorElement): string {
  const explicit = anchor.getAttribute('data-vv-placement')?.trim();
  if (explicit) {
    return explicit.slice(0, 100);
  }
  return DEFAULT_APP_STORE_PLACEMENT;
}

/**
 * Record an App Store button click. transport_type beacon lets the hit leave
 * the page even when the browser navigates immediately. No-ops unless a
 * collectable measurement ID is configured, so development and the retired
 * Firebase ID do not send this event.
 */
export function trackAppStoreClick(
  linkUrl: string,
  placement: string
): void {
  if (!activeMeasurementId()) {
    return;
  }
  if (typeof window === 'undefined' || typeof window.gtag !== 'function') {
    return;
  }
  const pageLocation = window.location.href;
  window.gtag('event', APP_STORE_CLICK_EVENT, {
    link_url: linkUrl,
    page_location: pageLocation,
    placement,
    transport_type: 'beacon',
  });
}

function handleAppStoreClick(event: MouseEvent): void {
  const node = event.target;
  const element =
    node instanceof Element
      ? node
      : node instanceof Node
        ? node.parentElement
        : null;
  const anchor = element?.closest('a');
  if (!(anchor instanceof HTMLAnchorElement)) {
    return;
  }
  const linkUrl = anchor.href;
  if (!isAppStoreUrl(linkUrl, configuredStoreUrl())) {
    return;
  }
  trackAppStoreClick(linkUrl, placementFor(anchor));
}

/**
 * Listen for App Store links on the marketing site and /app. One listener
 * covers every placement, including links added later, without a second
 * gtag('config').
 */
export function installAppStoreClickTracking(options?: {
  measurementId?: string;
  storeUrl?: string;
}): void {
  if (options && 'measurementId' in options) {
    measurementIdOverride = options.measurementId;
  }
  if (options && 'storeUrl' in options) {
    configuredStoreUrlOverride = options.storeUrl;
  }
  if (listenerInstalled || typeof document === 'undefined') {
    return;
  }
  listenerInstalled = true;
  document.addEventListener('click', handleAppStoreClick, true);
}

/** Test isolation. Not used by the app. */
export function resetGa4ForTests(): void {
  if (listenerInstalled && typeof document !== 'undefined') {
    document.removeEventListener('click', handleAppStoreClick, true);
  }
  listenerInstalled = false;
  measurementIdOverride = undefined;
  configuredStoreUrlOverride = undefined;
}
