// Everything a page might need that isn't page copy. Fill in the TODOs before launch;
// links left empty ('') hide the button that uses them.
export default {
  name: 'My Screen',
  // No trailing slash. Canonical URLs, sitemap and Open Graph all derive from it.
  url: 'https://mac-remote-screen.http200.shop', // TODO: final domain
  lang: 'en',
  tagline: 'See your Mac screen from your phone, from any room.',
  version: '1.0.0', // keep in sync with ../VERSION
  macos: 'macOS 12.3 or later',

  download: {
    mac: 'https://mac-remote-screen.http200.shop/download/MyScreen-1.0.0-mac.zip', // TODO
  },
  github: '', // TODO: 'https://github.com/OWNER/my-screen'

  // Donation platforms. Order = display order; empty url = hidden.
  donate: [
    { name: 'GitHub Sponsors', url: '', note: 'Monthly or one-time, no fees' },
    { name: 'Ko-fi', url: '', note: 'Buy me a coffee, card or PayPal' },
    { name: 'Buy Me a Coffee', url: '', note: 'One-time tip' },
  ],

  // Form endpoint for the "tell me when Windows/Linux is out" list (Buttondown,
  // Formspree, …). It must accept a POSTed `email` field. Empty = hide the form.
  notifyAction: '',
  contactEmail: '', // TODO: shown in the footer and on the privacy page

  twitter: '', // '@handle', for twitter:site
}
