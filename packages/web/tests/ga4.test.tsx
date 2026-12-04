import { readFileSync } from 'fs';
import { resolve } from 'path';
import { fireEvent, render, screen } from '@testing-library/react';
import { afterEach, describe, expect, it, vi } from 'vitest';
import AppStoreCallout from '../src/components/AppStoreCallout';
import {
  collectableGaMeasurementId,
  installAppStoreClickTracking,
  isAppStoreUrl,
  resetGa4ForTests,
  trackAppStoreClick,
  withoutRetiredMeasurementId,
} from '../src/shared/ga4';

const repoRoot = resolve(__dirname, '../../..');
const APPROVED_MEASUREMENT_ID = 'G-EDTWJ77TQ8';
const RETIRED_MEASUREMENT_ID = 'G-32PCGDSNT9';
const STORE_URL = 'https://apps.apple.com/app/vehicle-vitals/id6783861086';

describe('GA4 measurement ID', () => {
  it('accepts the approved Vehicle-Vitals measurement ID', () => {
    expect(collectableGaMeasurementId(`  ${APPROVED_MEASUREMENT_ID}  `)).toBe(
      APPROVED_MEASUREMENT_ID
    );
  });

  it('rejects the retired Firebase measurement ID and blank values', () => {
    expect(collectableGaMeasurementId(RETIRED_MEASUREMENT_ID)).toBeNull();
    expect(collectableGaMeasurementId('')).toBeNull();
    expect(collectableGaMeasurementId(undefined)).toBeNull();
    expect(collectableGaMeasurementId('%VITE_GA_MEASUREMENT_ID%')).toBeNull();
    expect(collectableGaMeasurementId('g-edtwj77tq8')).toBeNull();
    expect(withoutRetiredMeasurementId(RETIRED_MEASUREMENT_ID)).toBe('');
    expect(withoutRetiredMeasurementId('G-FQJQ74S5W4')).toBe('G-FQJQ74S5W4');
    expect(withoutRetiredMeasurementId(undefined)).toBe('');
  });

  it('does not keep the retired ID as a Firebase fallback', () => {
    const source = readFileSync(
      resolve(repoRoot, 'packages/web/src/shared/firebaseCore.ts'),
      'utf8'
    );
    expect(source).not.toMatch(/measurementId:\s*'G-32PCGDSNT9'/);
  });
});

describe('GA4 tag install', () => {
  const indexHtml = readFileSync(
    resolve(repoRoot, 'packages/web/index.html'),
    'utf8'
  );

  it('loads gtag.js after consent defaults and before GTM', () => {
    const consentAt = indexHtml.indexOf("gtag('consent', 'default'");
    const gaAt = indexHtml.indexOf('%VITE_GA_MEASUREMENT_ID%');
    const gtmAt = indexHtml.indexOf('googletagmanager.com/gtm.js');

    expect(consentAt).toBeGreaterThan(-1);
    expect(gaAt).toBeGreaterThan(consentAt);
    expect(gtmAt).toBeGreaterThan(gaAt);
    expect(indexHtml).toContain("analytics_storage: 'denied'");
    expect(indexHtml).toContain('send_page_view: false');
    expect(indexHtml).toContain('googletagmanager.com/gtag/js?id=');
    expect(indexHtml).toContain("id === 'G-32PCGDSNT9'");
    expect(indexHtml).toContain("/^G-[A-Z0-9]+$/");
  });

  it('writes the production measurement ID from the deploy workflow', () => {
    const workflow = readFileSync(
      resolve(repoRoot, '.github/workflows/master-pipeline.yml'),
      'utf8'
    );
    expect(workflow).toContain('GA_MEASUREMENT_ID=""');
    expect(workflow).toContain(
      'GA_MEASUREMENT_ID="${VITE_GA_MEASUREMENT_ID_PRODUCTION:-G-EDTWJ77TQ8}"'
    );
    expect(workflow).toContain(
      'Refusing retired GA4 measurement ID G-32PCGDSNT9'
    );
    expect(workflow).toContain(
      "printf 'VITE_GA_MEASUREMENT_ID=%s\\n' \"${GA_MEASUREMENT_ID:-}\""
    );
  });
});

describe('app_store_click', () => {
  afterEach(() => {
    resetGa4ForTests();
    delete window.gtag;
  });

  it('recognizes App Store destinations', () => {
    expect(isAppStoreUrl(STORE_URL)).toBe(true);
    expect(isAppStoreUrl('https://geo.itunes.apple.com/app/id6783861086')).toBe(
      true
    );
    expect(isAppStoreUrl('itms-apps://apps.apple.com/app/id6783861086')).toBe(
      true
    );
    expect(isAppStoreUrl('https://vehicle-vitals.com/app')).toBe(false);
    expect(
      isAppStoreUrl('https://example.com/listing', 'https://example.com/listing')
    ).toBe(true);
  });

  it('sends one beacon hit with link, page, and placement', () => {
    window.gtag = vi.fn();
    installAppStoreClickTracking({ measurementId: APPROVED_MEASUREMENT_ID });
    installAppStoreClickTracking({ measurementId: APPROVED_MEASUREMENT_ID });

    render(
      <AppStoreCallout href={STORE_URL} placement="getting_started" />
    );
    const link = screen.getByRole('link', {
      name: /View Vehicle-Vitals on the App Store/i,
    });
    expect(link).toHaveAttribute('data-vv-placement', 'getting_started');
    expect(link).toHaveAttribute('href', STORE_URL);

    fireEvent.click(link);

    expect(window.gtag).toHaveBeenCalledTimes(1);
    expect(window.gtag).toHaveBeenCalledWith('event', 'app_store_click', {
      link_url: STORE_URL,
      page_location: window.location.href,
      placement: 'getting_started',
      transport_type: 'beacon',
    });
  });

  it('labels clicks inside the button and defaults a missing placement', () => {
    window.gtag = vi.fn();
    installAppStoreClickTracking({ measurementId: APPROVED_MEASUREMENT_ID });

    const anchor = document.createElement('a');
    anchor.href = STORE_URL;
    const label = document.createElement('span');
    label.textContent = 'App Store';
    anchor.appendChild(label);
    document.body.appendChild(anchor);

    fireEvent.click(label);

    expect(window.gtag).toHaveBeenCalledWith(
      'event',
      'app_store_click',
      expect.objectContaining({
        link_url: STORE_URL,
        placement: 'app_store_link',
        transport_type: 'beacon',
      })
    );
  });

  it('ignores other links and does not send to the retired measurement ID', () => {
    window.gtag = vi.fn();
    installAppStoreClickTracking({ measurementId: RETIRED_MEASUREMENT_ID });
    trackAppStoreClick(STORE_URL, 'getting_started');

    const store = document.createElement('a');
    store.href = STORE_URL;
    store.textContent = 'Store';
    document.body.appendChild(store);
    fireEvent.click(store);

    const other = document.createElement('a');
    other.href = 'https://vehicle-vitals.com/help';
    other.textContent = 'Help';
    document.body.appendChild(other);
    fireEvent.click(other);

    expect(window.gtag).not.toHaveBeenCalled();
  });

  it('tracks a configured listing that is not on apps.apple.com', () => {
    window.gtag = vi.fn();
    const listing = 'https://example.com/vehicle-vitals/app-store';
    installAppStoreClickTracking({
      measurementId: APPROVED_MEASUREMENT_ID,
      storeUrl: listing,
    });

    const anchor = document.createElement('a');
    anchor.href = listing;
    anchor.setAttribute('data-vv-placement', 'footer');
    anchor.textContent = 'Download';
    document.body.appendChild(anchor);
    fireEvent.click(anchor);

    expect(window.gtag).toHaveBeenCalledWith(
      'event',
      'app_store_click',
      expect.objectContaining({
        link_url: listing,
        placement: 'footer',
        transport_type: 'beacon',
      })
    );
  });
});
