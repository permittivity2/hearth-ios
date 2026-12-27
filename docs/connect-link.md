# The connect link

A suite's account page and welcome mail carry `https://account.<bd>/app/connect?u=<email>` (and its QR). The page
at that address has an "Open in the Hearth app" button whose link is `hearth://connect?bd=<bd>&u=<email>`.

- The app registers the `hearth` URL scheme; opening either link fills the onboarding screen with the suite and
  the address (`ConnectLink.parse`; anything else is ignored, an address that is not one is dropped).
- The QR scanner (VisionKit `DataScannerViewController`) reads the same text.
- The address goes to the authorize endpoint as `login_hint`, so the suite's sign-in page has it filled.
- **The https link opens the app only with Universal Links**, which need the Associated Domains entitlement (the paid
  Apple Developer Program) and an `apple-app-site-association` file on `account.<bd>`. Until then the https link opens
  the suite's page in Safari, and its button opens the app.

In the Simulator: `xcrun simctl openurl booted 'hearth://connect?bd=example.org&u=you%40example.org'`.
