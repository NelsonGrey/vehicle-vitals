import { createRoot } from 'react-dom/client';
import App from './App';
import './components.css';
import ErrorBoundary from './components/ErrorBoundary';
import { installAppStoreClickTracking } from './shared/ga4';
import './styles.css';

// Self-hosted (CSP font-src is 'self' only, no fonts.gstatic.com) weights
// backing the Tailwind `sans`/`serif` families -- these were previously
// declared in tailwind.config but never actually loaded, silently falling
// back to system fonts everywhere.
import '@fontsource/inter/latin-400.css';
import '@fontsource/inter/latin-500.css';
import '@fontsource/inter/latin-600.css';
import '@fontsource/inter/latin-700.css';
import '@fontsource/playfair-display/latin-400.css';
import '@fontsource/playfair-display/latin-600.css';
import '@fontsource/playfair-display/latin-700.css';

// GTM (VITE_GTM_ID, container GTM-5GHJHB5J in production) and the GA4 tag
// (VITE_GA_MEASUREMENT_ID) load from index.html. Consent stays denied until
// CookieConsentBanner updates it. This listener records App Store clicks on
// the marketing site and /app. It does not load a second Google tag.
installAppStoreClickTracking();

declare global {
  interface Window {
    dataLayer?: Array<Record<string, unknown>>;
    gtag?: (...args: unknown[]) => void;
  }
}

const container = document.getElementById('root');
if (!container) {
  throw new Error('Root element not found');
}

const root = createRoot(container);

root.render(
  <ErrorBoundary>
    <App />
  </ErrorBoundary>
);
